#include "qshell/control_plane_driver.hpp"

#include <algorithm>
#include <limits>
#include <stdexcept>

namespace qshell::os {
namespace {

bool route_equal(const abi::install_route_body &left,
                 const abi::install_route_body &right) {
  return left.capability_id == right.capability_id &&
         left.context_id == right.context_id &&
         left.source_endpoint_id == right.source_endpoint_id &&
         left.decoder_endpoint_id == right.decoder_endpoint_id &&
         left.correction_endpoint_id == right.correction_endpoint_id &&
         left.syndrome_schema_id == right.syndrome_schema_id &&
         left.correction_schema_id == right.correction_schema_id &&
         left.initial_round_id == right.initial_round_id &&
         left.initial_route_version == right.initial_route_version &&
         left.output_window_rounds == right.output_window_rounds &&
         left.queue_limit_records == right.queue_limit_records;
}

service_health binding_health(const service_binding &binding) {
  if (binding.quarantined || binding.lifecycle == 5) {
    return service_health::faulted;
  }
  if (binding.decoupled || !binding.available || binding.lifecycle != 3) {
    return service_health::unavailable;
  }
  return service_health::healthy;
}

void validate_binding(const service_binding &binding,
                      const service_plan &plan) {
  if (binding.endpoint_id != plan.endpoint_id ||
      binding.physical_slot != plan.physical_slot ||
      binding.service_generation == 0) {
    throw registry_error(registry_result::invalid_state,
                         "resident service binding identity mismatch");
  }
}

void validate_provider(const coprocessor_provider_state &provider,
                       const service_plan &plan) {
  if (!plan.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "service plan has no co-processor requirement");
  }
  const auto &selection = *plan.coprocessor;
  if (provider.endpoint_id != selection.endpoint_id ||
      provider.endpoint_generation != selection.endpoint_generation ||
      provider.stream_abi != selection.stream_abi ||
      provider.mmio_abi != selection.mmio_abi ||
      provider.runtime_abi != selection.runtime_abi ||
      provider.firmware_abi != selection.firmware_abi ||
      provider.image_identity != selection.image_identity ||
      provider.maximum_packet_beats < selection.maximum_packet_beats ||
      !provider.available || !provider.healthy || provider.faulted) {
    throw registry_error(registry_result::stale_generation,
                         "co-processor provider changed after planning");
  }
  if (std::find(provider.reachable_slots.begin(),
                provider.reachable_slots.end(),
                plan.slot_id) == provider.reachable_slots.end()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor provider cannot reach the service slot");
  }
}

coprocessor_port_key port_key(const service_plan &plan) {
  return {plan.physical_slot, plan.coprocessor->logical_port};
}

coprocessor_port_key port_key(const loaded_service_state &service) {
  if (!service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "loaded service has no co-processor binding");
  }
  return {service.physical_slot, service.coprocessor->logical_port};
}

coprocessor_binding_status binding_status(coyote::CoprocessorState state) {
  switch (state) {
  case coyote::CoprocessorState::unbound:
    return coprocessor_binding_status::unbound;
  case coyote::CoprocessorState::ready:
    return coprocessor_binding_status::ready;
  case coyote::CoprocessorState::quiescing:
    return coprocessor_binding_status::quiescing;
  case coyote::CoprocessorState::quiesced:
    return coprocessor_binding_status::quiesced;
  case coyote::CoprocessorState::faulted:
    return coprocessor_binding_status::faulted;
  }
  throw registry_error(registry_result::invalid_state,
                       "unknown Coyote co-processor state");
}

void require_coprocessor_result(
    const coyote::CoprocessorControlResponse &response, const char *operation) {
  if (response.result == coyote::CoprocessorResult::ok) {
    return;
  }
  registry_result result = registry_result::invalid_state;
  if (response.result == coyote::CoprocessorResult::stale_generation) {
    result = registry_result::stale_generation;
  } else if (response.result == coyote::CoprocessorResult::occupied) {
    result = registry_result::conflict;
  } else if (response.result == coyote::CoprocessorResult::not_idle) {
    result = registry_result::busy;
  }
  throw registry_error(
      result, std::string(operation) + " failed with Coyote result " +
                  std::to_string(static_cast<unsigned>(response.result)));
}

} // namespace

