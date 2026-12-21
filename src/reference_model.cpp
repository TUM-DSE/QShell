#include "qshell/reference_model.hpp"

#include <algorithm>
#include <limits>
#include <stdexcept>

namespace qshell::model {
namespace {

bool service_usable(const service_state &service) {
  return service.available && !service.quarantined &&
         service.endpoint_id != 0 && service.queue_limit_records != 0;
}

} // namespace

std::uint64_t queue_delay_cycles(std::size_t admitted_streams,
                                 std::size_t records_per_stream,
                                 std::size_t max_record_beats,
                                 std::size_t service_interval_cycles,
                                 std::size_t scheduler_latency_cycles,
                                 std::size_t scheduler_record_gap_cycles) {
  if (admitted_streams == 0 || records_per_stream == 0 ||
      max_record_beats == 0 || service_interval_cycles == 0) {
    throw std::invalid_argument("queue bounds must be positive");
  }

  const auto maximum = std::numeric_limits<std::uint64_t>::max();
  if (max_record_beats > maximum - scheduler_record_gap_cycles) {
    throw std::overflow_error("queue record gap overflow");
  }
  const auto record_cycles = std::max(
      max_record_beats + scheduler_record_gap_cycles, service_interval_cycles);
  if (admitted_streams > maximum / records_per_stream) {
    throw std::overflow_error("queue record bound overflow");
  }
  const auto records_ahead = admitted_streams * records_per_stream - 1;
  if (records_ahead > (maximum - scheduler_latency_cycles) / record_cycles) {
    throw std::overflow_error("queue delay bound overflow");
  }
  return records_ahead * record_cycles + scheduler_latency_cycles;
}

void reference_model::assign_failure(failure *target, abi::error_code code,
                                     abi::error_scope scope,
                                     std::uint64_t observed,
                                     std::uint64_t expected) {
  if (target != nullptr) {
    *target = {code, scope, observed, expected};
  }
}

bool reference_model::add_service(const service_state &service,
                                  failure *error) {
  if (service.endpoint_id == 0 || service.queue_limit_records == 0 ||
      service.max_streams == 0 || service.max_record_beats == 0 ||
      service.service_interval_cycles == 0 || service.generation == 0 ||
      (service.policy == queue_policy::exclusive && service.max_streams != 1) ||
      services_.count(service.endpoint_id) != 0) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::quarantine_service, service.endpoint_id,
                   0);
    return false;
  }
  services_.emplace(service.endpoint_id, service);
  scheduler_cursor_.emplace(service.endpoint_id, 0);
  return true;
}

std::size_t
reference_model::admitted_streams(std::uint32_t endpoint_id,
                                  std::uint32_t excluded_capability) const {
  return static_cast<std::size_t>(
      std::count_if(routes_.begin(), routes_.end(), [&](const auto &entry) {
        const auto &[capability, route] = entry;
        if (!route.enabled || capability == excluded_capability) {
          return false;
        }
        return route.active_endpoint_id == endpoint_id ||
               (route.pending_endpoint_id.has_value() &&
                *route.pending_endpoint_id == endpoint_id) ||
               (route.fallback_endpoint_id.has_value() &&
                *route.fallback_endpoint_id == endpoint_id);
      }));
}

bool reference_model::set_service_state(std::uint32_t endpoint_id,
                                        bool available, bool quarantined,
                                        failure *error) {
  auto service = services_.find(endpoint_id);
  if (service == services_.end()) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::quarantine_service, endpoint_id, 0);
    return false;
  }
  service->second.available = available;
  service->second.quarantined = quarantined;
  evaluate_service_triggers(endpoint_id);
  return true;
}

bool reference_model::set_service_generation(std::uint32_t endpoint_id,
                                             std::uint32_t generation,
                                             failure *error) {
  auto service = services_.find(endpoint_id);
  if (service == services_.end() || generation == 0) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::quarantine_service, endpoint_id, 0);
    return false;
  }
  service->second.generation = generation;
  evaluate_service_triggers(endpoint_id);
  return true;
}

