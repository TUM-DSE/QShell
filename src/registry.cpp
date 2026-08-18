#include "qshell/registry.hpp"

#include <algorithm>
#include <set>
#include <utility>

namespace qshell::os {
namespace {

bool scheduler_equal(const scheduler_policy_state &left,
                     const scheduler_policy_state &right) {
  return left.kind == right.kind &&
         left.maximum_streams == right.maximum_streams &&
         left.maximum_records_per_stream == right.maximum_records_per_stream &&
         left.maximum_record_beats == right.maximum_record_beats &&
         left.service_interval_cycles == right.service_interval_cycles;
}

bool coprocessor_binding_contained(const coprocessor_binding_state &binding) {
  if (binding.status == coprocessor_binding_status::quiesced) {
    return !binding.application_decoupled && binding.streams_idle &&
           binding.mmio_idle && binding.provider_idle;
  }
  if (binding.status == coprocessor_binding_status::faulted) {
    return binding.application_decoupled && binding.streams_idle &&
           binding.mmio_idle && binding.provider_idle;
  }
  return false;
}

bool coprocessor_binding_usable(const coprocessor_binding_state &binding) {
  return binding.status == coprocessor_binding_status::ready &&
         !binding.application_decoupled;
}

bool coprocessor_plan_matches(const loaded_service_state &service,
                              const service_plan &plan) {
  if (!plan.coprocessor.has_value()) {
    return !service.coprocessor.has_value();
  }
  if (!service.coprocessor.has_value()) {
    return false;
  }
  const auto &selection = *plan.coprocessor;
  const auto &binding = *service.coprocessor;
  return binding.logical_port == selection.logical_port &&
         binding.endpoint_id == selection.endpoint_id &&
         binding.endpoint_generation == selection.endpoint_generation &&
         binding.binding_generation != 0 &&
         (selection.binding_generation == 0 ||
          binding.binding_generation == selection.binding_generation) &&
         coprocessor_binding_usable(binding) &&
         binding.service_id == service.service_id;
}

bool service_plan_matches(const loaded_service_state &service,
                          const service_plan &plan) {
  return service.artifact_id == plan.artifact_id &&
         service.slot_id == plan.slot_id &&
         service.physical_slot == plan.physical_slot &&
         service.endpoint_id == plan.endpoint_id &&
         coprocessor_plan_matches(service, plan);
}

} // namespace

admission_error::admission_error(admission_failure failure)
    : std::runtime_error(
          "admission rejected: " + std::string(to_string(failure.reason)) +
          (failure.subject.empty() ? "" : ": " + failure.subject)),
      failure_(std::move(failure)) {}

registry_error::registry_error(registry_result result,
                               const std::string &message)
    : std::runtime_error(message), result_(result) {}

host_registry::host_registry(fleet_snapshot initial_state,
                             std::uint64_t registry_secret)
    : state_(std::move(initial_state)), secret_(registry_secret),
      registry_tag_(make_nonce(registry_secret, 0, 0)) {
  validate_initial_state();
}

std::uint64_t host_registry::make_nonce(std::uint64_t secret,
                                        std::uint64_t sequence,
                                        std::uint32_t hardware_capability_id) {
  std::uint64_t value =
      secret ^ (sequence + 0x9e3779b97f4a7c15ull) ^ hardware_capability_id;
  value = (value ^ (value >> 30)) * 0xbf58476d1ce4e5b9ull;
  value = (value ^ (value >> 27)) * 0x94d049bb133111ebull;
  value ^= value >> 31;
  return value == 0 ? 1 : value;
}

void host_registry::validate_initial_state() const {
  if (secret_ == 0 || state_.shell.fpga_id.empty() ||
      state_.shell.maximum_route_capabilities == 0) {
    throw registry_error(registry_result::invalid_state,
                         "registry shell state or secret is invalid");
  }

  std::set<std::uint32_t> endpoint_ids;
  for (const auto &endpoint : state_.endpoints) {
    if (endpoint.endpoint_id == 0 ||
        !endpoint_ids.insert(endpoint.endpoint_id).second) {
      throw registry_error(registry_result::invalid_state,
                           "endpoint identity is zero or duplicated");
    }
  }

  std::set<std::uint16_t> coprocessor_endpoints;
  for (const auto &provider : state_.coprocessors) {
    if (provider.endpoint_id == 0 || provider.processor_class.empty() ||
        provider.stream_abi == 0 || provider.mmio_abi == 0 ||
        provider.runtime_abi.empty() || provider.firmware_abi.empty() ||
        provider.image_identity.empty() || provider.maximum_packet_beats == 0 ||
        !coprocessor_endpoints.insert(provider.endpoint_id).second ||
        provider.endpoint_generation == 0) {
      throw registry_error(registry_result::invalid_state,
                           "coprocessor provider identity is invalid");
    }
    if (provider.binding.has_value() &&
        (provider.binding->logical_port >=
             state_.shell.coprocessor_port_count ||
         provider.binding->endpoint_id != provider.endpoint_id ||
         provider.binding->endpoint_generation !=
             provider.endpoint_generation ||
         provider.binding->binding_generation == 0 ||
         provider.binding->service_id.empty() ||
         (!coprocessor_binding_usable(*provider.binding) &&
          !coprocessor_binding_contained(*provider.binding)))) {
      throw registry_error(registry_result::invalid_state,
                           "coprocessor provider binding is invalid");
    }
  }

  std::set<std::string> artifact_ids;
  for (const auto &artifact : state_.artifacts) {
    if (artifact.artifact_id.empty() ||
        !artifact_ids.insert(artifact.artifact_id).second) {
      throw registry_error(registry_result::invalid_state,
                           "artifact identity is empty or duplicated");
    }
  }

  std::set<std::string> slot_ids;
  std::set<std::uint16_t> physical_slots;
  std::set<std::uint32_t> slot_endpoints;
  for (const auto &slot : state_.slots) {
    if (slot.slot_id.empty() || slot.fpga_id != state_.shell.fpga_id ||
        slot.service_endpoint_id == 0 ||
        !slot_ids.insert(slot.slot_id).second ||
        !physical_slots.insert(slot.physical_slot).second ||
        !slot_endpoints.insert(slot.service_endpoint_id).second) {
      throw registry_error(registry_result::invalid_state,
                           "slot identity or topology is invalid");
    }
  }

  std::set<std::string> service_ids;
  std::set<std::uint32_t> service_endpoints;
  std::set<std::pair<std::string, std::uint16_t>> bound_coprocessor_roles;
  for (const auto &service : state_.services) {
    if (service.service_id.empty() || service.generation == 0 ||
        !service_ids.insert(service.service_id).second ||
        !service_endpoints.insert(service.endpoint_id).second ||
        !service.admitted_routes.empty() ||
        !service.fallback_reservations.empty()) {
      throw registry_error(
          registry_result::invalid_state,
          "loaded service identity or initial routes are invalid");
    }
    const auto artifact =
        std::find_if(state_.artifacts.begin(), state_.artifacts.end(),
                     [&](const auto &candidate) {
                       return candidate.artifact_id == service.artifact_id;
                     });
    if (artifact == state_.artifacts.end()) {
      throw registry_error(registry_result::invalid_state,
                           "loaded service artifact is absent");
    }
    const bool requires_coprocessor =
        artifact->auxiliary.kind == auxiliary_kind::coprocessor;
    const bool contained_without_provider =
        requires_coprocessor && !service.coprocessor.has_value() &&
        (service.health == service_health::quarantined ||
         service.health == service_health::faulted);
    if (requires_coprocessor != service.coprocessor.has_value() &&
        !contained_without_provider) {
      throw registry_error(registry_result::invalid_state,
                           "loaded service auxiliary binding is inconsistent");
    }
    const auto slot = std::find_if(
        state_.slots.begin(), state_.slots.end(), [&](const auto &candidate) {
          return candidate.slot_id == service.slot_id;
        });
    if (slot == state_.slots.end() ||
        slot->physical_slot != service.physical_slot ||
        slot->service_endpoint_id != service.endpoint_id ||
        !slot->loaded_service_id.has_value() ||
        *slot->loaded_service_id != service.service_id) {
      throw registry_error(registry_result::invalid_state,
                           "loaded service does not match its slot");
    }
    if (service.coprocessor.has_value()) {
      if (!artifact->auxiliary.coprocessor.has_value()) {
        throw registry_error(registry_result::invalid_state,
                             "coprocessor artifact requirement is absent");
      }
      const auto &requirement = *artifact->auxiliary.coprocessor;
      if (!bound_coprocessor_roles
               .insert({service.slot_id, service.coprocessor->logical_port})
               .second) {
        throw registry_error(registry_result::invalid_state,
                             "coprocessor logical role is duplicated");
      }
      const auto provider = std::find_if(
          state_.coprocessors.begin(), state_.coprocessors.end(),
          [&](const auto &candidate) {
            return candidate.endpoint_id == service.coprocessor->endpoint_id;
          });
      if (provider == state_.coprocessors.end() ||
          !provider->binding.has_value() ||
          std::find(provider->reachable_slots.begin(),
                    provider->reachable_slots.end(),
                    service.slot_id) == provider->reachable_slots.end() ||
          provider->stream_abi != requirement.stream_abi ||
          provider->mmio_abi != requirement.mmio_abi ||
          provider->runtime_abi != requirement.runtime_abi ||
          provider->firmware_abi != requirement.firmware_abi ||
          provider->image_identity != requirement.image_identity ||
          provider->maximum_packet_beats < requirement.maximum_packet_beats ||
          !provider->available || !provider->healthy || provider->faulted ||
          service.coprocessor->logical_port != requirement.logical_port ||
          provider->binding->logical_port !=
              service.coprocessor->logical_port ||
          provider->binding->endpoint_generation !=
              service.coprocessor->endpoint_generation ||
          provider->binding->binding_generation !=
              service.coprocessor->binding_generation ||
          provider->binding->service_id != service.service_id ||
          service.coprocessor->service_id != service.service_id ||
          provider->binding->status != service.coprocessor->status ||
          ((service.health == service_health::healthy &&
            !coprocessor_binding_usable(*service.coprocessor)) ||
           (service.health != service_health::healthy &&
            !coprocessor_binding_contained(*service.coprocessor))) ||
          provider->binding->application_decoupled !=
              service.coprocessor->application_decoupled ||
          provider->binding->physical_slot != service.physical_slot ||
          service.coprocessor->physical_slot != service.physical_slot) {
        throw registry_error(registry_result::invalid_state,
                             "loaded service coprocessor binding is invalid");
      }
    }
  }

  for (const auto &provider : state_.coprocessors) {
    if (!provider.binding.has_value()) {
      continue;
    }
    const auto owner = std::find_if(
        state_.services.begin(), state_.services.end(),
        [&](const auto &service) {
          return service.service_id == provider.binding->service_id;
        });
    if (owner == state_.services.end() || !owner->coprocessor.has_value() ||
        owner->coprocessor->endpoint_id != provider.endpoint_id ||
        owner->coprocessor->binding_generation !=
            provider.binding->binding_generation) {
      throw registry_error(
          registry_result::invalid_state,
          "coprocessor provider owner is absent or inconsistent");
    }
  }

  for (const auto &slot : state_.slots) {
    if (slot.loaded_service_id.has_value() &&
        service_ids.count(*slot.loaded_service_id) == 0) {
      throw registry_error(registry_result::invalid_state,
                           "slot references an absent loaded service");
    }
  }
}

fleet_snapshot host_registry::snapshot() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return state_;
}