coprocessor_provider_state
coyote_coprocessor_control::read_provider(std::uint16_t endpoint_id) {
  const auto response = control_.provider(0);
  require_coprocessor_result(response, "co-processor provider read");
  if (!response.provider.has_value() ||
      response.provider->endpoint_id != endpoint_id ||
      response.provider->live_runtime_abi == 0 ||
      response.provider->live_firmware_abi == 0 ||
      response.provider->image_identity.size() != 64) {
    throw registry_error(registry_result::invalid_state,
                         "live co-processor provider identity is incomplete");
  }
  const auto &provider = *response.provider;
  return {provider.endpoint_id,
          provider.processor_class,
          reachable_slots_,
          provider.stream_abi,
          provider.mmio_abi,
          provider.runtime_abi,
          provider.firmware_abi,
          provider.image_identity,
          provider.maximum_packet_beats,
          provider.available,
          provider.healthy,
          provider.fault,
          provider.generation,
          std::nullopt};
}

coprocessor_binding_state
coyote_coprocessor_control::read_binding(const coprocessor_port_key &port) {
  if (port.physical_slot != physical_slot_) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor port is outside the controlled slot");
  }
  const auto response = control_.binding(port.logical_port);
  require_coprocessor_result(response, "co-processor binding read");
  const auto &binding = response.binding;
  return {port.logical_port,
          binding.endpoint_id.value_or(0),
          binding.endpoint_generation,
          binding.binding_generation,
          binding_status(binding.state),
          "",
          binding.application_decoupled,
          binding.streams_idle,
          binding.mmio_idle,
          binding.provider_idle,
          port.physical_slot};
}

void coyote_coprocessor_control::bind(
    const coprocessor_port_key &port, std::uint16_t endpoint_id,
    std::uint32_t expected_endpoint_generation) {
  if (port.physical_slot != physical_slot_) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor bind targets another physical slot");
  }
  require_coprocessor_result(control_.bind(port.logical_port, endpoint_id,
                                           expected_endpoint_generation),
                             "co-processor bind");
}

void coyote_coprocessor_control::quiesce(
    const coprocessor_port_key &port,
    std::uint32_t expected_binding_generation) {
  if (port.physical_slot != physical_slot_) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor quiesce targets another physical slot");
  }
  require_coprocessor_result(
      control_.quiesce(port.logical_port, expected_binding_generation),
      "co-processor quiesce");
}

void coyote_coprocessor_control::unbind(
    const coprocessor_port_key &port,
    std::uint32_t expected_binding_generation) {
  if (port.physical_slot != physical_slot_) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor unbind targets another physical slot");
  }
  require_coprocessor_result(
      control_.unbind(port.logical_port, expected_binding_generation),
      "co-processor unbind");
}

void coyote_coprocessor_control::recover(
    const coprocessor_port_key &port,
    std::uint32_t expected_binding_generation) {
  if (port.physical_slot != physical_slot_) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor recovery targets another physical slot");
  }
  require_coprocessor_result(
      control_.recover(port.logical_port, expected_binding_generation),
      "co-processor recovery");
}

coprocessor_binding_state coyote_coprocessor_control::contain(
    const coprocessor_port_key &port, std::uint16_t expected_endpoint_id,
    std::uint32_t expected_endpoint_generation) {
  auto binding = read_binding(port);
  if (binding.status == coprocessor_binding_status::unbound) {
    return binding;
  }
  if (binding.endpoint_id != expected_endpoint_id ||
      binding.endpoint_generation != expected_endpoint_generation ||
      binding.binding_generation == 0) {
    throw registry_error(registry_result::stale_generation,
                         "co-processor containment identity mismatch");
  }
  if (binding.status == coprocessor_binding_status::faulted) {
    recover(port, binding.binding_generation);
    return read_binding(port);
  }
  if (binding.status == coprocessor_binding_status::ready ||
      binding.status == coprocessor_binding_status::quiescing) {
    quiesce(port, binding.binding_generation);
  } else if (binding.status != coprocessor_binding_status::quiesced) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor containment state is invalid");
  }
  for (std::size_t poll = 0; poll < lifecycle_poll_limit_; ++poll) {
    binding = read_binding(port);
    if (binding.endpoint_id != expected_endpoint_id ||
        binding.endpoint_generation != expected_endpoint_generation) {
      throw registry_error(registry_result::stale_generation,
                           "co-processor changed during containment");
    }
    if (binding.status == coprocessor_binding_status::quiesced) {
      unbind(port, binding.binding_generation);
      return read_binding(port);
    }
    if (binding.status == coprocessor_binding_status::faulted) {
      recover(port, binding.binding_generation);
      return read_binding(port);
    }
    if (binding.status != coprocessor_binding_status::quiescing) {
      throw registry_error(registry_result::invalid_state,
                           "co-processor containment transition is invalid");
    }
  }
  throw registry_error(registry_result::busy,
                       "co-processor containment exceeded the poll bound");
}

