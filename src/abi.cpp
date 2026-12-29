#include "qshell/abi.hpp"

#include <algorithm>
#include <limits>
#include <string>

namespace qshell::abi {
namespace {

template <typename T>
void write_le(std::uint8_t *bytes, std::size_t position, T value) {
  for (std::size_t index = 0; index < sizeof(T); ++index) {
    bytes[position + index] = static_cast<std::uint8_t>(value >> (index * 8));
  }
}

template <typename T>
T read_le(const std::uint8_t *bytes, std::size_t position) {
  T value = 0;
  for (std::size_t index = 0; index < sizeof(T); ++index) {
    value |= static_cast<T>(bytes[position + index]) << (index * 8);
  }
  return value;
}

std::size_t valid_bytes(std::uint64_t keep) {
  if (keep == std::numeric_limits<std::uint64_t>::max()) {
    return 64;
  }
  std::size_t count = 0;
  while ((keep & 1u) != 0) {
    ++count;
    keep >>= 1u;
  }
  if (keep != 0) {
    throw codec_error("QShell ABI tkeep is not a contiguous low-lane mask");
  }
  return count;
}

std::uint64_t keep_mask(std::size_t count) {
  if (count == 64) {
    return std::numeric_limits<std::uint64_t>::max();
  }
  return (std::uint64_t{1} << count) - 1;
}

bool valid_class(record_class value) {
  switch (value) {
  case record_class::syndrome:
  case record_class::correction:
  case record_class::control:
  case record_class::error:
    return true;
  }
  return false;
}

void validate_flags(record_class type, std::uint16_t flags) {
  if ((flags & ~known_flags) != 0) {
    throw codec_error("QShell ABI record has reserved flag bits set");
  }
  const std::uint16_t allowed =
      type == record_class::control ? flag_control_response
      : (type == record_class::syndrome || type == record_class::correction)
          ? flag_end_of_round
          : 0;
  if ((flags & ~allowed) != 0) {
    throw codec_error("QShell ABI flags are invalid for the record class");
  }
}

void append_u16(std::vector<std::uint8_t> &out, std::uint16_t value) {
  out.push_back(static_cast<std::uint8_t>(value));
  out.push_back(static_cast<std::uint8_t>(value >> 8));
}

void append_u32(std::vector<std::uint8_t> &out, std::uint32_t value) {
  for (unsigned shift = 0; shift < 32; shift += 8) {
    out.push_back(static_cast<std::uint8_t>(value >> shift));
  }
}

void append_u64(std::vector<std::uint8_t> &out, std::uint64_t value) {
  for (unsigned shift = 0; shift < 64; shift += 8) {
    out.push_back(static_cast<std::uint8_t>(value >> shift));
  }
}

} // namespace

std::vector<axis_beat> encode_record(const record &value,
                                     std::size_t max_payload_bytes) {
  if (!valid_class(value.header.type)) {
    throw codec_error("QShell ABI record class is unknown");
  }
  validate_flags(value.header.type, value.header.flags);
  if (value.payload.size() > max_payload_bytes ||
      value.payload.size() > std::numeric_limits<std::uint32_t>::max()) {
    throw codec_error("QShell ABI payload exceeds the configured maximum");
  }

  axis_beat first;
  write_le<std::uint32_t>(first.data.data(), offset::magic, magic);
  first.data[offset::abi_version] = version;
  first.data[offset::record_class] =
      static_cast<std::uint8_t>(value.header.type);
  write_le<std::uint16_t>(first.data.data(), offset::flags, value.header.flags);
  write_le<std::uint16_t>(first.data.data(), offset::header_bytes,
                          header_bytes);
  write_le<std::uint16_t>(first.data.data(), offset::reserved, 0);
  write_le<std::uint32_t>(first.data.data(), offset::payload_bytes,
                          static_cast<std::uint32_t>(value.payload.size()));
  write_le<std::uint32_t>(first.data.data(), offset::context_id,
                          value.header.context_id);
  write_le<std::uint32_t>(first.data.data(), offset::round_id,
                          value.header.round_id);
  write_le<std::uint32_t>(first.data.data(), offset::schema_id,
                          value.header.schema_id);
  write_le<std::uint32_t>(first.data.data(), offset::source_endpoint_id,
                          value.header.source_endpoint_id);
  write_le<std::uint32_t>(first.data.data(), offset::destination_endpoint_id,
                          value.header.destination_endpoint_id);
  write_le<std::uint32_t>(first.data.data(), offset::route_capability_id,
                          value.header.route_capability_id);
  write_le<std::uint32_t>(first.data.data(), offset::route_version,
                          value.header.route_version);
  write_le<std::uint32_t>(first.data.data(), offset::record_sequence,
                          value.header.record_sequence);

  const std::size_t first_payload =
      std::min(value.payload.size(), beat_bytes - header_bytes);
  std::copy_n(value.payload.begin(), first_payload,
              first.data.begin() + header_bytes);
  first.keep = keep_mask(header_bytes + first_payload);
  first.last = first_payload == value.payload.size();

  std::vector<axis_beat> result{first};
  for (std::size_t position = first_payload; position < value.payload.size();) {
    axis_beat continuation;
    const std::size_t count =
        std::min(beat_bytes, value.payload.size() - position);
    std::copy_n(value.payload.begin() + static_cast<std::ptrdiff_t>(position),
                count, continuation.data.begin());
    position += count;
    continuation.keep = keep_mask(count);
    continuation.last = position == value.payload.size();
    result.push_back(continuation);
  }
  return result;
}

record decode_record(const std::vector<axis_beat> &beats,
                     std::size_t max_payload_bytes) {
  if (beats.empty()) {
    throw codec_error("QShell ABI record has no first beat");
  }
  const axis_beat &first = beats.front();
  const std::size_t first_valid = valid_bytes(first.keep);
  if (first_valid < header_bytes) {
    throw codec_error(
        "QShell ABI first beat does not contain the complete header");
  }
  if (read_le<std::uint32_t>(first.data.data(), offset::magic) != magic) {
    throw codec_error("QShell ABI magic mismatch");
  }
  if (first.data[offset::abi_version] != version) {
    throw codec_error("QShell ABI version mismatch");
  }
  const auto type = static_cast<record_class>(first.data[offset::record_class]);
  if (!valid_class(type)) {
    throw codec_error("QShell ABI record class is unknown");
  }
  const auto flags = read_le<std::uint16_t>(first.data.data(), offset::flags);
  validate_flags(type, flags);
  if (read_le<std::uint16_t>(first.data.data(), offset::header_bytes) !=
      header_bytes) {
    throw codec_error("QShell ABI header size mismatch");
  }
  if (read_le<std::uint16_t>(first.data.data(), offset::reserved) != 0) {
    throw codec_error("QShell ABI reserved header field is nonzero");
  }
  const std::size_t payload_bytes =
      read_le<std::uint32_t>(first.data.data(), offset::payload_bytes);
  if (payload_bytes > max_payload_bytes) {
    throw codec_error("QShell ABI payload exceeds the configured maximum");
  }

  const std::size_t expected_beats =
      1 +
      (payload_bytes <= beat_bytes - header_bytes
           ? 0
           : (payload_bytes - (beat_bytes - header_bytes) + beat_bytes - 1) /
                 beat_bytes);
  if (beats.size() != expected_beats) {
    throw codec_error(
        "QShell ABI continuation beat count does not match payload length");
  }

  record result;
  result.header = {
      type,
      flags,
      read_le<std::uint32_t>(first.data.data(), offset::context_id),
      read_le<std::uint32_t>(first.data.data(), offset::round_id),
      read_le<std::uint32_t>(first.data.data(), offset::schema_id),
      read_le<std::uint32_t>(first.data.data(), offset::source_endpoint_id),
      read_le<std::uint32_t>(first.data.data(),
                             offset::destination_endpoint_id),
      read_le<std::uint32_t>(first.data.data(), offset::route_capability_id),
      read_le<std::uint32_t>(first.data.data(), offset::route_version),
      read_le<std::uint32_t>(first.data.data(), offset::record_sequence),
  };
  result.payload.reserve(payload_bytes);

  std::size_t remaining = payload_bytes;
  const std::size_t expected_first_payload =
      std::min(remaining, beat_bytes - header_bytes);
  if (first_valid != header_bytes + expected_first_payload ||
      first.last != (remaining == expected_first_payload)) {
    throw codec_error(
        "QShell ABI first-beat keep/last disagrees with payload length");
  }
  result.payload.insert(result.payload.end(), first.data.begin() + header_bytes,
                        first.data.begin() +
                            static_cast<std::ptrdiff_t>(first_valid));
  remaining -= expected_first_payload;

  for (std::size_t index = 1; index < beats.size(); ++index) {
    const axis_beat &beat = beats[index];
    const std::size_t count = valid_bytes(beat.keep);
    const std::size_t expected = std::min(remaining, beat_bytes);
    if (count != expected || beat.last != (remaining == expected)) {
      throw codec_error(
          "QShell ABI continuation keep/last disagrees with payload length");
    }
    result.payload.insert(result.payload.end(), beat.data.begin(),
                          beat.data.begin() +
                              static_cast<std::ptrdiff_t>(count));
    remaining -= count;
  }
  if (remaining != 0 || result.payload.size() != payload_bytes) {
    throw codec_error("QShell ABI payload assembly failed");
  }
  return result;
}

std::vector<std::uint8_t>
encode_control_payload(const control_header &header,
                       const std::vector<std::uint8_t> &body) {
  if ((header.flags & ~control_known_flags) != 0 || body.size() > 0xffffu ||
      header.body_bytes != body.size()) {
    throw codec_error("QShell control header is inconsistent with its body");
  }
  std::vector<std::uint8_t> result;
  result.reserve(control_header_bytes + body.size());
  append_u16(result, static_cast<std::uint16_t>(header.opcode));
  append_u16(result, header.flags);
  append_u32(result, header.request_id);
  append_u16(result, header.body_version);
  append_u16(result, header.body_bytes);
  append_u32(result, 0);
  result.insert(result.end(), body.begin(), body.end());
  return result;
}

control_header decode_control_header(const std::vector<std::uint8_t> &payload) {
  if (payload.size() < control_header_bytes) {
    throw codec_error("QShell control payload is shorter than its header");
  }
  control_header result;
  result.opcode =
      static_cast<control_opcode>(read_le<std::uint16_t>(payload.data(), 0));
  result.flags = read_le<std::uint16_t>(payload.data(), 2);
  result.request_id = read_le<std::uint32_t>(payload.data(), 4);
  result.body_version = read_le<std::uint16_t>(payload.data(), 8);
  result.body_bytes = read_le<std::uint16_t>(payload.data(), 10);
  if ((result.flags & ~control_known_flags) != 0 ||
      read_le<std::uint32_t>(payload.data(), 12) != 0 ||
      payload.size() != control_header_bytes + result.body_bytes) {
    throw codec_error("QShell control payload has invalid flags, reserved "
                      "bits, or body length");
  }
  return result;
}

std::vector<std::uint8_t>
encode_install_route_body(const install_route_body &value) {
  std::vector<std::uint8_t> result;
  result.reserve(install_route_bytes);
  append_u32(result, value.capability_id);
  append_u32(result, value.context_id);
  append_u32(result, value.source_endpoint_id);
  append_u32(result, value.decoder_endpoint_id);
  append_u32(result, value.correction_endpoint_id);
  append_u32(result, value.syndrome_schema_id);
  append_u32(result, value.correction_schema_id);
  append_u32(result, value.initial_round_id);
  append_u32(result, value.initial_route_version);
  append_u32(result, value.output_window_rounds);
  append_u32(result, value.queue_limit_records);
  return result;
}

install_route_body
decode_install_route_body(const std::vector<std::uint8_t> &body) {
  if (body.size() != install_route_bytes) {
    throw codec_error("QShell install-route body has the wrong size");
  }
  return {
      read_le<std::uint32_t>(body.data(), install_route_offset::capability_id),
      read_le<std::uint32_t>(body.data(), install_route_offset::context_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::source_endpoint_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::decoder_endpoint_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::correction_endpoint_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::syndrome_schema_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::correction_schema_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::initial_round_id),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::initial_route_version),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::output_window_rounds),
      read_le<std::uint32_t>(body.data(),
                             install_route_offset::queue_limit_records),
  };
}

