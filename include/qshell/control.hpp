#pragma once

#include "qshell/abi.hpp"

#include <chrono>
#include <cstdint>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell {

inline constexpr std::uint64_t control_magic = 0x0000000031435351ull;
inline constexpr std::uint16_t control_abi_version = 1;
inline constexpr std::uint64_t control_feature_packed_host_return =
    std::uint64_t{1} << 63;
// The shell identity registers exist (their value may be zero: no identity).
inline constexpr std::uint64_t control_feature_shell_identity = std::uint64_t{1}
                                                                << 62;
inline constexpr std::size_t control_command_bytes = 64;
inline constexpr std::size_t control_response_bytes = 64;

namespace control_register {
inline constexpr std::uint32_t magic = 0x000;
inline constexpr std::uint32_t version = 0x008;
inline constexpr std::uint32_t status = 0x010;
inline constexpr std::uint32_t doorbell = 0x018;
inline constexpr std::uint32_t acknowledge = 0x020;
inline constexpr std::uint32_t response_info = 0x028;
inline constexpr std::uint32_t live_route = 0x030;
inline constexpr std::uint32_t snapshot_generation = 0x038;
// Four read-only words, least significant first.
inline constexpr std::uint32_t shell_identity = 0x040;
inline constexpr std::uint32_t command_base = 0x100;
inline constexpr std::uint32_t response_base = 0x180;
} // namespace control_register

enum class control_result : std::uint16_t {
  success = 0,
  malformed = 2,
  unsupported = 3,
  invalid_body = 4,
  not_found = 5,
  conflict = 6,
};

enum class control_transfer_kind { read, write };

struct control_transfer {
  control_transfer_kind kind = control_transfer_kind::read;
  std::uint32_t offset = 0;
  std::uint64_t value = 0;
};

class control_io {
public:
  virtual ~control_io() = default;
  virtual void transact(std::vector<control_transfer> &transfers) = 0;
};

class coyote_control_io final : public control_io {
public:
  explicit coyote_control_io(std::uint32_t device = 0);
  ~coyote_control_io() override;

  coyote_control_io(const coyote_control_io &) = delete;
  coyote_control_io &operator=(const coyote_control_io &) = delete;

  void transact(std::vector<control_transfer> &transfers) override;

private:
  class implementation;
  std::unique_ptr<implementation> implementation_;
};

class control_error : public std::runtime_error {
public:
  control_error(control_result result, const std::string &message);
  control_result result() const noexcept { return result_; }

private:
  control_result result_;
};

struct control_status {
  std::uint32_t reset_generation = 0;
  bool route_valid = false;
  bool service_state_valid = false;
  bool quiesced = false;
  bool faulted = false;
  std::uint32_t snapshot_generation = 0;
};

struct counter_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t reset_generation = 0;
  std::uint64_t accepted_commands = 0;
  std::uint64_t rejected_commands = 0;
  std::uint64_t readback_commands = 0;
};

struct datapath_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t reset_generation = 0;
  std::uint64_t shell_cycles = 0;
  std::uint64_t ingress_accepted = 0;
  std::uint64_t ingress_rejected = 0;
  std::uint64_t corrections_accepted = 0;
  std::uint64_t corrections_rejected = 0;
};

struct datapath_route_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t route_slot = 0;
  std::uint32_t route_capability_id = 0;
  std::uint32_t current_occupancy = 0;
  std::uint32_t high_water_occupancy = 0;
  std::uint64_t enqueued_records = 0;
  std::uint64_t dequeued_records = 0;
  std::uint64_t overflow_attempts = 0;
  std::uint64_t backpressure_cycles = 0;
};

struct datapath_service_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t service_slot = 0;
  std::uint8_t lifecycle = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t service_generation = 0;
  std::uint64_t request_records = 0;
  std::uint64_t output_beats = 0;
  std::uint64_t backpressure_cycles = 0;
  std::uint64_t invalidated_records = 0;
};

struct datapath_service_health_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t service_slot = 0;
  std::uint8_t lifecycle = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t service_generation = 0;
  std::uint64_t lifecycle_changes = 0;
  std::uint64_t generation_changes = 0;
  std::uint64_t healthy_entries = 0;
  std::uint64_t fault_entries = 0;
};

enum class route_latency_metric : std::uint8_t {
  dispatch = static_cast<std::uint8_t>(abi::latency_metric::dispatch),
  queue = static_cast<std::uint8_t>(abi::latency_metric::queue),
  return_path = static_cast<std::uint8_t>(abi::latency_metric::return_path),
};

