// Sliding-window decoding through the resident service on hardware.
//
// Each input line holds one shot: the request payloads of its decoding
// windows, in hex (tools/windowed-decoding/windowed_decoding.py --export).
// The command binds one frame context, with or without residual-syndrome
// forwarding, sends each shot's windows as one QShell round each, receives
// the applied pauli_frame_xor records the shell passes on to the host, reads
// the frame's first X word and clears the context for the next shot. Route,
// endpoint and context identifiers default to those of the windowed-decoding
// testbench, so the records can be compared byte for byte with its run.
//
// Corrections have different lengths. Coyote passes an application's host
// output on only against host writes of the same length, and the shell
// forwards a correction only once it has received all of it, so the command
// posts one-beat writes and splits the beats at each record's length. It keeps
// enough writes posted for the corrections of every window in flight at their
// longest (qshell::abi::correction_receive_beats): with fewer, Coyote can hold
// back a completion the host waits for until the host posts another write. At
// the end it sends one --drain-payload window per posted write, whose
// corrections are single-beat empty commits, so no write is left outstanding.

#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/qshell.hpp"

#include <boost/program_options.hpp>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <iostream>
#include <sstream>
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
    for (std::size_t i = 0; i < qshell::abi::beat_bytes; ++i) {
      if ((beat.keep & (std::uint64_t{1} << i)) != 0) {
        bytes.push_back(beat.data[i]);
      }
    }
  }
  return bytes;
}

std::string to_hex(const std::uint8_t *data, std::size_t size) {
  static constexpr char digits[] = "0123456789abcdef";
  std::string result;
  result.reserve(size * 2);
  for (std::size_t i = 0; i < size; ++i) {
    result.push_back(digits[data[i] >> 4]);
    result.push_back(digits[data[i] & 0x0f]);
  }
  return result;
}

std::uint32_t read_u32(const std::vector<std::uint8_t> &bytes,
                       std::size_t offset) {
  std::uint32_t value = 0;
  for (std::size_t i = 0; i < 4; ++i) {
    value |= static_cast<std::uint32_t>(bytes[offset + i]) << (8 * i);
  }
  return value;
}

std::vector<std::vector<std::vector<std::uint8_t>>>
read_shots(const std::string &path, std::size_t limit) {
  std::ifstream in(path);
  if (!in) {
    throw std::runtime_error("failed to open payload file: " + path);
  }
  std::vector<std::vector<std::vector<std::uint8_t>>> shots;
  std::string line;
  while (std::getline(in, line) && (limit == 0 || shots.size() < limit)) {
    std::istringstream fields(line);
    std::vector<std::vector<std::uint8_t>> windows;
    std::string field;
    while (fields >> field) {
      windows.push_back(qshell::parse_hex_bytes(field));
    }
    if (!windows.empty()) {
      shots.push_back(std::move(windows));
    }
  }
  return shots;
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

struct banks {
  qshell::latency_summary service, dispatch, queue, ret;
  std::uint64_t corrections_accepted = 0, corrections_rejected = 0;
  std::uint64_t ingress_rejected = 0;
};

void write_delta(std::ostream &out, const char *name,
                 const qshell::latency_summary &now,
                 const qshell::latency_summary &before) {
  out << ",\"" << name << "\":[" << now.samples - before.samples << ','
      << now.total_cycles - before.total_cycles << ']';
}

} // namespace

