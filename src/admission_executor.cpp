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
  bool registry_resident = false;
  bool registered = false;
  bool coprocessor_bind_attempted = false;
  bool coprocessor_acquired = false;
  bool coprocessor_unbound = false;
  bool context_initialized = false;
  bool hardware_removed = false;
};

class maintenance_guard {
public:
  explicit maintenance_guard(host_registry &registry) : registry_(registry) {
    registry_.begin_maintenance();
  }
  ~maintenance_guard() {
    try {
      registry_.end_maintenance();
    } catch (...) {
    }
  }

private:
  host_registry &registry_;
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
      service.registry_resident = true;
      if (service.plan.coprocessor.has_value()) {
        service.state->coprocessor =
            driver_.verify_coprocessor(service.plan, *service.state);
      }
      return;
    }
    driver_.load_image(service.plan);
    service.image_loaded = true;
    service.state = driver_.start_service(service.plan);
    service.started = true;
    if (service.plan.coprocessor.has_value()) {
      try {
        service.state->coprocessor =
            driver_.bind_coprocessor(service.plan, *service.state);
        service.coprocessor_bind_attempted = true;
        service.coprocessor_acquired = true;
      } catch (const coprocessor_lifecycle_error &error) {
        service.coprocessor_bind_attempted = error.binding_may_remain();
        throw;
      }
    }
    service.state =
        driver_.configure_scheduler(*service.state, service.plan.scheduler);
    registry_.register_loaded_service(*service.state);
    service.registry_resident = true;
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
    try {
      driver_.install_route(route, primary.state->generation);
      route_installed = true;
    } catch (const route_authority_error &error) {
      route_installed = error.authority_may_remain();
      throw;
    }

    if (reservation.plan.fallback.has_value()) {
      fallback_installed = true;
      driver_.install_fallback(reservation.hardware_capability_id,
                               fallback.state->endpoint_id,
                               fallback.state->generation);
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
        return true;
      } catch (...) {
        rollback_failures.push_back(operation + ": " + exception_message());
        return false;
      }
    };

    if (fallback_installed) {
      rollback("remove fallback", [&] {
        driver_.remove_fallback(reservation.hardware_capability_id);
      });
    }

    bool authority_retired = !route_installed;
    if (route_installed && rollback("remove route", [&] {
          driver_.remove_route(reservation.hardware_capability_id);
        })) {
      authority_retired = rollback("fence route", [&] {
        driver_.fence_route(reservation.hardware_capability_id);
      });
    }

    bool dependencies_clean = authority_retired;
    if (dependencies_clean && fallback.context_initialized) {
      dependencies_clean = rollback("release fallback context", [&] {
        driver_.release_context(*fallback.state, request.context_id);
      });
    }
    if (dependencies_clean && primary.context_initialized) {
      dependencies_clean = rollback("release primary context", [&] {
        driver_.release_context(*primary.state, request.context_id);
      });
    }
    if (dependencies_clean && frame.has_value()) {
      dependencies_clean = rollback("release resident frame",
                                    [&] { driver_.release_frame(*frame); });
    }

    const auto release_coprocessor = [&](materialized_service &service,
                                         const std::string &name) {
      if (!dependencies_clean || !service.coprocessor_bind_attempted) {
        return;
      }
      if (!service.coprocessor_acquired ||
          !service.state->coprocessor.has_value()) {
        rollback_failures.push_back(name +
                                    " co-processor bind outcome is uncertain");
        dependencies_clean = false;
        return;
      }
      const auto quiesced = rollback("quiesce " + name + " co-processor", [&] {
        service.state->coprocessor =
            driver_.quiesce_coprocessor(*service.state);
      });
      if (quiesced && service.state->coprocessor->status ==
                          coprocessor_binding_status::unbound) {
        service.coprocessor_unbound = true;
      } else if (quiesced) {
        service.coprocessor_unbound =
            rollback("unbind " + name + " co-processor",
                     [&] { driver_.unbind_coprocessor(*service.state); });
      }
      dependencies_clean = dependencies_clean && service.coprocessor_unbound;
    };
    if (reservation.plan.fallback.has_value()) {
      release_coprocessor(fallback, "fallback service");
    }
    release_coprocessor(primary, "primary service");

    const auto remove_hardware = [&](materialized_service &service,
                                     const std::string &name) {
      if (!dependencies_clean || !service.image_loaded) {
        return;
      }
      bool stopped = !service.started;
      if (service.started) {
        stopped = rollback("stop " + name,
                           [&] { driver_.stop_service(*service.state); });
      }
      if (stopped) {
        service.hardware_removed = rollback(
            "unload " + name, [&] { driver_.unload_image(service.plan); });
      }
      dependencies_clean = dependencies_clean && service.hardware_removed;
    };
    if (reservation.plan.fallback.has_value()) {
      remove_hardware(fallback, "fallback service");
    }
    remove_hardware(primary, "primary service");

    const bool cleanup_clean = rollback_failures.empty();
    const bool reservation_clean = rollback(
        cleanup_clean ? "cancel reservation" : "abandon reservation", [&] {
          if (cleanup_clean) {
            registry_.cancel(reservation.handle);
          } else {
            registry_.abandon(reservation.handle);
          }
        });
    const bool clean = cleanup_clean && reservation_clean;
    if (!clean) {
      rollback("quiesce QShell routing", [&] { driver_.quiesce_routing(); });
    }

    const auto reconcile_service = [&](materialized_service &service,
                                       const std::string &name) {
      if (!service.state.has_value()) {
        return;
      }
      if (service.registered && service.hardware_removed) {
        rollback("remove " + name + " registry entry", [&] {
          if (service.state->coprocessor.has_value()) {
            registry_.complete_service_eviction(
                service.state->service_id, service.state->generation,
                service.state->coprocessor->binding_generation);
          } else {
            registry_.remove_loaded_service(service.state->service_id,
                                            service.state->generation);
          }
        });
        return;
      }
      if (!clean) {
        const auto prior = *service.state;
        const auto quarantined =
            rollback("quarantine " + name + " hardware", [&] {
              service.state = driver_.quarantine_service(prior);
            });
        if (quarantined && service.registry_resident) {
          rollback("quarantine " + name + " registry entry", [&] {
            registry_.update_service_state(
                service.state->service_id, prior.generation,
                service_health::quarantined, service.state->generation);
          });
        }
      }
    };
    if (reservation.plan.fallback.has_value()) {
      reconcile_service(fallback, "fallback service");
    }
    reconcile_service(primary, "primary service");

    if (!rollback_failures.empty()) {
      registry_.require_recovery();
    }
    throw transaction_error(primary_failure, std::move(rollback_failures),
                            registry_.recovery_required());
  }
}

