#include "qshell/peer.hpp"

#include <cassert>
#include <iostream>
#include <map>

namespace {

// Register file standing in for the resident service window.
class fake_io final : public qshell::control_io {
public:
  std::map<std::uint32_t, std::uint64_t> words;
  std::vector<std::pair<std::uint32_t, std::uint64_t>> writes;

  void transact(std::vector<qshell::control_transfer> &transfers) override {
    for (auto &transfer : transfers) {
      if (transfer.kind == qshell::control_transfer_kind::write) {
        writes.emplace_back(transfer.offset, transfer.value);
        words[transfer.offset] = transfer.value;
      } else {
        transfer.value = words[transfer.offset];
      }
    }
  }
};

// The control word a read-modify-write starts from: one-shot bits removed;
// an error-completion readback (all ones) falls back to the status word.
void qshell_control_base_values() {
  qshell::peer::qshell_status status;
  status.control = 0x11fu;
  assert(qshell::peer::qshell_control_base(status) == 0x11cu);
  status.control = 0xffffffffu;
  status.ingress_enabled = false;
  assert(qshell::peer::qshell_control_base(status) == 0u);
  status.ingress_enabled = true;
  assert(qshell::peer::qshell_control_base(status) ==
         qshell::peer::control_ingress_enable);
  qshell::peer::bridge_status bridge;
  bridge.control = 0x11fu;
  assert(qshell::peer::bridge_control_base(bridge) == 0x1cu);
  bridge.control = 0xffffffffu;
  assert(qshell::peer::bridge_control_base(bridge) == 0u);
}

void qshell_register_layout() {
  fake_io io;
  const std::uint32_t base = qshell::peer::qshell_register_base;
  io.words[base + 0x00] = (1ull << 48) | (2ull << 32) | 0x80000001ull;
  // link_up, lane_up 0xf, channel_up, ingress enabled, fault 0x4, last 0x1
  io.words[base + 0x08] = (0x1ull << 32) | (0x4ull << 16) | (1ull << 6) |
                          (1ull << 5) | (0xfull << 1) | 1ull;
  io.words[base + 0x10] = (3ull << 32) | 4ull;
  io.words[base + 0x18] = 100;
  io.words[base + 0x20] = 200;
  io.words[base + 0x28] = (5ull << 32) | 6ull;
  io.words[base + 0x30] = 300;
  io.words[base + 0x38] = 400;
  io.words[base + 0x40] = (7ull << 32) | 8ull;
  io.words[base + 0x48] = (9ull << 32) | 10ull;
  io.words[base + 0x50] = 11;
  io.words[base + 0x58] = (1024ull << 16) | 94ull;
  io.words[base + 0x60] = 12;
  io.words[base + 0x68] = 13;
  io.words[base + 0x70] = 14;
  io.words[base + 0x78] = 15;
  io.words[base + 0x80] = 0x100;
  qshell::peer::qshell_registers registers(io);
  const auto status = registers.read();
  assert(status.endpoint_id == 0x80000001u);
  assert(status.interface_version == qshell::peer::interface_version);
  assert(status.wire_contract_version == qshell::peer::wire_contract_version);
  assert(status.ingress_enabled);
  assert(status.link.link_up && status.link.channel_up);
  assert(status.link.lane_up == 0xf);
  assert(status.link.fault == qshell::peer::fault_integrity);
  assert(status.link.last_fault == qshell::peer::fault_channel_down);
  assert(status.link.epoch == 4 && status.link.epochs_ended == 3);
  assert(status.link.rx_frames == 100 && status.link.rx_beats == 200);
  assert(status.link.rx_dropped_frames == 6 &&
         status.link.tx_discarded_beats == 5);
  assert(status.link.tx_frames == 300 && status.link.tx_beats == 400);
  assert(status.link.integrity_errors == 8 && status.link.soft_errors == 7);
  assert(status.link.hard_errors == 10 && status.link.pause_requests == 9);
  assert(status.link.pause_cycles == 11);
  assert(status.link.rx_buffer_high_water == 94 &&
         status.link.rx_buffer_capacity == 1024);
  assert(status.ingress_records == 12 && status.ingress_held_cycles == 13);
  assert(status.egress_records == 14 && status.egress_discarded_records == 15);
  registers.write_control(qshell::peer::control_ingress_enable);
  assert(io.writes.back().first == base + 0x80);
}

void bridge_register_layout() {
  fake_io io;
  io.words[0x00] = (0x50425247ull << 32) | (1ull << 16) | 4096ull;
  io.words[0x08] = 1;
  io.words[0x68] = 2;
  io.words[0x70] = 1;
  io.words[0x88] = 1000;
  io.words[0x90] = 1300;
  io.words[0x98] = 1310;
  qshell::peer::bridge_registers bridge(io);
  const auto status = bridge.read();
  assert(status.log_depth == 4096 && status.layout_version == 1);
  assert(status.link.link_up);
  assert(status.tx_logged == 2 && status.rx_logged == 1);
  assert(bridge.tx_entry(3) == 1000);
  assert(io.writes.back().first == 0x78 && io.writes.back().second == 3);
  const auto rx = bridge.rx_entry(4);
  assert(rx.first == 1300 && rx.second == 1310);

  assert(!status.has_transmit_hold);
  assert(qshell::peer::to_json(status).find("\"transmit_hold\":null") !=
         std::string::npos);

  // Layout 2 adds the transmit hold word.
  io.words[0x00] = (0x50425247ull << 32) | (2ull << 16) | 4096ull;
  io.words[0xb0] = (3ull << 48) | (128ull << 32) | 5ull;
  const auto held = bridge.read();
  assert(held.layout_version == 2 && held.has_transmit_hold);
  assert(held.transmit_hold.dropped_packets == 5);
  assert(held.transmit_hold.max_frame_beats == 128);
  assert(held.transmit_hold.held_beats == 3);
  assert(qshell::peer::to_json(held).find(
             "\"transmit_hold\":{\"dropped_packets\":5,\"max_frame_beats\":128,"
             "\"held_beats\":3}") != std::string::npos);

  fake_io other;
  other.words[0x00] = 0x1234;
  qshell::peer::bridge_registers wrong(other);
  bool rejected = false;
  try {
    wrong.read();
  } catch (const std::runtime_error &) {
    rejected = true;
  }
  assert(rejected);
}

void loopback_correction_bytes() {
  qshell::abi::record syndrome;
  syndrome.header.type = qshell::abi::record_class::syndrome;
  syndrome.header.flags = qshell::abi::flag_end_of_round;
  syndrome.header.context_id = 0x11;
  syndrome.header.round_id = 42;
  syndrome.header.schema_id = qshell::abi::schema_opaque_loopback;
  syndrome.header.source_endpoint_id = 0x20; // forged; QShell stamps
  syndrome.header.route_capability_id = 0xc1;
  syndrome.header.record_sequence = 9;
  for (std::size_t length : {0u, 1u, 16u, 17u, 80u, 81u, 4112u}) {
    syndrome.payload.assign(length, 0);
    for (std::size_t index = 0; index < length; ++index) {
      syndrome.payload[index] = static_cast<std::uint8_t>(index * 7 + 3);
    }
    const auto bytes = qshell::peer::record_bytes(syndrome);
    assert(bytes.size() == qshell::abi::header_bytes + length);
    std::vector<std::uint8_t> buffer = bytes;
    buffer.resize(bytes.size() + 64, 0xee);
    assert(qshell::peer::parse_record(buffer) == syndrome);

    const auto correction =
        qshell::peer::loopback_correction(syndrome, 0x40, 7);
    assert(correction.header.type == qshell::abi::record_class::correction);
    assert(correction.header.source_endpoint_id == 0x40);
    assert(correction.header.destination_endpoint_id ==
           qshell::peer::default_endpoint_id);
    assert(correction.header.route_version == 7);
    assert(correction.header.record_sequence == 0);
    assert(correction.header.context_id == 0x11 &&
           correction.header.round_id == 42);
    assert(correction.payload == syndrome.payload);
  }
}

void latency_summary() {
  std::vector<double> values;
  for (int index = 1; index <= 1000; ++index) {
    values.push_back(index);
  }
  const auto summary = qshell::peer::summarize(values);
  assert(summary.samples == 1000);
  assert(summary.min == 1 && summary.max == 1000);
  assert(summary.p50 == 500 && summary.p99 == 990 && summary.p999 == 999);
  assert(qshell::peer::summarize({}).samples == 0);
}

} // namespace

int main() {
  qshell_register_layout();
  qshell_control_base_values();
  bridge_register_layout();
  loopback_correction_bytes();
  latency_summary();
  std::cout << "qshell peer tests passed\n";
  return 0;
}