std::vector<std::uint8_t>
encode_stage_route_body(const stage_route_body &value) {
  std::vector<std::uint8_t> result;
  result.reserve(stage_route_bytes);
  append_u32(result, value.capability_id);
  append_u32(result, value.decoder_endpoint_id);
  return result;
}

stage_route_body
decode_stage_route_body(const std::vector<std::uint8_t> &body) {
  if (body.size() != stage_route_bytes) {
    throw codec_error("QShell stage-route body has the wrong size");
  }
  return {
      read_le<std::uint32_t>(body.data(), stage_route_offset::capability_id),
      read_le<std::uint32_t>(body.data(),
                             stage_route_offset::decoder_endpoint_id),
  };
}

std::vector<std::uint8_t>
encode_remove_route_body(const remove_route_body &value) {
  std::vector<std::uint8_t> result;
  result.reserve(remove_route_bytes);
  append_u32(result, value.capability_id);
  return result;
}

remove_route_body
decode_remove_route_body(const std::vector<std::uint8_t> &body) {
  if (body.size() != remove_route_bytes) {
    throw codec_error("QShell remove-route body has the wrong size");
  }
  return {
      read_le<std::uint32_t>(body.data(), remove_route_offset::capability_id)};
}

std::vector<std::uint8_t>
encode_set_service_state_body(const set_service_state_body &value) {
  std::vector<std::uint8_t> result;
  result.reserve(set_service_state_bytes);
  append_u32(result, value.endpoint_id);
  result.push_back(value.available ? 1 : 0);
  result.push_back(value.quarantined ? 1 : 0);
  append_u16(result, 0);
  return result;
}