bool reference_model::install_route(const route_install &route,
                                    failure *error) {
  const auto service = services_.find(route.decoder_endpoint_id);
  if (route.capability_id == 0 || route.decoder_endpoint_id == 0 ||
      route.source_endpoint_id == 0 || route.correction_endpoint_id == 0 ||
      route.syndrome_schema_id == 0 || route.correction_schema_id == 0 ||
      route.initial_route_version == 0 || route.queue_limit_records == 0 ||
      routes_.count(route.capability_id) != 0) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::disable_route, route.capability_id, 0);
    return false;
  }
  if (service == services_.end() || !service_usable(service->second)) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::disable_route, route.decoder_endpoint_id,
                   0);
    return false;
  }
  if (route.queue_limit_records > service->second.queue_limit_records ||
      admitted_streams(route.decoder_endpoint_id) >=
          service->second.max_streams) {
    assign_failure(error, abi::error_code::queue_overflow,
                   abi::error_scope::disable_route,
                   admitted_streams(route.decoder_endpoint_id),
                   service->second.max_streams);
    return false;
  }
  route_state state;
  state.contract = route;
  state.active_endpoint_id = route.decoder_endpoint_id;
  state.active_version = route.initial_route_version;
  state.active_service_generation = service->second.generation;
  state.expected_round_id = route.initial_round_id;
  routes_.emplace(route.capability_id, state);
  queues_.emplace(route.capability_id, std::deque<abi::record>{});
  return true;
}

bool reference_model::stage_route(std::uint32_t capability_id,
                                  std::uint32_t decoder_endpoint_id,
                                  failure *error) {
  auto route = routes_.find(capability_id);
  const auto service = services_.find(decoder_endpoint_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (service == services_.end() || !service_usable(service->second)) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::disable_route, decoder_endpoint_id, 0);
    return false;
  }
  if (route->second.contract.queue_limit_records >
          service->second.queue_limit_records ||
      (route->second.active_endpoint_id != decoder_endpoint_id &&
       admitted_streams(decoder_endpoint_id, capability_id) >=
           service->second.max_streams)) {
    assign_failure(error, abi::error_code::queue_overflow,
                   abi::error_scope::disable_route,
                   admitted_streams(decoder_endpoint_id, capability_id),
                   service->second.max_streams);
    return false;
  }
  if (route->second.active_version ==
      std::numeric_limits<std::uint32_t>::max()) {
    assign_failure(error, abi::error_code::version_exhausted,
                   abi::error_scope::disable_route,
                   route->second.active_version, 0);
    return false;
  }
  route->second.pending_endpoint_id = decoder_endpoint_id;
  route->second.pending_service_generation = service->second.generation;
  route->second.pending_reason = abi::route_change_reason::planned_rebind;
  return true;
}

bool reference_model::install_fallback(std::uint32_t capability_id,
                                       std::uint32_t decoder_endpoint_id,
                                       failure *error) {
  auto route = routes_.find(capability_id);
  const auto service = services_.find(decoder_endpoint_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (decoder_endpoint_id == 0 ||
      decoder_endpoint_id == route->second.active_endpoint_id ||
      (route->second.pending_endpoint_id.has_value() &&
       *route->second.pending_endpoint_id == decoder_endpoint_id)) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::disable_route, decoder_endpoint_id, 0);
    return false;
  }
  if (service == services_.end() || !service_usable(service->second)) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::disable_route, decoder_endpoint_id, 0);
    return false;
  }
  if (route->second.contract.queue_limit_records >
          service->second.queue_limit_records ||
      admitted_streams(decoder_endpoint_id, capability_id) >=
          service->second.max_streams) {
    assign_failure(error, abi::error_code::queue_overflow,
                   abi::error_scope::disable_route,
                   admitted_streams(decoder_endpoint_id, capability_id),
                   service->second.max_streams);
    return false;
  }
  route->second.fallback_endpoint_id = decoder_endpoint_id;
  route->second.fallback_service_generation = service->second.generation;
  return true;
}

bool reference_model::remove_fallback(std::uint32_t capability_id,
                                      failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (route->second.pending_endpoint_id.has_value() &&
      route->second.pending_reason !=
          abi::route_change_reason::planned_rebind) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  route->second.fallback_endpoint_id.reset();
  route->second.fallback_service_generation = 0;
  return true;
}

void reference_model::commit_pending(route_state &route) {
  route.active_endpoint_id = *route.pending_endpoint_id;
  route.active_service_generation = route.pending_service_generation;
  ++route.active_version;
  route.last_commit_reason = route.pending_reason;
  if (route.pending_reason != abi::route_change_reason::planned_rebind) {
    route.fallback_endpoint_id.reset();
    route.fallback_service_generation = 0;
  }
  route.pending_endpoint_id.reset();
  route.pending_service_generation = 0;
  route.pending_reason = abi::route_change_reason::none;
  ++counters_.route_commits;
}

