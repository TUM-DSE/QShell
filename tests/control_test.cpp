#include "qshell/control.hpp"

#include <algorithm>
#include <array>
#include <cassert>
#include <cstdint>
#include <iostream>
#include <optional>

namespace {

void require(bool condition, const char *message) {
  if (!condition) {
    throw std::runtime_error(message);
  }
}

void append_u16(std::vector<std::uint8_t> &bytes, std::uint16_t value) {
  for (std::size_t i = 0; i < 2; ++i) {
    bytes.push_back(static_cast<std::uint8_t>(value >> (i * 8)));
  }
}

void append_u32(std::vector<std::uint8_t> &bytes, std::uint32_t value) {
  for (std::size_t i = 0; i < 4; ++i) {
    bytes.push_back(static_cast<std::uint8_t>(value >> (i * 8)));
  }
}

void append_u64(std::vector<std::uint8_t> &bytes, std::uint64_t value) {
  for (std::size_t i = 0; i < 8; ++i) {
    bytes.push_back(static_cast<std::uint8_t>(value >> (i * 8)));
  }
}

std::uint16_t read_u16(const std::vector<std::uint8_t> &bytes,
                       std::size_t offset) {
  return static_cast<std::uint16_t>(bytes.at(offset)) |
         (static_cast<std::uint16_t>(bytes.at(offset + 1)) << 8);
}

std::uint32_t read_u32(const std::vector<std::uint8_t> &bytes,
                       std::size_t offset) {
  std::uint32_t value = 0;
  for (std::size_t i = 0; i < 4; ++i) {
    value |= static_cast<std::uint32_t>(bytes.at(offset + i)) << (i * 8);
  }
  return value;
}

class mock_control_io final : public qshell::control_io {
public:
  bool good_identity = true;
  bool packed_host_return = false;
  bool force_busy = false;
  bool stall_response = false;
  bool malformed_latency_reserved = false;
  bool mismatch_latency_key = false;
  bool malformed_service_binding = false;
  bool mismatch_service_binding = false;
  bool malformed_slot_trace_status = false;
  bool malformed_slot_trace_record = false;
  bool change_slot_trace_epoch_after_record = false;
  bool change_slot_trace_count_after_record = false;
  bool change_slot_trace_flags_after_record = false;
  bool slot_trace_invalid = false;
  bool slot_trace_overflow = false;
  bool shell_identity_registers = false;
  std::array<std::uint64_t, 4> shell_identity{};

  void transact(std::vector<qshell::control_transfer> &transfers) override {
    for (auto &transfer : transfers) {
      if (transfer.kind == qshell::control_transfer_kind::read) {
        transfer.value = read(transfer.offset);
      } else {
        write(transfer.offset, transfer.value);
      }
    }
  }

private:
  std::array<std::uint8_t, qshell::control_command_bytes> command_{};
  std::array<std::uint8_t, qshell::control_response_bytes> response_{};
  std::optional<qshell::abi::install_route_body> route_;
  bool route_enabled_ = false;
  std::optional<qshell::abi::set_service_state_body> service_state_;
  std::optional<qshell::abi::service_scheduler_policy_body> scheduler_policy_;
  std::optional<qshell::abi::route_health_threshold_body> health_threshold_;
  std::optional<std::uint32_t> pending_endpoint_;
  std::uint32_t pending_generation_ = 0;
  std::uint32_t slot_trace_record_reads_ = 0;
  qshell::abi::route_change_reason pending_reason_ =
      qshell::abi::route_change_reason::none;
  std::optional<std::uint32_t> fallback_endpoint_;
  std::uint32_t fallback_generation_ = 0;
  qshell::abi::route_change_reason last_commit_reason_ =
      qshell::abi::route_change_reason::none;
  std::uint32_t last_commit_version_ = 0;
  std::uint32_t last_commit_endpoint_ = 0;
  bool health_event_valid_ = false;
  bool frame_context_valid_ = false;
  std::uint32_t frame_context_id_ = 0;
  std::uint16_t frame_qubit_count_ = 0;
  std::uint32_t frame_generation_ = 0;
  bool quiesced_ = false;
  std::uint32_t reset_generation_ = 0;
  std::uint32_t snapshot_generation_ = 0;
  std::uint32_t datapath_snapshot_generation_ = 0;
  std::uint64_t shell_cycles_ = 123;
  std::uint64_t ingress_accepted_ = 11;
  std::uint64_t ingress_rejected_ = 3;
  std::uint64_t corrections_accepted_ = 7;
  std::uint64_t corrections_rejected_ = 2;
  std::uint32_t route_occupancy_ = 2;
  std::uint32_t route_high_water_occupancy_ = 3;
  std::uint64_t route_enqueued_records_ = 9;
  std::uint64_t route_dequeued_records_ = 7;
  std::uint64_t route_overflow_attempts_ = 4;
  std::uint64_t route_backpressure_cycles_ = 12;
  std::uint32_t snapshot_route_capability_id_ = 0;
  std::uint32_t snapshot_route_occupancy_ = 0;
  std::uint32_t snapshot_route_high_water_occupancy_ = 0;
  std::uint64_t snapshot_route_enqueued_records_ = 0;
  std::uint64_t snapshot_route_dequeued_records_ = 0;
  std::uint64_t snapshot_route_overflow_attempts_ = 0;
  std::uint64_t snapshot_route_backpressure_cycles_ = 0;
  bool snapshot_health_event_valid_ = false;
  std::uint32_t snapshot_health_event_route_version_ = 0;
  std::uint32_t snapshot_health_event_service_generation_ = 0;
  std::uint64_t snapshot_health_event_observed_cycles_ = 0;
  std::uint64_t snapshot_health_event_threshold_cycles_ = 0;
  std::uint64_t snapshot_health_event_cycle_ = 0;
  std::uint32_t service_generation_ = 1;
  std::uint8_t service_lifecycle_ = 3;
  std::uint64_t service_request_records_ = 9;
  std::uint64_t service_output_beats_ = 17;
  std::uint64_t service_backpressure_cycles_ = 6;
  std::uint64_t service_invalidated_records_ = 2;
  std::uint64_t service_lifecycle_changes_ = 4;
  std::uint64_t service_generation_changes_ = 2;
  std::uint64_t service_healthy_entries_ = 1;
  std::uint64_t service_fault_entries_ = 1;
  std::uint32_t snapshot_service_endpoint_id_ = 0;
  std::uint32_t snapshot_service_generation_ = 0;
  std::uint8_t snapshot_service_lifecycle_ = 0;
  std::uint64_t snapshot_service_request_records_ = 0;
  std::uint64_t snapshot_service_output_beats_ = 0;
  std::uint64_t snapshot_service_backpressure_cycles_ = 0;
  std::uint64_t snapshot_service_invalidated_records_ = 0;
  std::uint64_t snapshot_service_lifecycle_changes_ = 0;
  std::uint64_t snapshot_service_generation_changes_ = 0;
  std::uint64_t snapshot_service_healthy_entries_ = 0;
  std::uint64_t snapshot_service_fault_entries_ = 0;
  std::uint64_t accepted_ = 0;
  std::uint64_t rejected_ = 0;
  std::uint64_t readbacks_ = 0;
  std::uint16_t response_result_ = 0;
  std::uint16_t response_bytes_ = 0;
  std::uint32_t response_request_id_ = 0;
  std::uint8_t state_ = 0;