set_service_state_body
decode_set_service_state_body(const std::vector<std::uint8_t> &body) {
  if (body.size() != set_service_state_bytes ||
      body[set_service_state_offset::available] > 1 ||
      body[set_service_state_offset::quarantined] > 1 ||
      read_le<std::uint16_t>(body.data(), set_service_state_offset::reserved) !=
          0) {
    throw codec_error("QShell set-service-state body is malformed");
  }
  return {
      read_le<std::uint32_t>(body.data(),
                             set_service_state_offset::endpoint_id),
      body[set_service_state_offset::available] != 0,
      body[set_service_state_offset::quarantined] != 0,
  };
}

std::vector<std::uint8_t> encode_service_scheduler_policy_body(
    const service_scheduler_policy_body &value) {
  std::vector<std::uint8_t> result;
  result.reserve(service_scheduler_policy_bytes);
  append_u32(result, value.endpoint_id);
  result.push_back(static_cast<std::uint8_t>(value.mode));
  result.insert(result.end(), 3, 0);
  append_u32(result, value.max_streams);
  append_u32(result, value.max_records_per_stream);
  append_u32(result, value.max_record_beats);
  append_u32(result, value.service_interval_cycles);
  return result;
}

service_scheduler_policy_body
decode_service_scheduler_policy_body(const std::vector<std::uint8_t> &body) {
  const auto mode = body.size() == service_scheduler_policy_bytes
                        ? body[service_scheduler_policy_offset::mode]
                        : 0xff;
  const auto max_streams =
      body.size() == service_scheduler_policy_bytes
          ? read_le<std::uint32_t>(body.data(),
                                   service_scheduler_policy_offset::max_streams)
          : 0;
  if (body.size() != service_scheduler_policy_bytes ||
      mode > static_cast<std::uint8_t>(scheduler_mode::bounded) ||
      body[service_scheduler_policy_offset::reserved] != 0 ||
      body[service_scheduler_policy_offset::reserved + 1] != 0 ||
      body[service_scheduler_policy_offset::reserved + 2] != 0 ||
      max_streams == 0 ||
      read_le<std::uint32_t>(
          body.data(),
          service_scheduler_policy_offset::max_records_per_stream) == 0 ||
      read_le<std::uint32_t>(
          body.data(), service_scheduler_policy_offset::max_record_beats) ==
          0 ||
      read_le<std::uint32_t>(
          body.data(),
          service_scheduler_policy_offset::service_interval_cycles) == 0 ||
      (mode == static_cast<std::uint8_t>(scheduler_mode::exclusive) &&
       max_streams != 1)) {
    throw codec_error("QShell service-scheduler policy body is malformed");
  }
  return {
      read_le<std::uint32_t>(body.data(),
                             service_scheduler_policy_offset::endpoint_id),
      static_cast<scheduler_mode>(mode),
      max_streams,
      read_le<std::uint32_t>(
          body.data(), service_scheduler_policy_offset::max_records_per_stream),
      read_le<std::uint32_t>(body.data(),
                             service_scheduler_policy_offset::max_record_beats),
      read_le<std::uint32_t>(
          body.data(),
          service_scheduler_policy_offset::service_interval_cycles),
  };
}

