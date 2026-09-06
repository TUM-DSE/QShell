#include "qshell/registry.hpp"

#include <algorithm>
#include <cassert>
#include <cstdint>
#include <optional>
#include <string>

namespace {

using namespace qshell::os;

decoder_contract artifact(std::string identity, std::string decoder_class,
                          std::string quality) {
  decoder_contract value;
  value.artifact_id = std::move(identity);
  value.shell_compatibility_id = "shell";
  value.service_name = "fixture";
  value.service_family = "fixture";
  value.quality_class = std::move(quality);
  value.code_family = "surface";
  value.problem_sizes = {3};
  value.decoder_class = std::move(decoder_class);
  value.targets = {"u280"};
  value.slot_classes = {"small"};
  value.resources = {10, 10, 0, 0, 0};
  value.syndrome = {0x10001, "syndrome", 64, true};
  value.correction = {0x30001, "correction", 64, true};
  value.contexts = {context_kind::single, 1, true};
  value.queue = {queue_kind::exclusive, 1, 1, "none", {}};
  value.timing = {true, 250000000, 100, 50000000, 0, "worst_case"};
  return value;
}

fleet_snapshot fleet(bool include_fallback = false) {
  fleet_snapshot value;
  value.shell = {"fpga-0", "u280", "shell", true, 250000000, 3, 5, 4, 8, 65};
  value.endpoints = {
      {10, true, false, true, 20, {0x10001}, {}},
      {11, false, true, true, 10, {}, {0x30001}},
  };
  value.artifacts = {artifact("primary-artifact", "mwpm", "exact")};
  if (include_fallback) {
    value.artifacts.push_back(
        artifact("fallback-artifact", "union-find", "bounded"));
  }
  slot_state primary_slot;
  primary_slot.slot_id = "slot-a";
  primary_slot.physical_slot = 0;
  primary_slot.fpga_id = "fpga-0";
  primary_slot.slot_class = "small";
  primary_slot.service_endpoint_id = 100;
  primary_slot.capacity = {100, 100, 10, 10, 10};
  value.slots.push_back(primary_slot);
  if (include_fallback) {
    auto fallback_slot = primary_slot;
    fallback_slot.slot_id = "slot-b";
    fallback_slot.physical_slot = 1;
    fallback_slot.service_endpoint_id = 101;
    value.slots.push_back(fallback_slot);
  }
  return value;
}

decoder_request request(bool require_fallback = false) {
  decoder_request value;
  value.context_id = 0x44;
  value.code_family = "surface";
  value.problem_size = 3;
  value.decoder_class = "mwpm";
  value.quality_classes = {"exact"};
  value.syndrome_schema_id = 0x10001;
  value.correction_schema_id = 0x30001;
  value.maximum_syndrome_payload_bytes = 64;
  value.maximum_correction_payload_bytes = 64;
  value.source_endpoint_id = 10;
  value.correction_endpoint_id = 11;
  value.deadline_ns = 1000;
  value.queue_limit_records = 1;
  value.fallback.required = require_fallback;
  if (require_fallback) {
    value.fallback.decoder_classes = {"union-find"};
    value.fallback.quality_classes = {"bounded"};
  }
  return value;
}

loaded_service_state loaded(const service_plan &plan, std::string service_id,
                            std::uint32_t generation) {
  loaded_service_state service;
  service.service_id = std::move(service_id);
  service.artifact_id = plan.artifact_id;
  service.slot_id = plan.slot_id;
  service.physical_slot = plan.physical_slot;
  service.endpoint_id = plan.endpoint_id;
  service.generation = generation;
  service.health = service_health::healthy;
  service.scheduler = plan.scheduler;
  return service;
}

fleet_snapshot hybrid_loaded_fleet() {
  auto value = fleet();
  value.shell.coprocessor_port_count = 1;
  auto &decoder = value.artifacts.front();
  decoder.auxiliary.kind = auxiliary_kind::coprocessor;
  decoder.auxiliary.exclusive = true;
  decoder.auxiliary.time_sharing_model = "exclusive";
  decoder.auxiliary.coprocessor = coprocessor_requirement{
      0,
      1,
      1,
      "baremetal",
      "fixture-provider-v1",
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      4,
      true,
  };
  coprocessor_provider_state provider;
  provider.endpoint_id = 1;
  provider.processor_class = "r5";
  provider.reachable_slots = {"slot-a"};
  provider.stream_abi = 1;
  provider.mmio_abi = 1;
  provider.runtime_abi = "baremetal";
  provider.firmware_abi = "fixture-provider-v1";
  provider.image_identity =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  provider.maximum_packet_beats = 64;
  provider.available = true;
  provider.healthy = true;
  provider.endpoint_generation = 8;
  value.coprocessors = {provider};

  const auto plan = admission_planner().plan(value, request()).plan->primary;
  auto service = loaded(plan, "hybrid-service", 7);
  coprocessor_binding_state binding;
  binding.logical_port = 0;
  binding.endpoint_id = 1;
  binding.endpoint_generation = 8;
  binding.binding_generation = 5;
  binding.status = coprocessor_binding_status::ready;
  binding.service_id = service.service_id;
  service.coprocessor = binding;
  value.coprocessors[0].binding = binding;
  value.slots[0].loaded_service_id = service.service_id;
  value.services = {service};
  return value;
}

template <typename Function>
void expect_registry_error(Function function, registry_result expected) {
  bool rejected = false;
  try {
    function();
  } catch (const registry_error &error) {
    rejected = true;
    assert(error.result() == expected);
  }
  assert(rejected);
}

} // namespace

