#include "qshell/evaluation.hpp"

#include "qshell/abi.hpp"
#include "qshell/reference_model.hpp"

#include <algorithm>
#include <cmath>
#include <limits>
#include <map>
#include <optional>
#include <queue>
#include <set>
#include <tuple>
#include <utility>

namespace qshell::evaluation {
namespace {

enum class event_kind {
  admit,
  syndrome,
  decoder_done,
  service_release,
  correction_return
};

struct event {
  std::uint64_t time_ns = 0;
  std::uint64_t sequence = 0;
  event_kind kind = event_kind::admit;
  std::size_t context_index = 0;
  std::uint32_t endpoint_id = 0;
  abi::record record;
};

int event_priority(event_kind kind) {
  switch (kind) {
  case event_kind::decoder_done:
  case event_kind::correction_return:
    return 0;
  case event_kind::service_release:
    return 1;
  case event_kind::admit:
    return 2;
  case event_kind::syndrome:
    return 3;
  }
  return 4;
}

struct later_event {
  bool operator()(const event &left, const event &right) const {
    return std::make_tuple(left.time_ns, event_priority(left.kind),
                           left.sequence) >
           std::make_tuple(right.time_ns, event_priority(right.kind),
                           right.sequence);
  }
};

struct admitted_context {
  std::uint32_t capability_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint32_t correction_schema_id = 0;
  std::uint64_t deadline_ns = 0;
  os::timing_composition timing;
};

struct service_runtime {
  std::string artifact_id;
  std::uint64_t decoder_latency_ns = 0;
  std::uint64_t service_interval_ns = 0;
  bool busy = false;
};

std::uint64_t checked_add(std::uint64_t left, std::uint64_t right,
                          const char *subject) {
  if (right > std::numeric_limits<std::uint64_t>::max() - left) {
    throw simulation_error(std::string(subject) + " timestamp overflow");
  }
  return left + right;
}

std::uint64_t cycles_to_ns(std::uint64_t cycles, std::uint64_t clock_hz) {
  if (clock_hz == 0) {
    throw simulation_error("service clock must be nonzero");
  }
  constexpr std::uint64_t scale = 1000000000ull;
  const auto seconds = cycles / clock_hz;
  const auto remainder = cycles % clock_hz;
  if (seconds > std::numeric_limits<std::uint64_t>::max() / scale) {
    throw simulation_error("cycle conversion overflow");
  }
  auto result = seconds * scale;
  if (remainder != 0) {
    if (remainder >
        (std::numeric_limits<std::uint64_t>::max() - (clock_hz - 1)) / scale) {
      throw simulation_error("cycle conversion overflow");
    }
    result = checked_add(result, (remainder * scale + clock_hz - 1) / clock_hz,
                         "cycle conversion");
  }
  return result;
}

const os::decoder_contract &artifact_for(const os::fleet_snapshot &fleet,
                                         const std::string &artifact_id) {
  const auto found =
      std::find_if(fleet.artifacts.begin(), fleet.artifacts.end(),
                   [&](const auto &artifact) {
                     return artifact.artifact_id == artifact_id;
                   });
  if (found == fleet.artifacts.end()) {
    throw simulation_error("loaded service references an unknown artifact");
  }
  return *found;
}

model::service_state model_service(const os::loaded_service_state &service) {
  return {
      service.endpoint_id,
      service.scheduler.maximum_records_per_stream,
      service.health == os::service_health::healthy,
      service.health == os::service_health::quarantined,
      service.scheduler.kind == os::queue_kind::bounded
          ? model::queue_policy::bounded
          : model::queue_policy::exclusive,
      service.scheduler.maximum_streams,
      service.scheduler.maximum_record_beats,
      service.scheduler.service_interval_cycles,
      service.generation,
  };
}

std::uint64_t percentile_99(std::vector<std::uint64_t> values) {
  if (values.empty()) {
    return 0;
  }
  std::sort(values.begin(), values.end());
  const auto rank = static_cast<std::size_t>(
      std::ceil(0.99 * static_cast<double>(values.size())));
  return values[std::max<std::size_t>(1, rank) - 1];
}

} // namespace

const char *to_string(deployment_policy policy) noexcept {
  switch (policy) {
  case deployment_policy::static_full_device:
    return "static";
  case deployment_policy::generic_first_fit:
    return "generic";
  case deployment_policy::qshell:
    return "qshell";
  case deployment_policy::qshell_time_share:
    return "qshell-timeshare";
  case deployment_policy::qshell_fallback:
    return "qshell-fallback";
  }
  return "unknown";
}

simulation_result simulator::run(const scenario &input) const {
  if (input.format != 1 || input.name.empty() || input.contexts.empty()) {
    throw simulation_error(
        "scenario identity, format, or contexts are invalid");
  }
  if (input.policy == deployment_policy::static_full_device ||
      input.policy == deployment_policy::generic_first_fit) {
    throw simulation_error("selected baseline policy is not implemented yet");
  }
  if (input.policy == deployment_policy::qshell_fallback) {
    throw simulation_error("fallback events are not implemented yet");
  }

  os::fleet_snapshot fleet = input.fleet;
  model::reference_model datapath;
  std::map<std::uint32_t, service_runtime> services;
  std::set<std::uint32_t> model_endpoints;

  auto add_service = [&](const os::loaded_service_state &service) {
    if (model_endpoints.insert(service.endpoint_id).second) {
      model::failure failure;
      if (!datapath.add_service(model_service(service), &failure)) {
        throw simulation_error(
            "failed to materialize service in reference model");
      }
      const auto &artifact = artifact_for(fleet, service.artifact_id);
      services.emplace(
          service.endpoint_id,
          service_runtime{
              service.artifact_id,
              artifact.timing.decoder_latency_ns,
              cycles_to_ns(service.scheduler.service_interval_cycles,
                           fleet.shell.clock_hz),
              false,
          });
    }
  };
  for (const auto &service : fleet.services) {
    if (!service.admitted_routes.empty() ||
        !service.fallback_reservations.empty()) {
      throw simulation_error(
          "pre-existing route state is not supported by scenario format 1");
    }
    add_service(service);
  }

  simulation_result result;
  result.scenario_name = input.name;
  result.policy = input.policy;
  result.requests = input.contexts.size();
  for (const auto &context : input.contexts) {
    result.rounds_offered =
        checked_add(result.rounds_offered, context.syndrome_arrivals_ns.size(),
                    "offered round count");
    if (!std::is_sorted(context.syndrome_arrivals_ns.begin(),
                        context.syndrome_arrivals_ns.end()) ||
        (!context.syndrome_arrivals_ns.empty() &&
         context.syndrome_arrivals_ns.front() < context.request_time_ns)) {
      throw simulation_error(
          "context arrivals must be ordered after its request");
    }
  }

  std::priority_queue<event, std::vector<event>, later_event> events;
  std::uint64_t next_sequence = 0;
  auto schedule = [&](event value) {
    value.sequence = next_sequence++;
    events.push(std::move(value));
  };
  for (std::size_t index = 0; index < input.contexts.size(); ++index) {
    schedule(
        {input.contexts[index].request_time_ns, 0, event_kind::admit, index});
  }

  os::admission_planner planner;
  std::vector<std::optional<admitted_context>> admitted(input.contexts.size());
  std::map<std::pair<std::uint32_t, std::uint32_t>, std::uint64_t> arrivals;
  std::uint32_t next_capability = 1;
  std::uint32_t next_service = 1;
  std::uint64_t backlog = 0;

  auto materialize = [&](const os::service_plan &plan) {
    auto existing = std::find_if(
        fleet.services.begin(), fleet.services.end(), [&](const auto &service) {
          return service.endpoint_id == plan.endpoint_id;
        });
    if (existing == fleet.services.end()) {
      os::loaded_service_state service;
      service.service_id =
          "simulation-service-" + std::to_string(next_service++);
      service.artifact_id = plan.artifact_id;
      service.slot_id = plan.slot_id;
      service.physical_slot = plan.physical_slot;
      service.endpoint_id = plan.endpoint_id;
      service.generation = 1;
      service.health = os::service_health::healthy;
      service.scheduler = plan.scheduler;
      fleet.services.push_back(service);
      existing = std::prev(fleet.services.end());
      auto slot = std::find_if(fleet.slots.begin(), fleet.slots.end(),
                               [&](const auto &candidate) {
                                 return candidate.slot_id == plan.slot_id;
                               });
      if (slot == fleet.slots.end()) {
        throw simulation_error("admission selected an unknown slot");
      }
      slot->loaded_service_id = service.service_id;
    }
    add_service(*existing);
    return existing;
  };

  auto start_service = [&](std::uint64_t now, std::uint32_t endpoint) {
    auto &runtime = services.at(endpoint);
    if (runtime.busy) {
      return;
    }
    auto record = datapath.schedule_next(endpoint);
    if (!record.has_value()) {
      return;
    }
    runtime.busy = true;
    schedule({checked_add(now, runtime.decoder_latency_ns, "decoder"), 0,
              event_kind::decoder_done, 0, endpoint, *record});
    schedule({checked_add(now, runtime.service_interval_ns, "service"), 0,
              event_kind::service_release, 0, endpoint});
  };

  while (!events.empty()) {
    auto current = events.top();
    events.pop();

    switch (current.kind) {
    case event_kind::admit: {
      auto request = input.contexts[current.context_index].request;
      request.allow_time_sharing =
          input.policy == deployment_policy::qshell_time_share ||
          input.policy == deployment_policy::qshell_fallback;
      if (input.policy != deployment_policy::qshell_fallback) {
        request.fallback.required = false;
      }
      const auto decision = planner.plan(fleet, request);
      if (!decision.accepted()) {
        ++result.requests_rejected;
        result.rounds_rejected +=
            input.contexts[current.context_index].syndrome_arrivals_ns.size();
        result.request_rejections.push_back(
            os::to_string(decision.failure.reason));
        break;
      }
      materialize(decision.plan->primary);
      if (next_capability == std::numeric_limits<std::uint32_t>::max()) {
        throw simulation_error("route capability identifiers exhausted");
      }
      const auto capability = next_capability++;
      model::route_install route{
          capability,
          request.context_id,
          request.source_endpoint_id,
          decision.plan->primary.endpoint_id,
          request.correction_endpoint_id,
          request.syndrome_schema_id,
          request.correction_schema_id,
          request.initial_round_id,
          request.initial_route_version,
          decision.plan->route_output_window_rounds,
          request.queue_limit_records,
      };
      model::failure failure;
      if (!datapath.install_route(route, &failure)) {
        throw simulation_error(
            "admitted route failed reference-model installation");
      }
      if (decision.plan->fallback.has_value()) {
        materialize(*decision.plan->fallback);
        if (!datapath.install_fallback(
                capability, decision.plan->fallback->endpoint_id, &failure)) {
          throw simulation_error(
              "admitted fallback failed reference-model installation");
        }
      }
      auto primary = std::find_if(fleet.services.begin(), fleet.services.end(),
                                  [&](const auto &service) {
                                    return service.endpoint_id ==
                                           decision.plan->primary.endpoint_id;
                                  });
      if (primary == fleet.services.end()) {
        throw simulation_error("primary service disappeared during admission");
      }
      primary->admitted_routes.push_back(
          {capability, request.source_endpoint_id,
           request.correction_endpoint_id, request.deadline_ns,
           request.queue_limit_records});
      admitted[current.context_index] =
          admitted_context{capability, request.correction_endpoint_id,
                           request.correction_schema_id, request.deadline_ns,
                           decision.plan->primary.timing};
      ++result.requests_admitted;
      const auto &trace = input.contexts[current.context_index];
      for (std::size_t round = 0; round < trace.syndrome_arrivals_ns.size();
           ++round) {
        abi::record syndrome;
        syndrome.header.type = abi::record_class::syndrome;
        syndrome.header.flags = abi::flag_end_of_round;
        syndrome.header.context_id = request.context_id;
        if (round > std::numeric_limits<std::uint32_t>::max() -
                        request.initial_round_id) {
          throw simulation_error("round identifiers exhausted");
        }
        syndrome.header.round_id =
            request.initial_round_id + static_cast<std::uint32_t>(round);
        syndrome.header.schema_id = request.syndrome_schema_id;
        syndrome.header.source_endpoint_id = request.source_endpoint_id;
        syndrome.header.route_capability_id = capability;
        const auto arrival = trace.syndrome_arrivals_ns[round];
        arrivals.emplace(std::make_pair(capability, syndrome.header.round_id),
                         arrival);
        const auto peer_done =
            checked_add(arrival, decision.plan->primary.timing.peer_ns, "peer");
        schedule(
            {checked_add(peer_done, decision.plan->primary.timing.dispatch_ns,
                         "dispatch"),
             0, event_kind::syndrome, current.context_index, 0,
             std::move(syndrome)});
      }
      break;
    }
    case event_kind::syndrome: {
      if (backlog == std::numeric_limits<std::uint64_t>::max()) {
        throw simulation_error("backlog counter overflow");
      }
      ++backlog;
      result.maximum_backlog = std::max(result.maximum_backlog, backlog);
      const auto dispatch = datapath.accept_syndrome(current.record);
      if (!dispatch.accepted) {
        ++result.rounds_rejected;
        if (backlog != 0) {
          --backlog;
        }
        break;
      }
      start_service(current.time_ns,
                    dispatch.forwarded.header.destination_endpoint_id);
      break;
    }
    case event_kind::decoder_done: {
      const auto capability = current.record.header.route_capability_id;
      const auto context = std::find_if(
          admitted.begin(), admitted.end(), [&](const auto &candidate) {
            return candidate.has_value() &&
                   candidate->capability_id == capability;
          });
      if (context == admitted.end()) {
        throw simulation_error("decoder completion has no admitted context");
      }
      abi::record correction;
      correction.header.type = abi::record_class::correction;
      correction.header.flags = abi::flag_end_of_round;
      correction.header.context_id = current.record.header.context_id;
      correction.header.round_id = current.record.header.round_id;
      correction.header.schema_id = (*context)->correction_schema_id;
      correction.header.source_endpoint_id = current.endpoint_id;
      correction.header.destination_endpoint_id =
          (*context)->correction_endpoint_id;
      correction.header.route_capability_id = capability;
      correction.header.route_version = current.record.header.route_version;
      schedule({checked_add(current.time_ns, (*context)->timing.return_ns,
                            "correction return"),
                0, event_kind::correction_return, 0, current.endpoint_id,
                std::move(correction)});
      break;
    }
    case event_kind::service_release:
      services.at(current.endpoint_id).busy = false;
      start_service(current.time_ns, current.endpoint_id);
      break;
    case event_kind::correction_return: {
      const auto accepted = datapath.accept_correction(current.record);
      if (!accepted.accepted) {
        ++result.rounds_rejected;
      } else {
        const auto key =
            std::make_pair(current.record.header.route_capability_id,
                           current.record.header.round_id);
        const auto arrival = arrivals.find(key);
        if (arrival == arrivals.end() || current.time_ns < arrival->second) {
          throw simulation_error("correction has no valid arrival timestamp");
        }
        const auto latency = current.time_ns - arrival->second;
        result.latencies_ns.push_back(latency);
        ++result.rounds_completed;
        const auto context = std::find_if(
            admitted.begin(), admitted.end(), [&](const auto &candidate) {
              return candidate.has_value() &&
                     candidate->capability_id ==
                         current.record.header.route_capability_id;
            });
        if (context == admitted.end()) {
          throw simulation_error("correction has no admitted deadline");
        }
        if (latency >= (*context)->deadline_ns) {
          ++result.deadline_misses;
        }
      }
      if (backlog != 0) {
        --backlog;
      }
      break;
    }
    }
  }

  if (!result.latencies_ns.empty()) {
    std::uint64_t sum = 0;
    for (const auto latency : result.latencies_ns) {
      if (latency > std::numeric_limits<std::uint64_t>::max() - sum) {
        throw simulation_error("latency sum overflow");
      }
      sum += latency;
    }
    result.mean_latency_ns = sum / result.latencies_ns.size();
    result.p99_latency_ns = percentile_99(result.latencies_ns);
  }
  return result;
}

} // namespace qshell::evaluation
