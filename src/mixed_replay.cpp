#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/replay_manifest.hpp"
#include "qshell/replay_validation.hpp"

#include <boost/program_options.hpp>

#include <algorithm>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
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
  bool setup = false;

  po::options_description options("qshell mixed-replay options");
  options.add_options()("help,h", "show help")(
      "manifest", po::value<std::string>(&manifest_path)->required(),
      "TSV stream manifest")("output",
                             po::value<std::string>(&output_path)->required(),
                             "JSON-lines result path")(
      "limit", po::value<std::size_t>(&limit)->default_value(0),
      "maximum rounds per stream (0: all)")(
      "queue-limit", po::value<std::uint32_t>(&queue_limit)->default_value(4),
      "per-service queue limit in records")(
      "service-interval",
      po::value<std::uint32_t>(&service_interval)->default_value(1),
      "service interval in shell cycles")(
      "setup", po::bool_switch(&setup),
      "reset and install all manifest routes")(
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
  std::vector<qshell::service_binding> bindings;
  std::vector<std::uint32_t> route_versions(streams.size(), 0);
  bindings.reserve(streams.size());
  if (setup) {
    client.reset_epoch();
    for (const auto &stream : streams) {
      client.set_service_state({stream.endpoint, false, false});
      qshell::abi::service_scheduler_policy_body policy;
      policy.endpoint_id = stream.endpoint;
      policy.mode = qshell::abi::scheduler_mode::bounded;
      policy.max_streams = 1;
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
      bindings.push_back(binding);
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
    for (const auto &stream : streams) {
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
      bindings.push_back(binding);
      route_versions[bindings.size() - 1] =
          client.read_route_binding(stream.capability).active_route_version;
    }
  }
  for (std::size_t i = 0; i < streams.size(); ++i) {
    require_binding(client, streams[i], bindings[i], route_versions[i]);
  }

  std::ofstream output(output_path);
  if (!output) {
    throw std::runtime_error("failed to open output: " + output_path);
  }
  output << "{\"kind\":\"setup\",\"streams\":" << streams.size()
         << ",\"gateway_vfpga\":0,\"setup\":" << (setup ? "true" : "false")
         << "}\n";

  qshell::coyote_transport transport(0, device);
  for (std::size_t round = 0; round < rounds; ++round) {
    for (std::size_t i = 0; i < streams.size(); ++i) {
      require_binding(client, streams[i], bindings[i], route_versions[i]);
    }
    std::vector<std::vector<std::uint8_t>> tx;
    std::vector<qshell::abi::record_header> expected;
    std::vector<std::size_t> rx_windows, response_bounds;
    std::vector<std::uint32_t> rx_destinations;
    std::vector<std::vector<std::uint8_t>> round_answers, poison_contents;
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
      round_answers.push_back(answers[i][round]);
      qshell::abi::record expected_record;
      expected_record.header = identity;
      expected_record.payload = answers[i][round];
      auto poison = flatten(qshell::abi::encode_record(expected_record));
      for (auto &byte : poison) {
        byte ^= 0xff;
      }
      poison_contents.push_back(std::move(poison));
      const auto exact_bytes =
          qshell::abi::header_bytes + answers[i][round].size();
      if (exact_bytes > stream.response_bound) {
        throw std::runtime_error(
            "known answer exceeds response bound for endpoint " +
            std::to_string(stream.endpoint));
      }
      rx_windows.push_back(exact_bytes);
      response_bounds.push_back(stream.response_bound);
      rx_destinations.push_back(stream.region);
    }

    const auto windows = transport.roundtrip_many(
        tx, rx_windows, rx_destinations, poison_contents,
        std::chrono::milliseconds(timeout_ms), std::chrono::microseconds(50));
    for (std::size_t i = 0; i < streams.size(); ++i) {
      require_binding(client, streams[i], bindings[i], route_versions[i]);
    }
    const auto records = qshell::match_replay_responses(
        windows, expected, response_bounds, round_answers);
    output << "{\"round\":" << round << ",\"responses\":[";
    for (std::size_t i = 0; i < records.size(); ++i) {
      output << (i ? "," : "") << "{\"endpoint\":" << streams[i].endpoint
             << ",\"region\":" << streams[i].region
             << ",\"context\":" << streams[i].context
             << ",\"schema\":" << streams[i].correction_schema
             << ",\"payload\":\"" << to_hex(records[i].payload) << "\"}";
    }
    output << "]}\n";
  }
  std::cout << "replayed " << rounds << " rounds across " << streams.size()
            << " manifest streams to " << output_path << '\n';
  return 0;
}
