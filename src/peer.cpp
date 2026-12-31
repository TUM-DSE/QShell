#include "qshell/peer.hpp"

#include <algorithm>
#include <cmath>
#include <numeric>
#include <sstream>
#include <stdexcept>

namespace qshell::peer {
namespace {

std::vector<std::uint64_t> read_words(control_io &io, std::uint32_t base,
                                      std::uint32_t first_offset,
                                      std::uint32_t count) {
  std::vector<control_transfer> transfers;
  transfers.reserve(count);
  for (std::uint32_t index = 0; index < count; ++index) {
    transfers.push_back(
        {control_transfer_kind::read, base + first_offset + 8 * index, 0});
  }
  io.transact(transfers);
  std::vector<std::uint64_t> words;
  words.reserve(count);
  for (const auto &transfer : transfers) {
    words.push_back(transfer.value);
  }
  return words;
}

void write_word(control_io &io, std::uint32_t offset, std::uint64_t value) {
  std::vector<control_transfer> transfers{
      {control_transfer_kind::write, offset, value}};
  io.transact(transfers);
}

std::uint32_t low32(std::uint64_t value) {
  return static_cast<std::uint32_t>(value);
}
std::uint32_t high32(std::uint64_t value) {
  return static_cast<std::uint32_t>(value >> 32);
}

} // namespace

link_status decode_link_status(const std::vector<std::uint64_t> &words) {
  if (words.size() < 11) {
    throw std::invalid_argument("peer link status needs 11 words");
  }
  link_status status;
  status.link_up = (words[0] & 0x1) != 0;
  status.lane_up = static_cast<std::uint8_t>((words[0] >> 1) & 0xf);
  status.channel_up = ((words[0] >> 5) & 0x1) != 0;
  status.fault = static_cast<std::uint16_t>(words[0] >> 16);
  status.last_fault = static_cast<std::uint16_t>(words[0] >> 32);
  status.epoch = low32(words[1]);
  status.epochs_ended = high32(words[1]);
  status.rx_frames = words[2];
  status.rx_beats = words[3];
  status.rx_dropped_frames = low32(words[4]);
  status.tx_discarded_beats = high32(words[4]);
  status.tx_frames = words[5];
  status.tx_beats = words[6];
  status.integrity_errors = low32(words[7]);
  status.soft_errors = high32(words[7]);
  status.hard_errors = low32(words[8]);
  status.pause_requests = high32(words[8]);
  status.pause_cycles = words[9];
  status.rx_buffer_high_water = static_cast<std::uint16_t>(words[10]);
  status.rx_buffer_capacity = static_cast<std::uint16_t>(words[10] >> 16);
  return status;
}

qshell_registers::qshell_registers(control_io &io, std::uint32_t base)
    : io_(io), base_(base) {}

qshell_status qshell_registers::read() {
  const auto words = read_words(io_, base_, 0x00, 17);
  qshell_status status;
  status.endpoint_id = low32(words[0]);
  status.interface_version = static_cast<std::uint16_t>(words[0] >> 32);
  status.wire_contract_version = static_cast<std::uint16_t>(words[0] >> 48);
  status.link = decode_link_status(
      std::vector<std::uint64_t>(words.begin() + 1, words.begin() + 12));
  status.ingress_enabled = ((words[1] >> 6) & 0x1) != 0;
  status.ingress_records = words[12];
  status.ingress_held_cycles = words[13];
  status.egress_records = words[14];
  status.egress_discarded_records = words[15];
  status.control = low32(words[16]);
  return status;
}

std::uint32_t qshell_control_base(const qshell_status &status) {
  constexpr std::uint32_t defined = 0x11fu;
  std::uint32_t control = status.control;
  if ((control & ~defined) != 0) {
    control = status.ingress_enabled ? control_ingress_enable : 0u;
  }
  return control & ~(control_reset_request | control_clear_faults);
}

std::uint32_t bridge_control_base(const bridge_status &status) {
  constexpr std::uint32_t defined = 0x11fu;
  const std::uint32_t control =
      (status.control & ~defined) != 0 ? 0u : status.control;
  return control &
         ~(control_reset_request | control_clear_faults | control_clear_logs);
}

void qshell_registers::write_control(std::uint32_t value) {
  write_word(io_, base_ + 0x80, value);
}

bridge_registers::bridge_registers(control_io &io, std::uint32_t base)
    : io_(io), base_(base) {}

bridge_status bridge_registers::read() {
  const auto words = read_words(io_, base_, 0x00, 17);
  if (high32(words[0]) != bridge_identity_magic) {
    throw std::runtime_error("service window is not a peer host bridge");
  }
  bridge_status status;
  status.layout_version = static_cast<std::uint16_t>(words[0] >> 16);
  status.log_depth = static_cast<std::uint16_t>(words[0]);
  status.link = decode_link_status(
      std::vector<std::uint64_t>(words.begin() + 1, words.begin() + 12));
  status.cycle = words[12];
  status.tx_logged = words[13];
  status.rx_logged = words[14];
  status.control = low32(words[16]);
  if (status.layout_version >= 2) {
    const auto hold = read_words(io_, base_, 0xb0, 1).front();
    status.has_transmit_hold = true;
    status.transmit_hold.dropped_packets = low32(hold);
    status.transmit_hold.max_frame_beats =
        static_cast<std::uint16_t>(hold >> 32);
    status.transmit_hold.held_beats = static_cast<std::uint16_t>(hold >> 48);
  }
  return status;
}

void bridge_registers::write_control(std::uint32_t value) {
  write_word(io_, base_ + 0x80, value);
}

std::uint64_t bridge_registers::tx_entry(std::uint32_t index) {
  write_word(io_, base_ + 0x78, index);
  return read_words(io_, base_, 0x88, 1).front();
}

std::pair<std::uint64_t, std::uint64_t>
bridge_registers::rx_entry(std::uint32_t index) {
  write_word(io_, base_ + 0x78, index);
  const auto words = read_words(io_, base_, 0x90, 2);
  return {words[0], words[1]};
}

std::string to_json(const link_status &s) {
  std::ostringstream out;
  out << "{\"link_up\":" << (s.link_up ? "true" : "false")
      << ",\"channel_up\":" << (s.channel_up ? "true" : "false")
      << ",\"lane_up\":" << static_cast<unsigned>(s.lane_up)
      << ",\"fault\":" << s.fault << ",\"last_fault\":" << s.last_fault
      << ",\"epoch\":" << s.epoch << ",\"epochs_ended\":" << s.epochs_ended
      << ",\"rx_frames\":" << s.rx_frames << ",\"rx_beats\":" << s.rx_beats
      << ",\"rx_dropped_frames\":" << s.rx_dropped_frames
      << ",\"tx_frames\":" << s.tx_frames << ",\"tx_beats\":" << s.tx_beats
      << ",\"tx_discarded_beats\":" << s.tx_discarded_beats
      << ",\"integrity_errors\":" << s.integrity_errors
      << ",\"soft_errors\":" << s.soft_errors
      << ",\"hard_errors\":" << s.hard_errors
      << ",\"pause_requests\":" << s.pause_requests
      << ",\"pause_cycles\":" << s.pause_cycles
      << ",\"rx_buffer_high_water\":" << s.rx_buffer_high_water
      << ",\"rx_buffer_capacity\":" << s.rx_buffer_capacity << "}";
  return out.str();
}

std::string to_json(const qshell_status &s) {
  std::ostringstream out;
  out << "{\"endpoint_id\":" << s.endpoint_id
      << ",\"interface_version\":" << s.interface_version
      << ",\"wire_contract_version\":" << s.wire_contract_version
      << ",\"ingress_enabled\":" << (s.ingress_enabled ? "true" : "false")
      << ",\"ingress_records\":" << s.ingress_records
      << ",\"ingress_held_cycles\":" << s.ingress_held_cycles
      << ",\"egress_records\":" << s.egress_records
      << ",\"egress_discarded_records\":" << s.egress_discarded_records
      << ",\"control\":" << s.control << ",\"link\":" << to_json(s.link) << "}";
  return out.str();
}

std::string to_json(const bridge_status &s) {
  std::ostringstream out;
  out << "{\"layout_version\":" << s.layout_version
      << ",\"log_depth\":" << s.log_depth << ",\"cycle\":" << s.cycle
      << ",\"tx_logged\":" << s.tx_logged << ",\"rx_logged\":" << s.rx_logged
      << ",\"control\":" << s.control << ",\"transmit_hold\":";
  if (s.has_transmit_hold) {
    out << "{\"dropped_packets\":" << s.transmit_hold.dropped_packets
        << ",\"max_frame_beats\":" << s.transmit_hold.max_frame_beats
        << ",\"held_beats\":" << s.transmit_hold.held_beats << "}";
  } else {
    out << "null";
  }
  out << ",\"link\":" << to_json(s.link) << "}";
  return out.str();
}

abi::record loopback_correction(const abi::record &syndrome,
                                std::uint32_t decoder_endpoint_id,
                                std::uint32_t route_version,
                                std::uint32_t peer_endpoint_id) {
  abi::record correction = syndrome;
  correction.header.type = abi::record_class::correction;
  correction.header.schema_id = abi::schema_opaque_loopback;
  correction.header.source_endpoint_id = decoder_endpoint_id;
  correction.header.destination_endpoint_id = peer_endpoint_id;
  correction.header.route_version = route_version;
  correction.header.record_sequence = 0;
  return correction;
}

std::vector<std::uint8_t> record_bytes(const abi::record &value) {
  std::vector<std::uint8_t> bytes;
  for (const auto &beat : abi::encode_record(value)) {
    for (std::size_t index = 0; index < abi::beat_bytes; ++index) {
      if ((beat.keep >> index) & 0x1) {
        bytes.push_back(beat.data[index]);
      }
    }
  }
  return bytes;
}

abi::record parse_record(const std::vector<std::uint8_t> &buffer) {
  if (buffer.size() < abi::header_bytes) {
    throw abi::codec_error("buffer is shorter than a record header");
  }
  const std::size_t payload = static_cast<std::size_t>(buffer[12]) |
                              (static_cast<std::size_t>(buffer[13]) << 8) |
                              (static_cast<std::size_t>(buffer[14]) << 16) |
                              (static_cast<std::size_t>(buffer[15]) << 24);
  const std::size_t total = abi::header_bytes + payload;
  if (total > buffer.size()) {
    throw abi::codec_error("buffer is shorter than the record");
  }
  std::vector<abi::axis_beat> beats;
  for (std::size_t position = 0; position < total;
       position += abi::beat_bytes) {
    abi::axis_beat beat;
    const std::size_t count = std::min(abi::beat_bytes, total - position);
    std::copy_n(buffer.begin() + static_cast<std::ptrdiff_t>(position), count,
                beat.data.begin());
    beat.keep = count == 64 ? ~0ull : ((1ull << count) - 1);
    beat.last = position + count == total;
    beats.push_back(beat);
  }
  return abi::decode_record(beats);
}

latency_summary summarize(std::vector<double> values) {
  latency_summary summary;
  summary.samples = values.size();
  if (values.empty()) {
    return summary;
  }
  std::sort(values.begin(), values.end());
  auto quantile = [&](double q) {
    const auto index = static_cast<std::size_t>(
        std::ceil(q * static_cast<double>(values.size())) - 1);
    return values[std::min(index, values.size() - 1)];
  };
  summary.min = values.front();
  summary.max = values.back();
  summary.p50 = quantile(0.50);
  summary.p99 = quantile(0.99);
  summary.p999 = quantile(0.999);
  summary.mean = std::accumulate(values.begin(), values.end(), 0.0) /
                 static_cast<double>(values.size());
  return summary;
}

} // namespace qshell::peer