bool reference_model::trigger_installed_fallback(
    route_state &route, abi::route_change_reason reason, failure *error) {
  if (!route.fallback_endpoint_id.has_value()) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::disable_route,
                   route.contract.capability_id, 0);
    return false;
  }
  const auto endpoint = *route.fallback_endpoint_id;
  const auto service = services_.find(endpoint);
  if (service == services_.end() || !service_usable(service->second) ||
      service->second.generation != route.fallback_service_generation) {
    assign_failure(error, abi::error_code::service_unavailable,
                   abi::error_scope::disable_route, endpoint,
                   route.fallback_service_generation);
    return false;
  }
  if (route.active_version == std::numeric_limits<std::uint32_t>::max()) {
    assign_failure(error, abi::error_code::version_exhausted,
                   abi::error_scope::disable_route, route.active_version, 0);
    return false;
  }
  if (route.pending_endpoint_id.has_value()) {
    if (*route.pending_endpoint_id == endpoint &&
        route.pending_service_generation == service->second.generation &&
        route.pending_reason == reason) {
      return true;
    }
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::disable_route,
                   route.contract.capability_id, 0);
    return false;
  }
  route.pending_endpoint_id = endpoint;
  route.pending_service_generation = service->second.generation;
  route.pending_reason = reason;
  if (!route.round_open) {
    commit_pending(route);
  }
  return true;
}

bool reference_model::trigger_fallback(std::uint32_t capability_id,
                                       failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  return trigger_installed_fallback(
      route->second, abi::route_change_reason::explicit_fallback, error);
}

bool reference_model::report_latency_violation(std::uint32_t capability_id,
                                               failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  return trigger_installed_fallback(
      route->second, abi::route_change_reason::latency_threshold, error);
}

bool reference_model::cancel_route_change(std::uint32_t capability_id,
                                          failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  route->second.pending_endpoint_id.reset();
  route->second.pending_service_generation = 0;
  route->second.pending_reason = abi::route_change_reason::none;
  return true;
}

void reference_model::evaluate_service_triggers(std::uint32_t endpoint_id) {
  const auto service = services_.find(endpoint_id);
  if (service == services_.end()) {
    return;
  }
  for (auto &[capability, route] : routes_) {
    (void)capability;
    if (!route.enabled || route.active_endpoint_id != endpoint_id ||
        route.pending_endpoint_id.has_value()) {
      continue;
    }
    if (service->second.quarantined) {
      trigger_installed_fallback(route,
                                 abi::route_change_reason::service_quarantined);
    } else if (!service->second.available) {
      trigger_installed_fallback(route,
                                 abi::route_change_reason::service_unavailable);
    } else if (service->second.generation != route.active_service_generation) {
      trigger_installed_fallback(
          route, abi::route_change_reason::service_generation_changed);
    }
  }
}