loaded_service_state &
host_registry::find_service(const std::string &service_id) {
  const auto found = std::find_if(
      state_.services.begin(), state_.services.end(),
      [&](const auto &service) { return service.service_id == service_id; });
  if (found == state_.services.end()) {
    throw registry_error(registry_result::not_found,
                         "loaded service was not found: " + service_id);
  }
  return *found;
}

const loaded_service_state &
host_registry::find_service(const std::string &service_id) const {
  const auto found = std::find_if(
      state_.services.begin(), state_.services.end(),
      [&](const auto &service) { return service.service_id == service_id; });
  if (found == state_.services.end()) {
    throw registry_error(registry_result::not_found,
                         "loaded service was not found: " + service_id);
  }
  return *found;
}

const slot_state &host_registry::find_slot(const std::string &slot_id) const {
  const auto found =
      std::find_if(state_.slots.begin(), state_.slots.end(),
                   [&](const auto &slot) { return slot.slot_id == slot_id; });
  if (found == state_.slots.end()) {
    throw registry_error(registry_result::not_found,
                         "slot was not found: " + slot_id);
  }
  return *found;
}

void host_registry::register_loaded_service(loaded_service_state service) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (service.service_id.empty() || service.generation == 0 ||
      service.endpoint_id == 0 || !service.admitted_routes.empty() ||
      !service.fallback_reservations.empty()) {
    throw registry_error(registry_result::invalid_state,
                         "loaded service registration is invalid");
  }
  if (std::any_of(state_.services.begin(), state_.services.end(),
                  [&](const auto &current) {
                    return current.service_id == service.service_id ||
                           current.endpoint_id == service.endpoint_id;
                  })) {
    throw registry_error(registry_result::conflict,
                         "loaded service identity is already in use");
  }
  const auto artifact = std::find_if(
      state_.artifacts.begin(), state_.artifacts.end(), [&](const auto &value) {
        return value.artifact_id == service.artifact_id;
      });
  if (artifact == state_.artifacts.end()) {
    throw registry_error(registry_result::not_found,
                         "loaded service artifact is not registered");
  }
  const bool requires_coprocessor =
      artifact->auxiliary.kind == auxiliary_kind::coprocessor;
  if (requires_coprocessor != service.coprocessor.has_value()) {
    throw registry_error(registry_result::conflict,
                         "loaded service auxiliary binding is inconsistent");
  }
  std::optional<std::uint16_t> provider_to_bind;
  if (service.coprocessor.has_value()) {
    if (!artifact->auxiliary.coprocessor.has_value()) {
      throw registry_error(registry_result::conflict,
                           "coprocessor artifact requirement is absent");
    }
    const auto &requirement = *artifact->auxiliary.coprocessor;
    if (std::any_of(state_.services.begin(), state_.services.end(),
                    [&](const auto &current) {
                      return current.slot_id == service.slot_id &&
                             current.coprocessor.has_value() &&
                             current.coprocessor->logical_port ==
                                 service.coprocessor->logical_port;
                    })) {
      throw registry_error(registry_result::conflict,
                           "coprocessor logical role is already owned");
    }
    const auto provider = std::find_if(
        state_.coprocessors.begin(), state_.coprocessors.end(),
        [&](const auto &candidate) {
          return candidate.endpoint_id == service.coprocessor->endpoint_id;
        });
    if (provider == state_.coprocessors.end() ||
        provider->binding.has_value() ||
        std::find(provider->reachable_slots.begin(),
                  provider->reachable_slots.end(),
                  service.slot_id) == provider->reachable_slots.end() ||
        provider->stream_abi != requirement.stream_abi ||
        provider->mmio_abi != requirement.mmio_abi ||
        provider->runtime_abi != requirement.runtime_abi ||
        provider->firmware_abi != requirement.firmware_abi ||
        provider->image_identity != requirement.image_identity ||
        provider->maximum_packet_beats < requirement.maximum_packet_beats ||
        !provider->available || !provider->healthy || provider->faulted ||
        provider->endpoint_generation !=
            service.coprocessor->endpoint_generation ||
        service.coprocessor->logical_port != requirement.logical_port ||
        service.coprocessor->binding_generation == 0 ||
        service.coprocessor->status != coprocessor_binding_status::ready ||
        service.coprocessor->application_decoupled ||
        service.coprocessor->physical_slot != service.physical_slot ||
        service.coprocessor->service_id != service.service_id) {
      throw registry_error(
          registry_result::conflict,
          "loaded service coprocessor is not authoritatively bound");
    }
    provider_to_bind = provider->endpoint_id;
  }
  auto slot = std::find_if(state_.slots.begin(), state_.slots.end(),
                           [&](const auto &candidate) {
                             return candidate.slot_id == service.slot_id;
                           });
  if (slot == state_.slots.end() || !slot->available ||
      slot->physical_slot != service.physical_slot ||
      slot->loaded_service_id.has_value() ||
      slot->service_endpoint_id != service.endpoint_id) {
    throw registry_error(registry_result::conflict,
                         "loaded service slot is unavailable or incompatible");
  }
  if (pending_.has_value()) {
    const auto matches_primary =
        service_plan_matches(service, pending_->plan.primary);
    const auto matches_fallback =
        pending_->plan.fallback.has_value() &&
        service_plan_matches(service, *pending_->plan.fallback);
    if (!matches_primary && !matches_fallback) {
      throw registry_error(registry_result::busy,
                           "an unrelated service cannot load during admission");
    }
  }
  state_.services.reserve(state_.services.size() + 1);
  if (provider_to_bind.has_value()) {
    auto provider =
        std::find_if(state_.coprocessors.begin(), state_.coprocessors.end(),
                     [&](const auto &candidate) {
                       return candidate.endpoint_id == *provider_to_bind;
                     });
    provider->binding = service.coprocessor;
  }
  slot->loaded_service_id = service.service_id;
  state_.services.push_back(std::move(service));
  std::sort(state_.services.begin(), state_.services.end(),
            [](const auto &left, const auto &right) {
              return left.service_id < right.service_id;
            });
}