void admission_executor::evict(const std::string &service_id) {
  maintenance_guard maintenance(registry_);
  const auto snapshot = registry_.snapshot();
  const auto found = std::find_if(
      snapshot.services.begin(), snapshot.services.end(),
      [&](const auto &service) { return service.service_id == service_id; });
  if (found == snapshot.services.end()) {
    throw registry_error(registry_result::not_found,
                         "service eviction target is absent");
  }
  auto service = *found;
  if (!service.admitted_routes.empty() ||
      !service.fallback_reservations.empty()) {
    throw registry_error(registry_result::conflict,
                         "service eviction target still owns routes");
  }

  service_plan plan;
  plan.artifact_id = service.artifact_id;
  plan.service_id = service.service_id;
  plan.slot_id = service.slot_id;
  plan.physical_slot = service.physical_slot;
  plan.endpoint_id = service.endpoint_id;
  plan.service_generation = service.generation;

  std::vector<std::string> failures;
  const auto attempt = [&](const std::string &operation, auto action) {
    try {
      action();
      return true;
    } catch (...) {
      failures.push_back(operation + ": " + exception_message());
      return false;
    }
  };
  const auto step = [&](const std::string &operation, auto action) {
    if (!failures.empty()) {
      return false;
    }
    return attempt(operation, action);
  };

  const auto prior_generation = service.generation;
  const bool had_coprocessor = service.coprocessor.has_value();
  std::uint32_t binding_generation = 0;
  bool coprocessor_contained = !had_coprocessor;
  if (had_coprocessor) {
    binding_generation = service.coprocessor->binding_generation;
    coprocessor_contained = attempt("quiesce service co-processor", [&] {
      service.coprocessor = driver_.quiesce_coprocessor(service);
    });
    if (!coprocessor_contained) {
      coprocessor_contained = attempt("contain service co-processor", [&] {
        service.coprocessor = driver_.contain_coprocessor(service);
      });
    }
  }
  const bool service_quarantined = attempt("quarantine service hardware", [&] {
    service = driver_.quarantine_service(service);
  });
  bool registry_contained = false;
  if (service_quarantined && coprocessor_contained) {
    registry_contained = attempt("quarantine service registry", [&] {
      if (!had_coprocessor) {
        registry_.update_service_state(service.service_id, prior_generation,
                                       service_health::quarantined,
                                       service.generation);
      } else if (service.coprocessor->status ==
                 coprocessor_binding_status::unbound) {
        registry_.update_detached_service(
            service.service_id, prior_generation, service_health::quarantined,
            service.generation, binding_generation);
        service.coprocessor.reset();
      } else {
        registry_.update_contained_service(
            service.service_id, prior_generation, service_health::quarantined,
            service.generation, *service.coprocessor);
      }
    });
  }
  if (had_coprocessor && registry_contained &&
      service.coprocessor.has_value()) {
    if (step("unbind service co-processor",
             [&] { driver_.unbind_coprocessor(service); })) {
      step("detach service co-processor registry entry", [&] {
        registry_.detach_coprocessor(service.service_id, service.generation,
                                     binding_generation);
        service.coprocessor.reset();
      });
    }
  }
  step("stop service", [&] { driver_.stop_service(service); });
  step("unload service image", [&] { driver_.unload_image(plan); });
  step("remove service registry entry", [&] {
    registry_.remove_loaded_service(service.service_id, service.generation);
  });

  if (!failures.empty()) {
    registry_.require_recovery();
    throw transaction_error("service eviction failed", std::move(failures),
                            true);
  }
}