bool reference_model::remove_route(std::uint32_t capability_id,
                                   failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end()) {
    assign_failure(error, abi::error_code::unknown_capability,
                   abi::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (route->second.round_open) {
    assign_failure(error, abi::error_code::invalid_transition,
                   abi::error_scope::abort_round, capability_id,
                   route->second.expected_round_id);
    return false;
  }
  route->second.enabled = false;
  route->second.pending_endpoint_id.reset();
  route->second.pending_service_generation = 0;
  route->second.pending_reason = abi::route_change_reason::none;
  route->second.fallback_endpoint_id.reset();
  route->second.fallback_service_generation = 0;
  route->second.last_commit_reason = abi::route_change_reason::none;
  return true;
}

dispatch_result reference_model::reject_syndrome(abi::error_code code,
                                                 std::uint64_t observed,
                                                 std::uint64_t expected) {
  ++counters_.ingress_rejected;
  if (code == abi::error_code::queue_overflow) {
    ++counters_.queue_overflows;
  }
  return {false, {}, {code, abi::error_scope::drop_record, observed, expected}};
}

dispatch_result reference_model::reject_correction(abi::error_code code,
                                                   std::uint64_t observed,
                                                   std::uint64_t expected) {
  ++counters_.corrections_rejected;
  return {false, {}, {code, abi::error_scope::drop_record, observed, expected}};
}

dispatch_result reference_model::accept_syndrome(const abi::record &input) {
  if (input.header.type != abi::record_class::syndrome) {
    return reject_syndrome(
        abi::error_code::unknown_record_class,
        static_cast<std::uint8_t>(input.header.type),
        static_cast<std::uint8_t>(abi::record_class::syndrome));
  }
  auto route_it = routes_.find(input.header.route_capability_id);
  if (route_it == routes_.end()) {
    return reject_syndrome(abi::error_code::unknown_capability,
                           input.header.route_capability_id, 0);
  }
  route_state &route = route_it->second;
  if (!route.enabled) {
    return reject_syndrome(abi::error_code::route_disabled,
                           input.header.route_capability_id, 0);
  }
  if (input.header.route_version != 0) {
    return reject_syndrome(abi::error_code::ingress_route_version_nonzero,
                           input.header.route_version, 0);
  }
  if (input.header.source_endpoint_id != route.contract.source_endpoint_id) {
    return reject_syndrome(abi::error_code::source_mismatch,
                           input.header.source_endpoint_id,
                           route.contract.source_endpoint_id);
  }
  if (input.header.destination_endpoint_id != 0) {
    return reject_syndrome(abi::error_code::correction_destination_mismatch,
                           input.header.destination_endpoint_id, 0);
  }
  if (input.header.context_id != route.contract.context_id) {
    return reject_syndrome(abi::error_code::context_mismatch,
                           input.header.context_id, route.contract.context_id);
  }
  if (input.header.schema_id != route.contract.syndrome_schema_id) {
    return reject_syndrome(abi::error_code::schema_mismatch,
                           input.header.schema_id,
                           route.contract.syndrome_schema_id);
  }
  if (input.header.round_id != route.expected_round_id) {
    return reject_syndrome(abi::error_code::round_replay, input.header.round_id,
                           route.expected_round_id);
  }
  if (input.header.record_sequence != route.expected_syndrome_sequence) {
    return reject_syndrome(abi::error_code::sequence_mismatch,
                           input.header.record_sequence,
                           route.expected_syndrome_sequence);
  }

  const auto service_it = services_.find(route.active_endpoint_id);
  if (service_it == services_.end() || !service_it->second.available) {
    return reject_syndrome(abi::error_code::service_unavailable,
                           route.active_endpoint_id, 0);
  }
  if (service_it->second.generation != route.active_service_generation) {
    return reject_syndrome(abi::error_code::service_unavailable,
                           service_it->second.generation,
                           route.active_service_generation);
  }
  if (service_it->second.quarantined) {
    return reject_syndrome(abi::error_code::service_quarantined,
                           route.active_endpoint_id, 0);
  }
  auto &queue = queues_.at(route.contract.capability_id);
  const auto route_queued = queue.size();
  if (route_queued >= service_it->second.queue_limit_records ||
      route_queued >= route.contract.queue_limit_records) {
    return reject_syndrome(
        abi::error_code::queue_overflow, route_queued,
        std::min<std::size_t>(service_it->second.queue_limit_records,
                              route.contract.queue_limit_records));
  }

  if (!route.round_open) {
    route.round_open = true;
    route.open_owner = {route.expected_round_id, route.active_version,
                        route.active_endpoint_id, 0, false};
  }

  abi::record forwarded = input;
  forwarded.header.destination_endpoint_id = route.active_endpoint_id;
  forwarded.header.route_version = route.active_version;
  queue.push_back(forwarded);
  ++route.expected_syndrome_sequence;
  ++counters_.ingress_accepted;

  if ((input.header.flags & abi::flag_end_of_round) != 0) {
    route.retained.push_back(route.open_owner);
    route.round_open = false;
    route.expected_syndrome_sequence = 0;
    ++route.expected_round_id;

    const std::size_t retain =
        static_cast<std::size_t>(route.contract.output_window_rounds) + 1;
    while (route.retained.size() > retain) {
      route.retained.pop_front();
    }

    if (route.pending_endpoint_id.has_value()) {
      commit_pending(route);
    }
  }

  return {true, std::move(forwarded), {}};
}

dispatch_result reference_model::accept_correction(const abi::record &input) {
  if (input.header.type != abi::record_class::correction) {
    return reject_correction(
        abi::error_code::unknown_record_class,
        static_cast<std::uint8_t>(input.header.type),
        static_cast<std::uint8_t>(abi::record_class::correction));
  }
  auto route_it = routes_.find(input.header.route_capability_id);
  if (route_it == routes_.end()) {
    return reject_correction(abi::error_code::unknown_capability,
                             input.header.route_capability_id, 0);
  }
  route_state &route = route_it->second;
  auto owner =
      std::find_if(route.retained.begin(), route.retained.end(),
                   [&](const ownership &candidate) {
                     return candidate.round_id == input.header.round_id;
                   });
  if (owner == route.retained.end()) {
    return reject_correction(abi::error_code::stale_correction,
                             input.header.round_id, input.header.route_version);
  }
  if (input.header.route_version != owner->route_version) {
    return reject_correction(abi::error_code::correction_version_mismatch,
                             input.header.route_version, owner->route_version);
  }
  if (owner->correction_closed) {
    return reject_correction(abi::error_code::correction_duplicate,
                             input.header.record_sequence,
                             owner->expected_correction_sequence);
  }
  if (input.header.context_id != route.contract.context_id) {
    return reject_correction(abi::error_code::context_mismatch,
                             input.header.context_id,
                             route.contract.context_id);
  }
  if (input.header.source_endpoint_id != owner->decoder_endpoint_id) {
    return reject_correction(abi::error_code::correction_producer_mismatch,
                             input.header.source_endpoint_id,
                             owner->decoder_endpoint_id);
  }
  if (input.header.destination_endpoint_id !=
      route.contract.correction_endpoint_id) {
    return reject_correction(abi::error_code::correction_destination_mismatch,
                             input.header.destination_endpoint_id,
                             route.contract.correction_endpoint_id);
  }
  if (input.header.schema_id != route.contract.correction_schema_id) {
    return reject_correction(abi::error_code::correction_schema_mismatch,
                             input.header.schema_id,
                             route.contract.correction_schema_id);
  }
  if (input.header.record_sequence != owner->expected_correction_sequence) {
    return reject_correction(abi::error_code::sequence_mismatch,
                             input.header.record_sequence,
                             owner->expected_correction_sequence);
  }

  ++owner->expected_correction_sequence;
  if ((input.header.flags & abi::flag_end_of_round) != 0) {
    owner->correction_closed = true;
  }
  ++counters_.corrections_accepted;
  return {true, input, {}};
}

std::optional<abi::record>
reference_model::schedule_next(std::uint32_t decoder_endpoint_id) {
  if (services_.count(decoder_endpoint_id) == 0) {
    return std::nullopt;
  }

  const auto cursor = scheduler_cursor_[decoder_endpoint_id];
  auto selected = queues_.end();
  for (auto queue = queues_.upper_bound(cursor); queue != queues_.end();
       ++queue) {
    if (!queue->second.empty() &&
        queue->second.front().header.destination_endpoint_id ==
            decoder_endpoint_id) {
      selected = queue;
      break;
    }
  }
  if (selected == queues_.end()) {
    for (auto queue = queues_.begin();
         queue != queues_.end() && queue->first <= cursor; ++queue) {
      if (!queue->second.empty() &&
          queue->second.front().header.destination_endpoint_id ==
              decoder_endpoint_id) {
        selected = queue;
        break;
      }
    }
  }
  if (selected == queues_.end()) {
    return std::nullopt;
  }

  scheduler_cursor_[decoder_endpoint_id] = selected->first;
  abi::record result = std::move(selected->second.front());
  selected->second.pop_front();
  return result;
}

std::optional<std::uint32_t>
reference_model::active_endpoint(std::uint32_t capability_id) const {
  const auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    return std::nullopt;
  }
  return route->second.active_endpoint_id;
}

