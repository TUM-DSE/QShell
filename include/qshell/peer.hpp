#pragma once

#include "qshell/abi.hpp"
#include "qshell/control.hpp"

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

// Host access to the Coyote peer link as QShell uses it: the QShell peer
// registers (upper half of the resident service window), the partner host
// bridge registers (Coyote example 17), and the correction QShell's loopback
// decoder returns for a peer record.
namespace qshell::peer {

inline constexpr std::uint32_t default_endpoint_id = 0x80000001u;
inline constexpr std::uint32_t qshell_register_base = 0x800;
inline constexpr std::uint32_t bridge_register_base = 0x000;
inline constexpr std::uint32_t bridge_identity_magic = 0x50425247u; // "PBRG"
inline constexpr std::uint16_t interface_version = 2;
inline constexpr std::uint16_t wire_contract_version = 1;
inline constexpr const char *wire_contract =
    "aurora64b66b-4x25g78-nfc-crc-bytelane-1";

// Fault reason bits (Coyote coyote_peer_pkg).
enum fault_bit : std::uint16_t {
  fault_channel_down = 1u << 0,
  fault_hard_error = 1u << 1,
  fault_integrity = 1u << 2,
  fault_rx_overflow = 1u << 3,
  fault_oversize_frame = 1u << 4,
  fault_integrity_missing = 1u << 5,
  fault_phy_not_ready = 1u << 6,
  fault_reset_request = 1u << 7,
};

// Transport status common to both register maps (offsets 0x08-0x58).
struct link_status {
  bool link_up = false;
  bool channel_up = false;
  std::uint8_t lane_up = 0;
  std::uint16_t fault = 0;
  std::uint16_t last_fault = 0;
  std::uint32_t epoch = 0;
  std::uint32_t epochs_ended = 0;
  std::uint64_t rx_frames = 0;
  std::uint64_t rx_beats = 0;
  std::uint32_t rx_dropped_frames = 0;
  std::uint32_t tx_discarded_beats = 0;
  std::uint64_t tx_frames = 0;
  std::uint64_t tx_beats = 0;
  std::uint32_t integrity_errors = 0;
  std::uint32_t soft_errors = 0;
  std::uint32_t hard_errors = 0;
  std::uint32_t pause_requests = 0;
  std::uint64_t pause_cycles = 0;
  std::uint16_t rx_buffer_high_water = 0;
  std::uint16_t rx_buffer_capacity = 0;
};

// Words at offsets 0x08, 0x10, ..., 0x58.
link_status decode_link_status(const std::vector<std::uint64_t> &words);

struct qshell_status {
  std::uint32_t endpoint_id = 0;
  std::uint16_t interface_version = 0;
  std::uint16_t wire_contract_version = 0;
  bool ingress_enabled = false;
  link_status link;
  std::uint64_t ingress_records = 0;
  std::uint64_t ingress_held_cycles = 0;
  std::uint64_t egress_records = 0;
  std::uint64_t egress_discarded_records = 0;
  std::uint32_t control = 0;
};

// The bridge's transmit hold (window layout 2 and later): every host packet
// is held until its last beat and then sent at the link rate, so the transmit
// log marks the start of the send rather than the host's first DMA beat.
struct bridge_transmit_hold {
  std::uint32_t dropped_packets = 0; // longer than max_frame_beats
  std::uint16_t max_frame_beats = 0;
  std::uint16_t held_beats = 0;
};

struct bridge_status {
  std::uint16_t layout_version = 0;
  std::uint16_t log_depth = 0;
  link_status link;
  std::uint64_t cycle = 0;
  std::uint64_t tx_logged = 0;
  std::uint64_t rx_logged = 0;
  std::uint32_t control = 0;
  bool has_transmit_hold = false;
  bridge_transmit_hold transmit_hold;
};

// Control word bits (both maps).
inline constexpr std::uint32_t control_reset_request = 1u << 0;
inline constexpr std::uint32_t control_clear_faults = 1u << 1;
inline constexpr std::uint32_t control_ingress_enable = 1u << 8; // QShell
inline constexpr std::uint32_t control_clear_logs = 1u << 8;     // bridge

// The QShell control word to base a read-modify-write on, with the one-shot
// reset and clear bits removed. A readback with undefined bits set is not a
// control value (an error completion reads as all ones); then the ingress bit
// comes from the status word and loopback is off.
std::uint32_t qshell_control_base(const qshell_status &status);
// The same for the bridge: an invalid readback gives 0 (loopback off).
std::uint32_t bridge_control_base(const bridge_status &status);

class qshell_registers {
public:
  explicit qshell_registers(control_io &io,
                            std::uint32_t base = qshell_register_base);
  qshell_status read();
  void write_control(std::uint32_t value);

private:
  control_io &io_;
  std::uint32_t base_;
};

class bridge_registers {
public:
  explicit bridge_registers(control_io &io,
                            std::uint32_t base = bridge_register_base);
  bridge_status read();
  void write_control(std::uint32_t value);
  // First-beat cycle of transmitted frame `index` (modulo the log depth).
  std::uint64_t tx_entry(std::uint32_t index);
  // First- and last-beat cycle of received frame `index`.
  std::pair<std::uint64_t, std::uint64_t> rx_entry(std::uint32_t index);

private:
  control_io &io_;
  std::uint32_t base_;
};

std::string to_json(const link_status &status);
std::string to_json(const qshell_status &status);
std::string to_json(const bridge_status &status);

// The correction QShell returns to the peer for `syndrome` when the decoder
// is the loopback service: the dispatcher binds the decoder endpoint and the
// active route version, the source endpoint is the provisioned peer
// endpoint, and the decoder swaps the endpoints and clears the sequence.
abi::record
loopback_correction(const abi::record &syndrome,
                    std::uint32_t decoder_endpoint_id,
                    std::uint32_t route_version,
                    std::uint32_t peer_endpoint_id = default_endpoint_id);

// Serialize a record for the stream (whole beats, the final one partial).
std::vector<std::uint8_t> record_bytes(const abi::record &value);
// Parse the first `bytes` bytes of a stream buffer as one record.
abi::record parse_record(const std::vector<std::uint8_t> &buffer);

struct latency_summary {
  std::size_t samples = 0;
  double p50 = 0;
  double p99 = 0;
  double p999 = 0;
  double max = 0;
  double min = 0;
  double mean = 0;
};

latency_summary summarize(std::vector<double> values);

} // namespace qshell::peer