void admission_executor::release(const capability_handle &handle) {
  maintenance_guard maintenance(registry_);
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
      return true;
    } catch (...) {
      failures.push_back(operation + ": " + exception_message());
      return false;
    }
  };

  if (fallback.has_value()) {
    cleanup("remove fallback",
            [&] { driver_.remove_fallback(view.hardware_capability_id); });
  }
  const bool route_removed = cleanup("remove route", [&] {
    driver_.remove_route(view.hardware_capability_id);
  });
  const bool route_fenced = route_removed && cleanup("fence route", [&] {
                              driver_.fence_route(view.hardware_capability_id);
                            });

  bool dependencies_clean = route_fenced;
  if (dependencies_clean && fallback.has_value()) {
    dependencies_clean = cleanup("release fallback context", [&] {
      driver_.release_context(*fallback, view.request.context_id);
    });
  }
  if (dependencies_clean) {
    dependencies_clean = cleanup("release primary context", [&] {
      driver_.release_context(primary, view.request.context_id);
    });
  }
  if (dependencies_clean && view.resident_frame.has_value()) {
    dependencies_clean = cleanup("release resident frame", [&] {
      driver_.release_frame(*view.resident_frame);
    });
  }
  if (dependencies_clean && failures.empty()) {
    cleanup("release registry capability", [&] { registry_.release(handle); });
  }

  if (!failures.empty()) {
    cleanup("quiesce QShell routing", [&] { driver_.quiesce_routing(); });
    const auto quarantine = [&](const loaded_service_state &service,
                                const std::string &name) {
      std::optional<coprocessor_binding_state> contained_coprocessor;
      bool coprocessor_contained = !service.coprocessor.has_value();
      if (service.coprocessor.has_value()) {
        coprocessor_contained =
            cleanup("quiesce " + name + " co-processor", [&] {
              contained_coprocessor = driver_.quiesce_coprocessor(service);
            });
        if (!coprocessor_contained) {
          coprocessor_contained =
              cleanup("contain " + name + " co-processor", [&] {
                contained_coprocessor = driver_.contain_coprocessor(service);
              });
        }
        if (coprocessor_contained &&
            contained_coprocessor->status !=
                coprocessor_binding_status::quiesced &&
            contained_coprocessor->status !=
                coprocessor_binding_status::faulted &&
            contained_coprocessor->status !=
                coprocessor_binding_status::unbound) {
          failures.push_back(name +
                             " co-processor containment state is invalid");
          coprocessor_contained = false;
        }
      }
      std::optional<loaded_service_state> authoritative;
      if (cleanup("quarantine " + name + " hardware", [&] {
            authoritative = driver_.quarantine_service(service);
          })) {
        if (service.coprocessor.has_value() && coprocessor_contained) {
          cleanup("contain " + name + " registry entry", [&] {
            if (contained_coprocessor->status ==
                coprocessor_binding_status::unbound) {
              registry_.update_detached_service(
                  service.service_id, service.generation,
                  service_health::quarantined, authoritative->generation,
                  service.coprocessor->binding_generation);
            } else {
              registry_.update_contained_service(
                  service.service_id, service.generation,
                  service_health::quarantined, authoritative->generation,
                  *contained_coprocessor);
            }
          });
        } else if (!service.coprocessor.has_value()) {
          cleanup("quarantine " + name + " registry entry", [&] {
            registry_.update_service_state(
                service.service_id, service.generation,
                service_health::quarantined, authoritative->generation);
          });
        }
      }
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