std::optional<std::uint32_t>
reference_model::active_version(std::uint32_t capability_id) const {
  const auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    return std::nullopt;
  }
  return route->second.active_version;
}

std::optional<std::uint32_t>
reference_model::fallback_endpoint(std::uint32_t capability_id) const {
  const auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled) {
    return std::nullopt;
  }
  return route->second.fallback_endpoint_id;
}

std::optional<abi::route_change_reason>
reference_model::pending_reason(std::uint32_t capability_id) const {
  const auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled ||
      !route->second.pending_endpoint_id.has_value()) {
    return std::nullopt;
  }
  return route->second.pending_reason;
}

std::optional<abi::route_change_reason>
reference_model::last_commit_reason(std::uint32_t capability_id) const {
  const auto route = routes_.find(capability_id);
  if (route == routes_.end() || !route->second.enabled ||
      route->second.last_commit_reason == abi::route_change_reason::none) {
    return std::nullopt;
  }
  return route->second.last_commit_reason;
}

std::size_t
reference_model::queued_records(std::uint32_t decoder_endpoint_id) const {
  std::size_t result = 0;
  for (const auto &[capability, queue] : queues_) {
    (void)capability;
    result += static_cast<std::size_t>(std::count_if(
        queue.begin(), queue.end(), [&](const abi::record &record) {
          return record.header.destination_endpoint_id == decoder_endpoint_id;
        }));
  }
  return result;
}

void reference_model::reset_epoch() {
  routes_.clear();
  services_.clear();
  queues_.clear();
  scheduler_cursor_.clear();
  counters_ = {};
}

} // namespace qshell::model