abi::set_service_state_body control_client_resident_control::set_service_state(
    const abi::set_service_state_body &state) {
  return client_.set_service_state(state);
}

service_binding control_client_resident_control::read_service_binding(
    std::uint32_t endpoint_id) {
  return client_.read_service_binding(endpoint_id);
}

abi::service_scheduler_policy_body
control_client_resident_control::configure_service_scheduler(
    const abi::service_scheduler_policy_body &policy) {
  return client_.configure_service_scheduler(policy);
}

resident_frame_context
control_client_resident_control::initialize_frame_context(
    std::uint32_t context_id, std::uint16_t qubit_count) {
  return client_.initialize_frame_context(context_id, qubit_count);
}

void control_client_resident_control::release_frame_context(
    std::uint32_t context_id, std::uint32_t frame_generation) {
  client_.release_frame_context(context_id, frame_generation);
}

abi::install_route_body control_client_resident_control::install_route(
    const abi::install_route_body &route) {
  return client_.install_route(route);
}

void control_client_resident_control::remove_route(
    std::uint32_t capability_id) {
  client_.remove_route(capability_id);
}

void control_client_resident_control::fence_route(std::uint32_t capability_id) {
  client_.fence_route(capability_id);
}

void control_client_resident_control::install_route_fallback(
    std::uint32_t capability_id, std::uint32_t endpoint_id) {
  client_.install_route_fallback(capability_id, endpoint_id);
}

void control_client_resident_control::remove_route_fallback(
    std::uint32_t capability_id) {
  client_.remove_route_fallback(capability_id);
}

route_binding control_client_resident_control::read_route_binding(
    std::uint32_t capability_id) {
  return client_.read_route_binding(capability_id);
}

bool control_client_resident_control::set_quiesced(bool value) {
  return client_.set_quiesced(value);
}

void control_plane_driver::load_image(const service_plan &plan) {
  images_.load(plan);
}

loaded_service_state
control_plane_driver::verify_loaded_service(const service_plan &plan) {
  const auto binding = control_.read_service_binding(plan.endpoint_id);
  validate_binding(binding, plan);
  if (binding.service_generation != plan.service_generation ||
      binding_health(binding) != service_health::healthy ||
      !binding.scheduler_configured) {
    throw registry_error(registry_result::stale_generation,
                         "loaded service binding changed after planning");
  }
  loaded_service_state service;
  service.service_id = plan.service_id;
  service.artifact_id = plan.artifact_id;
  service.slot_id = plan.slot_id;
  service.physical_slot = plan.physical_slot;
  service.endpoint_id = plan.endpoint_id;
  service.generation = binding.service_generation;
  service.health = service_health::healthy;
  service.scheduler = plan.scheduler;
  if (plan.coprocessor.has_value()) {
    const auto &selection = *plan.coprocessor;
    service.coprocessor = coprocessor_binding_state{
        selection.logical_port,
        selection.endpoint_id,
        selection.endpoint_generation,
        selection.binding_generation,
        coprocessor_binding_status::ready,
        service.service_id,
        false,
        true,
        true,
        true,
        service.physical_slot,
    };
  }
  return service;
}

