#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace qshell::os {

enum class queue_kind { exclusive, bounded };
enum class context_kind { stateless, single, banked };
enum class auxiliary_kind { none, hard_cpu, coprocessor };
enum class coprocessor_binding_status {
  unbound,
  ready,
  quiescing,
  quiesced,
  faulted,
};
enum class service_health { healthy, unavailable, quarantined, faulted };
enum class candidate_kind { loaded_dedicated, loaded_shared, cached_placement };

enum class rejection_reason {
  none,
  invalid_request,
  source_endpoint_not_found,
  correction_endpoint_not_found,
  endpoint_unauthorized,
  endpoint_schema_mismatch,
  endpoint_timing_unbounded,
  artifact_not_found,
  code_family_mismatch,
  problem_size_unsupported,
  decoder_class_mismatch,
  quality_class_disallowed,
  syndrome_schema_mismatch,
  correction_schema_mismatch,
  payload_too_large,
  shell_incompatible,
  target_incompatible,
  slot_class_incompatible,
  resource_capacity_exceeded,
  auxiliary_unavailable,
  coprocessor_unavailable,
  coprocessor_incompatible,
  coprocessor_unhealthy,
  coprocessor_faulted,
  coprocessor_occupied,
  coprocessor_generation_invalid,
  service_unhealthy,
  service_generation_invalid,
  context_capacity_exceeded,
  time_sharing_disallowed,
  stream_capacity_exceeded,
  queue_capacity_exceeded,
  queue_model_invalid,
  frame_capacity_exceeded,
  timing_bound_missing,
  timing_overflow,
  deadline_not_met,
  fallback_unavailable,
};

const char *to_string(rejection_reason reason) noexcept;

struct resource_vector {
  std::uint64_t luts = 0;
  std::uint64_t registers = 0;
  std::uint64_t bram36 = 0;
  std::uint64_t uram = 0;
  std::uint64_t dsps = 0;
};

struct stream_contract {
  std::uint32_t schema_id = 0;
  std::string schema_name;
  std::uint32_t maximum_payload_bytes = 0;
  bool requires_end_of_round = true;
};

struct queue_contract {
  queue_kind kind = queue_kind::exclusive;
  std::uint32_t maximum_streams = 1;
  std::uint32_t maximum_records_per_stream = 1;
  std::string arbitration;
  std::string bound_formula;
};

struct context_contract {
  context_kind kind = context_kind::single;
  std::uint32_t maximum_contexts = 1;
  bool reset_between_tenants = true;
};

struct decoder_timing_contract {
  bool bounded = false;
  std::uint64_t clock_hz = 0;
  std::uint64_t decoder_latency_ns = 0;
  std::uint64_t service_rate_records_per_second = 0;
  std::uint32_t output_window_rounds = 0;
  std::string bound_kind;
};

struct coprocessor_requirement {
  std::uint16_t logical_port = 0;
  std::uint32_t stream_abi = 0;
  std::uint32_t mmio_abi = 0;
  std::string runtime_abi;
  std::string firmware_abi;
  std::string image_identity;
  std::uint32_t maximum_packet_beats = 0;
  bool exclusive = true;
};

struct auxiliary_contract {
  auxiliary_kind kind = auxiliary_kind::none;
  bool exclusive = false;
  std::string resource_id;
  std::string runtime;
  std::string time_sharing_model;
  std::optional<coprocessor_requirement> coprocessor;
};

struct lifecycle_contract {
  std::vector<std::string> commands;
  bool quiesce_requires_empty = true;
  bool reset_clears_context = true;
};

struct decoder_contract {
  std::string artifact_id;
  std::string source_revision;
  std::string shell_compatibility_id;
  std::string service_name;
  std::string service_family;
  std::string quality_class;
  std::string code_family;
  std::vector<std::uint32_t> problem_sizes;
  std::string decoder_class;
  std::vector<std::string> targets;
  std::vector<std::string> slot_classes;
  resource_vector resources;
  auxiliary_contract auxiliary;
  stream_contract syndrome;
  stream_contract correction;
  context_contract contexts;
  queue_contract queue;
  decoder_timing_contract timing;
  lifecycle_contract lifecycle;
  std::uint32_t record_abi = 0;
  std::uint32_t control_abi = 0;
};

struct endpoint_state {
  std::uint32_t endpoint_id = 0;
  bool may_source_syndromes = false;
  bool may_receive_corrections = false;
  bool timing_bounded = false;
  std::uint64_t transport_bound_ns = 0;
  std::vector<std::uint32_t> syndrome_schema_ids;
  std::vector<std::uint32_t> correction_schema_ids;
  bool requires_resident_frame = false;
  std::uint16_t maximum_frame_qubits = 0;
};

struct shell_state {
  std::string fpga_id;
  std::string target;
  std::string compatibility_id;
  bool timing_bounded = false;
  std::uint64_t clock_hz = 0;
  std::uint64_t dispatch_cycles = 0;
  std::uint64_t return_cycles = 0;
  std::uint32_t maximum_route_capabilities = 4;
  std::uint32_t maximum_queue_records = 8;
  std::uint32_t maximum_record_beats = 65;
  std::uint16_t coprocessor_port_count = 0;
};