void host_registry::update_service_state(const std::string &service_id,
                                         std::uint32_t expected_generation,
                                         service_health health,
                                         std::uint32_t new_generation) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "service state cannot change during admission");
  }
  auto &service = find_service(service_id);
  if (service.generation != expected_generation) {
    throw registry_error(registry_result::stale_generation,
                         "loaded service generation is stale");
  }
  if (new_generation == 0 || new_generation < service.generation) {
    throw registry_error(registry_result::invalid_state,
                         "new loaded service generation is invalid");
  }
  if (new_generation != service.generation &&
      (!service.admitted_routes.empty() ||
       !service.fallback_reservations.empty()) &&
      health != service_health::quarantined &&
      health != service_health::faulted) {
    throw registry_error(
        registry_result::conflict,
        "only containment may advance a generation with published routes");
  }
  service.health = health;
  service.generation = new_generation;
}

void host_registry::update_contained_service(
    const std::string &service_id, std::uint32_t expected_generation,
    service_health health, std::uint32_t new_generation,
    coprocessor_binding_state binding) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "service containment cannot change during admission");
  }
  auto &service = find_service(service_id);
  if (service.generation != expected_generation ||
      !service.coprocessor.has_value() ||
      service.coprocessor->binding_generation != binding.binding_generation) {
    throw registry_error(registry_result::stale_generation,
                         "contained service identity is stale");
  }
  if (health != service_health::quarantined &&
      health != service_health::faulted) {
    throw registry_error(registry_result::invalid_state,
                         "contained service health is invalid");
  }
  if (new_generation == 0 || new_generation < expected_generation ||
      binding.logical_port != service.coprocessor->logical_port ||
      binding.physical_slot != service.physical_slot ||
      binding.endpoint_id != service.coprocessor->endpoint_id ||
      binding.endpoint_generation != service.coprocessor->endpoint_generation ||
      binding.service_id != service.service_id ||
      !coprocessor_binding_contained(binding)) {
    throw registry_error(registry_result::invalid_state,
                         "contained co-processor binding is invalid");
  }
  auto provider =
      std::find_if(state_.coprocessors.begin(), state_.coprocessors.end(),
                   [&](const auto &candidate) {
                     return candidate.endpoint_id == binding.endpoint_id;
                   });
  if (provider == state_.coprocessors.end() || !provider->binding.has_value() ||
      provider->binding->binding_generation != binding.binding_generation ||
      provider->binding->service_id != service.service_id) {
    throw registry_error(registry_result::stale_generation,
                         "contained provider ownership is stale");
  }
  service.health = health;
  service.generation = new_generation;
  service.coprocessor = binding;
  provider->binding = std::move(binding);
}

