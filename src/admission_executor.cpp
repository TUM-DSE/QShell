#include "qshell/admission_executor.hpp"

#include <algorithm>
#include <exception>
#include <sstream>
#include <utility>

namespace qshell::os {
namespace {

std::string exception_message() {
  try {
    throw;
  } catch (const std::exception &error) {
    return error.what();
  } catch (...) {
    return "unknown non-standard exception";
  }
}

std::string transaction_message(const std::string &primary,
                                const std::vector<std::string> &rollback,
                                bool recovery_required) {
  std::ostringstream message;
  message << "admission transaction failed: " << primary;
  if (!rollback.empty()) {
    message << "; rollback failures:";
    for (const auto &failure : rollback) {
      message << " [" << failure << ']';
    }
  }
  if (recovery_required) {
    message << "; operator recovery required";
  }
  return message.str();
}

struct materialized_service {
  service_plan plan;
  std::optional<loaded_service_state> state;
  bool image_loaded = false;
  bool started = false;
  bool registered = false;
  bool context_initialized = false;
  bool hardware_removed = false;
};

const endpoint_state &find_endpoint(const fleet_snapshot &snapshot,
                                    std::uint32_t endpoint_id) {
  const auto found =
      std::find_if(snapshot.endpoints.begin(), snapshot.endpoints.end(),
                   [&](const auto &endpoint) {
                     return endpoint.endpoint_id == endpoint_id;
                   });
  if (found == snapshot.endpoints.end()) {
    throw registry_error(registry_result::not_found,
                         "planned endpoint is absent");
  }
  return *found;
}

} // namespace

transaction_error::transaction_error(std::string primary_failure,
                                     std::vector<std::string> rollback_failures,
                                     bool recovery_required)
    : std::runtime_error(transaction_message(primary_failure, rollback_failures,
                                             recovery_required)),
      primary_failure_(std::move(primary_failure)),
      rollback_failures_(std::move(rollback_failures)),
      recovery_required_(recovery_required) {}

capability_handle admission_executor::admit(const decoder_request &request) {
  const auto reservation = registry_.reserve(request);
  if (reservation.plan.primary.coprocessor.has_value() ||
      (reservation.plan.fallback.has_value() &&
       reservation.plan.fallback->coprocessor.has_value())) {
    registry_.cancel(reservation.handle);
    throw registry_error(
        registry_result::invalid_state,
        "coprocessor admission requires the transactional provider driver");
  }
  materialized_service primary{reservation.plan.primary};
  materialized_service fallback;
  if (reservation.plan.fallback.has_value()) {
    fallback.plan = *reservation.plan.fallback;
  }
  std::optional<resident_frame_binding> frame;
  bool route_installed = false;
  bool fallback_installed = false;

  const auto materialize = [&](materialized_service &service) {
    if (service.plan.kind != candidate_kind::cached_placement) {
      service.state = driver_.verify_loaded_service(service.plan);
      return;
    }
    driver_.load_image(service.plan);
    service.image_loaded = true;
    service.state = driver_.start_service(service.plan);
    service.started = true;
    service.state =
        driver_.configure_scheduler(*service.state, service.plan.scheduler);
    registry_.register_loaded_service(*service.state);
    service.registered = true;
  };

  try {
    materialize(primary);
    if (reservation.plan.fallback.has_value()) {
      materialize(fallback);
    }

    const auto infrastructure = registry_.snapshot();
    const auto &correction_endpoint =
        find_endpoint(infrastructure, request.correction_endpoint_id);
    if (correction_endpoint.requires_resident_frame) {
      frame = driver_.initialize_frame(request.context_id,
                                       request.resident_frame_qubits);
      if (frame->context_id != request.context_id ||
          frame->frame_generation == 0 ||
          frame->qubit_count != request.resident_frame_qubits) {
        throw registry_error(registry_result::invalid_state,
                             "driver returned invalid resident frame identity");
      }
    }

    driver_.initialize_context(*primary.state, request, frame);
    primary.context_initialized = true;
    if (reservation.plan.fallback.has_value()) {
      driver_.initialize_context(*fallback.state, request, frame);
      fallback.context_initialized = true;
    }

    abi::install_route_body route;
    route.capability_id = reservation.hardware_capability_id;
    route.context_id = request.context_id;
    route.source_endpoint_id = request.source_endpoint_id;
    route.decoder_endpoint_id = primary.state->endpoint_id;
    route.correction_endpoint_id = request.correction_endpoint_id;
    route.syndrome_schema_id = request.syndrome_schema_id;
    route.correction_schema_id = request.correction_schema_id;
    route.initial_round_id = request.initial_round_id;
    route.initial_route_version = request.initial_route_version;
    route.output_window_rounds = reservation.plan.route_output_window_rounds;
    route.queue_limit_records = request.queue_limit_records;
    driver_.install_route(route);
    route_installed = true;

    if (reservation.plan.fallback.has_value()) {
      driver_.install_fallback(reservation.hardware_capability_id,
                               fallback.state->endpoint_id);
      fallback_installed = true;
    }

    return registry_.commit(
        reservation.handle, primary.state->service_id,
        reservation.plan.fallback.has_value()
            ? std::optional<std::string>(fallback.state->service_id)
            : std::nullopt,
        frame);
  } catch (...) {
    const auto primary_failure = exception_message();
    std::vector<std::string> rollback_failures;
    const auto rollback = [&](const std::string &operation, auto action) {
      try {
        action();
      } catch (...) {
        rollback_failures.push_back(operation + ": " + exception_message());
      }
    };

    if (fallback_installed) {
      rollback("remove fallback", [&] {
        driver_.remove_fallback(reservation.hardware_capability_id);
      });
    }
    if (route_installed) {
      rollback("remove route", [&] {
        driver_.remove_route(reservation.hardware_capability_id);
      });
    }
    if (fallback.context_initialized) {
      rollback("release fallback context", [&] {
        driver_.release_context(*fallback.state, request.context_id);
      });
    }
    if (primary.context_initialized) {
      rollback("release primary context", [&] {
        driver_.release_context(*primary.state, request.context_id);
      });
    }
    if (frame.has_value()) {
      rollback("release resident frame",
               [&] { driver_.release_frame(*frame); });
    }

    const auto remove_hardware = [&](materialized_service &service,
                                     const std::string &name) {
      if (!service.image_loaded) {
        return;
      }
      bool stopped = !service.started;
      if (service.started) {
        const auto failures_before = rollback_failures.size();
        rollback("stop " + name, [&] { driver_.stop_service(*service.state); });
        stopped = rollback_failures.size() == failures_before;
      }
      if (stopped) {
        const auto failures_before = rollback_failures.size();
        rollback("unload " + name, [&] { driver_.unload_image(service.plan); });
        service.hardware_removed = rollback_failures.size() == failures_before;
      }
    };
    if (reservation.plan.fallback.has_value()) {
      remove_hardware(fallback, "fallback service");
    }
    remove_hardware(primary, "primary service");

    const bool hardware_clean = rollback_failures.empty();
    rollback(hardware_clean ? "cancel reservation" : "abandon reservation",
             [&] {
               if (hardware_clean) {
                 registry_.cancel(reservation.handle);
               } else {
                 registry_.abandon(reservation.handle);
               }
             });

    const auto cleanup_registry_service = [&](materialized_service &service,
                                              const std::string &name) {
      if (!service.registered) {
        return;
      }
      if (service.hardware_removed) {
        rollback("remove " + name + " registry entry", [&] {
          registry_.remove_loaded_service(service.state->service_id,
                                          service.state->generation);
        });
      } else {
        rollback("quarantine " + name, [&] {
          registry_.update_service_state(
              service.state->service_id, service.state->generation,
              service_health::quarantined, service.state->generation);
        });
      }
    };
    if (reservation.plan.fallback.has_value()) {
      cleanup_registry_service(fallback, "fallback service");
    }
    cleanup_registry_service(primary, "primary service");

    if (!rollback_failures.empty()) {
      registry_.require_recovery();
    }
    throw transaction_error(primary_failure, std::move(rollback_failures),
                            registry_.recovery_required());
  }
}

void admission_executor::release(const capability_handle &handle) {
  const auto view = registry_.lookup(handle);
  const auto snapshot = registry_.snapshot();
  const auto find_snapshot_service = [&](const std::string &service_id) {
    const auto found = std::find_if(
        snapshot.services.begin(), snapshot.services.end(),
        [&](const auto &service) { return service.service_id == service_id; });
    if (found == snapshot.services.end()) {
      throw registry_error(registry_result::not_found,
                           "capability service is absent from the registry");
    }
    return *found;
  };
  const auto primary = find_snapshot_service(view.primary_service_id);
  std::optional<loaded_service_state> fallback;
  if (view.fallback_service_id.has_value()) {
    fallback = find_snapshot_service(*view.fallback_service_id);
  }

  std::vector<std::string> failures;
  const auto cleanup = [&](const std::string &operation, auto action) {
    try {
      action();
    } catch (...) {
      failures.push_back(operation + ": " + exception_message());
    }
  };

  if (fallback.has_value()) {
    cleanup("remove fallback",
            [&] { driver_.remove_fallback(view.hardware_capability_id); });
  }
  cleanup("remove route",
          [&] { driver_.remove_route(view.hardware_capability_id); });
  if (fallback.has_value()) {
    cleanup("release fallback context", [&] {
      driver_.release_context(*fallback, view.request.context_id);
    });
  }
  cleanup("release primary context",
          [&] { driver_.release_context(primary, view.request.context_id); });
  if (view.resident_frame.has_value()) {
    cleanup("release resident frame",
            [&] { driver_.release_frame(*view.resident_frame); });
  }

  if (failures.empty()) {
    cleanup("release registry capability", [&] { registry_.release(handle); });
  }
  if (!failures.empty()) {
    const auto quarantine = [&](const loaded_service_state &service,
                                const std::string &name) {
      cleanup("quarantine " + name, [&] {
        registry_.update_service_state(service.service_id, service.generation,
                                       service_health::quarantined,
                                       service.generation);
      });
    };
    if (fallback.has_value()) {
      quarantine(*fallback, "fallback service");
    }
    quarantine(primary, "primary service");
    registry_.require_recovery();
    throw transaction_error("capability release cleanup failed",
                            std::move(failures), true);
  }
}

} // namespace qshell::os