loaded_service_state
control_plane_driver::start_service(const service_plan &plan) {
  const auto identity = images_.identify(plan);
  if (identity.service_id.empty() || identity.artifact_id != plan.artifact_id ||
      identity.slot_id != plan.slot_id ||
      identity.endpoint_id != plan.endpoint_id) {
    throw registry_error(registry_result::invalid_state,
                         "loaded image identity does not match the plan");
  }

  const abi::set_service_state_body unavailable{plan.endpoint_id, false, false};
  const auto committed = control_.set_service_state(unavailable);
  if (committed.endpoint_id != plan.endpoint_id || committed.available ||
      committed.quarantined) {
    throw registry_error(registry_result::invalid_state,
                         "unavailable service state readback mismatch");
  }
  const auto binding = control_.read_service_binding(plan.endpoint_id);
  validate_binding(binding, plan);
  if (binding.available || binding.quarantined || binding.decoupled) {
    throw registry_error(registry_result::invalid_state,
                         "new service did not bind unavailable and coupled");
  }

  loaded_service_state service;
  service.service_id = identity.service_id;
  service.artifact_id = identity.artifact_id;
  service.slot_id = identity.slot_id;
  service.physical_slot = binding.physical_slot;
  service.endpoint_id = identity.endpoint_id;
  service.generation = binding.service_generation;
  service.health = binding_health(binding);
  service.scheduler = plan.scheduler;
  return service;
}

loaded_service_state control_plane_driver::configure_scheduler(
    const loaded_service_state &service,
    const scheduler_policy_state &scheduler) {
  const auto before = control_.read_service_binding(service.endpoint_id);
  if (before.endpoint_id != service.endpoint_id ||
      before.physical_slot != service.physical_slot ||
      before.service_generation != service.generation || before.available ||
      before.quarantined || before.decoupled) {
    throw registry_error(registry_result::stale_generation,
                         "service changed before scheduler configuration");
  }
  if (scheduler.service_interval_cycles == 0 ||
      scheduler.service_interval_cycles >
          std::numeric_limits<std::uint32_t>::max()) {
    throw registry_error(registry_result::invalid_state,
                         "scheduler interval does not fit the control ABI");
  }
  const abi::service_scheduler_policy_body policy{
      service.endpoint_id,
      scheduler.kind == queue_kind::bounded ? abi::scheduler_mode::bounded
                                            : abi::scheduler_mode::exclusive,
      scheduler.maximum_streams,
      scheduler.maximum_records_per_stream,
      scheduler.maximum_record_beats,
      static_cast<std::uint32_t>(scheduler.service_interval_cycles),
  };
  const auto configured = control_.configure_service_scheduler(policy);
  if (configured.endpoint_id != policy.endpoint_id ||
      configured.mode != policy.mode ||
      configured.max_streams != policy.max_streams ||
      configured.max_records_per_stream != policy.max_records_per_stream ||
      configured.max_record_beats != policy.max_record_beats ||
      configured.service_interval_cycles != policy.service_interval_cycles) {
    throw registry_error(registry_result::invalid_state,
                         "scheduler policy readback mismatch");
  }

  const abi::set_service_state_body available{service.endpoint_id, true, false};
  const auto committed = control_.set_service_state(available);
  if (!committed.available || committed.quarantined ||
      committed.endpoint_id != service.endpoint_id) {
    throw registry_error(registry_result::invalid_state,
                         "available service state readback mismatch");
  }
  const auto transitioned = control_.read_service_binding(service.endpoint_id);
  if (transitioned.endpoint_id != service.endpoint_id ||
      transitioned.physical_slot != service.physical_slot ||
      transitioned.service_generation == 0 || !transitioned.available ||
      transitioned.quarantined || transitioned.decoupled) {
    throw registry_error(registry_result::invalid_state,
                         "available service transition readback mismatch");
  }
  const auto binding =
      wait_for_healthy(service.endpoint_id, transitioned.service_generation);
  if (binding.physical_slot != service.physical_slot ||
      !binding.scheduler_configured) {
    throw registry_error(registry_result::invalid_state,
                         "healthy service lacks scheduler configuration");
  }

  auto result = service;
  result.generation = binding.service_generation;
  result.health = service_health::healthy;
  result.scheduler = scheduler;
  return result;
}

service_binding
control_plane_driver::wait_for_healthy(std::uint32_t endpoint_id,
                                       std::uint32_t expected_generation) {
  if (expected_generation == 0) {
    throw registry_error(registry_result::invalid_state,
                         "expected service generation is zero");
  }
  for (std::size_t poll = 0; poll < lifecycle_poll_limit_; ++poll) {
    const auto binding = control_.read_service_binding(endpoint_id);
    if (binding.endpoint_id != endpoint_id ||
        binding.service_generation != expected_generation) {
      throw registry_error(registry_result::invalid_state,
                           "service lifecycle identity changed while polling");
    }
    if (binding.quarantined || binding.decoupled || binding.lifecycle == 5) {
      throw registry_error(registry_result::invalid_state,
                           "service faulted while becoming healthy");
    }
    if (binding.available && binding.lifecycle == 3) {
      return binding;
    }
  }
  throw registry_error(registry_result::invalid_state,
                       "service did not become healthy within the poll bound");
}

