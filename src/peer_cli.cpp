// qshell peer-* commands: the QShell side of the V80 peer link (status,
// link control, admission of peer contexts) and the partner side (records
// through the Coyote example-17 host bridge, byte-exact correction check and
// the round trip measured on the bridge clock).

#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/peer.hpp"

#include <boost/program_options.hpp>

#include <chrono>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <map>
#include <random>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {

namespace po = boost::program_options;

std::uint32_t parse_u32(const std::string &text) {
  return static_cast<std::uint32_t>(std::stoul(text, nullptr, 0));
}

bool parse_common(po::options_description &opts, int argc, char **argv,
                  po::variables_map &vm) {
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return false;
  }
  po::notify(vm);
  return true;
}

std::string summary_json(const qshell::peer::latency_summary &s) {
  std::ostringstream out;
  out << "{\"samples\":" << s.samples << ",\"min\":" << s.min
      << ",\"p50\":" << s.p50 << ",\"p99\":" << s.p99
      << ",\"p999\":" << s.p999 << ",\"max\":" << s.max
      << ",\"mean\":" << s.mean << "}";
  return out.str();
}

} // namespace

// Every register word as one batch and as single-operation transactions, in
// hex, so a word the batch reads differently or an error completion (all ones)
// is visible.
static void print_raw_registers(qshell::control_io &io, std::uint32_t base,
                         std::uint32_t words) {
  std::vector<qshell::control_transfer> batch;
  for (std::uint32_t index = 0; index < words; ++index) {
    batch.push_back(
        {qshell::control_transfer_kind::read, base + 8 * index, 0});
  }
  io.transact(batch);
  std::cout << "{\"base\":" << base << ",\"words\":[";
  for (std::uint32_t index = 0; index < words; ++index) {
    std::vector<qshell::control_transfer> single{
        {qshell::control_transfer_kind::read, base + 8 * index, 0}};
    io.transact(single);
    std::ostringstream entry;
    entry << std::hex << "{\"offset\":\"0x" << 8 * index << "\",\"batch\":\"0x"
          << batch[index].value << "\",\"single\":\"0x" << single[0].value
          << "\"}";
    std::cout << (index ? "," : "") << entry.str();
  }
  std::cout << "]}\n";
}

int peer_status_command(int argc, char **argv) {
  std::uint32_t device = 0;
  bool partner = false;
  bool raw = false;
  po::options_description opts("qshell peer-status options");
  opts.add_options()("help,h", "show help")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "partner", po::bool_switch(&partner),
      "read the peer host bridge (Coyote example 17) instead of QShell")(
      "raw", po::bool_switch(&raw),
      "print every register word in hex, batched and one at a time");
  po::variables_map vm;
  if (!parse_common(opts, argc, argv, vm)) {
    return 0;
  }
  qshell::coyote_control_io io(device);
  if (raw) {
    print_raw_registers(io,
                        partner ? qshell::peer::bridge_register_base
                                : qshell::peer::qshell_register_base,
                        partner ? 20 : 17);
    return 0;
  }
  if (partner) {
    qshell::peer::bridge_registers registers(io);
    std::cout << qshell::peer::to_json(registers.read()) << '\n';
  } else {
    qshell::peer::qshell_registers registers(io);
    std::cout << qshell::peer::to_json(registers.read()) << '\n';
  }
  return 0;
}