void host_registry::detach_coprocessor(
    const std::string &service_id, std::uint32_t expected_generation,
    std::uint32_t expected_binding_generation) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "co-processor cannot detach during admission");
  }
  auto &service = find_service(service_id);
  if (service.generation != expected_generation ||
      !service.coprocessor.has_value() ||
      service.coprocessor->binding_generation != expected_binding_generation) {
    throw registry_error(registry_result::stale_generation,
                         "co-processor detach identity is stale");
  }
  if ((!service.admitted_routes.empty() ||
       !service.fallback_reservations.empty()) ||
      (service.health != service_health::quarantined &&
       service.health != service_health::faulted) ||
      !coprocessor_binding_contained(*service.coprocessor)) {
    throw registry_error(registry_result::conflict,
                         "co-processor detach prerequisites are not met");
  }
  auto provider = std::find_if(
      state_.coprocessors.begin(), state_.coprocessors.end(),
      [&](const auto &candidate) {
        return candidate.endpoint_id == service.coprocessor->endpoint_id;
      });
  if (provider == state_.coprocessors.end() || !provider->binding.has_value() ||
      provider->binding->binding_generation != expected_binding_generation ||
      provider->binding->service_id != service.service_id) {
    throw registry_error(registry_result::stale_generation,
                         "co-processor provider detach identity is stale");
  }
  provider->binding.reset();
  service.coprocessor.reset();
}