void control_plane_driver::stop_service(const loaded_service_state &service) {
  const auto current = control_.read_service_binding(service.endpoint_id);
  if (current.endpoint_id != service.endpoint_id ||
      current.physical_slot != service.physical_slot ||
      current.service_generation != service.generation) {
    throw registry_error(registry_result::stale_generation,
                         "service changed before stop");
  }
  if (service.health == service_health::quarantined && current.quarantined &&
      !current.available && current.lifecycle == 5) {
    images_.stop(service);
    return;
  }
  const abi::set_service_state_body unavailable{service.endpoint_id, false,
                                                false};
  const auto committed = control_.set_service_state(unavailable);
  const auto binding = control_.read_service_binding(service.endpoint_id);
  if (committed.endpoint_id != service.endpoint_id || committed.available ||
      committed.quarantined || binding.endpoint_id != service.endpoint_id ||
      binding.available) {
    throw registry_error(registry_result::invalid_state,
                         "service stop readback mismatch");
  }
  images_.stop(service);
}

void control_plane_driver::unload_image(const service_plan &plan) {
  images_.unload(plan);
}

resident_frame_binding
control_plane_driver::initialize_frame(std::uint32_t context_id,
                                       std::uint16_t qubit_count) {
  const auto frame = control_.initialize_frame_context(context_id, qubit_count);
  return {frame.context_id, frame.frame_generation, frame.qubit_count};
}

void control_plane_driver::release_frame(const resident_frame_binding &frame) {
  control_.release_frame_context(frame.context_id, frame.frame_generation);
}

void control_plane_driver::initialize_context(
    const loaded_service_state &service, const decoder_request &request,
    const std::optional<resident_frame_binding> &frame) {
  contexts_.initialize(service, request, frame);
}

void control_plane_driver::release_context(const loaded_service_state &service,
                                           std::uint32_t context_id) {
  contexts_.release(service, context_id);
}

void control_plane_driver::install_route(
    const abi::install_route_body &route,
    std::uint32_t expected_service_generation) {
  if (expected_service_generation == 0) {
    throw registry_error(registry_result::invalid_state,
                         "route service generation is zero");
  }
  abi::install_route_body installed;
  try {
    installed = control_.install_route(route);
  } catch (const control_error &error) {
    throw route_authority_error(error.what(), false);
  } catch (const std::exception &error) {
    throw route_authority_error(error.what(), true);
  } catch (...) {
    throw route_authority_error("unknown route-install completion failure",
                                true);
  }
  try {
    if (!route_equal(installed, route)) {
      throw registry_error(registry_result::invalid_state,
                           "installed route readback mismatch");
    }
    const auto binding = control_.read_route_binding(route.capability_id);
    if (binding.capability_id != route.capability_id ||
        binding.active_endpoint_id != route.decoder_endpoint_id ||
        binding.active_route_version != route.initial_route_version ||
        binding.active_service_generation != expected_service_generation) {
      throw registry_error(registry_result::invalid_state,
                           "installed route binding mismatch");
    }
  } catch (const std::exception &error) {
    try {
      control_.remove_route(route.capability_id);
      fence_route(route.capability_id);
      throw route_authority_error(error.what(), false);
    } catch (const route_authority_error &) {
      throw;
    } catch (const std::exception &cleanup_error) {
      throw route_authority_error(
          std::string(error.what()) +
              "; route cleanup failed: " + cleanup_error.what(),
          true);
    }
  }
}

void control_plane_driver::remove_route(std::uint32_t hardware_capability_id) {
  try {
    control_.remove_route(hardware_capability_id);
  } catch (const control_error &error) {
    if (error.result() != control_result::not_found) {
      throw;
    }
  }
}

void control_plane_driver::fence_route(std::uint32_t hardware_capability_id) {
  for (std::size_t poll = 0; poll < lifecycle_poll_limit_; ++poll) {
    try {
      control_.fence_route(hardware_capability_id);
      return;
    } catch (const control_error &error) {
      if (error.result() == control_result::not_found) {
        return;
      }
      if (error.result() != control_result::conflict) {
        throw;
      }
    }
  }
  throw registry_error(registry_result::busy,
                       "route authority did not drain within the poll bound");
}

