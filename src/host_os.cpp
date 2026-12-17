#include "qshell/host_os.hpp"
#include "qshell/reference_model.hpp"

#include <algorithm>
#include <limits>
#include <set>
#include <stdexcept>
#include <tuple>

namespace qshell::os {
namespace {

constexpr std::uint64_t nanoseconds_per_second = 1000000000ull;

struct failure_tracker {
  admission_failure failure{rejection_reason::artifact_not_found, {}};
  int priority = -1;

  void record(rejection_reason reason, const std::string &subject = {},
              std::uint64_t observed = 0, std::uint64_t limit = 0) {
    const int candidate_priority = static_cast<int>(reason);
    if (candidate_priority > priority ||
        (candidate_priority == priority && subject < failure.subject)) {
      priority = candidate_priority;
      failure = {reason, subject, observed, limit};
    }
  }
};

struct evaluated_candidate {
  service_plan plan;
  std::uint64_t minimum_slack_ns = 0;
  std::string stable_key;
  std::string exclusive_auxiliary;
};

bool contains(const std::vector<std::string> &values,
              const std::string &value) {
  return std::find(values.begin(), values.end(), value) != values.end();
}

bool contains(const std::vector<std::uint32_t> &values, std::uint32_t value) {
  return std::find(values.begin(), values.end(), value) != values.end();
}

bool fits(const resource_vector &required, const resource_vector &capacity) {
  return required.luts <= capacity.luts &&
         required.registers <= capacity.registers &&
         required.bram36 <= capacity.bram36 && required.uram <= capacity.uram &&
         required.dsps <= capacity.dsps;
}

bool checked_add(std::uint64_t left, std::uint64_t right,
                 std::uint64_t &result) {
  if (right > std::numeric_limits<std::uint64_t>::max() - left) {
    return false;
  }
  result = left + right;
  return true;
}

bool cycles_to_ns(std::uint64_t cycles, std::uint64_t clock_hz,
                  std::uint64_t &result) {
  if (clock_hz == 0) {
    return false;
  }
  const auto seconds = cycles / clock_hz;
  const auto remainder = cycles % clock_hz;
  if (seconds >
      std::numeric_limits<std::uint64_t>::max() / nanoseconds_per_second) {
    return false;
  }
  result = seconds * nanoseconds_per_second;
  if (remainder == 0) {
    return true;
  }
  if (remainder > (std::numeric_limits<std::uint64_t>::max() - (clock_hz - 1)) /
                      nanoseconds_per_second) {
    return false;
  }
  const auto fractional =
      (remainder * nanoseconds_per_second + clock_hz - 1) / clock_hz;
  return checked_add(result, fractional, result);
}

bool ceiling_divide(std::uint64_t numerator, std::uint64_t denominator,
                    std::uint64_t &result) {
  if (denominator == 0) {
    return false;
  }
  result = numerator / denominator;
  if (numerator % denominator != 0) {
    if (result == std::numeric_limits<std::uint64_t>::max()) {
      return false;
    }
    ++result;
  }
  return true;
}

bool record_beats(std::uint32_t payload_bytes, std::uint32_t &result) {
  constexpr std::uint64_t first_beat_payload = 16;
  constexpr std::uint64_t continuation_payload = 64;
  if (payload_bytes <= first_beat_payload) {
    result = 1;
    return true;
  }
  const std::uint64_t remainder =
      static_cast<std::uint64_t>(payload_bytes) - first_beat_payload;
  const std::uint64_t continuations =
      (remainder + continuation_payload - 1) / continuation_payload;
  if (continuations >= std::numeric_limits<std::uint32_t>::max()) {
    return false;
  }
  result = static_cast<std::uint32_t>(1 + continuations);
  return true;
}

const endpoint_state *find_endpoint(const fleet_snapshot &fleet,
                                    std::uint32_t endpoint_id) {
  const auto found =
      std::find_if(fleet.endpoints.begin(), fleet.endpoints.end(),
                   [endpoint_id](const auto &endpoint) {
                     return endpoint.endpoint_id == endpoint_id;
                   });
  return found == fleet.endpoints.end() ? nullptr : &*found;
}

const decoder_contract *find_artifact(const fleet_snapshot &fleet,
                                      const std::string &artifact_id) {
  const auto found =
      std::find_if(fleet.artifacts.begin(), fleet.artifacts.end(),
                   [&](const auto &artifact) {
                     return artifact.artifact_id == artifact_id;
                   });
  return found == fleet.artifacts.end() ? nullptr : &*found;
}

const slot_state *find_slot(const fleet_snapshot &fleet,
                            const std::string &slot_id) {
  const auto found =
      std::find_if(fleet.slots.begin(), fleet.slots.end(),
                   [&](const auto &slot) { return slot.slot_id == slot_id; });
  return found == fleet.slots.end() ? nullptr : &*found;
}

bool coprocessor_compatible(const coprocessor_provider_state &provider,
                            const coprocessor_requirement &requirement) {
  return provider.stream_abi == requirement.stream_abi &&
         provider.mmio_abi == requirement.mmio_abi &&
         provider.runtime_abi == requirement.runtime_abi &&
         provider.firmware_abi == requirement.firmware_abi &&
         provider.image_identity == requirement.image_identity &&
         provider.maximum_packet_beats >= requirement.maximum_packet_beats;
}

bool binding_equal(const coprocessor_binding_state &left,
                   const coprocessor_binding_state &right) {
  return left.logical_port == right.logical_port &&
         left.endpoint_id == right.endpoint_id &&
         left.endpoint_generation == right.endpoint_generation &&
         left.binding_generation == right.binding_generation &&
         left.status == right.status && left.service_id == right.service_id &&
         left.application_decoupled == right.application_decoupled &&
         left.physical_slot == right.physical_slot;
}

const coprocessor_provider_state *
select_coprocessor(const fleet_snapshot &fleet,
                   const decoder_contract &artifact, const slot_state &slot,
                   const loaded_service_state *service,
                   std::uint16_t excluded_endpoint,
                   std::uint16_t required_endpoint, failure_tracker &failures) {
  if (artifact.auxiliary.kind != auxiliary_kind::coprocessor) {
    return nullptr;
  }
  if (!artifact.auxiliary.coprocessor.has_value()) {
    failures.record(rejection_reason::coprocessor_incompatible,
                    artifact.artifact_id);
    return nullptr;
  }
  const auto &requirement = *artifact.auxiliary.coprocessor;
  if (fleet.shell.coprocessor_port_count == 0 ||
      requirement.logical_port >= fleet.shell.coprocessor_port_count) {
    failures.record(rejection_reason::coprocessor_unavailable,
                    std::to_string(requirement.logical_port));
    return nullptr;
  }
  std::vector<const coprocessor_provider_state *> providers;
  for (const auto &provider : fleet.coprocessors) {
    if (provider.endpoint_id == excluded_endpoint ||
        (required_endpoint != 0 && provider.endpoint_id != required_endpoint) ||
        !contains(provider.reachable_slots, slot.slot_id)) {
      continue;
    }
    providers.push_back(&provider);
  }
  std::sort(providers.begin(), providers.end(),
            [](const auto *left, const auto *right) {
              return left->endpoint_id < right->endpoint_id;
            });
  if (providers.empty()) {
    failures.record(rejection_reason::coprocessor_unavailable, slot.slot_id);
    return nullptr;
  }

  for (const auto *provider : providers) {
    const auto subject = std::to_string(provider->endpoint_id);
    if (!coprocessor_compatible(*provider, requirement)) {
      failures.record(rejection_reason::coprocessor_incompatible, subject);
      continue;
    }
    if (provider->endpoint_generation == 0) {
      failures.record(rejection_reason::coprocessor_generation_invalid,
                      subject);
      continue;
    }
    if (!provider->available) {
      failures.record(rejection_reason::coprocessor_unavailable, subject);
      continue;
    }
    if (provider->faulted) {
      failures.record(rejection_reason::coprocessor_faulted, subject);
      continue;
    }
    if (!provider->healthy) {
      failures.record(rejection_reason::coprocessor_unhealthy, subject);
      continue;
    }
    if (service == nullptr) {
      if (provider->binding.has_value()) {
        failures.record(rejection_reason::coprocessor_occupied, subject);
        continue;
      }
      return provider;
    }

    if (!service->coprocessor.has_value() || !provider->binding.has_value() ||
        !binding_equal(*service->coprocessor, *provider->binding) ||
        provider->binding->service_id != service->service_id ||
        provider->binding->logical_port != requirement.logical_port ||
        provider->binding->endpoint_id != provider->endpoint_id ||
        provider->binding->endpoint_generation !=
            provider->endpoint_generation ||
        provider->binding->binding_generation == 0 ||
        provider->binding->status != coprocessor_binding_status::ready ||
        provider->binding->application_decoupled) {
      failures.record(rejection_reason::coprocessor_generation_invalid,
                      subject);
      continue;
    }
    return provider;
  }
  return nullptr;
}

bool artifact_matches(const decoder_contract &artifact,
                      const decoder_request &request,
                      const std::vector<std::string> &decoder_classes,
                      const std::vector<std::string> &quality_classes,
                      failure_tracker &failures) {
  if (artifact.code_family != request.code_family) {
    failures.record(rejection_reason::code_family_mismatch,
                    artifact.artifact_id);
    return false;
  }
  if (!contains(artifact.problem_sizes, request.problem_size)) {
    failures.record(rejection_reason::problem_size_unsupported,
                    artifact.artifact_id, request.problem_size);
    return false;
  }
  if (!contains(decoder_classes, artifact.decoder_class)) {
    failures.record(rejection_reason::decoder_class_mismatch,
                    artifact.artifact_id);
    return false;
  }
  if (!quality_classes.empty() &&
      !contains(quality_classes, artifact.quality_class)) {
    failures.record(rejection_reason::quality_class_disallowed,
                    artifact.artifact_id);
    return false;
  }
  if (artifact.syndrome.schema_id != request.syndrome_schema_id) {
    failures.record(rejection_reason::syndrome_schema_mismatch,
                    artifact.artifact_id, artifact.syndrome.schema_id,
                    request.syndrome_schema_id);
    return false;
  }
  if (artifact.correction.schema_id != request.correction_schema_id) {
    failures.record(rejection_reason::correction_schema_mismatch,
                    artifact.artifact_id, artifact.correction.schema_id,
                    request.correction_schema_id);
    return false;
  }
  if (request.maximum_syndrome_payload_bytes >
          artifact.syndrome.maximum_payload_bytes ||
      request.maximum_correction_payload_bytes >
          artifact.correction.maximum_payload_bytes) {
    failures.record(rejection_reason::payload_too_large, artifact.artifact_id,
                    std::max(request.maximum_syndrome_payload_bytes,
                             request.maximum_correction_payload_bytes),
                    std::max(artifact.syndrome.maximum_payload_bytes,
                             artifact.correction.maximum_payload_bytes));
    return false;
  }
  return true;
}

bool compose_timing(const fleet_snapshot &fleet,
                    const decoder_contract &artifact,
                    const scheduler_policy_state &scheduler,
                    std::size_t stream_count, std::uint32_t queue_records,
                    const endpoint_state &source,
                    const endpoint_state &correction, std::uint64_t deadline_ns,
                    timing_composition &composition,
                    admission_failure &failure) {
  if (!fleet.shell.timing_bounded || !artifact.timing.bounded ||
      fleet.shell.clock_hz == 0 || artifact.timing.clock_hz == 0 ||
      artifact.timing.service_rate_records_per_second == 0) {
    failure = {rejection_reason::timing_bound_missing, artifact.artifact_id};
    return false;
  }
  if (!source.timing_bounded || !correction.timing_bounded) {
    failure = {rejection_reason::endpoint_timing_unbounded,
               !source.timing_bounded ? std::to_string(source.endpoint_id)
                                      : std::to_string(correction.endpoint_id)};
    return false;
  }

  composition.peer_ns = source.transport_bound_ns;
  if (!cycles_to_ns(fleet.shell.dispatch_cycles, fleet.shell.clock_hz,
                    composition.dispatch_ns)) {
    failure = {rejection_reason::timing_overflow, "dispatch"};
    return false;
  }

  std::uint64_t queue_cycles = 0;
  {
    const bool shared = scheduler.kind == queue_kind::bounded;
    try {
      // Dedicated execution still has its own admitted backlog and registered
      // request path. It is not a zero-cycle, zero-queue bypass.
      queue_cycles = model::queue_delay_cycles(
          stream_count, queue_records, scheduler.maximum_record_beats,
          scheduler.service_interval_cycles,
          shared ? model::shared_scheduler_latency_cycles
                 : model::exclusive_scheduler_latency_cycles,
          shared ? model::shared_scheduler_record_gap_cycles
                 : model::exclusive_scheduler_record_gap_cycles);
    } catch (const std::overflow_error &) {
      failure = {rejection_reason::timing_overflow, "queue"};
      return false;
    } catch (const std::invalid_argument &) {
      failure = {rejection_reason::queue_model_invalid, artifact.artifact_id};
      return false;
    }
  }
  if (!cycles_to_ns(queue_cycles, fleet.shell.clock_hz, composition.queue_ns)) {
    failure = {rejection_reason::timing_overflow, "queue"};
    return false;
  }
  composition.decoder_ns = artifact.timing.decoder_latency_ns;

  std::uint64_t shell_return_ns = 0;
  if (!cycles_to_ns(fleet.shell.return_cycles, fleet.shell.clock_hz,
                    shell_return_ns) ||
      !checked_add(shell_return_ns, correction.transport_bound_ns,
                   composition.return_ns)) {
    failure = {rejection_reason::timing_overflow, "return"};
    return false;
  }

  std::uint64_t total = 0;
  if (!checked_add(total, composition.peer_ns, total) ||
      !checked_add(total, composition.dispatch_ns, total) ||
      !checked_add(total, composition.queue_ns, total) ||
      !checked_add(total, composition.decoder_ns, total) ||
      !checked_add(total, composition.return_ns, total)) {
    failure = {rejection_reason::timing_overflow, artifact.artifact_id};
    return false;
  }
  composition.total_ns = total;
  if (total >= deadline_ns) {
    failure = {rejection_reason::deadline_not_met, artifact.artifact_id, total,
               deadline_ns};
    return false;
  }
  composition.slack_ns = deadline_ns - total;
  return true;
}

bool validate_scheduler(const fleet_snapshot &fleet,
                        const decoder_contract &artifact,
                        const scheduler_policy_state &scheduler,
                        std::size_t existing_streams,
                        const decoder_request &request,
                        std::uint32_t request_record_beats,
                        failure_tracker &failures) {
  const auto resulting_streams = existing_streams + 1;
  if (request.queue_limit_records > fleet.shell.maximum_queue_records ||
      request.queue_limit_records > artifact.queue.maximum_records_per_stream ||
      request.queue_limit_records > scheduler.maximum_records_per_stream) {
    failures.record(rejection_reason::queue_capacity_exceeded,
                    artifact.artifact_id, request.queue_limit_records,
                    std::min({fleet.shell.maximum_queue_records,
                              artifact.queue.maximum_records_per_stream,
                              scheduler.maximum_records_per_stream}));
    return false;
  }
  if (request_record_beats > fleet.shell.maximum_record_beats ||
      request_record_beats > scheduler.maximum_record_beats) {
    failures.record(rejection_reason::payload_too_large, artifact.artifact_id,
                    request_record_beats,
                    std::min(fleet.shell.maximum_record_beats,
                             scheduler.maximum_record_beats));
    return false;
  }
  if (resulting_streams > artifact.contexts.maximum_contexts) {
    failures.record(rejection_reason::context_capacity_exceeded,
                    artifact.artifact_id, resulting_streams,
                    artifact.contexts.maximum_contexts);
    return false;
  }
  if (resulting_streams > artifact.queue.maximum_streams ||
      resulting_streams > scheduler.maximum_streams) {
    failures.record(
        rejection_reason::stream_capacity_exceeded, artifact.artifact_id,
        resulting_streams,
        std::min(artifact.queue.maximum_streams, scheduler.maximum_streams));
    return false;
  }
  if (existing_streams != 0 && (!request.allow_time_sharing ||
                                artifact.queue.kind != queue_kind::bounded ||
                                scheduler.kind != queue_kind::bounded)) {
    failures.record(rejection_reason::time_sharing_disallowed,
                    artifact.artifact_id);
    return false;
  }
  if (scheduler.maximum_streams == 0 ||
      scheduler.maximum_records_per_stream == 0 ||
      scheduler.maximum_record_beats == 0 ||
      scheduler.service_interval_cycles == 0 ||
      (scheduler.kind == queue_kind::exclusive &&
       scheduler.maximum_streams != 1)) {
    failures.record(rejection_reason::queue_model_invalid,
                    artifact.artifact_id);
    return false;
  }
  return true;
}

std::vector<admitted_route_state>
all_reserved_routes(const loaded_service_state &service) {
  auto routes = service.admitted_routes;
  routes.insert(routes.end(), service.fallback_reservations.begin(),
                service.fallback_reservations.end());
  return routes;
}

bool evaluate_loaded(
    const fleet_snapshot &fleet, const decoder_contract &artifact,
    const loaded_service_state &service, const decoder_request &request,
    std::uint32_t request_record_beats, std::uint16_t excluded_coprocessor,
    std::uint16_t required_coprocessor, failure_tracker &failures,
    evaluated_candidate &candidate) {
  if (service.health != service_health::healthy) {
    failures.record(rejection_reason::service_unhealthy, service.service_id);
    return false;
  }
  if (service.generation == 0) {
    failures.record(rejection_reason::service_generation_invalid,
                    service.service_id);
    return false;
  }
  const auto *slot = find_slot(fleet, service.slot_id);
  if (slot == nullptr || slot->fpga_id != fleet.shell.fpga_id ||
      slot->service_endpoint_id != service.endpoint_id ||
      !slot->loaded_service_id.has_value() ||
      *slot->loaded_service_id != service.service_id ||
      !contains(artifact.slot_classes, slot->slot_class)) {
    failures.record(rejection_reason::slot_class_incompatible,
                    service.service_id);
    return false;
  }
  if (!fits(artifact.resources, slot->capacity)) {
    failures.record(rejection_reason::resource_capacity_exceeded,
                    service.service_id);
    return false;
  }
  const coprocessor_provider_state *coprocessor = nullptr;
  if (artifact.auxiliary.kind == auxiliary_kind::hard_cpu &&
      (artifact.auxiliary.resource_id.empty() ||
       !contains(slot->auxiliary_resources, artifact.auxiliary.resource_id))) {
    failures.record(rejection_reason::auxiliary_unavailable,
                    service.service_id);
    return false;
  }
  if (artifact.auxiliary.kind == auxiliary_kind::coprocessor) {
    coprocessor = select_coprocessor(fleet, artifact, *slot, &service,
                                     excluded_coprocessor, required_coprocessor,
                                     failures);
    if (coprocessor == nullptr) {
      return false;
    }
  }

  const auto reserved = all_reserved_routes(service);
  if (!validate_scheduler(fleet, artifact, service.scheduler, reserved.size(),
                          request, request_record_beats, failures)) {
    return false;
  }

  std::uint32_t maximum_queue_records = request.queue_limit_records;
  for (const auto &route : reserved) {
    maximum_queue_records =
        std::max(maximum_queue_records, route.queue_limit_records);
  }
  const auto resulting_streams = reserved.size() + 1;

  const auto *source = find_endpoint(fleet, request.source_endpoint_id);
  const auto *correction = find_endpoint(fleet, request.correction_endpoint_id);
  admission_failure timing_failure;
  if (!compose_timing(fleet, artifact, service.scheduler, resulting_streams,
                      maximum_queue_records, *source, *correction,
                      request.deadline_ns, candidate.plan.timing,
                      timing_failure)) {
    failures.record(timing_failure.reason, timing_failure.subject,
                    timing_failure.observed, timing_failure.limit);
    return false;
  }

  candidate.minimum_slack_ns = candidate.plan.timing.slack_ns;
  for (const auto &route : reserved) {
    const auto *old_source = find_endpoint(fleet, route.source_endpoint_id);
    const auto *old_correction =
        find_endpoint(fleet, route.correction_endpoint_id);
    if (old_source == nullptr || old_correction == nullptr) {
      failures.record(rejection_reason::endpoint_unauthorized,
                      service.service_id);
      return false;
    }
    timing_composition old_timing;
    if (!compose_timing(fleet, artifact, service.scheduler, resulting_streams,
                        maximum_queue_records, *old_source, *old_correction,
                        route.deadline_ns, old_timing, timing_failure)) {
      failures.record(timing_failure.reason, service.service_id,
                      timing_failure.observed, timing_failure.limit);
      return false;
    }
    candidate.minimum_slack_ns =
        std::min(candidate.minimum_slack_ns, old_timing.slack_ns);
  }

  candidate.plan.kind = reserved.empty() ? candidate_kind::loaded_dedicated
                                         : candidate_kind::loaded_shared;
  candidate.plan.artifact_id = artifact.artifact_id;
  candidate.plan.service_id = service.service_id;
  candidate.plan.slot_id = service.slot_id;
  candidate.plan.physical_slot = slot->physical_slot;
  candidate.plan.endpoint_id = service.endpoint_id;
  candidate.plan.service_generation = service.generation;
  candidate.plan.output_window_rounds = artifact.timing.output_window_rounds;
  candidate.plan.scheduler = service.scheduler;
  if (coprocessor != nullptr) {
    candidate.plan.coprocessor = coprocessor_selection{
        artifact.auxiliary.coprocessor->logical_port,
        coprocessor->endpoint_id,
        coprocessor->endpoint_generation,
        coprocessor->stream_abi,
        coprocessor->mmio_abi,
        coprocessor->runtime_abi,
        coprocessor->firmware_abi,
        coprocessor->image_identity,
        coprocessor->maximum_packet_beats,
        service.coprocessor->binding_generation,
    };
  }
  candidate.stable_key =
      service.service_id +
      (coprocessor == nullptr
           ? ""
           : "/coprocessor-" + std::to_string(coprocessor->endpoint_id));
  if (artifact.auxiliary.kind == auxiliary_kind::hard_cpu &&
      artifact.auxiliary.exclusive) {
    candidate.exclusive_auxiliary = artifact.auxiliary.resource_id;
  }
  return true;
}

bool slot_matches(const fleet_snapshot &fleet, const decoder_contract &artifact,
                  const slot_state &slot, const std::string &excluded_slot,
                  const std::string &excluded_auxiliary,
                  failure_tracker &failures) {
  if (!excluded_slot.empty() && slot.slot_id == excluded_slot) {
    return false;
  }
  if (!slot.available || slot.loaded_service_id.has_value() ||
      slot.fpga_id != fleet.shell.fpga_id || slot.service_endpoint_id == 0) {
    failures.record(rejection_reason::slot_class_incompatible, slot.slot_id);
    return false;
  }
  if (!contains(artifact.slot_classes, slot.slot_class)) {
    failures.record(rejection_reason::slot_class_incompatible, slot.slot_id);
    return false;
  }
  if (!fits(artifact.resources, slot.capacity)) {
    failures.record(rejection_reason::resource_capacity_exceeded, slot.slot_id);
    return false;
  }
  if (artifact.auxiliary.kind == auxiliary_kind::hard_cpu) {
    if (artifact.auxiliary.resource_id.empty() ||
        !contains(slot.auxiliary_resources, artifact.auxiliary.resource_id) ||
        (artifact.auxiliary.exclusive &&
         artifact.auxiliary.resource_id == excluded_auxiliary)) {
      failures.record(rejection_reason::auxiliary_unavailable, slot.slot_id);
      return false;
    }
  }
  return true;
}

bool evaluate_placement(const fleet_snapshot &fleet,
                        const decoder_contract &artifact,
                        const slot_state &slot, const decoder_request &request,
                        std::uint32_t request_record_beats,
                        std::uint16_t excluded_coprocessor,
                        std::uint16_t required_coprocessor,
                        failure_tracker &failures,
                        evaluated_candidate &candidate) {
  const coprocessor_provider_state *coprocessor = nullptr;
  if (artifact.auxiliary.kind == auxiliary_kind::coprocessor) {
    coprocessor =
        select_coprocessor(fleet, artifact, slot, nullptr, excluded_coprocessor,
                           required_coprocessor, failures);
    if (coprocessor == nullptr) {
      return false;
    }
  }
  scheduler_policy_state scheduler;
  scheduler.kind =
      request.allow_time_sharing && artifact.queue.kind == queue_kind::bounded
          ? queue_kind::bounded
          : queue_kind::exclusive;
  scheduler.maximum_streams = scheduler.kind == queue_kind::bounded
                                  ? artifact.queue.maximum_streams
                                  : 1;
  scheduler.maximum_records_per_stream =
      artifact.queue.maximum_records_per_stream;
  scheduler.maximum_record_beats = request_record_beats;
  if (!ceiling_divide(fleet.shell.clock_hz,
                      artifact.timing.service_rate_records_per_second,
                      scheduler.service_interval_cycles) ||
      scheduler.service_interval_cycles == 0) {
    failures.record(rejection_reason::timing_bound_missing,
                    artifact.artifact_id);
    return false;
  }
  if (!validate_scheduler(fleet, artifact, scheduler, 0, request,
                          request_record_beats, failures)) {
    return false;
  }

  const auto *source = find_endpoint(fleet, request.source_endpoint_id);
  const auto *correction = find_endpoint(fleet, request.correction_endpoint_id);
  admission_failure timing_failure;
  if (!compose_timing(fleet, artifact, scheduler, 1,
                      request.queue_limit_records, *source, *correction,
                      request.deadline_ns, candidate.plan.timing,
                      timing_failure)) {
    failures.record(timing_failure.reason, timing_failure.subject,
                    timing_failure.observed, timing_failure.limit);
    return false;
  }

  candidate.plan.kind = candidate_kind::cached_placement;
  candidate.plan.artifact_id = artifact.artifact_id;
  candidate.plan.slot_id = slot.slot_id;
  candidate.plan.physical_slot = slot.physical_slot;
  candidate.plan.endpoint_id = slot.service_endpoint_id;
  candidate.plan.output_window_rounds = artifact.timing.output_window_rounds;
  candidate.plan.scheduler = scheduler;
  if (coprocessor != nullptr) {
    candidate.plan.coprocessor = coprocessor_selection{
        artifact.auxiliary.coprocessor->logical_port,
        coprocessor->endpoint_id,
        coprocessor->endpoint_generation,
        coprocessor->stream_abi,
        coprocessor->mmio_abi,
        coprocessor->runtime_abi,
        coprocessor->firmware_abi,
        coprocessor->image_identity,
        coprocessor->maximum_packet_beats,
        0,
    };
  }
  candidate.minimum_slack_ns = candidate.plan.timing.slack_ns;
  candidate.stable_key =
      artifact.artifact_id + "/" + slot.slot_id +
      (coprocessor == nullptr
           ? ""
           : "/coprocessor-" + std::to_string(coprocessor->endpoint_id));
  if (artifact.auxiliary.kind == auxiliary_kind::hard_cpu &&
      artifact.auxiliary.exclusive) {
    candidate.exclusive_auxiliary = artifact.auxiliary.resource_id;
  }
  return true;
}

int kind_rank(candidate_kind kind) {
  switch (kind) {
  case candidate_kind::loaded_dedicated:
    return 0;
  case candidate_kind::loaded_shared:
    return 1;
  case candidate_kind::cached_placement:
    return 2;
  }
  return 3;
}

void sort_candidates(std::vector<evaluated_candidate> &candidates) {
  std::sort(candidates.begin(), candidates.end(),
            [](const auto &left, const auto &right) {
              return std::make_tuple(kind_rank(left.plan.kind),
                                     std::numeric_limits<std::uint64_t>::max() -
                                         left.minimum_slack_ns,
                                     left.stable_key) <
                     std::make_tuple(kind_rank(right.plan.kind),
                                     std::numeric_limits<std::uint64_t>::max() -
                                         right.minimum_slack_ns,
                                     right.stable_key);
            });
}

std::vector<evaluated_candidate> collect_candidates(
    const fleet_snapshot &fleet, const decoder_request &request,
    const std::vector<std::string> &decoder_classes,
    const std::vector<std::string> &quality_classes,
    const std::string &excluded_slot, std::uint32_t excluded_endpoint,
    const std::string &excluded_auxiliary, std::uint16_t excluded_coprocessor,
    failure_tracker &failures) {
  std::vector<evaluated_candidate> candidates;
  std::uint32_t request_record_beats = 0;
  if (!record_beats(request.maximum_syndrome_payload_bytes,
                    request_record_beats)) {
    failures.record(rejection_reason::payload_too_large, "request");
    return candidates;
  }

  for (const auto &service : fleet.services) {
    if (service.endpoint_id == excluded_endpoint ||
        (!excluded_slot.empty() && service.slot_id == excluded_slot)) {
      continue;
    }
    const auto *artifact = find_artifact(fleet, service.artifact_id);
    if (artifact == nullptr) {
      failures.record(rejection_reason::artifact_not_found,
                      service.artifact_id);
      continue;
    }
    if (!artifact_matches(*artifact, request, decoder_classes, quality_classes,
                          failures)) {
      continue;
    }
    if (artifact->shell_compatibility_id != fleet.shell.compatibility_id) {
      failures.record(rejection_reason::shell_incompatible,
                      artifact->artifact_id);
      continue;
    }
    if (!contains(artifact->targets, fleet.shell.target)) {
      failures.record(rejection_reason::target_incompatible,
                      artifact->artifact_id);
      continue;
    }
    if (artifact->auxiliary.kind == auxiliary_kind::hard_cpu &&
        artifact->auxiliary.exclusive &&
        artifact->auxiliary.resource_id == excluded_auxiliary) {
      failures.record(rejection_reason::auxiliary_unavailable,
                      service.service_id);
      continue;
    }
    evaluated_candidate candidate;
    if (evaluate_loaded(fleet, *artifact, service, request,
                        request_record_beats, excluded_coprocessor,
                        service.coprocessor.has_value()
                            ? service.coprocessor->endpoint_id
                            : 0,
                        failures, candidate)) {
      candidates.push_back(std::move(candidate));
    }
  }

  for (const auto &artifact : fleet.artifacts) {
    if (!artifact_matches(artifact, request, decoder_classes, quality_classes,
                          failures)) {
      continue;
    }
    if (artifact.shell_compatibility_id != fleet.shell.compatibility_id) {
      failures.record(rejection_reason::shell_incompatible,
                      artifact.artifact_id);
      continue;
    }
    if (!contains(artifact.targets, fleet.shell.target)) {
      failures.record(rejection_reason::target_incompatible,
                      artifact.artifact_id);
      continue;
    }
    for (const auto &slot : fleet.slots) {
      if (!slot_matches(fleet, artifact, slot, excluded_slot,
                        excluded_auxiliary, failures)) {
        continue;
      }
      const auto evaluate_provider = [&](std::uint16_t endpoint_id) {
        evaluated_candidate candidate;
        if (evaluate_placement(fleet, artifact, slot, request,
                               request_record_beats, excluded_coprocessor,
                               endpoint_id, failures, candidate)) {
          candidates.push_back(std::move(candidate));
        }
      };
      if (artifact.auxiliary.kind == auxiliary_kind::coprocessor &&
          !fleet.coprocessors.empty()) {
        for (const auto &provider : fleet.coprocessors) {
          evaluate_provider(provider.endpoint_id);
        }
      } else {
        evaluate_provider(0);
      }
    }
  }

  sort_candidates(candidates);
  return candidates;
}

bool valid_request(const decoder_request &request) {
  return request.context_id != 0 && !request.code_family.empty() &&
         request.problem_size != 0 && !request.decoder_class.empty() &&
         request.syndrome_schema_id != 0 && request.correction_schema_id != 0 &&
         request.source_endpoint_id != 0 &&
         request.correction_endpoint_id != 0 && request.deadline_ns != 0 &&
         request.queue_limit_records != 0 &&
         request.initial_route_version != 0 &&
         (!request.fallback.required ||
          !request.fallback.decoder_classes.empty());
}

} // namespace

const char *to_string(rejection_reason reason) noexcept {
  switch (reason) {
  case rejection_reason::none:
    return "none";
  case rejection_reason::invalid_request:
    return "invalid_request";
  case rejection_reason::source_endpoint_not_found:
    return "source_endpoint_not_found";
  case rejection_reason::correction_endpoint_not_found:
    return "correction_endpoint_not_found";
  case rejection_reason::endpoint_unauthorized:
    return "endpoint_unauthorized";
  case rejection_reason::endpoint_schema_mismatch:
    return "endpoint_schema_mismatch";
  case rejection_reason::endpoint_timing_unbounded:
    return "endpoint_timing_unbounded";
  case rejection_reason::artifact_not_found:
    return "artifact_not_found";
  case rejection_reason::code_family_mismatch:
    return "code_family_mismatch";
  case rejection_reason::problem_size_unsupported:
    return "problem_size_unsupported";
  case rejection_reason::decoder_class_mismatch:
    return "decoder_class_mismatch";
  case rejection_reason::quality_class_disallowed:
    return "quality_class_disallowed";
  case rejection_reason::syndrome_schema_mismatch:
    return "syndrome_schema_mismatch";
  case rejection_reason::correction_schema_mismatch:
    return "correction_schema_mismatch";
  case rejection_reason::payload_too_large:
    return "payload_too_large";
  case rejection_reason::shell_incompatible:
    return "shell_incompatible";
  case rejection_reason::target_incompatible:
    return "target_incompatible";
  case rejection_reason::slot_class_incompatible:
    return "slot_class_incompatible";
  case rejection_reason::resource_capacity_exceeded:
    return "resource_capacity_exceeded";
  case rejection_reason::auxiliary_unavailable:
    return "auxiliary_unavailable";
  case rejection_reason::coprocessor_unavailable:
    return "coprocessor_unavailable";
  case rejection_reason::coprocessor_incompatible:
    return "coprocessor_incompatible";
  case rejection_reason::coprocessor_unhealthy:
    return "coprocessor_unhealthy";
  case rejection_reason::coprocessor_faulted:
    return "coprocessor_faulted";
  case rejection_reason::coprocessor_occupied:
    return "coprocessor_occupied";
  case rejection_reason::coprocessor_generation_invalid:
    return "coprocessor_generation_invalid";
  case rejection_reason::service_unhealthy:
    return "service_unhealthy";
  case rejection_reason::service_generation_invalid:
    return "service_generation_invalid";
  case rejection_reason::context_capacity_exceeded:
    return "context_capacity_exceeded";
  case rejection_reason::time_sharing_disallowed:
    return "time_sharing_disallowed";
  case rejection_reason::stream_capacity_exceeded:
    return "stream_capacity_exceeded";
  case rejection_reason::queue_capacity_exceeded:
    return "queue_capacity_exceeded";
  case rejection_reason::queue_model_invalid:
    return "queue_model_invalid";
  case rejection_reason::frame_capacity_exceeded:
    return "frame_capacity_exceeded";
  case rejection_reason::timing_bound_missing:
    return "timing_bound_missing";
  case rejection_reason::timing_overflow:
    return "timing_overflow";
  case rejection_reason::deadline_not_met:
    return "deadline_not_met";
  case rejection_reason::fallback_unavailable:
    return "fallback_unavailable";
  }
  return "unknown";
}

admission_result admission_planner::plan(const fleet_snapshot &fleet,
                                         const decoder_request &request) const {
  if (!valid_request(request) || fleet.shell.fpga_id.empty() ||
      fleet.shell.maximum_route_capabilities == 0) {
    return {std::nullopt, {rejection_reason::invalid_request, "request"}};
  }

  const auto *source = find_endpoint(fleet, request.source_endpoint_id);
  if (source == nullptr) {
    return {std::nullopt,
            {rejection_reason::source_endpoint_not_found,
             std::to_string(request.source_endpoint_id)}};
  }
  const auto *correction = find_endpoint(fleet, request.correction_endpoint_id);
  if (correction == nullptr) {
    return {std::nullopt,
            {rejection_reason::correction_endpoint_not_found,
             std::to_string(request.correction_endpoint_id)}};
  }
  if (!source->may_source_syndromes || !correction->may_receive_corrections) {
    return {std::nullopt,
            {rejection_reason::endpoint_unauthorized,
             !source->may_source_syndromes
                 ? std::to_string(source->endpoint_id)
                 : std::to_string(correction->endpoint_id)}};
  }
  if (!contains(source->syndrome_schema_ids, request.syndrome_schema_id) ||
      !contains(correction->correction_schema_ids,
                request.correction_schema_id)) {
    return {std::nullopt,
            {rejection_reason::endpoint_schema_mismatch,
             !contains(source->syndrome_schema_ids, request.syndrome_schema_id)
                 ? std::to_string(source->endpoint_id)
                 : std::to_string(correction->endpoint_id)}};
  }
  if (correction->requires_resident_frame &&
      (request.resident_frame_qubits == 0 ||
       request.resident_frame_qubits > correction->maximum_frame_qubits)) {
    return {std::nullopt,
            {rejection_reason::frame_capacity_exceeded,
             std::to_string(correction->endpoint_id),
             request.resident_frame_qubits, correction->maximum_frame_qubits}};
  }

  std::set<std::uint32_t> installed_capabilities;
  for (const auto &service : fleet.services) {
    for (const auto &route : service.admitted_routes) {
      installed_capabilities.insert(route.hardware_capability_id);
    }
    for (const auto &route : service.fallback_reservations) {
      installed_capabilities.insert(route.hardware_capability_id);
    }
  }
  if (installed_capabilities.size() >= fleet.shell.maximum_route_capabilities) {
    return {std::nullopt,
            {rejection_reason::stream_capacity_exceeded, "route_table",
             installed_capabilities.size(),
             fleet.shell.maximum_route_capabilities}};
  }

  failure_tracker primary_failures;
  const std::vector<std::string> primary_classes{request.decoder_class};
  auto primary_candidates = collect_candidates(fleet, request, primary_classes,
                                               request.quality_classes, {}, 0,
                                               {}, 0, primary_failures);
  if (primary_candidates.empty()) {
    return {std::nullopt, primary_failures.failure};
  }

  for (const auto &primary : primary_candidates) {
    admission_plan accepted{primary.plan, std::nullopt,
                            primary.plan.output_window_rounds};
    if (!request.fallback.required) {
      return {accepted, {}};
    }

    failure_tracker fallback_failures;
    auto fallback_candidates = collect_candidates(
        fleet, request, request.fallback.decoder_classes,
        request.fallback.quality_classes, primary.plan.slot_id,
        primary.plan.endpoint_id, primary.exclusive_auxiliary,
        primary.plan.coprocessor.has_value()
            ? primary.plan.coprocessor->endpoint_id
            : 0,
        fallback_failures);
    if (!fallback_candidates.empty()) {
      accepted.fallback = fallback_candidates.front().plan;
      accepted.route_output_window_rounds =
          std::max(accepted.route_output_window_rounds,
                   accepted.fallback->output_window_rounds);
      return {accepted, {}};
    }
    primary_failures.record(fallback_failures.failure.reason,
                            "fallback:" + fallback_failures.failure.subject,
                            fallback_failures.failure.observed,
                            fallback_failures.failure.limit);
  }

  if (primary_failures.failure.reason == rejection_reason::none) {
    primary_failures.record(rejection_reason::fallback_unavailable, "fallback");
  }
  return {std::nullopt, primary_failures.failure};
}

} // namespace qshell::os