void host_registry::update_detached_service(
    const std::string &service_id, std::uint32_t expected_generation,
    service_health health, std::uint32_t new_generation,
    std::uint32_t expected_binding_generation) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "service detachment cannot change during admission");
  }
  auto &service = find_service(service_id);
  if (service.generation != expected_generation ||
      !service.coprocessor.has_value() ||
      service.coprocessor->binding_generation != expected_binding_generation) {
    throw registry_error(registry_result::stale_generation,
                         "detached service identity is stale");
  }
  if ((health != service_health::quarantined &&
       health != service_health::faulted) ||
      new_generation == 0 || new_generation < expected_generation) {
    throw registry_error(registry_result::invalid_state,
                         "detached service state is invalid");
  }
  auto provider = std::find_if(
      state_.coprocessors.begin(), state_.coprocessors.end(),
      [&](const auto &candidate) {
        return candidate.endpoint_id == service.coprocessor->endpoint_id;
      });
  if (provider == state_.coprocessors.end() || !provider->binding.has_value() ||
      provider->binding->binding_generation != expected_binding_generation ||
      provider->binding->service_id != service.service_id) {
    throw registry_error(registry_result::stale_generation,
                         "detached provider ownership is stale");
  }
  provider->binding.reset();
  service.coprocessor.reset();
  service.health = health;
  service.generation = new_generation;
}