std::vector<std::uint8_t>
encode_route_health_threshold_body(const route_health_threshold_body &value) {
  if (value.capability_id == 0 ||
      (value.enabled && value.maximum_round_trip_cycles == 0) ||
      (!value.enabled && value.maximum_round_trip_cycles != 0)) {
    throw codec_error("QShell route-health threshold is invalid");
  }
  std::vector<std::uint8_t> result;
  result.reserve(route_health_threshold_bytes);
  append_u32(result, value.capability_id);
  result.push_back(value.enabled ? 1 : 0);
  result.insert(result.end(), 3, 0);
  append_u64(result, value.maximum_round_trip_cycles);
  return result;
}

route_health_threshold_body
decode_route_health_threshold_body(const std::vector<std::uint8_t> &body) {
  const auto enabled = body.size() == route_health_threshold_bytes
                           ? body[route_health_threshold_offset::enabled]
                           : 0xff;
  const auto maximum =
      body.size() == route_health_threshold_bytes
          ? read_le<std::uint64_t>(
                body.data(),
                route_health_threshold_offset::maximum_round_trip_cycles)
          : 0;
  if (body.size() != route_health_threshold_bytes || enabled > 1 ||
      body[route_health_threshold_offset::reserved] != 0 ||
      body[route_health_threshold_offset::reserved + 1] != 0 ||
      body[route_health_threshold_offset::reserved + 2] != 0 ||
      read_le<std::uint32_t>(
          body.data(), route_health_threshold_offset::capability_id) == 0 ||
      (enabled == 1 && maximum == 0) || (enabled == 0 && maximum != 0)) {
    throw codec_error("QShell route-health threshold body is malformed");
  }
  return {
      read_le<std::uint32_t>(body.data(),
                             route_health_threshold_offset::capability_id),
      enabled != 0,
      maximum,
  };
}

