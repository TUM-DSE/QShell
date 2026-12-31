// Replay recorded service payloads through installed resident routes and
// collect per-transfer hardware telemetry.
//
// Each input line holds one opaque service payload in hex. Records are sent in
// groups of --routes records, one per route and one Coyote transfer each,
// issued back to back, so a group models one round boundary at which every
// route delivers a syndrome. Response i is the i-th record the host received;
// its context identifies the route. After each group the command freezes the
// datapath telemetry and reports the deltas of the service round-trip and
// per-route latency banks, together with the exact correction payloads.

#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/qshell.hpp"
#include "qshell/replay_validation.hpp"

#include <boost/program_options.hpp>

#include <chrono>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr std::uint8_t lifecycle_healthy = 3;
constexpr std::uint8_t lifecycle_faulty = 5;

std::vector<std::uint8_t>
flatten(const std::vector<qshell::abi::axis_beat> &beats) {
  std::vector<std::uint8_t> bytes;
  for (const auto &beat : beats) {
    std::size_t valid = 0;
    while (valid < qshell::abi::beat_bytes &&
           (beat.keep & (std::uint64_t{1} << valid)) != 0) {
      ++valid;
    }
    bytes.insert(bytes.end(), beat.data.begin(),
                 beat.data.begin() + static_cast<std::ptrdiff_t>(valid));
  }
  return bytes;
}

std::uint32_t read_u32(const std::vector<std::uint8_t> &bytes,
                       std::size_t offset) {
  if (offset + 4 > bytes.size()) {
    throw std::runtime_error("received record is truncated");
  }
  std::uint32_t value = 0;
  for (std::size_t i = 0; i < 4; ++i) {
    value |= static_cast<std::uint32_t>(bytes[offset + i]) << (8 * i);
  }
  return value;
}

std::string hex(const std::vector<std::uint8_t> &bytes, std::size_t begin,
                std::size_t end) {
  static const char digits[] = "0123456789abcdef";
  std::string out;
  out.reserve(2 * (end - begin));
  for (std::size_t i = begin; i < end; ++i) {
    out.push_back(digits[bytes[i] >> 4]);
    out.push_back(digits[bytes[i] & 15]);
  }
  return out;
}

std::vector<std::vector<std::uint8_t>> read_payloads(const std::string &path,
                                                     std::size_t limit) {
  std::ifstream in(path);
  if (!in) {
    throw std::runtime_error("failed to open payload file: " + path);
  }
  std::vector<std::vector<std::uint8_t>> payloads;
  std::string line;
  while (std::getline(in, line) && (limit == 0 || payloads.size() < limit)) {
    const auto first = line.find_first_not_of(" \t\r");
    if (first == std::string::npos || line[first] == '#') {
      continue;
    }
    payloads.push_back(qshell::parse_hex_bytes(line));
  }
  return payloads;
}

struct latency_delta {
  std::uint64_t samples = 0;
  std::uint64_t cycles = 0;
};

latency_delta difference(const qshell::latency_summary &now,
                         const qshell::latency_summary &before) {
  return {now.samples - before.samples, now.total_cycles - before.total_cycles};
}