struct latency_summary {
  std::uint64_t samples = 0;
  std::uint64_t minimum_cycles = 0;
  std::uint64_t maximum_cycles = 0;
  std::uint64_t total_cycles = 0;
};

struct datapath_route_latency_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t route_slot = 0;
  route_latency_metric metric = route_latency_metric::dispatch;
  std::uint32_t route_capability_id = 0;
  latency_summary latency;
};

struct datapath_service_latency_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t service_slot = 0;
  std::uint8_t lifecycle = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t service_generation = 0;
  latency_summary round_trip;
};

struct route_binding {
  std::uint32_t capability_id = 0;
  std::uint32_t active_endpoint_id = 0;
  std::uint32_t active_route_version = 0;
  std::uint32_t active_service_generation = 0;
  bool pending_valid = false;
  abi::route_change_reason pending_reason = abi::route_change_reason::none;
  std::uint32_t pending_endpoint_id = 0;
  std::uint32_t pending_service_generation = 0;
  bool fallback_valid = false;
  std::uint32_t fallback_endpoint_id = 0;
  std::uint32_t fallback_service_generation = 0;
  abi::route_change_reason last_commit_reason = abi::route_change_reason::none;
  std::uint32_t last_commit_route_version = 0;
  std::uint32_t last_commit_endpoint_id = 0;
};

struct route_health_event {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t route_slot = 0;
  std::uint32_t route_capability_id = 0;
  bool valid = false;
  std::uint32_t route_version = 0;
  std::uint32_t service_generation = 0;
  std::uint64_t observed_round_trip_cycles = 0;
  std::uint64_t threshold_cycles = 0;
  std::uint64_t event_cycle = 0;
};

struct datapath_rejection_reason_snapshot {
  std::uint32_t snapshot_generation = 0;
  abi::telemetry_path path = abi::telemetry_path::ingress;
  abi::error_code code = abi::error_code::malformed_record;
  std::uint64_t count = 0;
};

struct datapath_route_change_reason_snapshot {
  std::uint32_t snapshot_generation = 0;
  abi::route_change_reason reason = abi::route_change_reason::planned_rebind;
  std::uint64_t commits = 0;
};

struct service_binding {
  std::uint32_t endpoint_id = 0;
  std::uint32_t service_generation = 0;
  std::uint16_t physical_slot = 0;
  std::uint8_t lifecycle = 0;
  bool available = false;
  bool quarantined = false;
  bool scheduler_configured = false;
  bool decoupled = false;
};

struct resident_frame_context {
  std::uint32_t context_id = 0;
  std::uint16_t qubit_count = 0;
  std::uint16_t physical_slot = 0;
  std::uint32_t frame_generation = 0;
};

struct resident_frame_word {
  std::uint32_t context_id = 0;
  std::uint32_t frame_generation = 0;
  std::uint16_t physical_slot = 0;
  std::uint16_t word_index = 0;
  std::uint64_t x_value = 0;
  std::uint64_t z_value = 0;
};

struct slot_trace_record {
  std::uint32_t slot = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t context_id = 0;
  std::uint32_t round_id = 0;
  std::uint32_t schema_id = 0;
  std::uint32_t capability_id = 0;
  std::uint32_t route_version = 0;
  std::uint32_t owner_generation = 0;
  std::uint32_t record_sequence = 0;
  std::uint64_t start_cycle = 0;
  std::uint64_t end_cycle = 0;
};

struct slot_trace_status {
  std::uint32_t epoch = 0;
  std::uint32_t capacity = 0;
  std::uint32_t count = 0;
  bool enabled = false;
  bool frozen = false;
  bool overflow = false;
  bool invalid = false;
};

struct datapath_control_event_snapshot {
  std::uint32_t snapshot_generation = 0;
  std::uint32_t reset_generation = 0;
  std::uint64_t route_installs = 0;
  std::uint64_t route_commits = 0;
  std::uint64_t route_removals = 0;
  std::uint64_t quiesce_changes = 0;
  std::uint64_t threshold_crossings = 0;
};

class control_client {
public:
  explicit control_client(control_io &io, std::chrono::milliseconds timeout =
                                              std::chrono::milliseconds(100));
  bool supports_packed_host_return() const noexcept {
    return packed_host_return_capable_;
  }
  // The shell's build-time identity as 64 lowercase hexadecimal digits, most
  // significant first; empty when the shell has no identity registers or
  // reports zero.
  std::string read_shell_identity();