std::vector<std::uint8_t>
encode_pauli_frame_update_payload(const pauli_frame_update_payload &value) {
  if (value.frame_generation == 0 ||
      value.entries.size() > maximum_pauli_frame_update_entries ||
      value.residuals.size() > maximum_pauli_frame_residual_entries) {
    throw codec_error("QShell Pauli-frame update bounds are invalid");
  }
  std::vector<std::uint8_t> payload;
  payload.reserve(pauli_frame_update_prefix_bytes +
                  value.entries.size() * pauli_frame_update_entry_bytes +
                  value.residuals.size() * pauli_frame_residual_entry_bytes);
  append_u32(payload, value.frame_generation);
  append_u16(payload, static_cast<std::uint16_t>(value.entries.size()));
  append_u16(payload, static_cast<std::uint16_t>(value.residuals.size()));
  std::uint32_t previous_index = 0;
  bool first = true;
  for (const auto &entry : value.entries) {
    if ((entry.x_mask == 0 && entry.z_mask == 0) ||
        (!first && entry.word_index <= previous_index)) {
      throw codec_error("QShell Pauli-frame update entries are not canonical");
    }
    append_u32(payload, entry.word_index);
    append_u64(payload, entry.x_mask);
    append_u64(payload, entry.z_mask);
    previous_index = entry.word_index;
    first = false;
  }
  first = true;
  for (const auto &residual : value.residuals) {
    if (residual.mask == 0 ||
        residual.word_index >= maximum_pauli_frame_residual_word_index ||
        (!first && residual.word_index <= previous_index)) {
      throw codec_error("QShell residual syndrome entries are not canonical");
    }
    append_u32(payload, residual.word_index);
    append_u64(payload, residual.mask);
    previous_index = residual.word_index;
    first = false;
  }
  return payload;
}

std::size_t maximum_pauli_frame_update_record_beats(std::uint32_t frame_qubits,
                                                    bool residual_forwarding) {
  const std::size_t frame_words =
      (static_cast<std::size_t>(frame_qubits) + 63) / 64;
  const std::size_t entries =
      std::min(frame_words, maximum_pauli_frame_update_entries);
  const std::size_t residuals =
      residual_forwarding ? maximum_pauli_frame_residual_entries : 0;
  const std::size_t bytes = header_bytes + pauli_frame_update_prefix_bytes +
                            entries * pauli_frame_update_entry_bytes +
                            residuals * pauli_frame_residual_entry_bytes;
  return (bytes + beat_bytes - 1) / beat_bytes;
}