void control_plane_driver::install_fallback(
    std::uint32_t hardware_capability_id, std::uint32_t decoder_endpoint_id,
    std::uint32_t expected_service_generation) {
  if (expected_service_generation == 0) {
    throw registry_error(registry_result::invalid_state,
                         "fallback service generation is zero");
  }
  control_.install_route_fallback(hardware_capability_id, decoder_endpoint_id);
  const auto binding = control_.read_route_binding(hardware_capability_id);
  if (!binding.fallback_valid ||
      binding.fallback_endpoint_id != decoder_endpoint_id ||
      binding.fallback_service_generation != expected_service_generation) {
    throw registry_error(registry_result::invalid_state,
                         "installed fallback binding mismatch");
  }
}

void control_plane_driver::remove_fallback(
    std::uint32_t hardware_capability_id) {
  try {
    control_.remove_route_fallback(hardware_capability_id);
  } catch (const control_error &error) {
    if (error.result() == control_result::not_found) {
      return;
    }
    throw;
  }
  const auto binding = control_.read_route_binding(hardware_capability_id);
  if (binding.fallback_valid || binding.fallback_endpoint_id != 0 ||
      binding.fallback_service_generation != 0) {
    throw registry_error(registry_result::invalid_state,
                         "removed fallback remains visible");
  }
}

void control_plane_driver::quiesce_routing() {
  if (!control_.set_quiesced(true)) {
    throw registry_error(registry_result::invalid_state,
                         "global QShell quiesce readback mismatch");
  }
}

loaded_service_state
control_plane_driver::quarantine_service(const loaded_service_state &service) {
  const auto current = control_.read_service_binding(service.endpoint_id);
  if (current.endpoint_id != service.endpoint_id ||
      current.physical_slot != service.physical_slot ||
      current.service_generation != service.generation) {
    throw registry_error(registry_result::stale_generation,
                         "service changed before quarantine");
  }
  if (current.quarantined && !current.available && current.lifecycle == 5) {
    auto result = service;
    result.health = service_health::quarantined;
    return result;
  }
  const abi::set_service_state_body quarantined{service.endpoint_id, false,
                                                true};
  const auto committed = control_.set_service_state(quarantined);
  if (committed.endpoint_id != service.endpoint_id || committed.available ||
      !committed.quarantined) {
    throw registry_error(registry_result::invalid_state,
                         "service quarantine command readback mismatch");
  }
  const auto binding = control_.read_service_binding(service.endpoint_id);
  if (binding.endpoint_id != service.endpoint_id ||
      binding.physical_slot != service.physical_slot || binding.available ||
      !binding.quarantined || binding.lifecycle != 5 ||
      binding.service_generation != current.service_generation + 1 ||
      binding.service_generation == 0) {
    throw registry_error(registry_result::invalid_state,
                         "service quarantine binding readback mismatch");
  }
  auto result = service;
  result.generation = binding.service_generation;
  result.health = service_health::quarantined;
  return result;
}