  template <typename ByteArray>
  static std::uint64_t load_word(const ByteArray &bytes, std::size_t offset) {
    std::uint64_t value = 0;
    for (std::size_t i = 0; i < 8; ++i) {
      value |= static_cast<std::uint64_t>(bytes.at(offset + i)) << (i * 8);
    }
    return value;
  }

  template <typename ByteArray>
  static void store_word(ByteArray &bytes, std::size_t offset,
                         std::uint64_t value) {
    for (std::size_t i = 0; i < 8; ++i) {
      bytes.at(offset + i) = static_cast<std::uint8_t>(value >> (i * 8));
    }
  }

  std::uint64_t read(std::uint32_t offset) const {
    if (offset == qshell::control_register::magic) {
      return good_identity ? qshell::control_magic : 0;
    }
    if (offset == qshell::control_register::version) {
      return (1ull << 56) | (1ull << 48) |
             (packed_host_return ? qshell::control_feature_packed_host_return
                                 : 0) |
             (shell_identity_registers ? qshell::control_feature_shell_identity
                                       : 0) |
             (qshell::control_response_bytes << 32) |
             (qshell::control_command_bytes << 16) |
             qshell::control_abi_version;
    }
    if (offset == qshell::control_register::status) {
      const auto reported_state = force_busy ? 1u : state_;
      return reported_state | (reported_state == 2 ? (1ull << 2) : 0) |
             (quiesced_ ? (1ull << 3) : 0) | (route_ ? (1ull << 5) : 0) |
             (service_state_ ? (1ull << 6) : 0) |
             (static_cast<std::uint64_t>(reset_generation_) << 32);
    }
    if (shell_identity_registers &&
        offset >= qshell::control_register::shell_identity &&
        offset < qshell::control_register::shell_identity + 32 &&
        offset % 8 == 0) {
      return shell_identity.at(
          (offset - qshell::control_register::shell_identity) / 8);
    }
    if (offset == qshell::control_register::response_info) {
      return (static_cast<std::uint64_t>(response_request_id_) << 32) |
             (static_cast<std::uint64_t>(response_bytes_) << 16) |
             response_result_;
    }
    if (offset >= qshell::control_register::response_base &&
        offset < qshell::control_register::response_base +
                     qshell::control_response_bytes) {
      return load_word(response_,
                       offset - qshell::control_register::response_base);
    }
    throw std::runtime_error("mock read from unmapped register");
  }

  void write(std::uint32_t offset, std::uint64_t value) {
    if (offset >= qshell::control_register::command_base &&
        offset < qshell::control_register::command_base +
                     qshell::control_command_bytes) {
      if (state_ != 0) {
        throw std::runtime_error("mock staging while busy");
      }
      store_word(command_, offset - qshell::control_register::command_base,
                 value);
      return;
    }
    if (offset == qshell::control_register::doorbell) {
      if (stall_response) {
        state_ = 1;
      } else {
        execute(static_cast<std::size_t>(value & 0xffffu));
      }
      return;
    }
    if (offset == qshell::control_register::acknowledge) {
      if (state_ != 2 ||
          static_cast<std::uint32_t>(value) != response_request_id_) {
        throw std::runtime_error("mock acknowledgement mismatch");
      }
      state_ = 0;
      response_.fill(0);
      return;
    }
    throw std::runtime_error("mock write to unmapped register");
  }

  void respond(qshell::abi::control_opcode opcode, std::uint32_t request_id,
               qshell::control_result result,
               const std::vector<std::uint8_t> &body) {
    qshell::abi::control_header header;
    header.opcode = opcode;
    header.flags = qshell::abi::control_flag_response;
    header.request_id = request_id;
    header.body_version = 1;
    header.body_bytes = static_cast<std::uint16_t>(body.size());
    const auto payload = qshell::abi::encode_control_payload(header, body);
    response_.fill(0);
    std::copy(payload.begin(), payload.end(), response_.begin());
    response_result_ = static_cast<std::uint16_t>(result);
    response_bytes_ = static_cast<std::uint16_t>(payload.size());
    response_request_id_ = request_id;
    state_ = 2;
    if (result == qshell::control_result::success) {
      ++accepted_;
    } else {
      ++rejected_;
    }
  }