void host_registry::remove_loaded_service(const std::string &service_id,
                                          std::uint32_t expected_generation) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "service cannot unload during admission");
  }
  auto service = std::find_if(state_.services.begin(), state_.services.end(),
                              [&](const auto &candidate) {
                                return candidate.service_id == service_id;
                              });
  if (service == state_.services.end()) {
    throw registry_error(registry_result::not_found,
                         "loaded service was not found: " + service_id);
  }
  if (service->generation != expected_generation) {
    throw registry_error(registry_result::stale_generation,
                         "loaded service generation is stale");
  }
  if (!service->admitted_routes.empty() ||
      !service->fallback_reservations.empty()) {
    throw registry_error(registry_result::conflict,
                         "loaded service still has route ownership");
  }
  if (service->coprocessor.has_value()) {
    throw registry_error(registry_result::conflict,
                         "coprocessor service requires transactional eviction");
  }
  auto slot = std::find_if(state_.slots.begin(), state_.slots.end(),
                           [&](const auto &candidate) {
                             return candidate.slot_id == service->slot_id;
                           });
  if (slot == state_.slots.end() || !slot->loaded_service_id.has_value() ||
      *slot->loaded_service_id != service_id) {
    throw registry_error(registry_result::invalid_state,
                         "loaded service slot ownership is inconsistent");
  }
  slot->loaded_service_id.reset();
  state_.services.erase(service);
}

void host_registry::complete_service_eviction(
    const std::string &service_id, std::uint32_t expected_generation,
    std::uint32_t expected_binding_generation) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "service cannot evict during admission");
  }
  auto service = std::find_if(state_.services.begin(), state_.services.end(),
                              [&](const auto &candidate) {
                                return candidate.service_id == service_id;
                              });
  if (service == state_.services.end()) {
    throw registry_error(registry_result::not_found,
                         "loaded service was not found: " + service_id);
  }
  if (service->generation != expected_generation ||
      !service->coprocessor.has_value() ||
      service->coprocessor->binding_generation != expected_binding_generation) {
    throw registry_error(registry_result::stale_generation,
                         "service eviction identity is stale");
  }
  if (!service->admitted_routes.empty() ||
      !service->fallback_reservations.empty()) {
    throw registry_error(registry_result::conflict,
                         "loaded service still has route ownership");
  }
  auto provider = std::find_if(
      state_.coprocessors.begin(), state_.coprocessors.end(),
      [&](const auto &candidate) {
        return candidate.endpoint_id == service->coprocessor->endpoint_id;
      });
  auto slot = std::find_if(state_.slots.begin(), state_.slots.end(),
                           [&](const auto &candidate) {
                             return candidate.slot_id == service->slot_id;
                           });
  if (provider == state_.coprocessors.end() || !provider->binding.has_value() ||
      provider->binding->service_id != service->service_id ||
      provider->binding->binding_generation != expected_binding_generation ||
      slot == state_.slots.end() || !slot->loaded_service_id.has_value() ||
      *slot->loaded_service_id != service_id) {
    throw registry_error(registry_result::invalid_state,
                         "service eviction ownership is inconsistent");
  }
  provider->binding.reset();
  slot->loaded_service_id.reset();
  state_.services.erase(service);
}

admission_reservation host_registry::reserve(const decoder_request &request) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value() || maintenance_active_) {
    throw registry_error(registry_result::busy,
                         "another lifecycle transaction is active");
  }
  if (recovery_required_) {
    throw registry_error(registry_result::invalid_state,
                         "registry requires operator recovery");
  }
  const auto planned = admission_planner().plan(state_, request);
  if (!planned.accepted()) {
    throw admission_error(planned.failure);
  }

  if (routes_.size() >= state_.shell.maximum_route_capabilities) {
    throw registry_error(registry_result::capacity_exhausted,
                         "hardware route-capability table is full");
  }
  if (next_hardware_capability_id_ == 0) {
    throw registry_error(registry_result::capacity_exhausted,
                         "route-capability identifier epoch is exhausted");
  }
  const auto hardware_capability_id = next_hardware_capability_id_++;

  ++sequence_;
  reservation_handle handle;
  handle.registry_tag_ = registry_tag_;
  handle.nonce_ = make_nonce(secret_, sequence_, hardware_capability_id);
  pending_ =
      pending_admission{handle, hardware_capability_id, request, *planned.plan};
  return {handle, hardware_capability_id, *planned.plan};
}