coprocessor_binding_state
control_plane_driver::bind_coprocessor(const service_plan &plan,
                                       const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !plan.coprocessor.has_value() ||
      service.physical_slot != plan.physical_slot) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor control is unavailable");
  }
  const auto &selection = *plan.coprocessor;
  validate_provider(coprocessors_->read_provider(selection.endpoint_id), plan);
  const auto port = port_key(plan);
  const auto before = coprocessors_->read_binding(port);
  if (before.logical_port != port.logical_port ||
      before.physical_slot != port.physical_slot || before.endpoint_id != 0 ||
      before.endpoint_generation != 0 ||
      before.status != coprocessor_binding_status::unbound ||
      before.application_decoupled || !before.streams_idle ||
      !before.mmio_idle || !before.provider_idle) {
    throw registry_error(registry_result::conflict,
                         "logical co-processor port is not safely unbound");
  }
  try {
    coprocessors_->bind(port, selection.endpoint_id,
                        selection.endpoint_generation);
    const auto bound = coprocessors_->read_binding(port);
    const auto expected_binding_generation = before.binding_generation + 1;
    if (expected_binding_generation == 0 ||
        bound.logical_port != port.logical_port ||
        bound.physical_slot != port.physical_slot ||
        bound.endpoint_id != selection.endpoint_id ||
        bound.endpoint_generation != selection.endpoint_generation ||
        bound.binding_generation != expected_binding_generation ||
        bound.status != coprocessor_binding_status::ready ||
        bound.application_decoupled) {
      throw registry_error(registry_result::invalid_state,
                           "co-processor bind readback mismatch");
    }
    validate_provider(coprocessors_->read_provider(selection.endpoint_id),
                      plan);
    auto result = bound;
    result.service_id = service.service_id;
    return result;
  } catch (...) {
    std::string failure;
    try {
      throw;
    } catch (const std::exception &error) {
      failure = error.what();
    } catch (...) {
      failure = "unknown co-processor bind completion failure";
    }

    bool contained = false;
    std::optional<coprocessor_binding_state> containment;
    try {
      containment = coprocessors_->contain(port, selection.endpoint_id,
                                           selection.endpoint_generation);
    } catch (const std::exception &error) {
      failure += "; co-processor containment response failed: ";
      failure += error.what();
      try {
        containment = coprocessors_->read_binding(port);
      } catch (...) {
      }
    } catch (...) {
      failure += "; unknown co-processor containment response failure";
      try {
        containment = coprocessors_->read_binding(port);
      } catch (...) {
      }
    }
    if (containment.has_value()) {
      const auto &binding = *containment;
      const auto maximum_generation = before.binding_generation + 1;
      contained = maximum_generation != 0 &&
                  binding.logical_port == port.logical_port &&
                  binding.physical_slot == port.physical_slot &&
                  binding.endpoint_id == 0 &&
                  binding.endpoint_generation == 0 &&
                  binding.binding_generation >= before.binding_generation &&
                  binding.binding_generation <= maximum_generation &&
                  binding.status == coprocessor_binding_status::unbound &&
                  !binding.application_decoupled && binding.streams_idle &&
                  binding.mmio_idle && binding.provider_idle;
    }
    if (!contained) {
      failure += "; co-processor containment readback mismatch";
    }
    throw coprocessor_lifecycle_error(failure, !contained);
  }
}

coprocessor_binding_state
control_plane_driver::verify_coprocessor(const service_plan &plan,
                                         const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !plan.coprocessor.has_value() ||
      !service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor verification is unavailable");
  }
  const auto &selection = *plan.coprocessor;
  validate_provider(coprocessors_->read_provider(selection.endpoint_id), plan);
  const auto binding = coprocessors_->read_binding(port_key(plan));
  if (binding.logical_port != selection.logical_port ||
      binding.physical_slot != plan.physical_slot ||
      binding.endpoint_id != selection.endpoint_id ||
      binding.endpoint_generation != selection.endpoint_generation ||
      binding.binding_generation == 0 ||
      binding.binding_generation != service.coprocessor->binding_generation ||
      (selection.binding_generation != 0 &&
       binding.binding_generation != selection.binding_generation) ||
      binding.status != coprocessor_binding_status::ready ||
      binding.application_decoupled) {
    throw registry_error(registry_result::stale_generation,
                         "loaded co-processor binding changed after planning");
  }
  auto result = binding;
  result.service_id = service.service_id;
  return result;
}