  void execute(std::size_t command_bytes) {
    std::vector<std::uint8_t> payload(command_.begin(),
                                      command_.begin() + command_bytes);
    const auto header = qshell::abi::decode_control_header(payload);
    std::vector<std::uint8_t> body(
        payload.begin() + qshell::abi::control_header_bytes, payload.end());
    using opcode = qshell::abi::control_opcode;
    switch (header.opcode) {
    case opcode::install_route: {
      if (route_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        route_ = qshell::abi::decode_install_route_body(body);
        route_enabled_ = true;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_install_route_body(*route_));
      }
      break;
    }
    case opcode::stage_route: {
      const auto staged = qshell::abi::decode_stage_route_body(body);
      if (!route_ || route_->capability_id != staged.capability_id) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        pending_endpoint_ = staged.decoder_endpoint_id;
        pending_generation_ = service_generation_;
        pending_reason_ = qshell::abi::route_change_reason::planned_rebind;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_stage_route_body(staged));
      }
      break;
    }
    case opcode::read_route: {
      const auto key = read_u32(body, 0);
      if (!route_ || route_->capability_id != key) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        ++readbacks_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_install_route_body(*route_));
      }
      break;
    }
    case opcode::remove_route: {
      const auto key =
          qshell::abi::decode_remove_route_body(body).capability_id;
      if (!route_ || route_->capability_id != key) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        route_enabled_ = false;
        pending_endpoint_.reset();
        fallback_endpoint_.reset();
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::fence_route: {
      const auto key = read_u32(body, 0);
      if (!route_ || route_->capability_id != key) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (route_enabled_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        route_.reset();
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::install_route_fallback: {
      const auto capability = read_u32(body, 0);
      const auto endpoint = read_u32(body, 4);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        fallback_endpoint_ = endpoint;
        fallback_generation_ = service_generation_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::remove_route_fallback: {
      const auto capability = read_u32(body, 0);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        fallback_endpoint_.reset();
        fallback_generation_ = 0;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::trigger_route_fallback: {
      const auto capability = read_u32(body, 0);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (!fallback_endpoint_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        route_->decoder_endpoint_id = *fallback_endpoint_;
        ++route_->initial_route_version;
        last_commit_reason_ =
            qshell::abi::route_change_reason::explicit_fallback;
        last_commit_version_ = route_->initial_route_version;
        last_commit_endpoint_ = route_->decoder_endpoint_id;
        fallback_endpoint_.reset();
        fallback_generation_ = 0;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::cancel_route_change: {
      const auto capability = read_u32(body, 0);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        pending_endpoint_.reset();
        pending_generation_ = 0;
        pending_reason_ = qshell::abi::route_change_reason::none;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::read_route_binding: {
      const auto capability = read_u32(body, 0);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, capability);
        append_u32(result, route_->decoder_endpoint_id);
        append_u32(result, route_->initial_route_version);
        append_u32(result, service_generation_);
        result.push_back(pending_endpoint_ ? 1 : 0);
        result.push_back(static_cast<std::uint8_t>(pending_reason_));
        append_u16(result, 0);
        append_u32(result, pending_endpoint_.value_or(0));
        append_u32(result, pending_generation_);
        result.push_back(fallback_endpoint_ ? 1 : 0);
        result.push_back(static_cast<std::uint8_t>(last_commit_reason_));
        append_u16(result, 0);
        append_u32(result, fallback_endpoint_.value_or(0));
        append_u32(result, fallback_generation_);
        append_u32(result, last_commit_version_);
        append_u32(result, last_commit_endpoint_);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::set_service_state: {
      const auto requested = qshell::abi::decode_set_service_state_body(body);
      if (service_state_ &&
          service_state_->endpoint_id != requested.endpoint_id) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        service_state_ = requested;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_set_service_state_body(*service_state_));
      }
      break;
    }
    case opcode::read_service_state: {
      const auto endpoint = read_u32(body, 0);
      if (!service_state_ || service_state_->endpoint_id != endpoint) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        ++readbacks_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_set_service_state_body(*service_state_));
      }
      break;
    }
    case opcode::configure_service_scheduler: {
      const auto requested =
          qshell::abi::decode_service_scheduler_policy_body(body);
      if (!service_state_ ||
          service_state_->endpoint_id != requested.endpoint_id) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        scheduler_policy_ = requested;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_service_scheduler_policy_body(
                    *scheduler_policy_));
      }
      break;
    }
    case opcode::read_service_scheduler: {
      const auto endpoint = read_u32(body, 0);
      if (!scheduler_policy_ || scheduler_policy_->endpoint_id != endpoint) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        ++readbacks_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_service_scheduler_policy_body(
                    *scheduler_policy_));
      }
      break;
    }
    case opcode::read_service_binding: {
      const auto endpoint = read_u32(body, 0);
      if (!service_state_ || service_state_->endpoint_id != endpoint) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, mismatch_service_binding ? endpoint + 1 : endpoint);
        append_u32(result, service_generation_);
        append_u16(result, 0);
        result.push_back(service_lifecycle_);
        result.push_back(service_state_->available ? 1 : 0);
        result.push_back(service_state_->quarantined ? 1 : 0);
        result.push_back(scheduler_policy_.has_value() ? 1 : 0);
        result.push_back(0);
        result.push_back(malformed_service_binding ? 1 : 0);
        ++readbacks_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::configure_route_health_threshold: {
      const auto requested =
          qshell::abi::decode_route_health_threshold_body(body);
      if (!route_ || route_->capability_id != requested.capability_id) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        health_threshold_ = requested;
        health_event_valid_ = requested.enabled;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_route_health_threshold_body(
                    *health_threshold_));
      }
      break;
    }
    case opcode::read_route_health_threshold: {
      const auto capability = read_u32(body, 0);
      if (!health_threshold_ ||
          health_threshold_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        ++readbacks_;
        respond(header.opcode, header.request_id,
                qshell::control_result::success,
                qshell::abi::encode_route_health_threshold_body(
                    *health_threshold_));
      }
      break;
    }
    case opcode::clear_route_health_event: {
      const auto capability = read_u32(body, 0);
      if (!route_ || route_->capability_id != capability) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        health_event_valid_ = false;
        respond(header.opcode, header.request_id,
                qshell::control_result::success, body);
      }
      break;
    }
    case opcode::snapshot_counters: {
      ++snapshot_generation_;
      ++readbacks_;
      std::vector<std::uint8_t> result;
      append_u32(result, snapshot_generation_);
      append_u32(result, reset_generation_);
      append_u64(result, accepted_ + 1);
      append_u64(result, rejected_);
      append_u64(result, readbacks_);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::snapshot_datapath: {
      ++datapath_snapshot_generation_;
      ++readbacks_;
      snapshot_route_capability_id_ = route_ ? route_->capability_id : 0;
      snapshot_route_occupancy_ = route_occupancy_;
      snapshot_route_high_water_occupancy_ = route_high_water_occupancy_;
      snapshot_route_enqueued_records_ = route_enqueued_records_;
      snapshot_route_dequeued_records_ = route_dequeued_records_;
      snapshot_route_overflow_attempts_ = route_overflow_attempts_;
      snapshot_route_backpressure_cycles_ = route_backpressure_cycles_;
      snapshot_health_event_valid_ = health_event_valid_;
      snapshot_health_event_route_version_ = health_event_valid_ ? 7 : 0;
      snapshot_health_event_service_generation_ = health_event_valid_ ? 1 : 0;
      snapshot_health_event_observed_cycles_ =
          health_event_valid_ ? health_threshold_->maximum_round_trip_cycles + 1
                              : 0;
      snapshot_health_event_threshold_cycles_ =
          health_event_valid_ ? health_threshold_->maximum_round_trip_cycles
                              : 0;
      snapshot_health_event_cycle_ = health_event_valid_ ? 100 : 0;
      snapshot_service_endpoint_id_ =
          service_state_ ? service_state_->endpoint_id : 0;
      snapshot_service_generation_ = service_generation_;
      snapshot_service_lifecycle_ = service_lifecycle_;
      snapshot_service_request_records_ = service_request_records_;
      snapshot_service_output_beats_ = service_output_beats_;
      snapshot_service_backpressure_cycles_ = service_backpressure_cycles_;
      snapshot_service_invalidated_records_ = service_invalidated_records_;
      snapshot_service_lifecycle_changes_ = service_lifecycle_changes_;
      snapshot_service_generation_changes_ = service_generation_changes_;
      snapshot_service_healthy_entries_ = service_healthy_entries_;
      snapshot_service_fault_entries_ = service_fault_entries_;
      std::vector<std::uint8_t> result;
      append_u32(result, datapath_snapshot_generation_);
      append_u32(result, reset_generation_);
      append_u64(result, shell_cycles_);
      append_u64(result, ingress_accepted_);
      append_u64(result, ingress_rejected_);
      append_u64(result, corrections_accepted_);
      append_u64(result, corrections_rejected_);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::read_datapath_route: {
      const auto generation =
          read_u32(body, qshell::abi::datapath_route_snapshot_request_offset::
                             snapshot_generation);
      const auto route_slot = read_u32(
          body,
          qshell::abi::datapath_route_snapshot_request_offset::route_slot);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else if (route_slot >= 4) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        ++readbacks_;
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u32(result, route_slot == 0 ? snapshot_route_capability_id_ : 0);
        append_u32(result, route_slot == 0 ? snapshot_route_occupancy_ : 0);
        append_u32(result,
                   route_slot == 0 ? snapshot_route_high_water_occupancy_ : 0);
        append_u64(result,
                   route_slot == 0 ? snapshot_route_enqueued_records_ : 0);
        append_u64(result,
                   route_slot == 0 ? snapshot_route_dequeued_records_ : 0);
        append_u64(result,
                   route_slot == 0 ? snapshot_route_overflow_attempts_ : 0);
        append_u64(result,
                   route_slot == 0 ? snapshot_route_backpressure_cycles_ : 0);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_datapath_service:
    case opcode::read_datapath_service_health: {
      const auto generation =
          read_u32(body, qshell::abi::datapath_service_snapshot_request_offset::
                             snapshot_generation);
      const auto service_slot = read_u32(
          body,
          qshell::abi::datapath_service_snapshot_request_offset::service_slot);
      const auto endpoint = read_u32(
          body,
          qshell::abi::datapath_service_snapshot_request_offset::endpoint_id);
      const auto service_generation =
          read_u32(body, qshell::abi::datapath_service_snapshot_request_offset::
                             service_generation);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else if (service_slot != 0) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (endpoint != snapshot_service_endpoint_id_ ||
                 service_generation != snapshot_service_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        ++readbacks_;
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u16(result, 0);
        result.push_back(snapshot_service_lifecycle_);
        result.push_back(0);
        append_u32(result, snapshot_service_endpoint_id_);
        append_u32(result, snapshot_service_generation_);
        if (header.opcode == opcode::read_datapath_service) {
          append_u64(result, snapshot_service_request_records_);
          append_u64(result, snapshot_service_output_beats_);
          append_u64(result, snapshot_service_backpressure_cycles_);
          append_u64(result, snapshot_service_invalidated_records_);
        } else {
          append_u64(result, snapshot_service_lifecycle_changes_);
          append_u64(result, snapshot_service_generation_changes_);
          append_u64(result, snapshot_service_healthy_entries_);
          append_u64(result, snapshot_service_fault_entries_);
        }
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_datapath_route_latency: {
      const auto generation = read_u32(
          body, qshell::abi::datapath_route_latency_snapshot_request_offset::
                    snapshot_generation);
      const auto route_slot = read_u32(
          body, qshell::abi::datapath_route_latency_snapshot_request_offset::
                    route_slot);
      const auto capability = read_u32(
          body, qshell::abi::datapath_route_latency_snapshot_request_offset::
                    route_capability_id);
      const auto metric = body
          [qshell::abi::datapath_route_latency_snapshot_request_offset::metric];
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else if (route_slot != 0) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (capability != snapshot_route_capability_id_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u16(result, 0);
        result.push_back(metric);
        result.push_back(malformed_latency_reserved ? 1 : 0);
        append_u32(result, mismatch_latency_key ? capability + 1 : capability);
        append_u32(result, 0);
        if (metric ==
            static_cast<std::uint8_t>(qshell::abi::latency_metric::dispatch)) {
          append_u64(result, 3);
          append_u64(result, 1);
          append_u64(result, 4);
          append_u64(result, 8);
        } else if (metric == static_cast<std::uint8_t>(
                                 qshell::abi::latency_metric::queue)) {
          append_u64(result, 2);
          append_u64(result, 0);
          append_u64(result, 5);
          append_u64(result, 5);
        } else {
          append_u64(result, 1);
          append_u64(result, 2);
          append_u64(result, 2);
          append_u64(result, 2);
        }
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_datapath_service_latency: {
      const auto generation =
          read_u32(body, qshell::abi::datapath_service_snapshot_request_offset::
                             snapshot_generation);
      const auto service_slot = read_u32(
          body,
          qshell::abi::datapath_service_snapshot_request_offset::service_slot);
      const auto endpoint = read_u32(
          body,
          qshell::abi::datapath_service_snapshot_request_offset::endpoint_id);
      const auto service_generation =
          read_u32(body, qshell::abi::datapath_service_snapshot_request_offset::
                             service_generation);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else if (service_slot != 0) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (endpoint != snapshot_service_endpoint_id_ ||
                 service_generation != snapshot_service_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u16(result, 0);
        result.push_back(snapshot_service_lifecycle_);
        result.push_back(0);
        append_u32(result, endpoint);
        append_u32(result, service_generation);
        append_u64(result, 1);
        append_u64(result, 19);
        append_u64(result, 19);
        append_u64(result, 19);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_route_health_event: {
      const auto generation = read_u32(
          body,
          qshell::abi::route_health_event_request_offset::snapshot_generation);
      const auto route_slot = read_u32(
          body, qshell::abi::route_health_event_request_offset::route_slot);
      const auto capability = read_u32(
          body,
          qshell::abi::route_health_event_request_offset::route_capability_id);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else if (route_slot != 0) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else if (capability != snapshot_route_capability_id_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u32(result, capability);
        result.push_back(snapshot_health_event_valid_ ? 1 : 0);
        result.insert(result.end(), 3, 0);
        append_u32(result, snapshot_health_event_route_version_);
        append_u32(result, snapshot_health_event_service_generation_);
        append_u16(result, 0);
        append_u16(result, 0);
        append_u64(result, snapshot_health_event_observed_cycles_);
        append_u64(result, snapshot_health_event_threshold_cycles_);
        append_u64(result, snapshot_health_event_cycle_);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_datapath_rejection_reason: {
      const auto generation =
          read_u32(body, qshell::abi::datapath_rejection_reason_request_offset::
                             snapshot_generation);
      const auto path =
          body[qshell::abi::datapath_rejection_reason_request_offset::path];
      const auto code = read_u16(
          body,
          qshell::abi::datapath_rejection_reason_request_offset::error_code);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        result.push_back(path);
        result.push_back(0);
        append_u16(result, code);
        std::uint64_t count = 0;
        if (path == static_cast<std::uint8_t>(
                        qshell::abi::telemetry_path::ingress) &&
            code == static_cast<std::uint16_t>(
                        qshell::abi::error_code::sequence_mismatch))
          count = 2;
        if (path == static_cast<std::uint8_t>(
                        qshell::abi::telemetry_path::correction) &&
            code == static_cast<std::uint16_t>(
                        qshell::abi::error_code::stale_correction))
          count = 3;
        append_u64(result, count);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_datapath_control_events: {
      const auto generation =
          read_u32(body, qshell::abi::datapath_control_event_request_offset::
                             snapshot_generation);
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        append_u32(result, reset_generation_);
        append_u64(result, 2);
        append_u64(result, 1);
        append_u64(result, 0);
        append_u64(result, 0);
        append_u64(result, 4);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::clear_slot_trace:
    case opcode::arm_slot_trace:
    case opcode::freeze_slot_trace: {
      respond(header.opcode, header.request_id, qshell::control_result::success,
              {});
      break;
    }
    case opcode::read_slot_trace_status: {
      std::vector<std::uint8_t> result;
      append_u32(result, change_slot_trace_epoch_after_record &&
                                 slot_trace_record_reads_ != 0
                             ? 10
                             : 9);
      append_u32(result, 16);
      append_u32(result, change_slot_trace_count_after_record &&
                                 slot_trace_record_reads_ != 0
                             ? 3
                             : 2);
      append_u32(result, malformed_slot_trace_status
                             ? 16
                             : 2 | (slot_trace_overflow ? 4 : 0) |
                                   ((slot_trace_invalid ||
                                     (change_slot_trace_flags_after_record &&
                                      slot_trace_record_reads_ != 0))
                                        ? 8
                                        : 0));
      append_u64(result, 0);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::read_slot_trace_record: {
      if (body.size() != qshell::abi::slot_trace_record_request_bytes ||
          read_u32(
              body,
              qshell::abi::slot_trace_record_request_offset::expected_epoch) !=
              9)
        throw std::runtime_error("slot-trace read omitted expected epoch");
      ++slot_trace_record_reads_;
      const auto part =
          read_u32(body, qshell::abi::slot_trace_record_request_offset::part);
      std::vector<std::uint8_t> result;
      if (part == 0) {
        append_u32(result, 1);
        append_u32(result, 102);
        append_u32(result, 22);
        append_u32(result, 33);
        append_u32(result, 0x2222);
        append_u32(result, 0xabc);
        append_u32(result, 7);
        append_u32(result, 2);
        append_u64(result, malformed_slot_trace_record ? 51 : 41);
        append_u64(result, 50);
      } else {
        append_u32(result, 17);
      }
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::read_datapath_route_change_reason: {
      const auto generation = read_u32(
          body, qshell::abi::datapath_route_change_reason_request_offset::
                    snapshot_generation);
      const auto reason = body
          [qshell::abi::datapath_route_change_reason_request_offset::reason];
      if (generation == 0 || generation != datapath_snapshot_generation_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::conflict, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, generation);
        result.push_back(reason);
        result.insert(result.end(), 3, 0);
        append_u64(
            result,
            reason == static_cast<std::uint8_t>(
                          qshell::abi::route_change_reason::explicit_fallback)
                ? 1
                : 0);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::initialize_frame_context: {
      frame_context_id_ = read_u32(body, 0);
      frame_qubit_count_ = read_u16(body, 4);
      frame_generation_ = frame_generation_ + 1;
      frame_context_valid_ = true;
      std::vector<std::uint8_t> result;
      append_u32(result, frame_context_id_);
      append_u16(result, frame_qubit_count_);
      append_u16(result, 0);
      append_u32(result, frame_generation_);
      append_u32(result, 0);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::read_frame_context: {
      if (!frame_context_valid_ || read_u32(body, 0) != frame_context_id_) {
        respond(header.opcode, header.request_id,
                qshell::control_result::not_found, {});
      } else {
        std::vector<std::uint8_t> result;
        append_u32(result, frame_context_id_);
        append_u16(result, frame_qubit_count_);
        append_u16(result, 0);
        append_u32(result, frame_generation_);
        append_u32(result, 0);
        respond(header.opcode, header.request_id,
                qshell::control_result::success, result);
      }
      break;
    }
    case opcode::read_frame_word: {
      std::vector<std::uint8_t> result;
      append_u32(result, read_u32(body, 0));
      append_u32(result, read_u32(body, 4));
      append_u16(result, 0);
      append_u16(result, read_u16(body, 8));
      append_u64(result, 0x1234);
      append_u64(result, 0x5678);
      append_u32(result, 0);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::clear_frame_context:
      respond(header.opcode, header.request_id, qshell::control_result::success,
              body);
      break;
    case opcode::release_frame_context:
      frame_context_valid_ = false;
      respond(header.opcode, header.request_id, qshell::control_result::success,
              body);
      break;
    case opcode::get_control_status: {
      ++readbacks_;
      std::vector<std::uint8_t> result;
      append_u32(result, reset_generation_);
      result.push_back(route_ ? 1 : 0);
      result.push_back(service_state_ ? 1 : 0);
      result.push_back(quiesced_ ? 1 : 0);
      result.push_back(0);
      append_u32(result, snapshot_generation_);
      append_u32(result, 0);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    case opcode::set_quiesce:
      quiesced_ = body.at(0) != 0;
      respond(header.opcode, header.request_id, qshell::control_result::success,
              body);
      break;
    case opcode::reset_epoch: {
      route_.reset();
      route_enabled_ = false;
      service_state_.reset();
      scheduler_policy_.reset();
      health_threshold_.reset();
      pending_endpoint_.reset();
      pending_generation_ = 0;
      pending_reason_ = qshell::abi::route_change_reason::none;
      fallback_endpoint_.reset();
      fallback_generation_ = 0;
      last_commit_reason_ = qshell::abi::route_change_reason::none;
      last_commit_version_ = 0;
      last_commit_endpoint_ = 0;
      health_event_valid_ = false;
      frame_context_valid_ = false;
      frame_context_id_ = 0;
      frame_qubit_count_ = 0;
      frame_generation_ = 0;
      quiesced_ = false;
      datapath_snapshot_generation_ = 0;
      shell_cycles_ = 0;
      ingress_accepted_ = 0;
      ingress_rejected_ = 0;
      corrections_accepted_ = 0;
      corrections_rejected_ = 0;
      route_occupancy_ = 0;
      route_high_water_occupancy_ = 0;
      route_enqueued_records_ = 0;
      route_dequeued_records_ = 0;
      route_overflow_attempts_ = 0;
      route_backpressure_cycles_ = 0;
      snapshot_route_capability_id_ = 0;
      snapshot_route_occupancy_ = 0;
      snapshot_route_high_water_occupancy_ = 0;
      snapshot_route_enqueued_records_ = 0;
      snapshot_route_dequeued_records_ = 0;
      snapshot_route_overflow_attempts_ = 0;
      snapshot_route_backpressure_cycles_ = 0;
      snapshot_health_event_valid_ = false;
      snapshot_health_event_route_version_ = 0;
      snapshot_health_event_service_generation_ = 0;
      snapshot_health_event_observed_cycles_ = 0;
      snapshot_health_event_threshold_cycles_ = 0;
      snapshot_health_event_cycle_ = 0;
      service_generation_ = 1;
      service_lifecycle_ = 0;
      service_request_records_ = 0;
      service_output_beats_ = 0;
      service_backpressure_cycles_ = 0;
      service_invalidated_records_ = 0;
      service_lifecycle_changes_ = 0;
      service_generation_changes_ = 0;
      service_healthy_entries_ = 0;
      service_fault_entries_ = 0;
      snapshot_service_endpoint_id_ = 0;
      snapshot_service_generation_ = 1;
      snapshot_service_lifecycle_ = 0;
      snapshot_service_request_records_ = 0;
      snapshot_service_output_beats_ = 0;
      snapshot_service_backpressure_cycles_ = 0;
      snapshot_service_invalidated_records_ = 0;
      snapshot_service_lifecycle_changes_ = 0;
      snapshot_service_generation_changes_ = 0;
      snapshot_service_healthy_entries_ = 0;
      snapshot_service_fault_entries_ = 0;
      ++reset_generation_;
      std::vector<std::uint8_t> result;
      append_u32(result, reset_generation_);
      respond(header.opcode, header.request_id, qshell::control_result::success,
              result);
      break;
    }
    default:
      respond(header.opcode, header.request_id,
              qshell::control_result::unsupported, {});
    }
  }
};

} // namespace

int main() {
  mock_control_io io;
  qshell::control_client client(io);
  assert(!client.supports_packed_host_return());
  mock_control_io packed_io;
  packed_io.packed_host_return = true;
  qshell::control_client packed_client(packed_io);
  assert(packed_client.supports_packed_host_return());

  qshell::abi::install_route_body route;
  route.capability_id = 0xcafe;
  route.context_id = 0x10;
  route.source_endpoint_id = 0x20;
  route.decoder_endpoint_id = 0x30;
  route.correction_endpoint_id = 0x40;
  route.syndrome_schema_id = 0x10001;
  route.correction_schema_id = 0x10002;
  route.initial_round_id = 5;
  route.initial_route_version = 7;
  route.output_window_rounds = 8;
  route.queue_limit_records = 16;

  const auto installed_route = client.install_route(route);
  assert(installed_route.capability_id == route.capability_id);
  const qshell::abi::stage_route_body staged{route.capability_id,
                                             route.decoder_endpoint_id};
  const auto staged_route = client.stage_route(staged);
  assert(staged_route.decoder_endpoint_id == route.decoder_endpoint_id);
  const auto read_route = client.read_route(route.capability_id);
  assert(read_route.decoder_endpoint_id == route.decoder_endpoint_id);
  auto binding = client.read_route_binding(route.capability_id);
  require(binding.pending_valid &&
              binding.pending_reason ==
                  qshell::abi::route_change_reason::planned_rebind,
          "planned route binding was not reported");
  client.cancel_route_change(route.capability_id);
  client.install_route_fallback(route.capability_id, 0x31);
  binding = client.read_route_binding(route.capability_id);
  require(!binding.pending_valid && binding.fallback_valid &&
              binding.fallback_endpoint_id == 0x31 &&
              binding.fallback_service_generation == 1,
          "installed fallback binding mismatch");
  client.trigger_route_fallback(route.capability_id);
  binding = client.read_route_binding(route.capability_id);
  require(binding.active_endpoint_id == 0x31 &&
              binding.active_route_version == 8 && !binding.fallback_valid &&
              binding.last_commit_reason ==
                  qshell::abi::route_change_reason::explicit_fallback &&
              binding.last_commit_route_version == 8 &&
              binding.last_commit_endpoint_id == 0x31,
          "fallback commit binding mismatch");

  qshell::abi::set_service_state_body service{0x30, true, false};
  const auto committed_service = client.set_service_state(service);
  assert(committed_service.available);
  const auto read_service = client.read_service_state(service.endpoint_id);
  assert(read_service.endpoint_id == service.endpoint_id);
  const qshell::abi::service_scheduler_policy_body policy{
      0x30, qshell::abi::scheduler_mode::bounded, 2, 3, 65, 100};
  const auto configured_policy = client.configure_service_scheduler(policy);
  assert(configured_policy.max_streams == 2);
  const auto read_policy = client.read_service_scheduler(policy.endpoint_id);
  assert(read_policy.mode == qshell::abi::scheduler_mode::bounded);
  assert(read_policy.max_records_per_stream == 3);
  assert(read_policy.max_record_beats == 65);
  assert(read_policy.service_interval_cycles == 100);
  const auto service_binding = client.read_service_binding(service.endpoint_id);
  assert(service_binding.endpoint_id == service.endpoint_id);
  assert(service_binding.service_generation == 1);
  assert(service_binding.physical_slot == 0);
  assert(service_binding.lifecycle == 3);
  assert(service_binding.available && !service_binding.quarantined);
  assert(service_binding.scheduler_configured && !service_binding.decoupled);
  io.malformed_service_binding = true;
  bool malformed_service_binding_rejected = false;
  try {
    (void)client.read_service_binding(service.endpoint_id);
  } catch (const qshell::abi::codec_error &) {
    malformed_service_binding_rejected = true;
  }
  io.malformed_service_binding = false;
  assert(malformed_service_binding_rejected);
  io.mismatch_service_binding = true;
  bool mismatched_service_binding_rejected = false;
  try {
    (void)client.read_service_binding(service.endpoint_id);
  } catch (const qshell::abi::codec_error &) {
    mismatched_service_binding_rejected = true;
  }
  io.mismatch_service_binding = false;
  assert(mismatched_service_binding_rejected);
  const qshell::abi::route_health_threshold_body threshold{route.capability_id,
                                                           true, 50};
  const auto configured_threshold =
      client.configure_route_health_threshold(threshold);
  require(configured_threshold.enabled &&
              configured_threshold.maximum_round_trip_cycles == 50,
          "route health threshold configuration mismatch");
  const auto read_threshold =
      client.read_route_health_threshold(route.capability_id);
  require(read_threshold.enabled &&
              read_threshold.maximum_round_trip_cycles == 50,
          "route health threshold readback mismatch");

  const auto quiesced = client.set_quiesced(true);
  assert(quiesced);
  const auto status = client.status();
  assert(status.route_valid && status.service_state_valid && status.quiesced);
  const auto snapshot = client.snapshot_counters();
  assert(snapshot.snapshot_generation == 1);
  assert(snapshot.accepted_commands >= 6);
  assert(snapshot.readback_commands >= 3);
  const auto datapath = client.snapshot_datapath();
  assert(datapath.snapshot_generation == 1);
  assert(datapath.reset_generation == 0);
  assert(datapath.shell_cycles == 123);
  assert(datapath.ingress_accepted == 11);
  assert(datapath.ingress_rejected == 3);
  assert(datapath.corrections_accepted == 7);
  assert(datapath.corrections_rejected == 2);
  const auto route_datapath =
      client.read_datapath_route(datapath.snapshot_generation, 0);
  assert(route_datapath.snapshot_generation == datapath.snapshot_generation);
  assert(route_datapath.route_slot == 0);
  assert(route_datapath.route_capability_id == route.capability_id);
  assert(route_datapath.current_occupancy == 2);
  assert(route_datapath.high_water_occupancy == 3);
  assert(route_datapath.enqueued_records == 9);
  assert(route_datapath.dequeued_records == 7);
  assert(route_datapath.overflow_attempts == 4);
  assert(route_datapath.backpressure_cycles == 12);
  const auto service_datapath = client.read_datapath_service(
      datapath.snapshot_generation, 0, service.endpoint_id, 1);
  assert(service_datapath.snapshot_generation == datapath.snapshot_generation);
  assert(service_datapath.service_slot == 0);
  assert(service_datapath.lifecycle == 3);
  assert(service_datapath.endpoint_id == service.endpoint_id);
  assert(service_datapath.service_generation == 1);
  assert(service_datapath.request_records == 9);
  assert(service_datapath.output_beats == 17);
  assert(service_datapath.backpressure_cycles == 6);
  assert(service_datapath.invalidated_records == 2);
  const auto service_health = client.read_datapath_service_health(
      datapath.snapshot_generation, 0, service.endpoint_id, 1);
  assert(service_health.lifecycle == 3);
  assert(service_health.lifecycle_changes == 4);
  assert(service_health.generation_changes == 2);
  assert(service_health.healthy_entries == 1);
  assert(service_health.fault_entries == 1);
  const auto dispatch_latency = client.read_datapath_route_latency(
      datapath.snapshot_generation, 0, route.capability_id,
      qshell::route_latency_metric::dispatch);
  require(dispatch_latency.route_capability_id == route.capability_id,
          "route latency capability mismatch");
  require(dispatch_latency.metric == qshell::route_latency_metric::dispatch,
          "route latency metric mismatch");
  require(dispatch_latency.latency.samples == 3 &&
              dispatch_latency.latency.minimum_cycles == 1 &&
              dispatch_latency.latency.maximum_cycles == 4 &&
              dispatch_latency.latency.total_cycles == 8,
          "dispatch latency summary mismatch");
  const auto queue_latency = client.read_datapath_route_latency(
      datapath.snapshot_generation, 0, route.capability_id,
      qshell::route_latency_metric::queue);
  require(queue_latency.latency.samples == 2 &&
              queue_latency.latency.minimum_cycles == 0 &&
              queue_latency.latency.maximum_cycles == 5 &&
              queue_latency.latency.total_cycles == 5,
          "queue latency summary mismatch");
  const auto service_latency = client.read_datapath_service_latency(
      datapath.snapshot_generation, 0, service.endpoint_id, 1);
  require(service_latency.lifecycle == 3 &&
              service_latency.round_trip.samples == 1 &&
              service_latency.round_trip.minimum_cycles == 19 &&
              service_latency.round_trip.maximum_cycles == 19 &&
              service_latency.round_trip.total_cycles == 19,
          "service round-trip latency summary mismatch");
  const auto ingress_sequence_reason = client.read_datapath_rejection_reason(
      datapath.snapshot_generation, qshell::abi::telemetry_path::ingress,
      qshell::abi::error_code::sequence_mismatch);
  require(ingress_sequence_reason.count == 2,
          "ingress rejection reason decode mismatch");
  const auto correction_stale_reason = client.read_datapath_rejection_reason(
      datapath.snapshot_generation, qshell::abi::telemetry_path::correction,
      qshell::abi::error_code::stale_correction);
  require(correction_stale_reason.count == 3,
          "correction rejection reason decode mismatch");
  client.clear_slot_trace();
  client.arm_slot_trace();
  client.freeze_slot_trace();
  const auto trace_status = client.read_slot_trace_status();
  require(trace_status.epoch == 9 && trace_status.capacity == 16 &&
              trace_status.count == 2 && !trace_status.enabled &&
              trace_status.frozen,
          "slot-trace status decode mismatch");
  const auto trace_record = client.read_slot_trace_record(9, 0);
  require(trace_record.slot == 1 && trace_record.endpoint_id == 102 &&
              trace_record.context_id == 22 && trace_record.round_id == 33 &&
              trace_record.schema_id == 0x2222 &&
              trace_record.capability_id == 0xabc &&
              trace_record.route_version == 7 &&
              trace_record.owner_generation == 2 &&
              trace_record.record_sequence == 17 &&
              trace_record.start_cycle == 41 && trace_record.end_cycle == 50,
          "slot-trace record decode mismatch");
  const auto trace_snapshot = client.read_slot_trace_snapshot(9);
  require(trace_snapshot.size() == 2 && trace_snapshot[0].record_sequence == 17,
          "coherent slot-trace snapshot mismatch");
  mock_control_io changed_trace_io;
  changed_trace_io.change_slot_trace_epoch_after_record = true;
  qshell::control_client changed_trace_client(changed_trace_io);
  bool changed_trace_rejected = false;
  try {
    (void)changed_trace_client.read_slot_trace_snapshot(9);
  } catch (const qshell::abi::codec_error &) {
    changed_trace_rejected = true;
  }
  require(changed_trace_rejected,
          "slot-trace snapshot accepted an epoch change between reads");
  for (const bool invalid : {false, true}) {
    mock_control_io invalid_trace_io;
    invalid_trace_io.slot_trace_invalid = invalid;
    invalid_trace_io.slot_trace_overflow = !invalid;
    qshell::control_client invalid_trace_client(invalid_trace_io);
    bool invalid_trace_rejected = false;
    try {
      (void)invalid_trace_client.read_slot_trace_snapshot(9);
    } catch (const qshell::abi::codec_error &) {
      invalid_trace_rejected = true;
    }
    require(invalid_trace_rejected,
            "slot-trace snapshot accepted invalid or overflow evidence");
  }
  mock_control_io changed_count_io;
  changed_count_io.change_slot_trace_count_after_record = true;
  qshell::control_client changed_count_client(changed_count_io);
  bool changed_count_rejected = false;
  try {
    (void)changed_count_client.read_slot_trace_snapshot(9);
  } catch (const qshell::abi::codec_error &) {
    changed_count_rejected = true;
  }
  require(changed_count_rejected,
          "slot-trace snapshot accepted a changed record count");
  mock_control_io changed_flags_io;
  changed_flags_io.change_slot_trace_flags_after_record = true;
  qshell::control_client changed_flags_client(changed_flags_io);
  bool changed_flags_rejected = false;
  try {
    (void)changed_flags_client.read_slot_trace_snapshot(9);
  } catch (const qshell::abi::codec_error &) {
    changed_flags_rejected = true;
  }
  require(changed_flags_rejected,
          "slot-trace snapshot accepted changed status flags");
  io.malformed_slot_trace_status = true;
  bool malformed_trace_status_rejected = false;
  try {
    (void)client.read_slot_trace_status();
  } catch (const qshell::abi::codec_error &) {
    malformed_trace_status_rejected = true;
  }
  io.malformed_slot_trace_status = false;
  require(malformed_trace_status_rejected,
          "malformed slot-trace status was accepted");
  io.malformed_slot_trace_record = true;
  bool malformed_trace_record_rejected = false;
  try {
    (void)client.read_slot_trace_record(9, 0);
  } catch (const qshell::abi::codec_error &) {
    malformed_trace_record_rejected = true;
  }
  io.malformed_slot_trace_record = false;
  require(malformed_trace_record_rejected,
          "malformed slot-trace record was accepted");

  const auto control_events =
      client.read_datapath_control_events(datapath.snapshot_generation);
  require(control_events.route_installs == 2 &&
              control_events.route_commits == 1 &&
              control_events.route_removals == 0 &&
              control_events.quiesce_changes == 0 &&
              control_events.threshold_crossings == 4,
          "control-event snapshot decode mismatch");
  const auto fallback_commits = client.read_datapath_route_change_reason(
      datapath.snapshot_generation,
      qshell::abi::route_change_reason::explicit_fallback);
  require(fallback_commits.commits == 1,
          "route-change reason snapshot decode mismatch");
  const auto health_event = client.read_route_health_event(
      datapath.snapshot_generation, 0, route.capability_id);
  require(health_event.valid && health_event.route_slot == 0 &&
              health_event.route_version == 7 &&
              health_event.service_generation == 1 &&
              health_event.observed_round_trip_cycles == 51 &&
              health_event.threshold_cycles == 50 &&
              health_event.event_cycle == 100,
          "route health event decoding mismatch");
  client.clear_route_health_event(route.capability_id);
  io.malformed_latency_reserved = true;
  bool malformed_latency_rejected = false;
  try {
    (void)client.read_datapath_route_latency(
        datapath.snapshot_generation, 0, route.capability_id,
        qshell::route_latency_metric::dispatch);
  } catch (const qshell::abi::codec_error &) {
    malformed_latency_rejected = true;
  }
  io.malformed_latency_reserved = false;
  require(malformed_latency_rejected,
          "malformed route latency response was accepted");
  io.mismatch_latency_key = true;
  bool latency_key_mismatch_rejected = false;
  try {
    (void)client.read_datapath_route_latency(
        datapath.snapshot_generation, 0, route.capability_id,
        qshell::route_latency_metric::dispatch);
  } catch (const qshell::abi::codec_error &) {
    latency_key_mismatch_rejected = true;
  }
  io.mismatch_latency_key = false;
  require(latency_key_mismatch_rejected,
          "route latency response key mismatch was accepted");
  bool invalid_latency_metric_rejected = false;
  try {
    (void)client.read_datapath_route_latency(
        datapath.snapshot_generation, 0, route.capability_id,
        static_cast<qshell::route_latency_metric>(9));
  } catch (const std::invalid_argument &) {
    invalid_latency_metric_rejected = true;
  }
  require(invalid_latency_metric_rejected,
          "invalid route latency metric was accepted");
  bool wrong_service_identity_rejected = false;
  try {
    (void)client.read_datapath_service(datapath.snapshot_generation, 0,
                                       service.endpoint_id + 1, 1);
  } catch (const qshell::control_error &error) {
    wrong_service_identity_rejected =
        error.result() == qshell::control_result::conflict;
  }
  assert(wrong_service_identity_rejected);

  const auto next_datapath = client.snapshot_datapath();
  const auto cleared_health_event = client.read_route_health_event(
      next_datapath.snapshot_generation, 0, route.capability_id);
  require(!cleared_health_event.valid &&
              cleared_health_event.observed_round_trip_cycles == 0 &&
              cleared_health_event.threshold_cycles == 0 &&
              cleared_health_event.event_cycle == 0,
          "cleared route health event was not snapshot as empty");
  bool stale_service_snapshot_rejected = false;
  try {
    (void)client.read_datapath_service(datapath.snapshot_generation, 0,
                                       service.endpoint_id, 1);
  } catch (const qshell::control_error &error) {
    stale_service_snapshot_rejected =
        error.result() == qshell::control_result::conflict;
  }
  assert(stale_service_snapshot_rejected);
  bool stale_snapshot_rejected = false;
  try {
    (void)client.read_datapath_route(datapath.snapshot_generation, 0);
  } catch (const qshell::control_error &error) {
    stale_snapshot_rejected =
        error.result() == qshell::control_result::conflict;
  }
  assert(stale_snapshot_rejected);
  bool invalid_route_slot_rejected = false;
  try {
    (void)client.read_datapath_route(next_datapath.snapshot_generation, 4);
  } catch (const qshell::control_error &error) {
    invalid_route_slot_rejected =
        error.result() == qshell::control_result::not_found;
  }
  assert(invalid_route_slot_rejected);

  bool not_found = false;
  try {
    (void)client.read_route(0xdead);
  } catch (const qshell::control_error &error) {
    not_found = error.result() == qshell::control_result::not_found;
  }
  assert(not_found);

  const auto frame = client.initialize_frame_context(0x44, 130);
  assert(frame.context_id == 0x44 && frame.qubit_count == 130 &&
         frame.physical_slot == 0 && frame.frame_generation == 1);
  const auto frame_readback = client.read_frame_context(0x44);
  assert(frame_readback.context_id == frame.context_id &&
         frame_readback.frame_generation == frame.frame_generation);
  const auto word = client.read_frame_word(0x44, 1, 2);
  assert(word.context_id == 0x44 && word.frame_generation == 1 &&
         word.physical_slot == 0 && word.word_index == 2 &&
         word.x_value == 0x1234 && word.z_value == 0x5678);
  client.clear_frame_context(0x44, 1);
  client.release_frame_context(0x44, 1);
  bool released_frame_missing = false;
  try {
    (void)client.read_frame_context(0x44);
  } catch (const qshell::control_error &error) {
    released_frame_missing =
        error.result() == qshell::control_result::not_found;
  }
  assert(released_frame_missing);

  client.remove_route(route.capability_id);
  client.fence_route(route.capability_id);
  assert(client.reset_epoch() == 1);
  assert(!client.status().route_valid);

  mock_control_io bad_identity;
  bad_identity.good_identity = false;
  bool identity_rejected = false;
  try {
    qshell::control_client rejected(bad_identity);
  } catch (const std::runtime_error &) {
    identity_rejected = true;
  }
  assert(identity_rejected);

  mock_control_io busy_io;
  qshell::control_client busy_client(busy_io);
  busy_io.force_busy = true;
  bool busy_rejected = false;
  try {
    (void)busy_client.status();
  } catch (const std::runtime_error &) {
    busy_rejected = true;
  }
  assert(busy_rejected);

  mock_control_io stalled_io;
  qshell::control_client stalled_client(stalled_io,
                                        std::chrono::milliseconds(0));
  stalled_io.stall_response = true;
  bool timeout_reported = false;
  try {
    (void)stalled_client.status();
  } catch (const std::runtime_error &) {
    timeout_reported = true;
  }
  assert(timeout_reported);

  // The shell identity: absent without the feature bit, empty when zero,
  // otherwise the most significant word first.
  mock_control_io no_identity_io;
  assert(qshell::control_client(no_identity_io).read_shell_identity().empty());
  mock_control_io zero_identity_io;
  zero_identity_io.shell_identity_registers = true;
  assert(
      qshell::control_client(zero_identity_io).read_shell_identity().empty());
  mock_control_io identity_io;
  identity_io.shell_identity_registers = true;
  identity_io.shell_identity = {0x00112233445566ffull, 0x8899aabbccddeeffull,
                                0x0123456789abcdefull, 0xf0e1d2c3b4a59687ull};
  assert(qshell::control_client(identity_io).read_shell_identity() ==
         "f0e1d2c3b4a59687"
         "0123456789abcdef"
         "8899aabbccddeeff"
         "00112233445566ff");

  std::cout << "control_test: PASS\n";
  return 0;
}
