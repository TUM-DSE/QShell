#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/replay_manifest.hpp"
#include "qshell/replay_validation.hpp"
#include "qshell/slot_trace_analysis.hpp"

#include <boost/program_options.hpp>

#include <algorithm>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <set>
#include <stdexcept>
#include <thread>

namespace {
constexpr std::uint8_t lifecycle_healthy = 3;
constexpr std::uint8_t lifecycle_faulty = 5;

std::vector<std::uint8_t>
flatten(const std::vector<qshell::abi::axis_beat> &beats) {
  std::vector<std::uint8_t> bytes;
  for (const auto &beat : beats) {
    for (std::size_t i = 0; i < qshell::abi::beat_bytes; ++i) {
      if ((beat.keep & (std::uint64_t{1} << i)) != 0) {
        bytes.push_back(beat.data[i]);
      }
    }
  }
  return bytes;
}

std::string to_hex(const std::vector<std::uint8_t> &bytes) {
  static constexpr char digits[] = "0123456789abcdef";
  std::string result;
  result.reserve(bytes.size() * 2);
  for (const auto byte : bytes) {
    result.push_back(digits[byte >> 4]);
    result.push_back(digits[byte & 0x0f]);
  }
  return result;
}

qshell::service_binding wait_healthy(qshell::control_client &client,
                                     std::uint32_t endpoint) {
  for (std::size_t attempt = 0; attempt < 1000; ++attempt) {
    const auto binding = client.read_service_binding(endpoint);
    if (binding.quarantined || binding.lifecycle == lifecycle_faulty) {
      throw std::runtime_error("service faulted during setup");
    }
    if (binding.available && !binding.decoupled &&
        binding.lifecycle == lifecycle_healthy) {
      return binding;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  throw std::runtime_error("service did not become healthy");
}

void require_binding(qshell::control_client &client,
                     const qshell::replay_stream_spec &stream,
                     const qshell::service_binding &expected,
                     std::uint32_t expected_route_version) {
  const auto current = client.read_service_binding(stream.endpoint);
  if (!current.available || current.quarantined || current.decoupled ||
      current.lifecycle != lifecycle_healthy ||
      current.physical_slot != stream.region ||
      current.service_generation != expected.service_generation) {
    throw std::runtime_error("service binding changed for endpoint " +
                             std::to_string(stream.endpoint));
  }
  const auto route = client.read_route_binding(stream.capability);
  if (route.active_endpoint_id != stream.endpoint ||
      route.active_route_version != expected_route_version ||
      route.active_service_generation != current.service_generation) {
    throw std::runtime_error("route owner/generation changed for capability " +
                             std::to_string(stream.capability));
  }
}

} // namespace

int mixed_replay_records(int argc, char **argv) {
  namespace po = boost::program_options;
  std::string manifest_path, output_path;
  std::size_t limit = 0;
  std::uint32_t queue_limit = 4, service_interval = 1, timeout_ms = 1000;
  std::uint32_t device = 0;
  bool setup = false, setup_only = false, packed_return = false;
  bool slot_trace = false;
  std::string mode = "bounded";

  po::options_description options("qshell mixed-replay options");
  options.add_options()("help,h", "show help")(
      "manifest", po::value<std::string>(&manifest_path)->required(),
      "TSV stream manifest")("output", po::value<std::string>(&output_path),
                             "JSON-lines result path (not needed with "
                             "--setup-only)")(
      "limit", po::value<std::size_t>(&limit)->default_value(0),
      "maximum rounds per stream (0: all)")(
      "queue-limit", po::value<std::uint32_t>(&queue_limit)->default_value(4),
      "per-service queue limit in records")(
      "service-interval",
      po::value<std::uint32_t>(&service_interval)->default_value(1),
      "service interval in shell cycles")(
      "setup", po::bool_switch(&setup),
      "reset and install all manifest routes")(
      "mode", po::value<std::string>(&mode)->default_value("bounded"),
      "scheduler mode set up for every service: exclusive, bounded, or auto "
      "(exclusive for a service with one manifest stream)")(
      "setup-only", po::bool_switch(&setup_only),
      "with --setup, configure owners/routes and exit without DMA")(
      "packed-return", po::bool_switch(&packed_return),
      "explicitly use the packed host-return transport (required)")(
      "slot-trace", po::bool_switch(&slot_trace),
      "capture bounded passive per-round physical-slot intervals")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "DMA timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, options), vm);
  if (vm.count("help")) {
    std::cout << options << '\n';
    return 0;
  }
  po::notify(vm);
  if (!setup_only && !vm.count("output")) {
    throw std::runtime_error("--output is required unless using --setup-only");
  }
  if (setup_only && !setup) {
    throw std::runtime_error("--setup-only requires --setup");
  }
  if (!packed_return) {
    throw std::runtime_error(
        "mixed replay requires explicit --packed-return for its packed image");
  }
  if (mode != "exclusive" && mode != "bounded" && mode != "auto") {
    throw std::runtime_error("mode must be exclusive, bounded, or auto");
  }
  if (!setup && !vm["mode"].defaulted()) {
    throw std::runtime_error("--mode configures services and requires --setup");
  }
  if (queue_limit == 0 || service_interval == 0 || timeout_ms == 0) {
    throw std::runtime_error(
        "queue-limit, service-interval, and timeout-ms must be positive");
  }

  std::ifstream manifest_input(manifest_path);
  if (!manifest_input) {
    throw std::runtime_error("failed to open manifest: " + manifest_path);
  }
  auto streams = qshell::parse_replay_manifest(manifest_input);
  qshell::validate_replay_regions(streams, setup);
  const auto manifest_dir = std::filesystem::path(manifest_path).parent_path();
  for (auto &stream : streams) {
    if (std::filesystem::path(stream.payload_file).is_relative()) {
      stream.payload_file = (manifest_dir / stream.payload_file).string();
    }
    if (std::filesystem::path(stream.expected_file).is_relative()) {
      stream.expected_file = (manifest_dir / stream.expected_file).string();
    }
  }

  std::vector<std::vector<std::vector<std::uint8_t>>> inputs, answers;
  std::size_t rounds = 0;
  std::uint32_t max_record_beats = 1;
  for (const auto &stream : streams) {
    inputs.push_back(
        qshell::read_replay_hex_records(stream.payload_file, limit));
    answers.push_back(
        qshell::read_replay_hex_records(stream.expected_file, limit));
    if (inputs.back().empty() ||
        inputs.back().size() != answers.back().size()) {
      throw std::runtime_error(
          "input and known-answer line counts differ for endpoint " +
          std::to_string(stream.endpoint));
    }
    if (rounds == 0) {
      rounds = inputs.back().size();
    } else if (inputs.back().size() != rounds) {
      throw std::runtime_error(
          "all manifest streams must have equal round counts");
    }
    for (const auto &payload : inputs.back()) {
      const auto bytes = qshell::abi::header_bytes + payload.size();
      max_record_beats = std::max<std::uint32_t>(
          max_record_beats,
          static_cast<std::uint32_t>((bytes + qshell::abi::beat_bytes - 1) /
                                     qshell::abi::beat_bytes));
    }
  }

  if (rounds > std::numeric_limits<std::uint32_t>::max()) {
    throw std::runtime_error("round count exceeds QShell round ID width");
  }

  qshell::coyote_control_io io(device);
  qshell::control_client client(io);
  qshell::validate_replay_return_mode(packed_return,
                                      client.supports_packed_host_return());
  std::vector<qshell::service_binding> bindings(streams.size());
  std::vector<std::uint32_t> route_versions(streams.size(), 0);
  std::vector<std::size_t> binding_order;
  std::set<std::uint32_t> seen_endpoints;
  for (std::size_t i = 0; i < streams.size(); ++i) {
    if (seen_endpoints.insert(streams[i].endpoint).second)
      binding_order.push_back(i);
  }
  std::sort(binding_order.begin(), binding_order.end(),
            [&](auto left, auto right) {
              return streams[left].region < streams[right].region;
            });
  if (setup) {
    client.reset_epoch();
    for (const auto index : binding_order) {
      const auto &stream = streams[index];
      client.set_service_state({stream.endpoint, false, false});
      qshell::abi::service_scheduler_policy_body policy;
      policy.endpoint_id = stream.endpoint;
      policy.max_streams = static_cast<std::uint32_t>(std::count_if(
          streams.begin(), streams.end(), [&](const auto &candidate) {
            return candidate.endpoint == stream.endpoint;
          }));
      if (mode == "exclusive" && policy.max_streams != 1) {
        throw std::runtime_error(
            "exclusive mode needs one manifest stream per service; endpoint " +
            std::to_string(stream.endpoint) + " has " +
            std::to_string(policy.max_streams));
      }
      policy.mode =
          mode == "exclusive" || (mode == "auto" && policy.max_streams == 1)
              ? qshell::abi::scheduler_mode::exclusive
              : qshell::abi::scheduler_mode::bounded;
      policy.max_records_per_stream = queue_limit;
      policy.max_record_beats = max_record_beats;
      policy.service_interval_cycles = service_interval;
      client.configure_service_scheduler(policy);
      client.set_service_state({stream.endpoint, true, false});
      const auto binding = wait_healthy(client, stream.endpoint);
      if (binding.physical_slot != stream.region) {
        throw std::runtime_error(
            "allocated service endpoint " + std::to_string(stream.endpoint) +
            " to physical RP " + std::to_string(binding.physical_slot) +
            ", manifest requires " + std::to_string(stream.region));
      }
      for (std::size_t i = 0; i < streams.size(); ++i) {
        if (streams[i].endpoint == stream.endpoint)
          bindings[i] = binding;
      }
    }
    for (const auto &stream : streams) {
      qshell::abi::install_route_body route;
      route.capability_id = stream.capability;
      route.context_id = stream.context;
      route.source_endpoint_id = stream.source;
      route.decoder_endpoint_id = stream.endpoint;
      route.correction_endpoint_id = stream.correction_endpoint;
      route.syndrome_schema_id = stream.syndrome_schema;
      route.correction_schema_id = stream.correction_schema;
      route.initial_round_id = 0;
      route.initial_route_version = 1;
      route.queue_limit_records = queue_limit;
      client.install_route(route);
    }
    for (std::size_t i = 0; i < streams.size(); ++i) {
      route_versions[i] =
          client.read_route_binding(streams[i].capability).active_route_version;
      if (route_versions[i] != 1) {
        throw std::runtime_error("new route did not install at version one");
      }
    }
  } else {
    for (std::size_t i = 0; i < streams.size(); ++i) {
      const auto &stream = streams[i];
      const auto binding = wait_healthy(client, stream.endpoint);
      if (binding.physical_slot != stream.region) {
        throw std::runtime_error(
            "manifest physical RP does not match active binding");
      }
      const auto route = client.read_route(stream.capability);
      if (route.context_id != stream.context ||
          route.source_endpoint_id != stream.source ||
          route.decoder_endpoint_id != stream.endpoint ||
          route.correction_endpoint_id != stream.correction_endpoint ||
          route.syndrome_schema_id != stream.syndrome_schema ||
          route.correction_schema_id != stream.correction_schema) {
        throw std::runtime_error(
            "manifest route does not match installed route");
      }
      bindings[i] = binding;
      route_versions[i] =
          client.read_route_binding(stream.capability).active_route_version;
    }
  }
  for (std::size_t i = 0; i < streams.size(); ++i) {
    require_binding(client, streams[i], bindings[i], route_versions[i]);
  }
  if (setup_only) {
    std::cout << "configured " << streams.size()
              << " manifest streams; setup-only mode, no DMA performed\n";
    return 0;
  }

  std::ofstream output(output_path);
  if (!output) {
    throw std::runtime_error("failed to open output: " + output_path);
  }
  output << "{\"kind\":\"setup\",\"streams\":" << streams.size()
         << ",\"gateway_vfpga\":0,\"packed_host_return\":true,\"setup\":"
         << (setup ? "true" : "false") << "}\n";

  qshell::coyote_transport transport(0, device);
  std::vector<std::vector<std::uint64_t>> trace_durations(streams.size());
  for (std::size_t round = 0; round < rounds; ++round) {
    for (std::size_t i = 0; i < streams.size(); ++i) {
      require_binding(client, streams[i], bindings[i], route_versions[i]);
    }
    const auto counters_before = client.snapshot_datapath();
    std::vector<std::vector<std::uint8_t>> tx, round_answers;
    std::vector<qshell::abi::record_header> expected;
    std::vector<std::size_t> response_bounds;
    std::vector<qshell::slot_trace_identity> trace_expected;
    std::size_t receive_bytes = 0;
    for (std::size_t i = 0; i < streams.size(); ++i) {
      const auto &stream = streams[i];
      qshell::abi::record input;
      input.header.type = qshell::abi::record_class::syndrome;
      input.header.flags = qshell::abi::flag_end_of_round;
      input.header.context_id = stream.context;
      input.header.round_id = static_cast<std::uint32_t>(round);
      input.header.schema_id = stream.syndrome_schema;
      input.header.source_endpoint_id = stream.source;
      input.header.route_capability_id = stream.capability;
      input.payload = inputs[i][round];
      tx.push_back(flatten(qshell::abi::encode_record(input)));

      qshell::abi::record_header identity;
      identity.type = qshell::abi::record_class::correction;
      identity.context_id = stream.context;
      identity.round_id = static_cast<std::uint32_t>(round);
      identity.schema_id = stream.correction_schema;
      identity.source_endpoint_id = stream.endpoint;
      identity.destination_endpoint_id = stream.correction_endpoint;
      identity.route_capability_id = stream.capability;
      identity.route_version = route_versions[i];
      expected.push_back(identity);
      trace_expected.push_back({stream.region, stream.endpoint, stream.context,
                                static_cast<std::uint32_t>(round),
                                stream.syndrome_schema, stream.capability,
                                route_versions[i],
                                bindings[i].service_generation, 0});
      round_answers.push_back(answers[i][round]);
      const auto exact_bytes =
          qshell::abi::header_bytes + answers[i][round].size();
      if (exact_bytes > stream.response_bound) {
        throw std::runtime_error(
            "known answer exceeds response bound for endpoint " +
            std::to_string(stream.endpoint));
      }
      const auto aligned_bytes = ((exact_bytes + qshell::abi::beat_bytes - 1) /
                                  qshell::abi::beat_bytes) *
                                 qshell::abi::beat_bytes;
      if (aligned_bytes >
          std::numeric_limits<std::size_t>::max() - receive_bytes) {
        throw std::runtime_error("packed response batch size overflow");
      }
      receive_bytes += aligned_bytes;
      response_bounds.push_back(stream.response_bound);
    }

    std::uint32_t trace_epoch = 0;
    if (slot_trace) {
      client.clear_slot_trace();
      const auto cleared = client.read_slot_trace_status();
      if (cleared.enabled || cleared.frozen || cleared.overflow ||
          cleared.invalid || cleared.count != 0 ||
          cleared.capacity < streams.size())
        throw std::runtime_error(
            "slot-trace is not clear or lacks batch capacity");
      trace_epoch = cleared.epoch;
      client.arm_slot_trace();
      const auto armed = client.read_slot_trace_status();
      if (armed.epoch != trace_epoch || !armed.enabled || armed.frozen ||
          armed.overflow || armed.invalid || armed.count != 0)
        throw std::runtime_error("slot-trace failed to arm cleanly");
      for (std::size_t i = 0; i < streams.size(); ++i)
        require_binding(client, streams[i], bindings[i], route_versions[i]);
    }
    std::vector<std::uint8_t> receive_poison(receive_bytes, 0xa5);
    std::vector<std::uint8_t> beat_stream;
    try {
      beat_stream = transport.roundtrip_packed_many(
          tx, receive_poison, std::chrono::milliseconds(timeout_ms),
          std::chrono::microseconds(50));
    } catch (const std::exception &) {
      // Show how far the batch got inside QShell before giving up.
      const auto counters = client.snapshot_datapath();
      std::cerr << "round " << round << ": QShell ingress accepted "
                << counters.ingress_accepted - counters_before.ingress_accepted
                << " rejected "
                << counters.ingress_rejected - counters_before.ingress_rejected
                << ", corrections accepted "
                << counters.corrections_accepted -
                       counters_before.corrections_accepted
                << " rejected "
                << counters.corrections_rejected -
                       counters_before.corrections_rejected
                << " of " << streams.size() << " records\n";
      for (const auto path : {qshell::abi::telemetry_path::ingress,
                              qshell::abi::telemetry_path::correction}) {
        for (std::size_t code = 1; code < qshell::abi::error_code_count;
             ++code) {
          try {
            const auto reason = client.read_datapath_rejection_reason(
                counters.snapshot_generation, path,
                static_cast<qshell::abi::error_code>(code));
            if (reason.count != 0) {
              std::cerr << "  "
                        << (path == qshell::abi::telemetry_path::ingress
                                ? "ingress"
                                : "correction")
                        << " rejections with error code 0x" << std::hex << code
                        << std::dec << ": " << reason.count << '\n';
            }
          } catch (const std::exception &) {
            // Codes without a counter are not reported.
          }
        }
      }
      throw;
    }
    for (std::size_t i = 0; i < streams.size(); ++i) {
      require_binding(client, streams[i], bindings[i], route_versions[i]);
    }
    const auto counters_after = client.snapshot_datapath();
    if (counters_after.reset_generation != counters_before.reset_generation ||
        counters_after.ingress_accepted < counters_before.ingress_accepted ||
        counters_after.ingress_rejected != counters_before.ingress_rejected ||
        counters_after.corrections_accepted <
            counters_before.corrections_accepted ||
        counters_after.corrections_rejected !=
            counters_before.corrections_rejected ||
        counters_after.ingress_accepted - counters_before.ingress_accepted !=
            streams.size() ||
        counters_after.corrections_accepted -
                counters_before.corrections_accepted !=
            streams.size()) {
      throw std::runtime_error("QShell datapath counters indicate missing or "
                               "rejected batch records");
    }
    const auto records = qshell::match_packed_replay_responses(
        beat_stream, expected, response_bounds, round_answers);
    std::vector<qshell::slot_trace_record> trace_records;
    qshell::slot_trace_status trace_frozen_status{};
    if (slot_trace) {
      client.freeze_slot_trace();
      trace_frozen_status = client.read_slot_trace_status();
      if (trace_frozen_status.epoch != trace_epoch ||
          trace_frozen_status.enabled || !trace_frozen_status.frozen ||
          trace_frozen_status.overflow || trace_frozen_status.invalid ||
          trace_frozen_status.count != streams.size())
        throw std::runtime_error("slot-trace frozen status/count invalid");
      trace_records = qshell::order_slot_trace_records(
          client.read_slot_trace_snapshot(trace_epoch), trace_expected);
      for (std::size_t i = 0; i < trace_records.size(); ++i)
        trace_durations[i].push_back(trace_records[i].end_cycle -
                                     trace_records[i].start_cycle);
    }
    output << "{\"round\":" << round << ",\"responses\":[";
    for (std::size_t i = 0; i < records.size(); ++i) {
      output << (i ? "," : "") << "{\"endpoint\":" << streams[i].endpoint
             << ",\"region\":" << streams[i].region
             << ",\"context\":" << streams[i].context
             << ",\"schema\":" << streams[i].correction_schema
             << ",\"payload\":\"" << to_hex(records[i].payload) << "\"}";
    }
    output << "]";
    if (slot_trace) {
      output << ",\"slot_trace_semantics\":\"simultaneous_in_flight_physical_"
                "slot_work\",\"slot_trace\":{\"capture\":{\"epoch\":"
             << trace_epoch
             << ",\"status\":{\"count\":" << trace_frozen_status.count
             << ",\"capacity\":" << trace_frozen_status.capacity
             << ",\"enabled\":"
             << (trace_frozen_status.enabled ? "true" : "false")
             << ",\"frozen\":"
             << (trace_frozen_status.frozen ? "true" : "false")
             << ",\"overflow\":"
             << (trace_frozen_status.overflow ? "true" : "false")
             << ",\"invalid\":"
             << (trace_frozen_status.invalid ? "true" : "false")
             << "}},\"intervals\":[";
      for (std::size_t i = 0; i < trace_records.size(); ++i) {
        const auto &r = trace_records[i];
        output << (i ? "," : "") << "{\"slot\":" << r.slot
               << ",\"endpoint\":" << r.endpoint_id
               << ",\"owner_generation\":" << r.owner_generation
               << ",\"capability\":" << r.capability_id
               << ",\"context\":" << r.context_id << ",\"round\":" << r.round_id
               << ",\"schema\":" << r.schema_id
               << ",\"route_version\":" << r.route_version
               << ",\"record_sequence\":" << r.record_sequence
               << ",\"start_cycle\":" << r.start_cycle
               << ",\"end_cycle\":" << r.end_cycle
               << ",\"duration_cycles\":" << (r.end_cycle - r.start_cycle)
               << "}";
      }
      output << "],\"pairwise_overlaps\":[";
      const auto overlaps = qshell::slot_trace_pair_overlaps(trace_records);
      for (std::size_t i = 0; i < overlaps.size(); ++i) {
        const auto &pair = overlaps[i];
        output << (i ? "," : "")
               << "{\"slot_a\":" << trace_records[pair.index_a].slot
               << ",\"slot_b\":" << trace_records[pair.index_b].slot
               << ",\"overlap_cycles\":" << pair.overlap_cycles
               << ",\"fraction_of_interval_a\":" << pair.fraction_a
               << ",\"fraction_of_interval_b\":" << pair.fraction_b
               << ",\"fraction_of_shorter_interval\":" << pair.fraction_shorter
               << "}";
      }
      output << "]}";
    }
    output << "}\n";
  }
  if (slot_trace) {
    output << "{\"kind\":\"slot_trace_summary\",\"quantiles\":\"linear_"
              "interpolation\",\"clock_units\":\"cycles\",\"semantics\":"
              "\"simultaneous_in_flight_physical_slot_work_not_engine_stage_"
              "overlap\",\"slots\":[";
    for (std::size_t i = 0; i < streams.size(); ++i) {
      output << (i ? "," : "") << "{\"slot\":" << streams[i].region
             << ",\"p50_cycles\":"
             << qshell::slot_trace_quantile(trace_durations[i], 0.50)
             << ",\"p99_cycles\":"
             << qshell::slot_trace_quantile(trace_durations[i], 0.99)
             << ",\"max_cycles\":"
             << *std::max_element(trace_durations[i].begin(),
                                  trace_durations[i].end())
             << "}";
    }
    output << "]}\n";
  }
  std::cout << "replayed " << rounds << " rounds across " << streams.size()
            << " manifest streams to " << output_path << '\n';
  return 0;
}
