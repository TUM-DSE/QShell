#include "qshell/evaluation.hpp"

#include "qshell/abi.hpp"
#include "qshell/reference_model.hpp"

#include <algorithm>
#include <cmath>
#include <deque>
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
  std::uint32_t decoder_endpoint_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint32_t correction_schema_id = 0;
  std::uint64_t deadline_ns = 0;
  os::timing_composition timing;
  bool baseline = false;
};

struct service_runtime {
  std::string artifact_id;
  std::uint64_t decoder_latency_ns = 0;
  std::uint64_t service_interval_ns = 0;
  bool busy = false;
  std::uint64_t next_start_ns = 0;
  bool baseline = false;
  std::size_t queue_limit_records = 1;
  std::deque<abi::record> baseline_queue;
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

bool contains(const std::vector<std::string> &values,
              const std::string &value) {
  return std::find(values.begin(), values.end(), value) != values.end();
}

bool contains(const std::vector<std::uint32_t> &values, std::uint32_t value) {
  return std::find(values.begin(), values.end(), value) != values.end();
}

bool resources_fit(const os::resource_vector &required,
                   const os::resource_vector &capacity) {
  return required.luts <= capacity.luts &&
         required.registers <= capacity.registers &&
         required.bram36 <= capacity.bram36 && required.uram <= capacity.uram &&
         required.dsps <= capacity.dsps;
}

bool baseline_matches(const os::decoder_contract &artifact,
                      const os::decoder_request &request,
                      const std::string &target) {
  return artifact.code_family == request.code_family &&
         contains(artifact.problem_sizes, request.problem_size) &&
         artifact.decoder_class == request.decoder_class &&
         (request.quality_classes.empty() ||
          contains(request.quality_classes, artifact.quality_class)) &&
         artifact.syndrome.schema_id == request.syndrome_schema_id &&
         artifact.correction.schema_id == request.correction_schema_id &&
         contains(artifact.targets, target);
}

const os::endpoint_state &endpoint_for(const os::fleet_snapshot &fleet,
                                       std::uint32_t endpoint_id) {
  const auto found =
      std::find_if(fleet.endpoints.begin(), fleet.endpoints.end(),
                   [&](const auto &endpoint) {
                     return endpoint.endpoint_id == endpoint_id;
                   });
  if (found == fleet.endpoints.end()) {
    throw simulation_error("baseline request references an unknown endpoint");
  }
  return *found;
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

std::uint64_t service_interval_cycles(std::uint64_t clock_hz,
                                      std::uint64_t records_per_second) {
  if (clock_hz == 0 || records_per_second == 0) {
    throw simulation_error("baseline service timing is unbounded");
  }
  return clock_hz / records_per_second +
         (clock_hz % records_per_second != 0 ? 1 : 0);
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
  if (input.contexts.size() > std::numeric_limits<std::uint32_t>::max()) {
    throw simulation_error("scenario has too many contexts");
  }

  os::fleet_snapshot fleet = input.fleet;
  const bool baseline_policy =
      input.policy == deployment_policy::static_full_device ||
      input.policy == deployment_policy::generic_first_fit;
  if (baseline_policy && !fleet.services.empty()) {
    throw simulation_error(
        "baseline format 1 requires an initially empty fleet");
  }
  model::reference_model datapath;
  std::map<std::uint32_t, service_runtime> services;
  std::set<std::uint32_t> model_endpoints;
  std::set<std::uint32_t> baseline_endpoints;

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
              0,
              baseline_endpoints.count(service.endpoint_id) != 0,
              input.policy == deployment_policy::static_full_device
                  ? input.static_queue_records
                  : service.scheduler.maximum_records_per_stream,
              {},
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
  result.trace_id = input.trace_id;
  result.policy = input.policy;
  result.requests = input.contexts.size();
  const bool explicit_trace = input.trace_id.has_value();
  if (explicit_trace && (input.trace_id->empty() ||
                         input.policy == deployment_policy::qshell_fallback)) {
    throw simulation_error("explicit trace identity or policy is invalid");
  }
  std::set<std::string> explicit_event_ids;
  std::set<std::string> explicit_sample_ids;
  std::map<std::pair<std::size_t, std::uint32_t>, std::size_t>
      explicit_result_indices;
  for (std::size_t context_index = 0; context_index < input.contexts.size();
       ++context_index) {
    const auto &context = input.contexts[context_index];
    if (context.syndrome_arrivals_ns.empty()) {
      throw simulation_error("each context must contain at least one event");
    }
    result.rounds_offered =
        checked_add(result.rounds_offered, context.syndrome_arrivals_ns.size(),
                    "offered round count");
    if (!std::is_sorted(context.syndrome_arrivals_ns.begin(),
                        context.syndrome_arrivals_ns.end()) ||
        context.syndrome_arrivals_ns.front() < context.request_time_ns) {
      throw simulation_error(
          "context arrivals must be ordered after its request");
    }
    if (explicit_trace != !context.explicit_events.empty()) {
      throw simulation_error(
          "explicit trace metadata must cover every scenario context");
    }
    if (explicit_trace) {
      if (context.patch_id.empty() ||
          context.explicit_events.size() !=
              context.syndrome_arrivals_ns.size() ||
          !context.fallback_trigger_rounds.empty() ||
          context.fallback_on_predicted_miss ||
          !context.primary_failure_rounds.empty()) {
        throw simulation_error("explicit trace context metadata is invalid");
      }
      for (std::size_t event_index = 0;
           event_index < context.explicit_events.size(); ++event_index) {
        const auto &trace_event = context.explicit_events[event_index];
        if (event_index > std::numeric_limits<std::uint32_t>::max() -
                              context.request.initial_round_id) {
          throw simulation_error("explicit trace round identifiers overflow");
        }
        const auto expected_round = context.request.initial_round_id +
                                    static_cast<std::uint32_t>(event_index);
        if (trace_event.event_id.empty() || trace_event.sample_id.empty() ||
            !explicit_event_ids.insert(trace_event.event_id).second ||
            !explicit_sample_ids.insert(trace_event.sample_id).second ||
            trace_event.round_id != expected_round ||
            trace_event.arrival_ns !=
                context.syndrome_arrivals_ns[event_index] ||
            trace_event.deadline_ns <= trace_event.arrival_ns ||
            trace_event.deadline_ns - trace_event.arrival_ns !=
                context.request.deadline_ns) {
          throw simulation_error("explicit trace event metadata is invalid");
        }
        const auto result_index = result.events.size();
        if (!explicit_result_indices
                 .emplace(std::make_pair(context_index, expected_round),
                          result_index)
                 .second) {
          throw simulation_error(
              "explicit trace event association is duplicate");
        }
        result.events.push_back({trace_event.event_id, trace_event.sample_id,
                                 context.patch_id, context.request.context_id,
                                 trace_event.round_id, trace_event.arrival_ns,
                                 trace_event.deadline_ns, "pending",
                                 std::nullopt, std::nullopt, false, ""});
      }
    }
    if (input.policy == deployment_policy::qshell_fallback &&
        (!context.request.fallback.required ||
         (context.fallback_trigger_rounds.empty() &&
          !context.fallback_on_predicted_miss))) {
      throw simulation_error(
          "fallback policy requires a fallback request and trigger");
    }
    if (!std::is_sorted(context.fallback_trigger_rounds.begin(),
                        context.fallback_trigger_rounds.end()) ||
        std::adjacent_find(context.fallback_trigger_rounds.begin(),
                           context.fallback_trigger_rounds.end()) !=
            context.fallback_trigger_rounds.end() ||
        context.fallback_trigger_rounds.size() > 1 ||
        (!context.fallback_trigger_rounds.empty() &&
         context.fallback_trigger_rounds.back() >=
             context.syndrome_arrivals_ns.size())) {
      throw simulation_error("fallback trigger rounds are invalid");
    }
    if (!std::is_sorted(context.primary_failure_rounds.begin(),
                        context.primary_failure_rounds.end()) ||
        std::adjacent_find(context.primary_failure_rounds.begin(),
                           context.primary_failure_rounds.end()) !=
            context.primary_failure_rounds.end() ||
        context.primary_failure_rounds.size() > 1 ||
        (!context.primary_failure_rounds.empty() &&
         context.primary_failure_rounds.back() >=
             context.syndrome_arrivals_ns.size())) {
      throw simulation_error("primary failure rounds are invalid");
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
  std::vector<std::uint64_t> terminal_rounds(input.contexts.size(), 0);
  std::map<std::pair<std::uint32_t, std::uint32_t>, std::uint64_t> arrivals;
  std::uint32_t next_capability = 1;
  std::uint32_t next_service = 1;

  auto explicit_result_for =
      [&](std::size_t context_index,
          std::uint32_t round_id) -> trace_event_result * {
    if (!explicit_trace) {
      return nullptr;
    }
    const auto found = explicit_result_indices.find({context_index, round_id});
    if (found == explicit_result_indices.end()) {
      throw simulation_error("explicit trace result association is missing");
    }
    return &result.events.at(found->second);
  };

  auto reject_explicit_event = [&](std::size_t context_index,
                                   std::uint32_t round_id,
                                   const std::string &reason) {
    auto *event_result = explicit_result_for(context_index, round_id);
    if (event_result == nullptr) {
      return;
    }
    if (event_result->status != "pending") {
      throw simulation_error("explicit trace event completed more than once");
    }
    event_result->status = "rejected";
    event_result->deadline_missed = true;
    event_result->rejection_reason = reason;
  };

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
    std::optional<abi::record> record;
    if (runtime.baseline) {
      if (!runtime.baseline_queue.empty()) {
        record = std::move(runtime.baseline_queue.front());
        runtime.baseline_queue.pop_front();
      }
    } else {
      record = datapath.schedule_next(endpoint);
    }
    if (!record.has_value()) {
      return;
    }
    runtime.busy = true;
    runtime.next_start_ns =
        checked_add(now, runtime.service_interval_ns, "service");
    schedule({checked_add(now, runtime.decoder_latency_ns, "decoder"), 0,
              event_kind::decoder_done, 0, endpoint, *record});
    schedule(
        {runtime.next_start_ns, 0, event_kind::service_release, 0, endpoint});
  };

  auto start_ready_services = [&](std::uint64_t now) {
    for (const auto &[endpoint, unused] : services) {
      (void)unused;
      start_service(now, endpoint);
    }
  };

  std::set<std::uint32_t> activated_fallbacks;
  auto activate_fallback = [&](std::size_t context_index) {
    const auto &context = admitted.at(context_index);
    if (!context.has_value() || context->baseline) {
      throw simulation_error("fallback trigger has no QShell context");
    }
    if (!activated_fallbacks.insert(context->capability_id).second) {
      throw simulation_error("fallback capability activated twice");
    }
    const auto before = datapath.active_endpoint(context->capability_id);
    model::failure failure;
    if (!before.has_value() ||
        !datapath.trigger_fallback(context->capability_id, &failure)) {
      throw simulation_error("fallback trigger failed");
    }
    const auto after = datapath.active_endpoint(context->capability_id);
    if (!after.has_value() || *after == *before) {
      throw simulation_error("fallback did not commit at round boundary");
    }

    auto primary = std::find_if(
        fleet.services.begin(), fleet.services.end(),
        [&](const auto &service) { return service.endpoint_id == *before; });
    auto fallback = std::find_if(
        fleet.services.begin(), fleet.services.end(),
        [&](const auto &service) { return service.endpoint_id == *after; });
    if (primary == fleet.services.end() || fallback == fleet.services.end()) {
      throw simulation_error("fallback service accounting is incomplete");
    }
    const auto reservation = std::find_if(
        fallback->fallback_reservations.begin(),
        fallback->fallback_reservations.end(), [&](const auto &route) {
          return route.hardware_capability_id == context->capability_id;
        });
    if (reservation == fallback->fallback_reservations.end()) {
      throw simulation_error("fallback reservation is missing");
    }
    fallback->admitted_routes.push_back(*reservation);
    fallback->fallback_reservations.erase(reservation);
    primary->admitted_routes.erase(
        std::remove_if(
            primary->admitted_routes.begin(), primary->admitted_routes.end(),
            [&](const auto &route) {
              return route.hardware_capability_id == context->capability_id;
            }),
        primary->admitted_routes.end());
    ++result.fallback_activations;
  };

  auto release_route = [&](std::size_t context_index) {
    auto &context = admitted.at(context_index);
    if (!context.has_value() || context->baseline) {
      return;
    }
    model::failure failure;
    if (!datapath.remove_route(context->capability_id, &failure)) {
      throw simulation_error("completed route could not be released");
    }
    for (auto &service : fleet.services) {
      const auto capability = context->capability_id;
      service.admitted_routes.erase(
          std::remove_if(service.admitted_routes.begin(),
                         service.admitted_routes.end(),
                         [&](const auto &route) {
                           return route.hardware_capability_id == capability;
                         }),
          service.admitted_routes.end());
      service.fallback_reservations.erase(
          std::remove_if(service.fallback_reservations.begin(),
                         service.fallback_reservations.end(),
                         [&](const auto &route) {
                           return route.hardware_capability_id == capability;
                         }),
          service.fallback_reservations.end());
    }
    context.reset();
  };

  auto finish_round = [&](std::size_t context_index) {
    auto &terminal = terminal_rounds.at(context_index);
    ++terminal;
    if (terminal ==
        input.contexts.at(context_index).syndrome_arrivals_ns.size()) {
      release_route(context_index);
    }
  };

  auto sample_backlog = [&](std::uint64_t now) {
    std::uint64_t queued = 0;
    for (const auto &[endpoint, runtime] : services) {
      const auto count = runtime.baseline ? runtime.baseline_queue.size()
                                          : datapath.queued_records(endpoint);
      queued = checked_add(queued, count, "queue backlog");
    }
    result.maximum_backlog = std::max(result.maximum_backlog, queued);
    if (!result.backlog.empty() && result.backlog.back().time_ns == now) {
      result.backlog.back().queued_rounds = queued;
    } else {
      result.backlog.push_back({now, queued});
    }
  };

  while (!events.empty()) {
    auto current = events.top();
    events.pop();

    switch (current.kind) {
    case event_kind::admit: {
      auto request = input.contexts[current.context_index].request;
      std::optional<os::admission_plan> selected;
      std::string rejection;
      if (input.policy == deployment_policy::qshell ||
          input.policy == deployment_policy::qshell_time_share ||
          input.policy == deployment_policy::qshell_fallback) {
        request.allow_time_sharing = input.policy != deployment_policy::qshell;
        if (input.policy != deployment_policy::qshell_fallback) {
          request.fallback.required = false;
        }
        const auto decision = planner.plan(fleet, request);
        if (decision.accepted()) {
          selected = *decision.plan;
        } else {
          rejection = os::to_string(decision.failure.reason);
        }
      } else {
        request.allow_time_sharing = false;
        request.fallback.required = false;
        const os::decoder_contract *artifact = nullptr;
        const os::slot_state *slot = nullptr;
        if (input.policy == deployment_policy::static_full_device) {
          if (fleet.artifacts.empty() ||
              !baseline_matches(fleet.artifacts.front(), request,
                                fleet.shell.target)) {
            rejection = "static_decoder_mismatch";
          } else if (fleet.slots.empty()) {
            rejection = "static_device_unavailable";
          } else {
            const auto &candidate_artifact = fleet.artifacts.front();
            const auto &candidate_slot = fleet.slots.front();
            if (!candidate_slot.available ||
                candidate_slot.service_endpoint_id == 0 ||
                candidate_slot.fpga_id != fleet.shell.fpga_id ||
                candidate_artifact.shell_compatibility_id !=
                    fleet.shell.compatibility_id ||
                !contains(candidate_artifact.slot_classes,
                          candidate_slot.slot_class) ||
                !resources_fit(candidate_artifact.resources,
                               candidate_slot.capacity)) {
              rejection = "static_device_incompatible";
            } else {
              artifact = &candidate_artifact;
              slot = &candidate_slot;
            }
          }
        } else {
          for (const auto &candidate_slot : fleet.slots) {
            if (!candidate_slot.available ||
                candidate_slot.loaded_service_id.has_value() ||
                candidate_slot.service_endpoint_id == 0 ||
                candidate_slot.fpga_id != fleet.shell.fpga_id) {
              continue;
            }
            const auto found = std::find_if(
                fleet.artifacts.begin(), fleet.artifacts.end(),
                [&](const auto &candidate_artifact) {
                  return baseline_matches(candidate_artifact, request,
                                          fleet.shell.target) &&
                         candidate_artifact.shell_compatibility_id ==
                             fleet.shell.compatibility_id &&
                         contains(candidate_artifact.slot_classes,
                                  candidate_slot.slot_class) &&
                         resources_fit(candidate_artifact.resources,
                                       candidate_slot.capacity);
                });
            if (found != fleet.artifacts.end()) {
              artifact = &*found;
              slot = &candidate_slot;
              break;
            }
          }
          if (artifact == nullptr) {
            rejection = "generic_slot_unavailable";
          }
        }

        if (artifact != nullptr && slot != nullptr) {
          if (artifact->timing.decoder_latency_ns == 0) {
            throw simulation_error("baseline decoder timing is unbounded");
          }
          os::service_plan plan;
          plan.kind = slot->loaded_service_id.has_value()
                          ? os::candidate_kind::loaded_shared
                          : os::candidate_kind::cached_placement;
          plan.artifact_id = artifact->artifact_id;
          plan.slot_id = slot->slot_id;
          plan.physical_slot = slot->physical_slot;
          plan.endpoint_id = slot->service_endpoint_id;
          plan.output_window_rounds = artifact->timing.output_window_rounds;
          plan.scheduler.kind = os::queue_kind::exclusive;
          plan.scheduler.maximum_streams = 1;
          plan.scheduler.maximum_records_per_stream =
              artifact->queue.maximum_records_per_stream;
          plan.scheduler.maximum_record_beats = 1;
          plan.scheduler.service_interval_cycles = service_interval_cycles(
              fleet.shell.clock_hz,
              artifact->timing.service_rate_records_per_second);
          const auto &source = endpoint_for(fleet, request.source_endpoint_id);
          const auto &correction =
              endpoint_for(fleet, request.correction_endpoint_id);
          plan.timing.peer_ns = source.transport_bound_ns;
          plan.timing.decoder_ns = artifact->timing.decoder_latency_ns;
          plan.timing.return_ns = correction.transport_bound_ns;
          plan.timing.total_ns =
              checked_add(checked_add(plan.timing.peer_ns,
                                      plan.timing.decoder_ns, "baseline path"),
                          plan.timing.return_ns, "baseline path");
          plan.timing.slack_ns =
              request.deadline_ns > plan.timing.total_ns
                  ? request.deadline_ns - plan.timing.total_ns
                  : 0;
          selected =
              os::admission_plan{plan, std::nullopt, plan.output_window_rounds};
        }
      }

      if (!selected.has_value()) {
        ++result.requests_rejected;
        const auto rejected_rounds =
            input.contexts[current.context_index].syndrome_arrivals_ns.size();
        result.rounds_rejected = checked_add(
            result.rounds_rejected, rejected_rounds, "rejected round count");
        result.deadline_misses = checked_add(
            result.deadline_misses, rejected_rounds, "deadline miss count");
        for (const auto &trace_event :
             input.contexts[current.context_index].explicit_events) {
          reject_explicit_event(current.context_index, trace_event.round_id,
                                "request_rejected:" + rejection);
        }
        result.request_rejections.push_back(std::move(rejection));
        break;
      }
      const auto &decision = *selected;
      if (baseline_policy) {
        baseline_endpoints.insert(decision.primary.endpoint_id);
      }
      materialize(decision.primary);
      if (next_capability == std::numeric_limits<std::uint32_t>::max()) {
        throw simulation_error("route capability identifiers exhausted");
      }
      const auto capability = next_capability++;
      model::route_install route{
          capability,
          request.context_id,
          request.source_endpoint_id,
          decision.primary.endpoint_id,
          request.correction_endpoint_id,
          request.syndrome_schema_id,
          request.correction_schema_id,
          request.initial_round_id,
          request.initial_route_version,
          decision.route_output_window_rounds,
          request.queue_limit_records,
      };
      model::failure failure;
      if (!baseline_policy && !datapath.install_route(route, &failure)) {
        throw simulation_error(
            "admitted route failed reference-model installation");
      }
      if (decision.fallback.has_value()) {
        materialize(*decision.fallback);
        if (!datapath.install_fallback(
                capability, decision.fallback->endpoint_id, &failure)) {
          throw simulation_error(
              "admitted fallback failed reference-model installation");
        }
        auto fallback = std::find_if(
            fleet.services.begin(), fleet.services.end(),
            [&](const auto &service) {
              return service.endpoint_id == decision.fallback->endpoint_id;
            });
        if (fallback == fleet.services.end()) {
          throw simulation_error(
              "fallback service disappeared during admission");
        }
        fallback->fallback_reservations.push_back(
            {capability, request.source_endpoint_id,
             request.correction_endpoint_id, request.deadline_ns,
             request.queue_limit_records});
      }
      auto primary = std::find_if(fleet.services.begin(), fleet.services.end(),
                                  [&](const auto &service) {
                                    return service.endpoint_id ==
                                           decision.primary.endpoint_id;
                                  });
      if (primary == fleet.services.end()) {
        throw simulation_error("primary service disappeared during admission");
      }
      if (!baseline_policy) {
        primary->admitted_routes.push_back(
            {capability, request.source_endpoint_id,
             request.correction_endpoint_id, request.deadline_ns,
             request.queue_limit_records});
      }
      admitted[current.context_index] = admitted_context{
          capability,
          decision.primary.endpoint_id,
          request.correction_endpoint_id,
          request.correction_schema_id,
          request.deadline_ns,
          decision.primary.timing,
          baseline_policy,
      };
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
            checked_add(arrival, decision.primary.timing.peer_ns, "peer");
        schedule({checked_add(peer_done, decision.primary.timing.dispatch_ns,
                              "dispatch"),
                  0, event_kind::syndrome, current.context_index, 0,
                  std::move(syndrome)});
      }
      break;
    }
    case event_kind::syndrome: {
      const auto &context = admitted.at(current.context_index);
      if (!context.has_value()) {
        throw simulation_error("syndrome has no admitted context");
      }
      const auto &trace = input.contexts[current.context_index];
      const auto initial_round = trace.request.initial_round_id;
      if (current.record.header.round_id < initial_round) {
        throw simulation_error("syndrome round precedes admitted trace");
      }
      const auto relative_round =
          current.record.header.round_id - initial_round;
      bool predicted_primary_miss = false;
      if (input.policy == deployment_policy::qshell_fallback &&
          !context->baseline && trace.fallback_on_predicted_miss &&
          activated_fallbacks.count(context->capability_id) == 0) {
        const auto active = datapath.active_endpoint(context->capability_id);
        if (!active.has_value()) {
          throw simulation_error("predicted fallback route has no endpoint");
        }
        if (*active == context->decoder_endpoint_id) {
          const auto &runtime = services.at(*active);
          const auto queued = datapath.queued_records(*active);
          auto service_start =
              runtime.busy ? runtime.next_start_ns : current.time_ns;
          if (queued != 0) {
            if (runtime.service_interval_ns >
                std::numeric_limits<std::uint64_t>::max() / queued) {
              throw simulation_error("predicted queue delay overflow");
            }
            service_start =
                checked_add(service_start, queued * runtime.service_interval_ns,
                            "predicted queue delay");
          }
          const auto completion = checked_add(
              checked_add(service_start, runtime.decoder_latency_ns,
                          "predicted decoder"),
              context->timing.return_ns, "predicted correction return");
          const auto arrival = arrivals.at(
              {context->capability_id, current.record.header.round_id});
          const auto deadline =
              checked_add(arrival, context->deadline_ns, "round deadline");
          predicted_primary_miss = completion >= deadline;
        }
      }
      if (input.policy == deployment_policy::qshell_fallback &&
          !context->baseline &&
          (predicted_primary_miss ||
           std::binary_search(trace.fallback_trigger_rounds.begin(),
                              trace.fallback_trigger_rounds.end(),
                              relative_round)) &&
          activated_fallbacks.count(context->capability_id) == 0) {
        activate_fallback(current.context_index);
      }
      const bool primary_failed =
          !trace.primary_failure_rounds.empty() &&
          relative_round >= trace.primary_failure_rounds.front();
      if (primary_failed && !context->baseline) {
        const auto active = datapath.active_endpoint(context->capability_id);
        if (!active.has_value()) {
          throw simulation_error("failed primary route has no active endpoint");
        }
        if (*active == context->decoder_endpoint_id) {
          ++result.rounds_rejected;
          ++result.deadline_misses;
          reject_explicit_event(current.context_index,
                                current.record.header.round_id,
                                "primary_service_failed");
          finish_round(current.context_index);
          break;
        }
      }
      if (context->baseline) {
        auto &runtime = services.at(context->decoder_endpoint_id);
        if (runtime.baseline_queue.size() >= runtime.queue_limit_records) {
          ++result.rounds_rejected;
          ++result.deadline_misses;
          reject_explicit_event(current.context_index,
                                current.record.header.round_id,
                                "baseline_queue_full");
          finish_round(current.context_index);
          break;
        }
        current.record.header.destination_endpoint_id =
            context->decoder_endpoint_id;
        current.record.header.route_version = 1;
        runtime.baseline_queue.push_back(std::move(current.record));
        start_service(current.time_ns, context->decoder_endpoint_id);
      } else {
        const auto dispatch = datapath.accept_syndrome(current.record);
        if (!dispatch.accepted) {
          ++result.rounds_rejected;
          ++result.deadline_misses;
          reject_explicit_event(current.context_index,
                                current.record.header.round_id,
                                "syndrome_rejected");
          finish_round(current.context_index);
          break;
        }
        start_ready_services(current.time_ns);
        if (input.policy == deployment_policy::qshell_fallback &&
            relative_round < std::numeric_limits<std::uint32_t>::max() &&
            std::binary_search(trace.fallback_trigger_rounds.begin(),
                               trace.fallback_trigger_rounds.end(),
                               relative_round + 1) &&
            activated_fallbacks.count(context->capability_id) == 0) {
          activate_fallback(current.context_index);
          start_ready_services(current.time_ns);
        }
      }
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
      start_ready_services(current.time_ns);
      break;
    case event_kind::correction_return: {
      const auto context = std::find_if(
          admitted.begin(), admitted.end(), [&](const auto &candidate) {
            return candidate.has_value() &&
                   candidate->capability_id ==
                       current.record.header.route_capability_id;
          });
      if (context == admitted.end()) {
        throw simulation_error("correction has no admitted context");
      }
      const auto context_index =
          static_cast<std::size_t>(std::distance(admitted.begin(), context));
      const bool accepted = (*context)->baseline ||
                            datapath.accept_correction(current.record).accepted;
      if (!accepted) {
        ++result.rounds_rejected;
        ++result.deadline_misses;
        reject_explicit_event(context_index, current.record.header.round_id,
                              "correction_rejected");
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
        auto *event_result =
            explicit_result_for(context_index, current.record.header.round_id);
        const bool deadline_missed =
            event_result != nullptr
                ? current.time_ns >= event_result->deadline_ns
                : latency >= (*context)->deadline_ns;
        if (deadline_missed) {
          ++result.deadline_misses;
          ++result.completed_deadline_misses;
        }
        if (event_result != nullptr) {
          if (event_result->status != "pending") {
            throw simulation_error(
                "explicit trace event completed more than once");
          }
          event_result->status = "completed";
          event_result->completion_ns = current.time_ns;
          event_result->latency_ns = latency;
          event_result->deadline_missed = deadline_missed;
        }
      }
      finish_round(context_index);
      break;
    }
    }
    sample_backlog(current.time_ns);
  }

  if (std::any_of(result.events.begin(), result.events.end(),
                  [](const auto &trace_event) {
                    return trace_event.status == "pending";
                  })) {
    throw simulation_error("explicit trace contains an unterminated event");
  }
  if (result.rounds_completed + result.rounds_rejected !=
      result.rounds_offered) {
    throw simulation_error("offered event accounting is not conserved");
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