int main() {
  {
    host_registry registry(fleet(), 0x1234);
    const auto reservation = registry.reserve(request());
    assert(reservation.hardware_capability_id == 1);
    assert(reservation.plan.primary.kind == candidate_kind::cached_placement);
    expect_registry_error([&] { registry.reserve(request()); },
                          registry_result::busy);

    auto service = loaded(reservation.plan.primary, "service-primary", 7);
    registry.register_loaded_service(service);
    expect_registry_error(
        [&] {
          auto unrelated = service;
          unrelated.service_id = "unrelated";
          unrelated.endpoint_id = 101;
          unrelated.slot_id = "other";
          registry.register_loaded_service(unrelated);
        },
        registry_result::conflict);

    const auto handle =
        registry.commit(reservation.handle, "service-primary", std::nullopt);
    const auto view = registry.lookup(handle);
    assert(view.hardware_capability_id == 1);
    assert(view.context_id == 0x44);
    assert(view.request.source_endpoint_id == 10);
    assert(view.request.correction_endpoint_id == 11);
    assert(view.request.syndrome_schema_id == 0x10001);
    assert(view.request.correction_schema_id == 0x30001);
    assert(view.request.deadline_ns == 1000);
    assert(view.request.initial_round_id == 0);
    assert(view.request.initial_route_version == 1);
    assert(view.plan.route_output_window_rounds == 0);
    assert(view.primary_service_id == "service-primary");
    assert(!view.fallback_service_id.has_value());
    assert(view.plan.primary.service_generation == 7);

    const auto state = registry.snapshot();
    assert(state.services.size() == 1);
    assert(state.services[0].admitted_routes.size() == 1);
    assert(state.services[0].admitted_routes[0].hardware_capability_id == 1);
    expect_registry_error(
        [&] { registry.remove_loaded_service("service-primary", 7); },
        registry_result::conflict);
    expect_registry_error(
        [&] {
          registry.update_service_state("service-primary", 7,
                                        service_health::healthy, 8);
        },
        registry_result::conflict);

    host_registry foreign_registry(fleet(), 0x5678);
    expect_registry_error([&] { foreign_registry.lookup(handle); },
                          registry_result::not_found);

    registry.release(handle);
    expect_registry_error([&] { registry.lookup(handle); },
                          registry_result::not_found);
    registry.update_service_state("service-primary", 7, service_health::healthy,
                                  8);
    expect_registry_error(
        [&] { registry.remove_loaded_service("service-primary", 7); },
        registry_result::stale_generation);
    registry.remove_loaded_service("service-primary", 8);
    assert(!registry.snapshot().slots[0].loaded_service_id.has_value());

    const auto reused = registry.reserve(request());
    assert(reused.hardware_capability_id == 2);
    registry.cancel(reused.handle);
    expect_registry_error([&] { registry.cancel(reused.handle); },
                          registry_result::not_found);
  }

  {
    host_registry registry(fleet(true), 0x9abc);
    const auto reservation = registry.reserve(request(true));
    assert(reservation.plan.fallback.has_value());
    assert(reservation.plan.primary.slot_id !=
           reservation.plan.fallback->slot_id);
    registry.register_loaded_service(
        loaded(reservation.plan.primary, "service-primary", 3));
    registry.register_loaded_service(
        loaded(*reservation.plan.fallback, "service-fallback", 5));
    const auto handle = registry.commit(reservation.handle, "service-primary",
                                        "service-fallback");
    const auto view = registry.lookup(handle);
    assert(view.fallback_service_id ==
           std::optional<std::string>("service-fallback"));
    const auto state = registry.snapshot();
    assert(state.services.size() == 2);
    const auto primary = std::find_if(
        state.services.begin(), state.services.end(), [](const auto &service) {
          return service.service_id == "service-primary";
        });
    const auto fallback = std::find_if(
        state.services.begin(), state.services.end(), [](const auto &service) {
          return service.service_id == "service-fallback";
        });
    assert(primary != state.services.end() && fallback != state.services.end());
    assert(primary->admitted_routes.size() == 1);
    assert(fallback->fallback_reservations.size() == 1);
    registry.release(handle);
    const auto released = registry.snapshot();
    const auto released_primary =
        std::find_if(released.services.begin(), released.services.end(),
                     [](const auto &service) {
                       return service.service_id == "service-primary";
                     });
    const auto released_fallback =
        std::find_if(released.services.begin(), released.services.end(),
                     [](const auto &service) {
                       return service.service_id == "service-fallback";
                     });
    assert(released_primary->admitted_routes.empty());
    assert(released_fallback->fallback_reservations.empty());
  }

  {
    host_registry registry(fleet(), 0x1111);
    auto invalid_request = request();
    invalid_request.correction_schema_id = 0xdead;
    bool rejected = false;
    try {
      registry.reserve(invalid_request);
    } catch (const admission_error &error) {
      rejected = true;
      assert(error.failure().reason ==
             rejection_reason::endpoint_schema_mismatch);
    }
    assert(rejected);
  }

  {
    auto initial = hybrid_loaded_fleet();
    initial.services.clear();
    initial.slots[0].loaded_service_id.reset();
    initial.coprocessors[0].binding.reset();
    host_registry registry(initial, 0x1700);
    const auto reservation = registry.reserve(request());
    auto service = loaded(reservation.plan.primary, "hybrid-new", 7);
    const auto &selection = *reservation.plan.primary.coprocessor;
    service.coprocessor = coprocessor_binding_state{
        selection.logical_port,
        selection.endpoint_id,
        selection.endpoint_generation,
        9,
        coprocessor_binding_status::ready,
        service.service_id,
        false,
        true,
        true,
        true,
        service.physical_slot,
    };
    registry.register_loaded_service(service);
    assert(registry.snapshot().coprocessors[0].binding->service_id ==
           service.service_id);
    const auto handle =
        registry.commit(reservation.handle, service.service_id, std::nullopt);
    assert(
        registry.lookup(handle).plan.primary.coprocessor->binding_generation ==
        9);
    expect_registry_error(
        [&] {
          registry.complete_service_eviction(service.service_id,
                                             service.generation, 9);
        },
        registry_result::conflict);
    registry.release(handle);
    assert(registry.snapshot().services[0].coprocessor.has_value());
    expect_registry_error(
        [&] {
          registry.complete_service_eviction(service.service_id,
                                             service.generation, 8);
        },
        registry_result::stale_generation);
    registry.complete_service_eviction(service.service_id, service.generation,
                                       9);
    assert(!registry.snapshot().coprocessors[0].binding.has_value());
    assert(registry.snapshot().services.empty());
  }

  {
    host_registry registry(hybrid_loaded_fleet(), 0x1780);
    auto binding = *registry.snapshot().services[0].coprocessor;
    binding.status = coprocessor_binding_status::quiesced;
    binding.streams_idle = true;
    binding.mmio_idle = true;
    binding.provider_idle = true;
    registry.update_contained_service("hybrid-service", 7,
                                      service_health::quarantined, 8, binding);
    auto contained = registry.snapshot();
    assert(contained.services[0].generation == 8);
    assert(contained.services[0].health == service_health::quarantined);
    assert(contained.coprocessors[0].binding->status ==
           coprocessor_binding_status::quiesced);
    registry.detach_coprocessor("hybrid-service", 8, 5);
    auto detached = registry.snapshot();
    assert(!detached.services[0].coprocessor.has_value());
    assert(!detached.coprocessors[0].binding.has_value());
    host_registry reconstructed(detached, 0x1781);
    reconstructed.remove_loaded_service("hybrid-service", 8);
    assert(reconstructed.snapshot().services.empty());
  }

  {
    host_registry registry(hybrid_loaded_fleet(), 0x1790);
    registry.update_detached_service("hybrid-service", 7,
                                     service_health::quarantined, 8, 5);
    const auto state = registry.snapshot();
    assert(state.services[0].generation == 8);
    assert(state.services[0].health == service_health::quarantined);
    assert(!state.services[0].coprocessor.has_value());
    assert(!state.coprocessors[0].binding.has_value());
  }

  {
    host_registry registry(hybrid_loaded_fleet(), 0x1800);
    const auto reservation = registry.reserve(request());
    assert(reservation.plan.primary.kind == candidate_kind::loaded_dedicated);
    assert(reservation.plan.primary.coprocessor.has_value());
    assert(reservation.plan.primary.coprocessor->binding_generation == 5);
    registry.cancel(reservation.handle);
    expect_registry_error(
        [&] { registry.remove_loaded_service("hybrid-service", 7); },
        registry_result::conflict);
  }

  {
    auto invalid = hybrid_loaded_fleet();
    invalid.coprocessors[0].endpoint_generation = 0;
    expect_registry_error([&] { host_registry registry(invalid, 0x1810); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    invalid.coprocessors.push_back(invalid.coprocessors[0]);
    expect_registry_error([&] { host_registry registry(invalid, 0x1815); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    invalid.coprocessors[0].mmio_abi = 2;
    expect_registry_error([&] { host_registry registry(invalid, 0x1820); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    invalid.coprocessors[0].reachable_slots.clear();
    expect_registry_error([&] { host_registry registry(invalid, 0x1830); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    invalid.services[0].coprocessor.reset();
    expect_registry_error([&] { host_registry registry(invalid, 0x1840); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    ++invalid.coprocessors[0].binding->binding_generation;
    expect_registry_error([&] { host_registry registry(invalid, 0x1850); },
                          registry_result::invalid_state);
    invalid = hybrid_loaded_fleet();
    invalid.services[0].coprocessor->service_id = "other-service";
    expect_registry_error([&] { host_registry registry(invalid, 0x1860); },
                          registry_result::invalid_state);
  }

  {
    host_registry registry(fleet(), 0x1900);
    registry.begin_maintenance();
    expect_registry_error([&] { (void)registry.reserve(request()); },
                          registry_result::busy);
    registry.end_maintenance();
    registry.require_recovery();
    auto authoritative = registry.snapshot();
    registry.reconcile(authoritative);
    assert(!registry.recovery_required());
  }

  {
    auto invalid = fleet();
    invalid.slots.push_back(invalid.slots.front());
    expect_registry_error([&] { host_registry registry(invalid, 0x2222); },
                          registry_result::invalid_state);
    expect_registry_error([&] { host_registry registry(fleet(), 0); },
                          registry_result::invalid_state);
  }

  return 0;
}
