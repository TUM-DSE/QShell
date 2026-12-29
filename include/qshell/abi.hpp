#pragma once

#include "qshell_abi_generated.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <stdexcept>
#include <vector>

namespace qshell::abi {

struct record_header {
  record_class type = record_class::syndrome;
  std::uint16_t flags = 0;
  std::uint32_t context_id = 0;
  std::uint32_t round_id = 0;
  std::uint32_t schema_id = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t destination_endpoint_id = 0;
  std::uint32_t route_capability_id = 0;
  std::uint32_t route_version = 0;
  std::uint32_t record_sequence = 0;

  bool operator==(const record_header &other) const {
    return type == other.type && flags == other.flags &&
           context_id == other.context_id && round_id == other.round_id &&
           schema_id == other.schema_id &&
           source_endpoint_id == other.source_endpoint_id &&
           destination_endpoint_id == other.destination_endpoint_id &&
           route_capability_id == other.route_capability_id &&
           route_version == other.route_version &&
           record_sequence == other.record_sequence;
  }
};

struct record {
  record_header header;
  std::vector<std::uint8_t> payload;

  bool operator==(const record &other) const {
    return header == other.header && payload == other.payload;
  }
};

struct axis_beat {
  std::array<std::uint8_t, beat_bytes> data{};
  std::uint64_t keep = 0;
  bool last = false;

  bool operator==(const axis_beat &other) const {
    return data == other.data && keep == other.keep && last == other.last;
  }
};

class codec_error : public std::runtime_error {
public:
  using std::runtime_error::runtime_error;
};

inline constexpr std::size_t default_max_payload_bytes = 1024 * 1024;

std::vector<axis_beat>
encode_record(const record &value,
              std::size_t max_payload_bytes = default_max_payload_bytes);
record decode_record(const std::vector<axis_beat> &beats,
                     std::size_t max_payload_bytes = default_max_payload_bytes);

struct control_header {
  control_opcode opcode = control_opcode::install_route;
  std::uint16_t flags = 0;
  std::uint32_t request_id = 0;
  std::uint16_t body_version = 1;
  std::uint16_t body_bytes = 0;
};

inline constexpr std::uint16_t control_flag_response = 0x0001;
inline constexpr std::uint16_t control_known_flags = control_flag_response;

std::vector<std::uint8_t>
encode_control_payload(const control_header &header,
                       const std::vector<std::uint8_t> &body);
control_header decode_control_header(const std::vector<std::uint8_t> &payload);

struct install_route_body {
  std::uint32_t capability_id = 0;
  std::uint32_t context_id = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t decoder_endpoint_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint32_t syndrome_schema_id = 0;
  std::uint32_t correction_schema_id = 0;
  std::uint32_t initial_round_id = 0;
  std::uint32_t initial_route_version = 0;
  std::uint32_t output_window_rounds = 0;
  std::uint32_t queue_limit_records = 0;
};

struct stage_route_body {
  std::uint32_t capability_id = 0;
  std::uint32_t decoder_endpoint_id = 0;
};

struct remove_route_body {
  std::uint32_t capability_id = 0;
};

struct set_service_state_body {
  std::uint32_t endpoint_id = 0;
  bool available = false;
  bool quarantined = false;
};

struct service_scheduler_policy_body {
  std::uint32_t endpoint_id = 0;
  scheduler_mode mode = scheduler_mode::exclusive;
  std::uint32_t max_streams = 1;
  std::uint32_t max_records_per_stream = 1;
  std::uint32_t max_record_beats = 1;
  std::uint32_t service_interval_cycles = 1;
};

inline constexpr std::size_t maximum_pauli_frame_update_entries = 4;
inline constexpr std::size_t maximum_pauli_frame_residual_entries = 4;
// Residual words address 64-bit words of the next window's first syndrome
// record payload; the scheduler bounds records to 65 beats.
inline constexpr std::uint32_t maximum_pauli_frame_residual_word_index = 512;

struct pauli_frame_update_entry {
  std::uint32_t word_index = 0;
  std::uint64_t x_mask = 0;
  std::uint64_t z_mask = 0;