  abi::install_route_body install_route(const abi::install_route_body &route);
  abi::stage_route_body stage_route(const abi::stage_route_body &route);
  abi::install_route_body read_route(std::uint32_t capability_id);
  void remove_route(std::uint32_t capability_id);
  void fence_route(std::uint32_t capability_id);
  void install_route_fallback(std::uint32_t capability_id,
                              std::uint32_t decoder_endpoint_id);
  void remove_route_fallback(std::uint32_t capability_id);
  void trigger_route_fallback(std::uint32_t capability_id);
  void cancel_route_change(std::uint32_t capability_id);
  route_binding read_route_binding(std::uint32_t capability_id);

  abi::set_service_state_body
  set_service_state(const abi::set_service_state_body &state);
  abi::set_service_state_body read_service_state(std::uint32_t endpoint_id);
  abi::service_scheduler_policy_body
  configure_service_scheduler(const abi::service_scheduler_policy_body &policy);
  abi::service_scheduler_policy_body
  read_service_scheduler(std::uint32_t endpoint_id);
  service_binding read_service_binding(std::uint32_t endpoint_id);

  counter_snapshot snapshot_counters();
  datapath_snapshot snapshot_datapath();
  datapath_route_snapshot read_datapath_route(std::uint32_t snapshot_generation,
                                              std::uint32_t route_slot);
  datapath_service_snapshot
  read_datapath_service(std::uint32_t snapshot_generation,
                        std::uint32_t service_slot, std::uint32_t endpoint_id,
                        std::uint32_t service_generation);
  datapath_service_health_snapshot read_datapath_service_health(
      std::uint32_t snapshot_generation, std::uint32_t service_slot,
      std::uint32_t endpoint_id, std::uint32_t service_generation);
  datapath_route_latency_snapshot read_datapath_route_latency(
      std::uint32_t snapshot_generation, std::uint32_t route_slot,
      std::uint32_t route_capability_id, route_latency_metric metric);
  datapath_service_latency_snapshot read_datapath_service_latency(
      std::uint32_t snapshot_generation, std::uint32_t service_slot,
      std::uint32_t endpoint_id, std::uint32_t service_generation);
  abi::route_health_threshold_body configure_route_health_threshold(
      const abi::route_health_threshold_body &threshold);
  abi::route_health_threshold_body
  read_route_health_threshold(std::uint32_t capability_id);
  route_health_event read_route_health_event(std::uint32_t snapshot_generation,
                                             std::uint32_t route_slot,
                                             std::uint32_t capability_id);
  void clear_route_health_event(std::uint32_t capability_id);
  datapath_rejection_reason_snapshot
  read_datapath_rejection_reason(std::uint32_t snapshot_generation,
                                 abi::telemetry_path path,
                                 abi::error_code code);
  datapath_control_event_snapshot
  read_datapath_control_events(std::uint32_t snapshot_generation);
  void clear_slot_trace();
  void arm_slot_trace();
  void freeze_slot_trace();
  slot_trace_status read_slot_trace_status();
  slot_trace_record read_slot_trace_record(std::uint32_t expected_epoch,
                                           std::uint32_t index);
  std::vector<slot_trace_record>
  read_slot_trace_snapshot(std::uint32_t expected_epoch);
  datapath_route_change_reason_snapshot
  read_datapath_route_change_reason(std::uint32_t snapshot_generation,
                                    abi::route_change_reason reason);
  // With residual_forwarding the shell forwards residual syndromes between
  // the context's decoding windows (shell built with RESIDUAL_FORWARDING).
  resident_frame_context
  initialize_frame_context(std::uint32_t context_id, std::uint16_t qubit_count,
                           bool residual_forwarding = false);
  resident_frame_context read_frame_context(std::uint32_t context_id);
  resident_frame_word read_frame_word(std::uint32_t context_id,
                                      std::uint32_t frame_generation,
                                      std::uint16_t word_index);
  void clear_frame_context(std::uint32_t context_id,
                           std::uint32_t frame_generation);
  void release_frame_context(std::uint32_t context_id,
                             std::uint32_t frame_generation);
  control_status status();
  bool set_quiesced(bool value);
  std::uint32_t reset_epoch();

private:
  control_io &io_;
  std::chrono::milliseconds timeout_;
  bool packed_host_return_capable_ = false;
  bool shell_identity_capable_ = false;
  std::uint32_t next_request_id_ = 1;
  std::mutex mutex_;

  std::vector<std::uint8_t> execute(abi::control_opcode opcode,
                                    const std::vector<std::uint8_t> &body);
};

} // namespace qshell