int peer_control_command(int argc, char **argv) {
  std::uint32_t device = 0;
  bool partner = false;
  std::string ingress;
  bool reset_link = false;
  bool clear_faults = false;
  po::options_description opts("qshell peer-control options");
  opts.add_options()("help,h", "show help")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")("partner", po::bool_switch(&partner),
                              "control the peer host bridge")(
      "ingress", po::value<std::string>(&ingress),
      "QShell peer ingress: on or off")(
      "reset-link", po::bool_switch(&reset_link),
      "pulse the link reset request (ends the epoch, retrains)")(
      "clear-faults", po::bool_switch(&clear_faults),
      "clear the sticky fault set and high-water mark");
  po::variables_map vm;
  if (!parse_common(opts, argc, argv, vm)) {
    return 0;
  }
  qshell::coyote_control_io io(device);
  // Read-modify-write keeps the other fields. The bridge readback must be a
  // control value; QShell's falls back to the status word (qshell_control_base).
  std::uint32_t control = 0;
  if (partner) {
    control = qshell::peer::bridge_control_base(
        qshell::peer::bridge_registers(io).read());
  } else {
    control = qshell::peer::qshell_control_base(
        qshell::peer::qshell_registers(io).read());
  }
  if (!ingress.empty()) {
    if (partner) {
      throw std::runtime_error("--ingress applies to QShell, not the bridge");
    }
    if (ingress == "on") {
      control |= qshell::peer::control_ingress_enable;
    } else if (ingress == "off") {
      control &= ~qshell::peer::control_ingress_enable;
    } else {
      throw std::runtime_error("--ingress must be on or off");
    }
  }
  auto write = [&](std::uint32_t value) {
    if (partner) {
      qshell::peer::bridge_registers(io).write_control(value);
    } else {
      qshell::peer::qshell_registers(io).write_control(value);
    }
  };
  if (reset_link || clear_faults) {
    write(control | (reset_link ? qshell::peer::control_reset_request : 0) |
          (clear_faults ? qshell::peer::control_clear_faults : 0));
    std::this_thread::sleep_for(std::chrono::microseconds(100));
  }
  write(control);
  if (partner) {
    std::cout << qshell::peer::to_json(qshell::peer::bridge_registers(io).read())
              << '\n';
  } else {
    std::cout << qshell::peer::to_json(qshell::peer::qshell_registers(io).read())
              << '\n';
  }
  return 0;
}

// Bind decode contexts to the peer endpoint: shared bounded scheduling on the
// decoder, one route per context whose source and correction endpoint are
// the peer, then open peer ingress.
int peer_admit_command(int argc, char **argv) {
  std::uint32_t device = 0;
  std::uint32_t contexts = 4;
  std::string decoder = "0x40";
  std::string capability_base = "0xc0";
  std::string context_base = "0x10";
  std::string peer_endpoint = "0x80000001";
  std::uint32_t initial_round = 0;
  std::uint32_t queue_limit = 2;
  std::uint32_t route_version = 7;
  std::uint32_t max_record_beats = 65;
  bool reset_epoch = false;
  bool retire = false;
  std::uint32_t timeout_ms = 100;
  po::options_description opts("qshell peer-admit options");
  opts.add_options()("help,h", "show help")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "contexts", po::value<std::uint32_t>(&contexts)->default_value(4),
      "decode contexts carried by the peer endpoint")(
      "decoder", po::value<std::string>(&decoder)->default_value("0x40"),
      "decoder service endpoint")(
      "capability-base",
      po::value<std::string>(&capability_base)->default_value("0xc0"),
      "route capability of context 0 (context i uses base + i)")(
      "context-base",
      po::value<std::string>(&context_base)->default_value("0x10"),
      "context ID of context 0")(
      "peer-endpoint",
      po::value<std::string>(&peer_endpoint)->default_value("0x80000001"),
      "provisioned peer endpoint")(
      "initial-round",
      po::value<std::uint32_t>(&initial_round)->default_value(0),
      "first expected round of every context")(
      "queue-limit", po::value<std::uint32_t>(&queue_limit)->default_value(2),
      "records per context in QShell; the partner window must not exceed it")(
      "route-version",
      po::value<std::uint32_t>(&route_version)->default_value(7),
      "initial route version")(
      "max-record-beats",
      po::value<std::uint32_t>(&max_record_beats)->default_value(65),
      "largest admitted record in 64-byte beats")(
      "reset-epoch", po::bool_switch(&reset_epoch),
      "reset the resident epoch first (drops all routes)")(
      "retire", po::bool_switch(&retire),
      "close peer ingress and retire the contexts' routes instead")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(100),
      "control timeout in milliseconds");
  po::variables_map vm;
  if (!parse_common(opts, argc, argv, vm)) {
    return 0;
  }
  const auto decoder_id = parse_u32(decoder);
  const auto capability0 = parse_u32(capability_base);
  const auto context0 = parse_u32(context_base);
  const auto peer_id = parse_u32(peer_endpoint);

  qshell::coyote_control_io io(device);
  qshell::control_client client(io, std::chrono::milliseconds(timeout_ms));
  qshell::peer::qshell_registers registers(io);
  const auto before = registers.read();
  if (before.endpoint_id != peer_id ||
      before.interface_version != qshell::peer::interface_version ||
      before.wire_contract_version != qshell::peer::wire_contract_version) {
    throw std::runtime_error("peer identity does not match: " +
                             qshell::peer::to_json(before));
  }
  const auto control_base = qshell::peer::qshell_control_base(before);
  registers.write_control(control_base & ~qshell::peer::control_ingress_enable);
  if (retire) {
    for (std::uint32_t index = 0; index < contexts; ++index) {
      client.remove_route(capability0 + index);
      for (int attempt = 0;; ++attempt) {
        try {
          client.fence_route(capability0 + index);
          break;
        } catch (const qshell::control_error &) {
          if (attempt >= 100) {
            throw;
          }
          std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
      }
    }
    std::cout << qshell::peer::to_json(registers.read()) << '\n';
    return 0;
  }
  if (!before.link.link_up) {
    throw std::runtime_error("peer link is not operational: " +
                             qshell::peer::to_json(before));
  }
  if (reset_epoch) {
    client.reset_epoch();
  }
  client.set_service_state({decoder_id, false, false});
  client.configure_service_scheduler({decoder_id,
                                      qshell::abi::scheduler_mode::bounded,
                                      contexts + 1, queue_limit,
                                      max_record_beats, 1});
  client.set_service_state({decoder_id, true, false});
  for (std::uint32_t index = 0; index < contexts; ++index) {
    qshell::abi::install_route_body route;
    route.capability_id = capability0 + index;
    route.context_id = context0 + index;
    route.source_endpoint_id = peer_id;
    route.decoder_endpoint_id = decoder_id;
    route.correction_endpoint_id = peer_id;
    route.syndrome_schema_id = qshell::abi::schema_opaque_loopback;
    route.correction_schema_id = qshell::abi::schema_opaque_loopback;
    route.initial_round_id = initial_round;
    route.initial_route_version = route_version;
    route.output_window_rounds = 2;
    route.queue_limit_records = queue_limit;
    client.install_route(route);
  }
  registers.write_control(control_base | qshell::peer::control_ingress_enable);
  const auto after = registers.read();
  std::cout << "{\"admitted_contexts\":" << contexts
            << ",\"epoch\":" << after.link.epoch
            << ",\"peer\":" << qshell::peer::to_json(after) << "}\n";
  return 0;
}