coprocessor_binding_state
control_plane_driver::quiesce_coprocessor(const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor quiesce is unavailable");
  }
  const auto port = port_key(service);
  const auto expected = service.coprocessor->binding_generation;
  auto current = coprocessors_->read_binding(port);
  if (current.logical_port != service.coprocessor->logical_port ||
      current.physical_slot != service.physical_slot ||
      current.binding_generation != expected) {
    throw registry_error(registry_result::stale_generation,
                         "co-processor changed before quiesce");
  }
  if (current.status == coprocessor_binding_status::unbound) {
    if (current.endpoint_id != 0 || current.endpoint_generation != 0 ||
        !current.streams_idle || !current.mmio_idle || !current.provider_idle) {
      throw registry_error(registry_result::invalid_state,
                           "unbound co-processor readback is not canonical");
    }
    current.service_id = service.service_id;
    return current;
  }
  if (current.status == coprocessor_binding_status::faulted) {
    recover_coprocessor(service);
    current = coprocessors_->read_binding(port);
    current.service_id = service.service_id;
    return current;
  }
  try {
    coprocessors_->quiesce(port, expected);
  } catch (...) {
    // A lost command response is resolved from authoritative status below.
  }
  for (std::size_t poll = 0; poll < lifecycle_poll_limit_; ++poll) {
    auto binding = coprocessors_->read_binding(port);
    if (binding.physical_slot != service.physical_slot ||
        binding.endpoint_id != service.coprocessor->endpoint_id ||
        binding.endpoint_generation !=
            service.coprocessor->endpoint_generation ||
        binding.binding_generation != expected ||
        binding.application_decoupled) {
      throw registry_error(registry_result::stale_generation,
                           "co-processor changed while quiescing");
    }
    if (binding.status == coprocessor_binding_status::faulted) {
      throw registry_error(registry_result::invalid_state,
                           "co-processor faulted while quiescing");
    }
    if (binding.status == coprocessor_binding_status::quiesced) {
      if (!binding.streams_idle || !binding.mmio_idle ||
          !binding.provider_idle) {
        throw registry_error(registry_result::invalid_state,
                             "quiesced co-processor is not idle");
      }
      binding.service_id = service.service_id;
      return binding;
    }
    if (binding.status != coprocessor_binding_status::quiescing) {
      throw registry_error(registry_result::invalid_state,
                           "co-processor entered an invalid quiesce state");
    }
  }
  throw registry_error(registry_result::busy,
                       "co-processor did not quiesce within the poll bound");
}

coprocessor_binding_state
control_plane_driver::contain_coprocessor(const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor containment is unavailable");
  }
  const auto &expected = *service.coprocessor;
  const auto port = port_key(service);
  std::optional<coprocessor_binding_state> observed;
  try {
    observed = coprocessors_->contain(port, expected.endpoint_id,
                                      expected.endpoint_generation);
  } catch (...) {
    observed = coprocessors_->read_binding(port);
  }
  auto binding = *observed;
  if (binding.logical_port != expected.logical_port ||
      binding.physical_slot != service.physical_slot ||
      binding.endpoint_id != 0 || binding.endpoint_generation != 0 ||
      binding.binding_generation != expected.binding_generation ||
      binding.status != coprocessor_binding_status::unbound ||
      binding.application_decoupled || !binding.streams_idle ||
      !binding.mmio_idle || !binding.provider_idle) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor containment readback mismatch");
  }
  binding.service_id = service.service_id;
  return binding;
}

void control_plane_driver::unbind_coprocessor(
    const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor unbind is unavailable");
  }
  const auto port = port_key(service);
  const auto expected = service.coprocessor->binding_generation;
  try {
    coprocessors_->unbind(port, expected);
  } catch (...) {
    // Resolve a possible post-effect failure through canonical readback.
  }
  const auto binding = coprocessors_->read_binding(port);
  if (binding.logical_port != service.coprocessor->logical_port ||
      binding.physical_slot != service.physical_slot ||
      binding.endpoint_id != 0 || binding.endpoint_generation != 0 ||
      binding.binding_generation != expected ||
      binding.status != coprocessor_binding_status::unbound ||
      binding.application_decoupled || !binding.streams_idle ||
      !binding.mmio_idle || !binding.provider_idle) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor unbind readback mismatch");
  }
}

void control_plane_driver::recover_coprocessor(
    const loaded_service_state &service) {
  if (coprocessors_ == nullptr || !service.coprocessor.has_value()) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor recovery is unavailable");
  }
  const auto port = port_key(service);
  try {
    coprocessors_->recover(port, service.coprocessor->binding_generation);
  } catch (...) {
    // Resolve a possible post-effect failure through canonical readback.
  }
  const auto binding = coprocessors_->read_binding(port);
  if (binding.logical_port != service.coprocessor->logical_port ||
      binding.physical_slot != service.physical_slot ||
      binding.endpoint_id != 0 || binding.endpoint_generation != 0 ||
      binding.status != coprocessor_binding_status::unbound ||
      binding.binding_generation != service.coprocessor->binding_generation ||
      binding.application_decoupled || !binding.streams_idle ||
      !binding.mmio_idle || !binding.provider_idle) {
    throw registry_error(registry_result::invalid_state,
                         "co-processor recovery readback mismatch");
  }
}

} // namespace qshell::os