std::size_t correction_receive_beats(std::size_t windows_in_flight,
                                     std::uint32_t frame_qubits,
                                     bool residual_forwarding) {
  return windows_in_flight * maximum_pauli_frame_update_record_beats(
                                 frame_qubits, residual_forwarding);
}

pauli_frame_update_payload
decode_pauli_frame_update_payload(const std::vector<std::uint8_t> &payload) {
  if (payload.size() < pauli_frame_update_prefix_bytes) {
    throw codec_error("QShell Pauli-frame update prefix is truncated");
  }
  const auto generation = read_le<std::uint32_t>(
      payload.data(), pauli_frame_update_prefix_offset::frame_generation);
  const auto count = read_le<std::uint16_t>(
      payload.data(), pauli_frame_update_prefix_offset::entry_count);
  const auto residual_count = read_le<std::uint16_t>(
      payload.data(), pauli_frame_update_prefix_offset::residual_count);
  if (generation == 0 || count > maximum_pauli_frame_update_entries ||
      residual_count > maximum_pauli_frame_residual_entries ||
      payload.size() !=
          pauli_frame_update_prefix_bytes +
              static_cast<std::size_t>(count) * pauli_frame_update_entry_bytes +
              static_cast<std::size_t>(residual_count) *
                  pauli_frame_residual_entry_bytes) {
    throw codec_error("QShell Pauli-frame update prefix is invalid");
  }
  pauli_frame_update_payload result;
  result.frame_generation = generation;
  result.entries.reserve(count);
  std::uint32_t previous_index = 0;
  for (std::size_t index = 0; index < count; ++index) {
    const auto offset = pauli_frame_update_prefix_bytes +
                        index * pauli_frame_update_entry_bytes;
    pauli_frame_update_entry entry{
        read_le<std::uint32_t>(payload.data(),
                               offset +
                                   pauli_frame_update_entry_offset::word_index),
        read_le<std::uint64_t>(
            payload.data(), offset + pauli_frame_update_entry_offset::x_mask),
        read_le<std::uint64_t>(
            payload.data(), offset + pauli_frame_update_entry_offset::z_mask),
    };
    if ((entry.x_mask == 0 && entry.z_mask == 0) ||
        (index != 0 && entry.word_index <= previous_index)) {
      throw codec_error("QShell Pauli-frame update entries are not canonical");
    }
    previous_index = entry.word_index;
    result.entries.push_back(entry);
  }
  const auto residual_base =
      pauli_frame_update_prefix_bytes +
      static_cast<std::size_t>(count) * pauli_frame_update_entry_bytes;
  result.residuals.reserve(residual_count);
  for (std::size_t index = 0; index < residual_count; ++index) {
    const auto offset =
        residual_base + index * pauli_frame_residual_entry_bytes;
    pauli_frame_residual_entry residual{
        read_le<std::uint32_t>(
            payload.data(),
            offset + pauli_frame_residual_entry_offset::word_index),
        read_le<std::uint64_t>(
            payload.data(), offset + pauli_frame_residual_entry_offset::mask),
    };
    if (residual.mask == 0 ||
        residual.word_index >= maximum_pauli_frame_residual_word_index ||
        (index != 0 && residual.word_index <= previous_index)) {
      throw codec_error("QShell residual syndrome entries are not canonical");
    }
    previous_index = residual.word_index;
    result.residuals.push_back(residual);
  }
  return result;
}

std::vector<std::uint8_t> encode_error_payload(const error_payload &value) {
  std::vector<std::uint8_t> result;
  result.reserve(error_payload_bytes);
  append_u16(result, static_cast<std::uint16_t>(value.code));
  result.push_back(static_cast<std::uint8_t>(value.scope));
  result.push_back(static_cast<std::uint8_t>(value.offending_class));
  append_u32(result, value.detail);
  append_u64(result, value.observed);
  append_u64(result, value.expected);
  return result;
}

error_payload decode_error_payload(const std::vector<std::uint8_t> &payload) {
  if (payload.size() != error_payload_bytes) {
    throw codec_error("QShell error payload has the wrong size");
  }
  return {
      static_cast<error_code>(read_le<std::uint16_t>(payload.data(), 0)),
      static_cast<error_scope>(payload[2]),
      static_cast<record_class>(payload[3]),
      read_le<std::uint32_t>(payload.data(), 4),
      read_le<std::uint64_t>(payload.data(), 8),
      read_le<std::uint64_t>(payload.data(), 16),
  };
}

} // namespace qshell::abi
