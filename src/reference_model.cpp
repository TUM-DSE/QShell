#include "qshell/reference_model.hpp"

#include <algorithm>
#include <limits>

namespace qshell::model {
namespace {

bool service_usable(const service_state &service) {
  return service.available && !service.quarantined &&
         service.endpoint_id != 0 && service.queue_limit_records != 0;
}

} // namespace

void reference_model::assign_failure(failure *target, abi_v2::error_code code,
                                     abi_v2::error_scope scope,
                                     std::uint64_t observed,
                                     std::uint64_t expected) {
  if (target != nullptr) {
    *target = {code, scope, observed, expected};
  }
}

bool reference_model::add_service(const service_state &service,
                                  failure *error) {
  if (service.endpoint_id == 0 || service.queue_limit_records == 0 ||
      services_.count(service.endpoint_id) != 0) {
    assign_failure(error, abi_v2::error_code::invalid_transition,
                   abi_v2::error_scope::quarantine_service, service.endpoint_id,
                   0);
    return false;
  }
  services_.emplace(service.endpoint_id, service);
  queues_.emplace(service.endpoint_id, std::deque<abi_v2::record>{});
  return true;
}

bool reference_model::set_service_state(std::uint32_t endpoint_id,
                                        bool available, bool quarantined,
                                        failure *error) {
  auto service = services_.find(endpoint_id);
  if (service == services_.end()) {
    assign_failure(error, abi_v2::error_code::service_unavailable,
                   abi_v2::error_scope::quarantine_service, endpoint_id, 0);
    return false;
  }
  service->second.available = available;
  service->second.quarantined = quarantined;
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
    assign_failure(error, abi_v2::error_code::invalid_transition,
                   abi_v2::error_scope::disable_route, route.capability_id, 0);
    return false;
  }
  if (service == services_.end() || !service_usable(service->second)) {
    assign_failure(error, abi_v2::error_code::service_unavailable,
                   abi_v2::error_scope::disable_route,
                   route.decoder_endpoint_id, 0);
    return false;
  }
  route_state state;
  state.contract = route;
  state.active_endpoint_id = route.decoder_endpoint_id;
  state.active_version = route.initial_route_version;
  state.expected_round_id = route.initial_round_id;
  routes_.emplace(route.capability_id, state);
  return true;
}