  bool operator==(const pauli_frame_update_entry &other) const {
    return word_index == other.word_index && x_mask == other.x_mask &&
           z_mask == other.z_mask;
  }
};

// A residual syndrome word: XORed into payload word `word_index` of the
// same stream's next window request.
struct pauli_frame_residual_entry {
  std::uint32_t word_index = 0;
  std::uint64_t mask = 0;

  bool operator==(const pauli_frame_residual_entry &other) const {
    return word_index == other.word_index && mask == other.mask;
  }
};

struct pauli_frame_update_payload {
  std::uint32_t frame_generation = 0;
  std::vector<pauli_frame_update_entry> entries;
  std::vector<pauli_frame_residual_entry> residuals;

  bool operator==(const pauli_frame_update_payload &other) const {
    return frame_generation == other.frame_generation &&
           entries == other.entries && residuals == other.residuals;
  }
};

std::vector<std::uint8_t>
encode_pauli_frame_update_payload(const pauli_frame_update_payload &value);
pauli_frame_update_payload
decode_pauli_frame_update_payload(const std::vector<std::uint8_t> &payload);

// Beats of the longest pauli_frame_xor record the shell accepts and passes on
// to the host for a frame of `frame_qubits` qubits: one entry per frame word
// (at most maximum_pauli_frame_update_entries) and, only with residual-syndrome
// forwarding, maximum_pauli_frame_residual_entries residual words.
std::size_t maximum_pauli_frame_update_record_beats(std::uint32_t frame_qubits,
                                                    bool residual_forwarding);

// One-beat host receives that must stay posted for the corrections of
// `windows_in_flight` windows of one frame context. Coyote passes the shell's
// host output on only into posted receives, and with fewer of them the host
// can wait for a completion that Coyote holds back until it posts another.
std::size_t correction_receive_beats(std::size_t windows_in_flight,
                                     std::uint32_t frame_qubits,
                                     bool residual_forwarding);

struct route_health_threshold_body {
  std::uint32_t capability_id = 0;
  bool enabled = false;
  std::uint64_t maximum_round_trip_cycles = 0;
};

std::vector<std::uint8_t>
encode_install_route_body(const install_route_body &value);
install_route_body
decode_install_route_body(const std::vector<std::uint8_t> &body);
std::vector<std::uint8_t>
encode_stage_route_body(const stage_route_body &value);
stage_route_body decode_stage_route_body(const std::vector<std::uint8_t> &body);
std::vector<std::uint8_t>
encode_remove_route_body(const remove_route_body &value);
remove_route_body
decode_remove_route_body(const std::vector<std::uint8_t> &body);
std::vector<std::uint8_t>
encode_set_service_state_body(const set_service_state_body &value);
set_service_state_body
decode_set_service_state_body(const std::vector<std::uint8_t> &body);
std::vector<std::uint8_t> encode_service_scheduler_policy_body(
    const service_scheduler_policy_body &value);
service_scheduler_policy_body
decode_service_scheduler_policy_body(const std::vector<std::uint8_t> &body);
std::vector<std::uint8_t>
encode_route_health_threshold_body(const route_health_threshold_body &value);
route_health_threshold_body
decode_route_health_threshold_body(const std::vector<std::uint8_t> &body);

struct error_payload {
  error_code code = error_code::malformed_record;
  error_scope scope = error_scope::drop_record;
  record_class offending_class = record_class::syndrome;
  std::uint32_t detail = 0;
  std::uint64_t observed = 0;
  std::uint64_t expected = 0;

  bool operator==(const error_payload &other) const {
    return code == other.code && scope == other.scope &&
           offending_class == other.offending_class && detail == other.detail &&
           observed == other.observed && expected == other.expected;
  }
};

std::vector<std::uint8_t> encode_error_payload(const error_payload &value);
error_payload decode_error_payload(const std::vector<std::uint8_t> &payload);

} // namespace qshell::abi