// Partner side: syndrome records for each context through the host bridge,
// at most `window` per context in flight, and the corrections QShell's
// loopback decoder returns, checked byte for byte. The bridge timestamps the
// first beat of every frame it sends and the first/last beat of every frame
// it receives, so the round trip excludes PCIe.
int peer_partner_command(int argc, char **argv) {
  std::uint32_t device = 0;
  std::uint32_t contexts = 4;
  std::uint32_t records = 1000;
  std::uint32_t window = 2;
  std::uint32_t payload_min = 0;
  std::uint32_t payload_max = 16;
  std::uint32_t seed = 1;
  std::string decoder = "0x40";
  std::string capability_base = "0xc0";
  std::string context_base = "0x10";
  std::string peer_endpoint = "0x80000001";
  std::uint32_t initial_round = 0;
  std::uint32_t route_version = 7;
  double clock_mhz = 250.0;
  std::uint32_t timeout_ms = 1000;
  std::string output;
  std::string claimed_source;
  bool send_only = false;
  po::options_description opts("qshell peer-partner options");
  opts.add_options()("help,h", "show help")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device (the bridge image)")(
      "contexts", po::value<std::uint32_t>(&contexts)->default_value(4),
      "decode contexts")(
      "records", po::value<std::uint32_t>(&records)->default_value(1000),
      "records per context")(
      "window", po::value<std::uint32_t>(&window)->default_value(2),
      "records per context in flight (<= QShell queue limit)")(
      "payload-min", po::value<std::uint32_t>(&payload_min)->default_value(0),
      "smallest syndrome payload in bytes")(
      "payload-max", po::value<std::uint32_t>(&payload_max)->default_value(16),
      "largest syndrome payload in bytes")(
      "seed", po::value<std::uint32_t>(&seed)->default_value(1),
      "payload and length seed")(
      "decoder", po::value<std::string>(&decoder)->default_value("0x40"),
      "decoder endpoint QShell binds")(
      "capability-base",
      po::value<std::string>(&capability_base)->default_value("0xc0"),
      "route capability of context 0")(
      "context-base",
      po::value<std::string>(&context_base)->default_value("0x10"),
      "context ID of context 0")(
      "peer-endpoint",
      po::value<std::string>(&peer_endpoint)->default_value("0x80000001"),
      "QShell's provisioned peer endpoint")(
      "initial-round",
      po::value<std::uint32_t>(&initial_round)->default_value(0),
      "first round of every context")(
      "route-version",
      po::value<std::uint32_t>(&route_version)->default_value(7),
      "route version QShell stamps")(
      "clock-mhz", po::value<double>(&clock_mhz)->default_value(250.0),
      "bridge timestamp clock")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "timeout for one window of corrections")(
      "output", po::value<std::string>(&output), "write the result JSON here")(
      "claimed-source", po::value<std::string>(&claimed_source),
      "source endpoint the records claim (QShell overwrites it); default "
      "the peer endpoint")(
      "send-only", po::bool_switch(&send_only),
      "send the records without receiving (records QShell must reject)");
  po::variables_map vm;
  if (!parse_common(opts, argc, argv, vm)) {
    return 0;
  }
  if (contexts == 0 || window == 0 || payload_min > payload_max) {
    throw std::runtime_error("invalid partner geometry");
  }
  const auto decoder_id = parse_u32(decoder);
  const auto capability0 = parse_u32(capability_base);
  const auto context0 = parse_u32(context_base);
  const auto peer_id = parse_u32(peer_endpoint);
  const auto source_id =
      claimed_source.empty() ? peer_id : parse_u32(claimed_source);

  qshell::coyote_control_io io(device);
  qshell::peer::bridge_registers bridge(io);
  const auto start = bridge.read();
  if (!start.link.link_up) {
    throw std::runtime_error("peer link is not operational: " +
                             qshell::peer::to_json(start));
  }
  const std::uint32_t bridge_control = qshell::peer::bridge_control_base(start);
  bridge.write_control(bridge_control | qshell::peer::control_clear_logs);
  bridge.write_control(bridge_control);

  qshell::coyote_transport transport(0, device);
  std::mt19937 rng(seed);
  std::uniform_int_distribution<std::uint32_t> length(payload_min, payload_max);
  std::uniform_int_distribution<int> byte(0, 255);

  struct sent_record {
    std::uint32_t context;
    std::uint32_t round;
    std::uint64_t log_index;
  };
  std::map<std::pair<std::uint32_t, std::uint32_t>, sent_record> in_flight;
  std::vector<double> round_trip_first;
  std::vector<double> round_trip_last;
  // Host-observed time per batch, from posting the transfers to the last
  // completion: an upper bound on the peer round trip (includes host DMA).
  std::vector<double> host_batch_round_trip;
  std::uint64_t tx_index = 0;
  std::uint64_t rx_index = 0;
  std::uint64_t mismatches = 0;
  std::uint64_t checked = 0;
  const auto log_depth = start.log_depth == 0 ? 4096u : start.log_depth;
  if (static_cast<std::uint64_t>(contexts) * window > log_depth) {
    throw std::runtime_error("window exceeds the bridge log");
  }

  for (std::uint32_t round_offset = 0; round_offset < records;
       round_offset += window) {
    const std::uint32_t rounds = std::min(window, records - round_offset);
    // One payload length per batch: every posted receive is exactly one
    // correction long, whatever order the corrections return in.
    const std::uint32_t batch_payload = length(rng);
    std::vector<std::vector<std::uint8_t>> batch;
    std::map<std::pair<std::uint32_t, std::uint32_t>, qshell::abi::record>
        expected;
    for (std::uint32_t r = 0; r < rounds; ++r) {
      for (std::uint32_t c = 0; c < contexts; ++c) {
        qshell::abi::record syndrome;
        syndrome.header.type = qshell::abi::record_class::syndrome;
        syndrome.header.flags = qshell::abi::flag_end_of_round;
        syndrome.header.context_id = context0 + c;
        syndrome.header.round_id = initial_round + round_offset + r;
        syndrome.header.schema_id = qshell::abi::schema_opaque_loopback;
        syndrome.header.source_endpoint_id = source_id;
        syndrome.header.route_capability_id = capability0 + c;
        syndrome.payload.resize(batch_payload);
        for (auto &value : syndrome.payload) {
          value = static_cast<std::uint8_t>(byte(rng));
        }
        const auto key = std::make_pair(syndrome.header.context_id,
                                        syndrome.header.round_id);
        expected[key] = qshell::peer::loopback_correction(
            syndrome, decoder_id, route_version, peer_id);
        in_flight[key] = {syndrome.header.context_id,
                          syndrome.header.round_id, tx_index++};
        batch.push_back(qshell::peer::record_bytes(syndrome));
      }
    }
    if (send_only) {
      transport.send_many(batch, std::chrono::milliseconds(timeout_ms));
      continue;
    }
    const auto host_start = std::chrono::steady_clock::now();
    const auto received = transport.roundtrip_many(
        batch, qshell::abi::header_bytes + batch_payload,
        std::chrono::milliseconds(timeout_ms), std::chrono::microseconds(0));
    host_batch_round_trip.push_back(static_cast<double>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now() - host_start)
            .count()));
    for (const auto &buffer : received) {
      qshell::abi::record correction;
      try {
        correction = qshell::peer::parse_record(buffer);
      } catch (const std::exception &error) {
        ++mismatches;
        std::cerr << "unparsable correction: " << error.what() << '\n';
        ++rx_index;
        continue;
      }
      const auto key = std::make_pair(correction.header.context_id,
                                      correction.header.round_id);
      const auto want = expected.find(key);
      const auto sent = in_flight.find(key);
      if (want == expected.end() || sent == in_flight.end()) {
        ++mismatches;
        std::cerr << "unexpected correction context=" << key.first
                  << " round=" << key.second << '\n';
      } else {
        if (!(correction == want->second)) {
          ++mismatches;
          std::cerr << "correction mismatch context=" << key.first
                    << " round=" << key.second << '\n';
        }
        ++checked;
        const auto tx_cycle =
            bridge.tx_entry(static_cast<std::uint32_t>(sent->second.log_index));
        const auto rx_cycles =
            bridge.rx_entry(static_cast<std::uint32_t>(rx_index));
        round_trip_first.push_back(
            static_cast<double>(rx_cycles.first - tx_cycle) * 1000.0 /
            clock_mhz);
        round_trip_last.push_back(
            static_cast<double>(rx_cycles.second - tx_cycle) * 1000.0 /
            clock_mhz);
        in_flight.erase(sent);
      }
      ++rx_index;
    }
  }

  const auto end = bridge.read();
  std::ostringstream result;
  result << "{\"wire_contract\":\"" << qshell::peer::wire_contract
         << "\",\"contexts\":" << contexts << ",\"records_per_context\":"
         << records << ",\"window\":" << window
         << ",\"payload_min\":" << payload_min
         << ",\"payload_max\":" << payload_max << ",\"seed\":" << seed
         << ",\"checked\":" << checked << ",\"mismatches\":" << mismatches
         << ",\"missing\":" << in_flight.size()
         << ",\"round_trip_first_beat_ns\":"
         << summary_json(qshell::peer::summarize(round_trip_first))
         << ",\"round_trip_last_beat_ns\":"
         << summary_json(qshell::peer::summarize(round_trip_last))
         << ",\"host_batch_round_trip_ns\":"
         << summary_json(qshell::peer::summarize(host_batch_round_trip))
         << ",\"bridge_before\":" << qshell::peer::to_json(start)
         << ",\"bridge_after\":" << qshell::peer::to_json(end) << "}";
  std::cout << result.str() << '\n';
  if (!output.empty()) {
    std::ofstream out(output);
    out << result.str() << '\n';
  }
  if (send_only) {
    // The records must not come back: nothing arrives within the timeout.
    std::this_thread::sleep_for(std::chrono::milliseconds(timeout_ms));
    const auto later = bridge.read();
    std::cout << "{\"send_only\":true,\"sent\":" << tx_index
              << ",\"received\":" << (later.link.rx_frames - start.link.rx_frames)
              << ",\"bridge\":" << qshell::peer::to_json(later) << "}\n";
    return later.link.rx_frames == start.link.rx_frames ? 0 : 1;
  }
  return (mismatches == 0 && in_flight.empty() &&
          end.link.epoch == start.link.epoch)
             ? 0
             : 1;
}