bool reference_model::stage_route(std::uint32_t capability_id,
                                  std::uint32_t decoder_endpoint_id,
                                  failure *error) {
  auto route = routes_.find(capability_id);
  const auto service = services_.find(decoder_endpoint_id);
  if (route == routes_.end() || !route->second.enabled) {
    assign_failure(error, abi_v2::error_code::unknown_capability,
                   abi_v2::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (service == services_.end() || !service_usable(service->second)) {
    assign_failure(error, abi_v2::error_code::service_unavailable,
                   abi_v2::error_scope::disable_route, decoder_endpoint_id, 0);
    return false;
  }
  if (route->second.active_version ==
      std::numeric_limits<std::uint32_t>::max()) {
    assign_failure(error, abi_v2::error_code::version_exhausted,
                   abi_v2::error_scope::disable_route,
                   route->second.active_version, 0);
    return false;
  }
  route->second.pending_endpoint_id = decoder_endpoint_id;
  return true;
}

bool reference_model::remove_route(std::uint32_t capability_id,
                                   failure *error) {
  auto route = routes_.find(capability_id);
  if (route == routes_.end()) {
    assign_failure(error, abi_v2::error_code::unknown_capability,
                   abi_v2::error_scope::disable_route, capability_id, 0);
    return false;
  }
  if (route->second.round_open) {
    assign_failure(error, abi_v2::error_code::invalid_transition,
                   abi_v2::error_scope::abort_round, capability_id,
                   route->second.expected_round_id);
    return false;
  }
  route->second.enabled = false;
  route->second.pending_endpoint_id.reset();
  return true;
}

dispatch_result reference_model::reject_syndrome(abi_v2::error_code code,
                                                 std::uint64_t observed,
                                                 std::uint64_t expected) {
  ++counters_.ingress_rejected;
  if (code == abi_v2::error_code::queue_overflow) {
    ++counters_.queue_overflows;
  }
  return {
      false, {}, {code, abi_v2::error_scope::drop_record, observed, expected}};
}

dispatch_result reference_model::reject_correction(abi_v2::error_code code,
                                                   std::uint64_t observed,
                                                   std::uint64_t expected) {
  ++counters_.corrections_rejected;
  return {
      false, {}, {code, abi_v2::error_scope::drop_record, observed, expected}};
}

dispatch_result reference_model::accept_syndrome(const abi_v2::record &input) {
  if (input.header.type != abi_v2::record_class::syndrome) {
    return reject_syndrome(
        abi_v2::error_code::unknown_record_class,
        static_cast<std::uint8_t>(input.header.type),
        static_cast<std::uint8_t>(abi_v2::record_class::syndrome));
  }
  auto route_it = routes_.find(input.header.route_capability_id);
  if (route_it == routes_.end()) {
    return reject_syndrome(abi_v2::error_code::unknown_capability,
                           input.header.route_capability_id, 0);
  }
  route_state &route = route_it->second;
  if (!route.enabled) {
    return reject_syndrome(abi_v2::error_code::route_disabled,
                           input.header.route_capability_id, 0);
  }
  if (input.header.route_version != 0) {
    return reject_syndrome(abi_v2::error_code::ingress_route_version_nonzero,
                           input.header.route_version, 0);
  }
  if (input.header.source_endpoint_id != route.contract.source_endpoint_id) {
    return reject_syndrome(abi_v2::error_code::source_mismatch,
                           input.header.source_endpoint_id,
                           route.contract.source_endpoint_id);
  }
  if (input.header.destination_endpoint_id != 0) {
    return reject_syndrome(abi_v2::error_code::correction_destination_mismatch,
                           input.header.destination_endpoint_id, 0);
  }
  if (input.header.context_id != route.contract.context_id) {
    return reject_syndrome(abi_v2::error_code::context_mismatch,
                           input.header.context_id, route.contract.context_id);
  }
  if (input.header.schema_id != route.contract.syndrome_schema_id) {
    return reject_syndrome(abi_v2::error_code::schema_mismatch,
                           input.header.schema_id,
                           route.contract.syndrome_schema_id);
  }
  if (input.header.round_id != route.expected_round_id) {
    return reject_syndrome(abi_v2::error_code::round_replay,
                           input.header.round_id, route.expected_round_id);
  }
  if (input.header.record_sequence != route.expected_syndrome_sequence) {
    return reject_syndrome(abi_v2::error_code::sequence_mismatch,
                           input.header.record_sequence,
                           route.expected_syndrome_sequence);
  }

  const auto service_it = services_.find(route.active_endpoint_id);
  if (service_it == services_.end() || !service_it->second.available) {
    return reject_syndrome(abi_v2::error_code::service_unavailable,
                           route.active_endpoint_id, 0);
  }
  if (service_it->second.quarantined) {
    return reject_syndrome(abi_v2::error_code::service_quarantined,
                           route.active_endpoint_id, 0);
  }
  auto &queue = queues_.at(route.active_endpoint_id);
  const auto route_queued = static_cast<std::size_t>(std::count_if(
      queue.begin(), queue.end(), [&](const abi_v2::record &queued) {
        return queued.header.route_capability_id ==
               route.contract.capability_id;
      }));
  if (queue.size() >= service_it->second.queue_limit_records ||
      route_queued >= route.contract.queue_limit_records) {
    return reject_syndrome(
        abi_v2::error_code::queue_overflow, route_queued,
        std::min<std::size_t>(service_it->second.queue_limit_records,
                              route.contract.queue_limit_records));
  }

  if (!route.round_open) {
    route.round_open = true;
    route.open_owner = {route.expected_round_id, route.active_version,
                        route.active_endpoint_id, 0, false};
  }

  abi_v2::record forwarded = input;
  forwarded.header.destination_endpoint_id = route.active_endpoint_id;
  forwarded.header.route_version = route.active_version;
  queue.push_back(forwarded);
  ++route.expected_syndrome_sequence;
  ++counters_.ingress_accepted;

  if ((input.header.flags & abi_v2::flag_end_of_round) != 0) {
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
      route.active_endpoint_id = *route.pending_endpoint_id;
      ++route.active_version;
      route.pending_endpoint_id.reset();
      ++counters_.route_commits;
    }
  }

  return {true, std::move(forwarded), {}};
}

dispatch_result
reference_model::accept_correction(const abi_v2::record &input) {
  if (input.header.type != abi_v2::record_class::correction) {
    return reject_correction(
        abi_v2::error_code::unknown_record_class,
        static_cast<std::uint8_t>(input.header.type),
        static_cast<std::uint8_t>(abi_v2::record_class::correction));
  }
  auto route_it = routes_.find(input.header.route_capability_id);
  if (route_it == routes_.end()) {
    return reject_correction(abi_v2::error_code::unknown_capability,
                             input.header.route_capability_id, 0);
  }
  route_state &route = route_it->second;
  auto owner =
      std::find_if(route.retained.begin(), route.retained.end(),
                   [&](const ownership &candidate) {
                     return candidate.round_id == input.header.round_id;
                   });
  if (owner == route.retained.end()) {
    return reject_correction(abi_v2::error_code::stale_correction,
                             input.header.round_id, input.header.route_version);
  }
  if (input.header.route_version != owner->route_version) {
    return reject_correction(abi_v2::error_code::correction_version_mismatch,
                             input.header.route_version, owner->route_version);
  }
  if (owner->correction_closed) {
    return reject_correction(abi_v2::error_code::correction_duplicate,
                             input.header.record_sequence,
                             owner->expected_correction_sequence);
  }
  if (input.header.context_id != route.contract.context_id) {
    return reject_correction(abi_v2::error_code::context_mismatch,
                             input.header.context_id,
                             route.contract.context_id);
  }
  if (input.header.source_endpoint_id != owner->decoder_endpoint_id) {
    return reject_correction(abi_v2::error_code::correction_producer_mismatch,
                             input.header.source_endpoint_id,
                             owner->decoder_endpoint_id);
  }
  if (input.header.destination_endpoint_id !=
      route.contract.correction_endpoint_id) {
    return reject_correction(
        abi_v2::error_code::correction_destination_mismatch,
        input.header.destination_endpoint_id,
        route.contract.correction_endpoint_id);
  }
  if (input.header.schema_id != route.contract.correction_schema_id) {
    return reject_correction(abi_v2::error_code::correction_schema_mismatch,
                             input.header.schema_id,
                             route.contract.correction_schema_id);
  }
  if (input.header.record_sequence != owner->expected_correction_sequence) {
    return reject_correction(abi_v2::error_code::sequence_mismatch,
                             input.header.record_sequence,
                             owner->expected_correction_sequence);
  }

  ++owner->expected_correction_sequence;
  if ((input.header.flags & abi_v2::flag_end_of_round) != 0) {
    owner->correction_closed = true;
  }
  ++counters_.corrections_accepted;
  return {true, input, {}};
}

std::optional<abi_v2::record>
reference_model::schedule_next(std::uint32_t decoder_endpoint_id) {
  auto queue = queues_.find(decoder_endpoint_id);
  if (queue == queues_.end() || queue->second.empty()) {
    return std::nullopt;
  }
  abi_v2::record result = std::move(queue->second.front());
  queue->second.pop_front();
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

std::size_t
reference_model::queued_records(std::uint32_t decoder_endpoint_id) const {
  const auto queue = queues_.find(decoder_endpoint_id);
  return queue == queues_.end() ? 0 : queue->second.size();
}

void reference_model::reset_epoch() {
  routes_.clear();
  services_.clear();
  queues_.clear();
  counters_ = {};
}

} // namespace qshell::model