void host_registry::validate_reservation(
    const reservation_handle &reservation) const {
  if (!pending_.has_value() || reservation.registry_tag_ != registry_tag_ ||
      reservation.nonce_ == 0 ||
      reservation.nonce_ != pending_->handle.nonce_) {
    throw registry_error(registry_result::not_found,
                         "admission reservation is absent or stale");
  }
}

void host_registry::cancel(const reservation_handle &reservation) {
  std::lock_guard<std::mutex> lock(mutex_);
  validate_reservation(reservation);
  pending_.reset();
}

void host_registry::abandon(const reservation_handle &reservation) {
  std::lock_guard<std::mutex> lock(mutex_);
  validate_reservation(reservation);
  recovery_required_ = true;
  pending_.reset();
}

void host_registry::require_recovery() {
  std::lock_guard<std::mutex> lock(mutex_);
  recovery_required_ = true;
}

bool host_registry::recovery_required() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return recovery_required_;
}

void host_registry::begin_maintenance() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value() || maintenance_active_) {
    throw registry_error(registry_result::busy,
                         "another lifecycle transaction is active");
  }
  maintenance_active_ = true;
}

void host_registry::end_maintenance() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!maintenance_active_) {
    throw registry_error(registry_result::invalid_state,
                         "lifecycle transaction is not active");
  }
  maintenance_active_ = false;
}

void host_registry::reconcile(fleet_snapshot authoritative_state) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value() || maintenance_active_ || !routes_.empty()) {
    throw registry_error(registry_result::busy,
                         "registry cannot reconcile active ownership");
  }
  auto previous = std::move(state_);
  state_ = std::move(authoritative_state);
  try {
    validate_initial_state();
  } catch (...) {
    state_ = std::move(previous);
    throw;
  }
  recovery_required_ = false;
}

void host_registry::validate_service_for_plan(
    const loaded_service_state &service, const service_plan &plan) const {
  if (!service_plan_matches(service, plan) || service.generation == 0 ||
      service.health != service_health::healthy ||
      !scheduler_equal(service.scheduler, plan.scheduler) ||
      (!plan.service_id.empty() && service.service_id != plan.service_id) ||
      (plan.service_generation != 0 &&
       service.generation != plan.service_generation)) {
    throw registry_error(registry_result::conflict,
                         "loaded service does not match the admitted plan");
  }
  const auto &slot = find_slot(service.slot_id);
  if (slot.physical_slot != service.physical_slot ||
      !slot.loaded_service_id.has_value() ||
      *slot.loaded_service_id != service.service_id) {
    throw registry_error(registry_result::invalid_state,
                         "loaded service is not published by its slot");
  }
  if (service.coprocessor.has_value()) {
    const auto provider = std::find_if(
        state_.coprocessors.begin(), state_.coprocessors.end(),
        [&](const auto &candidate) {
          return candidate.endpoint_id == service.coprocessor->endpoint_id;
        });
    if (provider == state_.coprocessors.end() ||
        !provider->binding.has_value() ||
        provider->binding->binding_generation !=
            service.coprocessor->binding_generation ||
        provider->endpoint_generation !=
            service.coprocessor->endpoint_generation) {
      throw registry_error(registry_result::stale_generation,
                           "coprocessor binding changed after admission");
    }
  }
}