struct slot_state {
  std::string slot_id;
  std::uint16_t physical_slot = 0;
  std::string fpga_id;
  std::string slot_class;
  std::uint32_t service_endpoint_id = 0;
  resource_vector capacity;
  std::vector<std::string> auxiliary_resources;
  bool available = true;
  std::optional<std::string> loaded_service_id;
};

struct admitted_route_state {
  std::uint32_t hardware_capability_id = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint64_t deadline_ns = 0;
  std::uint32_t queue_limit_records = 1;
};

struct scheduler_policy_state {
  queue_kind kind = queue_kind::exclusive;
  std::uint32_t maximum_streams = 1;
  std::uint32_t maximum_records_per_stream = 1;
  std::uint32_t maximum_record_beats = 1;
  std::uint64_t service_interval_cycles = 1;
};

struct coprocessor_binding_state {
  std::uint16_t logical_port = 0;
  std::uint16_t endpoint_id = 0;
  std::uint32_t endpoint_generation = 0;
  std::uint32_t binding_generation = 0;
  coprocessor_binding_status status = coprocessor_binding_status::unbound;
  std::string service_id;
  bool application_decoupled = false;
  bool streams_idle = true;
  bool mmio_idle = true;
  bool provider_idle = true;
  std::uint16_t physical_slot = 0;
};

struct coprocessor_provider_state {
  std::uint16_t endpoint_id = 0;
  std::string processor_class;
  std::vector<std::string> reachable_slots;
  std::uint32_t stream_abi = 0;
  std::uint32_t mmio_abi = 0;
  std::string runtime_abi;
  std::string firmware_abi;
  std::string image_identity;
  std::uint32_t maximum_packet_beats = 0;
  bool available = false;
  bool healthy = false;
  bool faulted = false;
  std::uint32_t endpoint_generation = 0;
  std::optional<coprocessor_binding_state> binding;
};

struct loaded_service_state {
  std::string service_id;
  std::string artifact_id;
  std::string slot_id;
  std::uint16_t physical_slot = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t generation = 0;
  service_health health = service_health::unavailable;
  scheduler_policy_state scheduler;
  std::vector<admitted_route_state> admitted_routes;
  std::vector<admitted_route_state> fallback_reservations;
  std::optional<coprocessor_binding_state> coprocessor;
};

struct fallback_request {
  bool required = false;
  std::vector<std::string> decoder_classes;
  std::vector<std::string> quality_classes;
};

struct decoder_request {
  std::uint32_t context_id = 0;
  std::string code_family;
  std::uint32_t problem_size = 0;
  std::string decoder_class;
  std::vector<std::string> quality_classes;
  std::uint32_t syndrome_schema_id = 0;
  std::uint32_t correction_schema_id = 0;
  std::uint32_t maximum_syndrome_payload_bytes = 0;
  std::uint32_t maximum_correction_payload_bytes = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint64_t deadline_ns = 0;
  std::uint32_t queue_limit_records = 1;
  std::uint32_t initial_round_id = 0;
  std::uint32_t initial_route_version = 1;
  std::uint16_t resident_frame_qubits = 0;
  bool allow_time_sharing = false;
  fallback_request fallback;
};

struct fleet_snapshot {
  shell_state shell;
  std::vector<endpoint_state> endpoints;
  std::vector<decoder_contract> artifacts;
  std::vector<slot_state> slots;
  std::vector<loaded_service_state> services;
  std::vector<coprocessor_provider_state> coprocessors;
};

struct timing_composition {
  std::uint64_t peer_ns = 0;
  std::uint64_t dispatch_ns = 0;
  std::uint64_t queue_ns = 0;
  std::uint64_t decoder_ns = 0;
  std::uint64_t return_ns = 0;
  std::uint64_t total_ns = 0;
  std::uint64_t slack_ns = 0;
};

struct coprocessor_selection {
  std::uint16_t logical_port = 0;
  std::uint16_t endpoint_id = 0;
  std::uint32_t endpoint_generation = 0;
  std::uint32_t stream_abi = 0;
  std::uint32_t mmio_abi = 0;
  std::string runtime_abi;
  std::string firmware_abi;
  std::string image_identity;
  std::uint32_t maximum_packet_beats = 0;
  std::uint32_t binding_generation = 0;
};

struct service_plan {
  candidate_kind kind = candidate_kind::cached_placement;
  std::string artifact_id;
  std::string service_id;
  std::string slot_id;
  std::uint16_t physical_slot = 0;
  std::uint32_t endpoint_id = 0;
  std::uint32_t service_generation = 0;
  std::uint32_t output_window_rounds = 0;
  scheduler_policy_state scheduler;
  timing_composition timing;
  std::optional<coprocessor_selection> coprocessor;
};

struct resident_frame_binding {
  std::uint32_t context_id = 0;
  std::uint32_t frame_generation = 0;
  std::uint16_t qubit_count = 0;
};

struct admission_plan {
  service_plan primary;
  std::optional<service_plan> fallback;
  std::uint32_t route_output_window_rounds = 0;
};

struct admission_failure {
  rejection_reason reason = rejection_reason::none;
  std::string subject;
  std::uint64_t observed = 0;
  std::uint64_t limit = 0;
};

struct admission_result {
  std::optional<admission_plan> plan;
  admission_failure failure;

  bool accepted() const noexcept { return plan.has_value(); }
};

class admission_planner {
public:
  admission_result plan(const fleet_snapshot &fleet,
                        const decoder_request &request) const;
};

} // namespace qshell::os