qshell::service_binding wait_healthy(qshell::control_client &client,
                                     std::uint32_t endpoint) {
  for (int poll = 0; poll < 1000; ++poll) {
    const auto binding = client.read_service_binding(endpoint);
    if (binding.quarantined || binding.lifecycle == lifecycle_faulty) {
      throw std::runtime_error("service faulted while becoming healthy");
    }
    if (binding.available && !binding.decoupled &&
        binding.lifecycle == lifecycle_healthy) {
      return binding;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  throw std::runtime_error("service did not become healthy");
}

std::string scheduler_name(qshell::abi::scheduler_mode mode) {
  return mode == qshell::abi::scheduler_mode::exclusive ? "exclusive"
                                                        : "bounded";
}

void report_rejections(qshell::control_client &client) {
  const auto snapshot = client.snapshot_datapath();
  std::cerr << "ingress accepted=" << snapshot.ingress_accepted
            << " rejected=" << snapshot.ingress_rejected
            << " corrections accepted=" << snapshot.corrections_accepted
            << " rejected=" << snapshot.corrections_rejected << '\n';
  for (const auto path : {qshell::abi::telemetry_path::ingress,
                          qshell::abi::telemetry_path::correction}) {
    for (std::size_t code = 1; code < qshell::abi::error_code_count; ++code) {
      try {
        const auto bank = client.read_datapath_rejection_reason(
            snapshot.snapshot_generation, path,
            static_cast<qshell::abi::error_code>(code));
        if (bank.count != 0) {
          std::cerr << (path == qshell::abi::telemetry_path::ingress
                            ? "ingress"
                            : "correction")
                    << " rejection code=" << code << " count=" << bank.count
                    << '\n';
        }
      } catch (const std::exception &) {
        // Codes without a telemetry bucket are not queryable.
      }
    }
  }
}

} // namespace

int replay_records(int argc, char **argv) {
  namespace po = boost::program_options;

  std::string payload_file;
  std::string output_file;
  std::size_t limit = 0;
  std::uint32_t routes = 1;
  std::uint32_t endpoint = 20;
  std::uint32_t source = 10;
  std::uint32_t correction_endpoint = 10;
  std::uint32_t capability_base = 1;
  std::uint32_t context_base = 1;
  std::uint32_t syndrome_schema = 0;
  std::uint32_t correction_schema = 0;
  std::uint32_t response_bytes = 0;
  std::uint32_t queue_limit = 4;
  std::uint32_t max_record_beats = 16;
  std::uint32_t service_interval = 1;
  std::string mode = "auto";
  bool setup = false;
  bool passthrough = false;
  bool packed_return = false;
  bool spin = false;
  std::uint32_t device = 0;
  std::int32_t vfpga = 0;
  std::uint32_t timeout_ms = 1000;

  po::options_description opts("qshell replay options");
  opts.add_options()("help,h", "show help")(
      "payloads", po::value<std::string>(&payload_file)->required(),
      "file with one hex service payload per line")(
      "output", po::value<std::string>(&output_file)->required(),
      "JSON-lines output, one line per transfer")(
      "limit", po::value<std::size_t>(&limit)->default_value(0),
      "replay at most this many payloads (0: all)")(
      "routes", po::value<std::uint32_t>(&routes)->default_value(1),
      "routes sharing the service; records per transfer")(
      "endpoint", po::value<std::uint32_t>(&endpoint)->default_value(20),
      "decoder service endpoint id")(
      "source", po::value<std::uint32_t>(&source)->default_value(10),
      "syndrome source endpoint id")(
      "correction-endpoint",
      po::value<std::uint32_t>(&correction_endpoint)->default_value(10),
      "correction endpoint id")(
      "capability-base",
      po::value<std::uint32_t>(&capability_base)->default_value(1),
      "capability id of the first route")(
      "context-base", po::value<std::uint32_t>(&context_base)->default_value(1),
      "context id of the first route")(
      "syndrome-schema", po::value<std::uint32_t>(&syndrome_schema)->required(),
      "syndrome schema id")(
      "correction-schema",
      po::value<std::uint32_t>(&correction_schema)->required(),
      "correction schema id")(
      "response-bytes", po::value<std::uint32_t>(&response_bytes)->required(),
      "exact correction record bytes, header included")(
      "queue-limit", po::value<std::uint32_t>(&queue_limit)->default_value(4),
      "per-route queue limit in records")(
      "max-record-beats",
      po::value<std::uint32_t>(&max_record_beats)->default_value(16),
      "scheduler record beat bound")(
      "service-interval",
      po::value<std::uint32_t>(&service_interval)->default_value(1),
      "conservative service interval in shell cycles")(
      "mode", po::value<std::string>(&mode)->default_value("auto"),
      "scheduler mode: exclusive, bounded, or auto (exclusive for one "
      "route); set up with --setup, otherwise checked against the service")(
      "setup", po::bool_switch(&setup),
      "reset the epoch, configure the service, and install the routes")(
      "passthrough", po::bool_switch(&passthrough),
      "use the unconfigured pass-through path; no routes or telemetry")(
      "packed-return", po::bool_switch(&packed_return),
      "use packed aggregate host return on a capability-advertising image")(
      "spin", po::bool_switch(&spin),
      "busy-poll for completion instead of sleeping between polls")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")("vfpga",
                              po::value<std::int32_t>(&vfpga)->default_value(0),
                              "Coyote vFPGA id")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "transfer timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  if (routes == 0 || routes > 4) {
    throw std::runtime_error("routes must be between 1 and 4");
  }
  if (packed_return && passthrough) {
    throw std::runtime_error(
        "packed replay requires installed routes for exact response identity");
  }
  if (response_bytes < qshell::abi::header_bytes) {
    throw std::runtime_error("response-bytes must include the record header");
  }
  qshell::abi::scheduler_mode scheduler;
  if (mode == "exclusive" || (mode == "auto" && routes == 1)) {
    scheduler = qshell::abi::scheduler_mode::exclusive;
  } else if (mode == "bounded" || mode == "auto") {
    scheduler = qshell::abi::scheduler_mode::bounded;
  } else {
    throw std::runtime_error("mode must be exclusive, bounded, or auto");
  }

  const auto payloads = read_payloads(payload_file, limit);
  if (payloads.empty()) {
    throw std::runtime_error("no payloads to replay");
  }

  qshell::coyote_control_io io(device);
  qshell::control_client client(io);
  qshell::validate_replay_return_mode(packed_return,
                                      client.supports_packed_host_return());

  if (passthrough && (setup || routes != 1)) {
    throw std::runtime_error(
        "pass-through replay uses one stream and no setup");
  }
  if (setup) {
    client.reset_epoch();
    client.set_service_state({endpoint, false, false});
    qshell::abi::service_scheduler_policy_body policy;
    policy.endpoint_id = endpoint;
    policy.mode = scheduler;
    policy.max_streams = routes;
    policy.max_records_per_stream = queue_limit;
    policy.max_record_beats = max_record_beats;
    policy.service_interval_cycles = service_interval;
    client.configure_service_scheduler(policy);
    client.set_service_state({endpoint, true, false});
    wait_healthy(client, endpoint);
    for (std::uint32_t r = 0; r < routes; ++r) {
      qshell::abi::install_route_body route;
      route.capability_id = capability_base + r;
      route.context_id = context_base + r;
      route.source_endpoint_id = source;
      route.decoder_endpoint_id = endpoint;
      route.correction_endpoint_id = correction_endpoint;
      route.syndrome_schema_id = syndrome_schema;
      route.correction_schema_id = correction_schema;
      route.initial_round_id = 0;
      route.initial_route_version = 1;
      route.output_window_rounds = 0;
      route.queue_limit_records = queue_limit;
      client.install_route(route);
    }
  }

  qshell::service_binding binding;
  if (!passthrough) {
    binding = wait_healthy(client, endpoint);
  }
  // Without --setup the routes were set up elsewhere (for example by
  // `mixed-replay --setup-only`): report the mode the service runs, and
  // refuse an explicit --mode it does not run.
  if (!passthrough && !setup) {
    const auto configured = client.read_service_scheduler(endpoint).mode;
    if (!vm["mode"].defaulted() && configured != scheduler) {
      throw std::runtime_error(
          "--mode " + mode + " asks for " + scheduler_name(scheduler) +
          ", but the service runs " + scheduler_name(configured));
    }
    scheduler = configured;
  }

  // Resolve the physical route slot of every capability from a snapshot.
  std::vector<std::uint32_t> route_slot(
      routes, std::numeric_limits<std::uint32_t>::max());
  if (!passthrough) {
    const auto snapshot = client.snapshot_datapath();
    for (std::uint32_t slot = 0; slot < 4; ++slot) {
      const auto bank =
          client.read_datapath_route(snapshot.snapshot_generation, slot);
      for (std::uint32_t r = 0; r < routes; ++r) {
        if (bank.route_capability_id == capability_base + r) {
          route_slot[r] = slot;
        }
      }
    }
    for (std::uint32_t r = 0; r < routes; ++r) {
      if (route_slot[r] == std::numeric_limits<std::uint32_t>::max()) {
        throw std::runtime_error("capability " +
                                 std::to_string(capability_base + r) +
                                 " has no installed route");
      }
    }
  }

  std::vector<std::uint32_t> route_versions(routes, 0);
  if (!passthrough) {
    for (std::uint32_t r = 0; r < routes; ++r) {
      const auto route = client.read_route_binding(capability_base + r);
      if (route.active_endpoint_id != endpoint ||
          route.active_service_generation != binding.service_generation ||
          route.active_route_version == 0) {
        throw std::runtime_error("route owner/generation is not current");
      }
      route_versions[r] = route.active_route_version;
    }
  }

  struct banks {
    qshell::latency_summary service;
    std::vector<qshell::latency_summary> dispatch, queue, ret;
    std::uint64_t shell_cycles = 0;
  };
  const auto verify_packed_ownership = [&]() {
    if (!packed_return)
      return;
    const auto current = client.read_service_binding(endpoint);
    if (!current.available || current.quarantined || current.decoupled ||
        current.physical_slot != binding.physical_slot ||
        current.service_generation != binding.service_generation) {
      throw std::runtime_error("packed replay service binding changed");
    }
    for (std::uint32_t r = 0; r < routes; ++r) {
      const auto route = client.read_route_binding(capability_base + r);
      if (route.active_endpoint_id != endpoint ||
          route.active_route_version != route_versions[r] ||
          route.active_service_generation != current.service_generation) {
        throw std::runtime_error("packed replay route owner changed");
      }
    }
  };

  const auto read_banks = [&]() {
    banks b;
    if (passthrough) {
      b.dispatch.resize(routes);
      b.queue.resize(routes);
      b.ret.resize(routes);
      return b;
    }
    const auto snapshot = client.snapshot_datapath();
    const auto generation = snapshot.snapshot_generation;
    b.shell_cycles = snapshot.shell_cycles;
    b.service =
        client
            .read_datapath_service_latency(generation, binding.physical_slot,
                                           endpoint, binding.service_generation)
            .round_trip;
    for (std::uint32_t r = 0; r < routes; ++r) {
      const auto cap = capability_base + r;
      b.dispatch.push_back(client
                               .read_datapath_route_latency(
                                   generation, route_slot[r], cap,
                                   qshell::route_latency_metric::dispatch)
                               .latency);
      b.queue.push_back(
          client
              .read_datapath_route_latency(generation, route_slot[r], cap,
                                           qshell::route_latency_metric::queue)
              .latency);
      b.ret.push_back(client
                          .read_datapath_route_latency(
                              generation, route_slot[r], cap,
                              qshell::route_latency_metric::return_path)
                          .latency);
    }
    return b;
  };

  std::ofstream out(output_file);
  if (!out) {
    throw std::runtime_error("failed to open output file: " + output_file);
  }
  out << "{\"kind\":\"setup\",\"routes\":" << routes
      << ",\"endpoint\":" << endpoint
      << ",\"service_slot\":" << binding.physical_slot
      << ",\"service_generation\":" << binding.service_generation
      << ",\"passthrough\":" << (passthrough ? "true" : "false")
      << ",\"scheduler\":"
      << (passthrough ? std::string("null")
                      : "\"" + scheduler_name(scheduler) + "\"")
      << ",\"shell_clock_cycle_ns\":4}\n";

  qshell::coyote_transport transport(vfpga, device);
  auto before = read_banks();
  const std::size_t groups = payloads.size() / routes;
  const auto poll =
      spin ? std::chrono::microseconds(0) : std::chrono::microseconds(50);

  for (std::size_t g = 0; g < groups; ++g) {
    verify_packed_ownership();
    std::vector<std::vector<std::uint8_t>> tx;
    std::vector<qshell::abi::record_header> expected;
    std::vector<std::size_t> response_bounds(routes, response_bytes);
    for (std::uint32_t r = 0; r < routes; ++r) {
      qshell::abi::record record;
      record.header.type = qshell::abi::record_class::syndrome;
      record.header.flags = qshell::abi::flag_end_of_round;
      record.header.context_id = context_base + r;
      record.header.round_id = static_cast<std::uint32_t>(g);
      record.header.schema_id = syndrome_schema;
      record.header.source_endpoint_id = passthrough ? 0 : source;
      record.header.route_capability_id = passthrough ? 0 : capability_base + r;
      // Ingress carries version zero; the dispatcher stamps the active
      // version. Each record closes its round, so its sequence is zero.
      record.header.route_version = 0;
      record.header.record_sequence = 0;
      record.payload = payloads[g * routes + r];
      tx.push_back(flatten(qshell::abi::encode_record(record)));
      qshell::abi::record_header identity;
      identity.type = qshell::abi::record_class::correction;
      identity.context_id = context_base + r;
      identity.round_id = static_cast<std::uint32_t>(g);
      identity.schema_id = correction_schema;
      identity.source_endpoint_id = endpoint;
      identity.destination_endpoint_id = correction_endpoint;
      identity.route_capability_id = passthrough ? 0 : capability_base + r;
      identity.route_version = passthrough ? 0 : route_versions[r];
      expected.push_back(identity);
    }

    const auto t0 = std::chrono::steady_clock::now();
    std::vector<std::vector<std::uint8_t>> rx;
    std::int64_t host_ns = 0;
    try {
      if (packed_return) {
        const auto aligned_record_bytes =
            ((static_cast<std::size_t>(response_bytes) +
              qshell::abi::beat_bytes - 1) /
             qshell::abi::beat_bytes) *
            qshell::abi::beat_bytes;
        if (aligned_record_bytes >
            std::numeric_limits<std::size_t>::max() / routes) {
          throw std::runtime_error("packed replay receive size overflow");
        }
        const auto receive_bytes = aligned_record_bytes * routes;
        const std::vector<std::uint8_t> poison(receive_bytes, 0xa5);
        const auto beat_stream = transport.roundtrip_packed_many(
            tx, poison, std::chrono::milliseconds(timeout_ms), poll);
        host_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                      std::chrono::steady_clock::now() - t0)
                      .count();
        const auto records = qshell::match_packed_replay_responses(
            beat_stream, expected, response_bounds);
        rx.reserve(records.size());
        for (const auto &response : records) {
          if (qshell::abi::header_bytes + response.payload.size() !=
              response_bytes) {
            throw std::runtime_error(
                "packed correction record length mismatch");
          }
          rx.push_back(flatten(qshell::abi::encode_record(response)));
        }
      } else {
        rx = transport.roundtrip_many(
            tx, response_bytes, std::chrono::milliseconds(timeout_ms), poll);
        host_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                      std::chrono::steady_clock::now() - t0)
                      .count();
      }
    } catch (const std::exception &) {
      if (!passthrough) {
        report_rejections(client);
      }
      throw;
    }
    verify_packed_ownership();
    const auto after = read_banks();

    const auto service = difference(after.service, before.service);
    out << "{\"group\":" << g << ",\"host_ns\":" << host_ns
        << ",\"service_samples\":" << service.samples
        << ",\"service_cycles\":" << service.cycles << ",\"routes\":[";
    for (std::uint32_t r = 0; r < routes; ++r) {
      const auto d = difference(after.dispatch[r], before.dispatch[r]);
      const auto q = difference(after.queue[r], before.queue[r]);
      const auto t = difference(after.ret[r], before.ret[r]);
      const auto &record = rx[r];
      const std::size_t offset = 0;
      const auto payload_bytes =
          read_u32(record, offset + qshell::abi::offset::payload_bytes);
      if (qshell::abi::header_bytes + payload_bytes != response_bytes) {
        throw std::runtime_error("group " + std::to_string(g) +
                                 ": correction record length mismatch");
      }
      out << (r ? "," : "") << "{\"capability\":" << capability_base + r
          << ",\"context\":"
          << read_u32(record, offset + qshell::abi::offset::context_id)
          << ",\"round\":"
          << read_u32(record, offset + qshell::abi::offset::round_id)
          << ",\"dispatch_samples\":" << d.samples
          << ",\"dispatch_cycles\":" << d.cycles
          << ",\"queue_samples\":" << q.samples
          << ",\"queue_cycles\":" << q.cycles
          << ",\"return_samples\":" << t.samples
          << ",\"return_cycles\":" << t.cycles << ",\"payload\":\""
          << hex(record, offset + qshell::abi::header_bytes,
                 offset + response_bytes)
          << "\"}";
    }
    out << "]}\n";
    before = after;
  }

  out.close();
  std::cout << "replayed " << groups * routes << " records in " << groups
            << " transfers to " << output_file << '\n';
  return 0;
}