capability_handle
host_registry::commit(const reservation_handle &reservation,
                      const std::string &primary_service_id,
                      const std::optional<std::string> &fallback_service_id,
                      std::optional<resident_frame_binding> resident_frame) {
  std::lock_guard<std::mutex> lock(mutex_);
  validate_reservation(reservation);
  if (recovery_required_) {
    throw registry_error(registry_result::invalid_state,
                         "admission cannot publish during recovery");
  }
  auto &primary = find_service(primary_service_id);
  validate_service_for_plan(primary, pending_->plan.primary);

  loaded_service_state *fallback = nullptr;
  if (pending_->plan.fallback.has_value()) {
    if (!fallback_service_id.has_value() ||
        *fallback_service_id == primary_service_id) {
      throw registry_error(
          registry_result::conflict,
          "admitted fallback service is absent or not distinct");
    }
    fallback = &find_service(*fallback_service_id);
    validate_service_for_plan(*fallback, *pending_->plan.fallback);
  } else if (fallback_service_id.has_value()) {
    throw registry_error(registry_result::conflict,
                         "unplanned fallback service was supplied");
  }

  const admitted_route_state route_state{
      pending_->hardware_capability_id,
      pending_->request.source_endpoint_id,
      pending_->request.correction_endpoint_id,
      pending_->request.deadline_ns,
      pending_->request.queue_limit_records,
  };

  ++sequence_;
  capability_handle handle;
  handle.registry_tag_ = registry_tag_;
  handle.hardware_capability_id_ = pending_->hardware_capability_id;
  handle.nonce_ =
      make_nonce(secret_, sequence_, pending_->hardware_capability_id);

  auto published_plan = pending_->plan;
  published_plan.primary.service_id = primary.service_id;
  published_plan.primary.service_generation = primary.generation;
  if (published_plan.primary.coprocessor.has_value()) {
    published_plan.primary.coprocessor->binding_generation =
        primary.coprocessor->binding_generation;
  }
  if (fallback != nullptr) {
    published_plan.fallback->service_id = fallback->service_id;
    published_plan.fallback->service_generation = fallback->generation;
    if (published_plan.fallback->coprocessor.has_value()) {
      published_plan.fallback->coprocessor->binding_generation =
          fallback->coprocessor->binding_generation;
    }
  }
  route_capability_view view{
      pending_->hardware_capability_id,
      pending_->request.context_id,
      pending_->request,
      primary.service_id,
      fallback == nullptr ? std::nullopt
                          : std::optional<std::string>(fallback->service_id),
      std::move(resident_frame),
      std::move(published_plan),
  };
  route_entry published{handle, std::move(view)};

  primary.admitted_routes.reserve(primary.admitted_routes.size() + 1);
  if (fallback != nullptr) {
    fallback->fallback_reservations.reserve(
        fallback->fallback_reservations.size() + 1);
  }
  routes_.reserve(routes_.size() + 1);
  primary.admitted_routes.push_back(route_state);
  if (fallback != nullptr) {
    fallback->fallback_reservations.push_back(route_state);
  }
  routes_.push_back(std::move(published));
  std::sort(routes_.begin(), routes_.end(),
            [](const auto &left, const auto &right) {
              return left.view.hardware_capability_id <
                     right.view.hardware_capability_id;
            });
  pending_.reset();
  return handle;
}

const host_registry::route_entry &
host_registry::find_route(const capability_handle &handle) const {
  if (handle.registry_tag_ != registry_tag_ || handle.nonce_ == 0 ||
      handle.hardware_capability_id_ == 0) {
    throw registry_error(registry_result::not_found,
                         "route capability handle is foreign or invalid");
  }
  const auto found =
      std::find_if(routes_.begin(), routes_.end(),
                   [&](const auto &route) { return route.handle == handle; });
  if (found == routes_.end()) {
    throw registry_error(registry_result::not_found,
                         "route capability handle is absent or stale");
  }
  return *found;
}

host_registry::route_entry &
host_registry::find_route(const capability_handle &handle) {
  return const_cast<route_entry &>(std::as_const(*this).find_route(handle));
}

route_capability_view
host_registry::lookup(const capability_handle &handle) const {
  std::lock_guard<std::mutex> lock(mutex_);
  return find_route(handle).view;
}

void host_registry::release(const capability_handle &handle) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (pending_.has_value()) {
    throw registry_error(registry_result::busy,
                         "route cannot release during admission");
  }
  const auto &entry = find_route(handle);
  const auto hardware_capability_id = entry.view.hardware_capability_id;
  const auto primary_service_id = entry.view.primary_service_id;
  const auto fallback_service_id = entry.view.fallback_service_id;

  auto &primary = find_service(primary_service_id);
  loaded_service_state *fallback = nullptr;
  if (fallback_service_id.has_value()) {
    fallback = &find_service(*fallback_service_id);
  }
  primary.admitted_routes.erase(
      std::remove_if(
          primary.admitted_routes.begin(), primary.admitted_routes.end(),
          [&](const auto &route) {
            return route.hardware_capability_id == hardware_capability_id;
          }),
      primary.admitted_routes.end());
  if (fallback != nullptr) {
    fallback->fallback_reservations.erase(
        std::remove_if(fallback->fallback_reservations.begin(),
                       fallback->fallback_reservations.end(),
                       [&](const auto &route) {
                         return route.hardware_capability_id ==
                                hardware_capability_id;
                       }),
        fallback->fallback_reservations.end());
  }

  routes_.erase(
      std::remove_if(routes_.begin(), routes_.end(),
                     [&](const auto &route) { return route.handle == handle; }),
      routes_.end());
}

} // namespace qshell::os