int windowed_replay(int argc, char **argv) {
  namespace po = boost::program_options;

  std::string payload_file;
  std::string output_file;
  std::size_t limit = 0;
  std::uint32_t endpoint = 0x40;
  std::uint32_t source = 0x20;
  std::uint32_t correction_endpoint = 0x20;
  std::uint32_t capability = 0xcafe;
  std::uint32_t context = 0x10;
  std::uint32_t syndrome_schema = 0x00010003;
  std::uint32_t route_version = 7;
  std::uint32_t qubits = 64;
  std::uint32_t receive_beats = 0;
  std::uint32_t frame_generation = 1;
  bool serial = false;
  bool paced_sends = false;
  std::uint32_t send_gap_us = 20;
  std::string drain_hex;
  bool forwarding = false;
  bool spin = false;
  std::uint32_t device = 0;
  std::int32_t vfpga = 0;
  std::uint32_t timeout_ms = 1000;

  po::options_description opts("qshell windowed-replay options");
  opts.add_options()("help,h", "show help")(
      "payloads", po::value<std::string>(&payload_file)->required(),
      "one shot per line: its window request payloads in hex")(
      "output", po::value<std::string>(&output_file)->required(),
      "JSON-lines output, one line per shot")(
      "limit", po::value<std::size_t>(&limit)->default_value(0),
      "replay at most this many shots (0: all)")(
      "forwarding", po::bool_switch(&forwarding),
      "bind the frame context with residual-syndrome forwarding")(
      "endpoint", po::value<std::uint32_t>(&endpoint)->default_value(0x40),
      "decoder service endpoint id")(
      "source", po::value<std::uint32_t>(&source)->default_value(0x20),
      "syndrome source endpoint id")(
      "correction-endpoint",
      po::value<std::uint32_t>(&correction_endpoint)->default_value(0x20),
      "correction endpoint id")(
      "capability",
      po::value<std::uint32_t>(&capability)->default_value(0xcafe),
      "route capability id")(
      "context", po::value<std::uint32_t>(&context)->default_value(0x10),
      "frame context id")(
      "syndrome-schema",
      po::value<std::uint32_t>(&syndrome_schema)->default_value(0x00010003),
      "window request schema id")(
      "route-version",
      po::value<std::uint32_t>(&route_version)->default_value(7),
      "initial route version")(
      "drain-payload", po::value<std::string>(&drain_hex)->required(),
      "hex payload of a window whose correction is one beat (an empty "
      "commit), sent to complete the outstanding receives")(
      "frame-generation",
      po::value<std::uint32_t>(&frame_generation)->default_value(1),
      "frame generation the window payloads carry; the bound context must "
      "have it")(
      "receive-beats",
      po::value<std::uint32_t>(&receive_beats)->default_value(0),
      "one-beat receives kept outstanding (0: as many as the corrections of "
      "all windows in flight can need; a larger value is allowed)")(
      "serial", po::bool_switch(&serial),
      "send each window only after the previous window's correction has "
      "arrived, so the decoder holds one window at a time")(
      "paced-sends", po::bool_switch(&paced_sends),
      "send a shot's windows as separate host reads, each after the "
      "previous one has completed and --send-gap-us has passed, so no two "
      "host-to-card packets overlap; the windows still reach the decoder "
      "without waiting for corrections")(
      "send-gap-us", po::value<std::uint32_t>(&send_gap_us)->default_value(20),
      "pause between paced sends in microseconds")(
      "spin", po::bool_switch(&spin),
      "busy-poll for completions instead of sleeping between polls")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")("vfpga",
                              po::value<std::int32_t>(&vfpga)->default_value(0),
                              "Coyote vFPGA id")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "per-transfer timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  const auto shots = read_shots(payload_file, limit);
  if (shots.empty()) {
    throw std::runtime_error("no shots to replay");
  }
  const auto drain_payload = qshell::parse_hex_bytes(drain_hex);
  if (serial && paced_sends) {
    throw std::runtime_error("--serial and --paced-sends exclude each other");
  }
  // Windows whose corrections can be on their way to the host at once: a
  // serial replay waits for each correction; otherwise a shot's windows are
  // all sent before its corrections are received.
  std::size_t windows_in_flight = 1;
  if (!serial) {
    for (const auto &windows : shots) {
      windows_in_flight = std::max(windows_in_flight, windows.size());
    }
  }
  const auto longest_correction_beats =
      qshell::abi::maximum_pauli_frame_update_record_beats(qubits, forwarding);
  const auto required_receive_beats = qshell::abi::correction_receive_beats(
      windows_in_flight, qubits, forwarding);
  if (receive_beats == 0) {
    receive_beats = static_cast<std::uint32_t>(required_receive_beats);
  } else if (receive_beats < required_receive_beats) {
    throw std::runtime_error(
        "--receive-beats " + std::to_string(receive_beats) + " is below the " +
        std::to_string(required_receive_beats) +
        " the corrections of the windows in flight can need");
  }
  if (receive_beats > 1024) {
    throw std::runtime_error("too many receives to keep posted");
  }

  qshell::coyote_control_io io(device);
  qshell::control_client client(io);

  client.reset_epoch();
  client.set_service_state({endpoint, false, false});
  qshell::abi::service_scheduler_policy_body policy;
  policy.endpoint_id = endpoint;
  policy.mode = qshell::abi::scheduler_mode::exclusive;
  policy.max_streams = 1;
  policy.max_records_per_stream = 4;
  policy.max_record_beats = 16;
  policy.service_interval_cycles = 1;
  client.configure_service_scheduler(policy);
  client.set_service_state({endpoint, true, false});
  const auto binding = wait_healthy(client, endpoint);

  qshell::abi::install_route_body route;
  route.capability_id = capability;
  route.context_id = context;
  route.source_endpoint_id = source;
  route.decoder_endpoint_id = endpoint;
  route.correction_endpoint_id = correction_endpoint;
  route.syndrome_schema_id = syndrome_schema;
  route.correction_schema_id = qshell::abi::schema_pauli_frame_xor;
  route.initial_round_id = 0;
  route.initial_route_version = route_version;
  route.output_window_rounds = 4;
  route.queue_limit_records = 4;
  client.install_route(route);

  std::uint32_t route_slot = 4;
  {
    const auto snapshot = client.snapshot_datapath();
    for (std::uint32_t slot = 0; slot < 4; ++slot) {
      if (client.read_datapath_route(snapshot.snapshot_generation, slot)
              .route_capability_id == capability) {
        route_slot = slot;
      }
    }
  }
  if (route_slot == 4) {
    throw std::runtime_error("the route was not installed");
  }

  const auto frame = client.initialize_frame_context(
      context, static_cast<std::uint16_t>(qubits), forwarding);
  if (frame.frame_generation != frame_generation) {
    throw std::runtime_error("bound frame generation " +
                             std::to_string(frame.frame_generation) +
                             " differs from the payloads' generation");
  }

  const auto read_banks = [&]() {
    banks b;
    const auto snapshot = client.snapshot_datapath();
    const auto generation = snapshot.snapshot_generation;
    b.corrections_accepted = snapshot.corrections_accepted;
    b.corrections_rejected = snapshot.corrections_rejected;
    b.ingress_rejected = snapshot.ingress_rejected;
    b.service =
        client
            .read_datapath_service_latency(generation, binding.physical_slot,
                                           endpoint, binding.service_generation)
            .round_trip;
    b.dispatch =
        client
            .read_datapath_route_latency(generation, route_slot, capability,
                                         qshell::route_latency_metric::dispatch)
            .latency;
    b.queue =
        client
            .read_datapath_route_latency(generation, route_slot, capability,
                                         qshell::route_latency_metric::queue)
            .latency;
    b.ret = client
                .read_datapath_route_latency(
                    generation, route_slot, capability,
                    qshell::route_latency_metric::return_path)
                .latency;
    return b;
  };

  std::ofstream out(output_file);
  if (!out) {
    throw std::runtime_error("failed to open output file: " + output_file);
  }
  out << "{\"kind\":\"setup\",\"forwarding\":"
      << (forwarding ? "true" : "false")
      << ",\"serial\":" << (serial ? "true" : "false")
      << ",\"paced_sends\":" << (paced_sends ? "true" : "false")
      << ",\"send_gap_us\":" << (paced_sends ? send_gap_us : 0)
      << ",\"receive_beats\":" << receive_beats << ",\"endpoint\":" << endpoint
      << ",\"service_slot\":" << binding.physical_slot
      << ",\"service_generation\":" << binding.service_generation
      << ",\"route_slot\":" << route_slot
      << ",\"frame_generation\":" << frame.frame_generation
      << ",\"frame_slot\":" << frame.physical_slot
      << ",\"shell_clock_cycle_ns\":4}\n";

  qshell::coyote_transport transport(vfpga, device);
  const auto timeout = std::chrono::milliseconds(timeout_ms);
  const auto poll =
      spin ? std::chrono::microseconds(0) : std::chrono::microseconds(50);
  std::uint32_t round_id = 0;
  const auto make_record = [&](const std::vector<std::uint8_t> &payload) {
    qshell::abi::record record;
    record.header.type = qshell::abi::record_class::syndrome;
    record.header.flags = qshell::abi::flag_end_of_round;
    record.header.context_id = context;
    record.header.round_id = round_id++;
    record.header.schema_id = syndrome_schema;
    record.header.source_endpoint_id = source;
    record.header.route_capability_id = capability;
    record.header.route_version = 0;
    record.header.record_sequence = 0;
    record.payload = payload;
    return flatten(qshell::abi::encode_record(record));
  };
  // Receives one correction; every consumed beat is replaced by a new
  // outstanding receive while `replace` holds.
  const auto receive_record = [&](bool replace) {
    auto record = transport.next_beat(timeout, poll);
    if (replace) {
      transport.post_beat();
    }
    if (read_u32(record, qshell::abi::offset::magic) != qshell::abi::magic) {
      throw std::runtime_error("received beat does not start a record");
    }
    const std::size_t total =
        qshell::abi::header_bytes +
        read_u32(record, qshell::abi::offset::payload_bytes);
    if (total > longest_correction_beats * qshell::abi::beat_bytes) {
      throw std::runtime_error("correction of " + std::to_string(total) +
                               " bytes is longer than the shell passes on");
    }
    while (record.size() < total) {
      const auto beat = transport.next_beat(timeout, poll);
      if (replace) {
        transport.post_beat();
      }
      record.insert(record.end(), beat.begin(), beat.end());
    }
    return to_hex(record.data(), total);
  };
  // Where a stalled record stopped: shell ingress, the route queue, the
  // decoder service (requests delivered, correction beats returned) or the
  // correction router.
  const auto report_counters = [&](const std::string &where,
                                   std::size_t received) {
    std::cerr << where << ": corrections received by the host=" << received
              << " host receives outstanding=" << transport.beats_outstanding()
              << '\n';
    const auto snapshot = client.snapshot_datapath();
    const auto generation = snapshot.snapshot_generation;
    std::cerr << where << ": ingress accepted=" << snapshot.ingress_accepted
              << " rejected=" << snapshot.ingress_rejected
              << " corrections accepted=" << snapshot.corrections_accepted
              << " rejected=" << snapshot.corrections_rejected << '\n';
    const auto route = client.read_datapath_route(generation, route_slot);
    std::cerr << where << ": route occupancy=" << route.current_occupancy
              << " high-water=" << route.high_water_occupancy
              << " enqueued=" << route.enqueued_records
              << " dequeued=" << route.dequeued_records
              << " overflow=" << route.overflow_attempts
              << " input-backpressure-cycles=" << route.backpressure_cycles
              << '\n';
    const auto service =
        client.read_datapath_service(generation, binding.physical_slot,
                                     endpoint, binding.service_generation);
    std::cerr << where
              << ": service lifecycle=" << static_cast<int>(service.lifecycle)
              << " requests delivered=" << service.request_records
              << " correction beats returned=" << service.output_beats
              << " output-backpressure-cycles=" << service.backpressure_cycles
              << " invalidated=" << service.invalidated_records << '\n';
  };

  transport.stream_open(std::max<std::size_t>(16, receive_beats));
  for (std::uint32_t i = 0; i < receive_beats; ++i) {
    transport.post_beat();
  }
  auto before = read_banks();

  for (std::size_t shot = 0; shot < shots.size(); ++shot) {
    const auto &windows = shots[shot];
    std::vector<std::vector<std::uint8_t>> tx;
    for (const auto &payload : windows) {
      tx.push_back(make_record(payload));
    }

    const auto t0 = std::chrono::steady_clock::now();
    std::vector<std::string> corrections;
    try {
      if (serial) {
        for (const auto &record : tx) {
          transport.send_many({record});
          corrections.push_back(receive_record(true));
          transport.wait_sent(timeout, poll);
        }
      } else if (paced_sends) {
        for (std::size_t i = 0; i < tx.size(); ++i) {
          if (i != 0) {
            const auto until = std::chrono::steady_clock::now() +
                               std::chrono::microseconds(send_gap_us);
            while (std::chrono::steady_clock::now() < until) {
            }
          }
          transport.send_many({tx[i]});
          transport.wait_sent(timeout, poll);
        }
        while (corrections.size() < windows.size()) {
          corrections.push_back(receive_record(true));
        }
      } else {
        transport.send_many(tx);
        while (corrections.size() < windows.size()) {
          corrections.push_back(receive_record(true));
        }
        transport.wait_sent(timeout, poll);
      }
    } catch (const std::exception &) {
      report_counters("shot " + std::to_string(shot), corrections.size());
      throw;
    }
    const auto host_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                             std::chrono::steady_clock::now() - t0)
                             .count();

    const auto word =
        client.read_frame_word(context, frame.frame_generation, 0);
    client.clear_frame_context(context, frame.frame_generation);
    const auto after = read_banks();
    if (after.corrections_rejected != before.corrections_rejected ||
        after.ingress_rejected != before.ingress_rejected) {
      throw std::runtime_error("shot " + std::to_string(shot) +
                               ": the shell rejected a record");
    }

    out << "{\"shot\":" << shot << ",\"frame_x\":" << word.x_value
        << ",\"host_ns\":" << host_ns;
    write_delta(out, "dispatch", after.dispatch, before.dispatch);
    write_delta(out, "queue", after.queue, before.queue);
    write_delta(out, "return", after.ret, before.ret);
    write_delta(out, "service", after.service, before.service);
    out << ",\"corrections\":[";
    for (std::size_t i = 0; i < corrections.size(); ++i) {
      out << (i ? "," : "") << '"' << corrections[i] << '"';
    }
    out << "]}\n";
    before = after;
  }

  // Complete the outstanding receives with single-beat empty commits.
  std::vector<std::string> drained;
  try {
    while (transport.beats_outstanding() != 0) {
      transport.send_many({make_record(drain_payload)});
      drained.push_back(receive_record(false));
      transport.wait_sent(timeout, poll);
    }
  } catch (const std::exception &) {
    report_counters("drain", drained.size());
    throw;
  }
  const auto word = client.read_frame_word(context, frame.frame_generation, 0);
  client.clear_frame_context(context, frame.frame_generation);
  out << "{\"kind\":\"drain\",\"frame_x\":" << word.x_value
      << ",\"corrections\":[";
  for (std::size_t i = 0; i < drained.size(); ++i) {
    out << (i ? "," : "") << '"' << drained[i] << '"';
  }
  out << "]}\n";
  out.close();

  // A frame context is released only once its route has stopped and no longer
  // owns corrections.
  client.remove_route(capability);
  client.fence_route(capability);
  client.release_frame_context(context, frame.frame_generation);
  std::cout << "replayed " << shots.size() << " shots to " << output_file
            << '\n';
  return 0;
}
