#include "qshell/admission_executor.hpp"

#include <algorithm>
#include <cassert>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace {

using namespace qshell::os;

decoder_contract artifact(std::string identity, std::string decoder_class,
                          std::string quality, std::uint32_t output_window) {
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
  value.correction = {0x30001, "frame", 88, true};
  value.contexts = {context_kind::single, 1, true};
  value.queue = {queue_kind::exclusive, 1, 1, "none", {}};
  value.timing = {true, 250000000, 100, 50000000, output_window, "worst_case"};
  return value;
}

fleet_snapshot fleet() {
  fleet_snapshot value;
  value.shell = {"fpga-0", "u280", "shell", true, 250000000, 3, 5, 4, 8, 65};
  value.endpoints = {
      {10, true, false, true, 20, {0x10001}, {}},
      {11, false, true, true, 10, {}, {0x30001}, true, 256},
  };
  value.artifacts = {
      artifact("primary-artifact", "mwpm", "exact", 1),
      artifact("fallback-artifact", "union-find", "bounded", 3),
  };
  slot_state primary;
  primary.slot_id = "slot-a";
  primary.physical_slot = 0;
  primary.fpga_id = "fpga-0";
  primary.slot_class = "small";
  primary.service_endpoint_id = 100;
  primary.capacity = {100, 100, 10, 10, 10};
  auto fallback = primary;
  fallback.slot_id = "slot-b";
  fallback.physical_slot = 1;
  fallback.service_endpoint_id = 101;
  value.slots = {primary, fallback};
  return value;
}

fleet_snapshot hybrid_fleet() {
  auto value = fleet();
  value.shell.coprocessor_port_count = 1;
  auto &primary = value.artifacts.front();
  primary.auxiliary.kind = auxiliary_kind::coprocessor;
  primary.auxiliary.exclusive = true;
  primary.auxiliary.time_sharing_model = "exclusive";
  primary.auxiliary.coprocessor = coprocessor_requirement{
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
  return value;
}

decoder_request request() {
  decoder_request value;
  value.context_id = 0x44;
  value.code_family = "surface";
  value.problem_size = 3;
  value.decoder_class = "mwpm";
  value.quality_classes = {"exact"};
  value.syndrome_schema_id = 0x10001;
  value.correction_schema_id = 0x30001;
  value.maximum_syndrome_payload_bytes = 64;
  value.maximum_correction_payload_bytes = 48;
  value.source_endpoint_id = 10;
  value.correction_endpoint_id = 11;
  value.deadline_ns = 1000;
  value.queue_limit_records = 1;
  value.initial_round_id = 9;
  value.initial_route_version = 3;
  value.resident_frame_qubits = 130;
  value.fallback.required = true;
  value.fallback.decoder_classes = {"union-find"};
  value.fallback.quality_classes = {"bounded"};
  return value;
}

class fake_driver final : public qshell_driver {
public:
  std::string fail_forward;
  std::string fail_rollback;
  std::set<std::string> fail_rollbacks;
  bool return_unhealthy_service = false;
  bool fail_bind_after_effect = false;
  bool fail_bind_containment = false;
  std::vector<std::string> operations;
  std::set<std::string> images;
  std::map<std::string, loaded_service_state> services;
  std::set<std::pair<std::string, std::uint32_t>> contexts;
  std::optional<resident_frame_binding> frame;
  std::optional<qshell::abi::install_route_body> route;
  bool route_enabled = false;
  std::optional<std::uint32_t> fallback_endpoint;
  std::optional<coprocessor_binding_state> coprocessor_binding;

  void load_image(const service_plan &plan) override {
    forward("load_image:" + plan.slot_id);
    images.insert(plan.slot_id);
  }

  loaded_service_state
  verify_loaded_service(const service_plan &plan) override {
    forward("verify_loaded_service:" + plan.slot_id);
    const auto service = services.find(plan.service_id);
    if (service == services.end()) {
      throw std::runtime_error("loaded service is absent");
    }
    return service->second;
  }

  loaded_service_state start_service(const service_plan &plan) override {
    forward("start_service:" + plan.slot_id);
    loaded_service_state service;
    service.service_id = "service-" + plan.slot_id;
    service.artifact_id = plan.artifact_id;
    service.slot_id = plan.slot_id;
    service.physical_slot = plan.physical_slot;
    service.endpoint_id = plan.endpoint_id;
    service.generation = plan.endpoint_id;
    service.health = return_unhealthy_service ? service_health::unavailable
                                              : service_health::healthy;
    service.scheduler = plan.scheduler;
    services.emplace(service.service_id, service);
    return service;
  }

  loaded_service_state
  configure_scheduler(const loaded_service_state &service,
                      const scheduler_policy_state &) override {
    forward("configure_scheduler:" + service.slot_id);
    return service;
  }

  void stop_service(const loaded_service_state &service) override {
    rollback("stop_service:" + service.slot_id);
    services.erase(service.service_id);
  }

  void unload_image(const service_plan &plan) override {
    rollback("unload_image:" + plan.slot_id);
    images.erase(plan.slot_id);
  }

  resident_frame_binding initialize_frame(std::uint32_t context_id,
                                          std::uint16_t qubit_count) override {
    forward("initialize_frame");
    frame = resident_frame_binding{context_id, 7, qubit_count};
    return *frame;
  }

  void release_frame(const resident_frame_binding &) override {
    rollback("release_frame");
    frame.reset();
  }

  void initialize_context(
      const loaded_service_state &service, const decoder_request &request,
      const std::optional<resident_frame_binding> &binding) override {
    forward("initialize_context:" + service.slot_id);
    if (!binding.has_value() || binding->frame_generation != 7) {
      throw std::runtime_error("missing frame binding");
    }
    contexts.emplace(service.service_id, request.context_id);
  }

  void release_context(const loaded_service_state &service,
                       std::uint32_t context_id) override {
    rollback("release_context:" + service.slot_id);
    contexts.erase({service.service_id, context_id});
  }

  void install_route(const qshell::abi::install_route_body &value,
                     std::uint32_t expected_generation) override {
    forward("install_route");
    assert(
        std::any_of(services.begin(), services.end(), [&](const auto &entry) {
          return entry.second.endpoint_id == value.decoder_endpoint_id &&
                 entry.second.generation == expected_generation;
        }));
    route = value;
    route_enabled = true;
  }

  void remove_route(std::uint32_t) override {
    rollback("remove_route");
    route_enabled = false;
    fallback_endpoint.reset();
  }

  void fence_route(std::uint32_t) override {
    rollback("fence_route");
    if (route_enabled) {
      throw std::runtime_error("route remains enabled");
    }
    route.reset();
  }

  void install_fallback(std::uint32_t, std::uint32_t decoder_endpoint_id,
                        std::uint32_t expected_generation) override {
    forward("install_fallback");
    assert(expected_generation == services.at("service-slot-b").generation);
    fallback_endpoint = decoder_endpoint_id;
  }

  void remove_fallback(std::uint32_t) override {
    rollback("remove_fallback");
    fallback_endpoint.reset();
  }

  void quiesce_routing() override {
    rollback("quiesce_routing");
    route_enabled = false;
  }

  loaded_service_state
  quarantine_service(const loaded_service_state &service) override {
    rollback("quarantine_service:" + service.slot_id);
    auto result = service;
    ++result.generation;
    result.health = service_health::quarantined;
    services[result.service_id] = result;
    route_enabled = false;
    return result;
  }

  coprocessor_binding_state
  bind_coprocessor(const service_plan &plan,
                   const loaded_service_state &service) override {
    forward("bind_coprocessor:" + service.slot_id);
    const auto &selection = *plan.coprocessor;
    coprocessor_binding =
        coprocessor_binding_state{selection.logical_port,
                                  selection.endpoint_id,
                                  selection.endpoint_generation,
                                  1,
                                  coprocessor_binding_status::ready,
                                  service.service_id,
                                  false,
                                  true,
                                  true,
                                  true,
                                  service.physical_slot};
    if (fail_bind_after_effect) {
      operations.push_back("contain_coprocessor:" + service.slot_id);
      if (fail_bind_containment) {
        throw coprocessor_lifecycle_error(
            "lost bind response; injected containment failure", true);
      }
      coprocessor_binding.reset();
      throw coprocessor_lifecycle_error("lost bind response", false);
    }
    return *coprocessor_binding;
  }

  coprocessor_binding_state
  verify_coprocessor(const service_plan &,
                     const loaded_service_state &service) override {
    forward("verify_coprocessor:" + service.slot_id);
    if (!service.coprocessor.has_value()) {
      throw std::runtime_error("loaded co-processor binding is absent");
    }
    return *service.coprocessor;
  }

  coprocessor_binding_state
  quiesce_coprocessor(const loaded_service_state &service) override {
    rollback("quiesce_coprocessor:" + service.slot_id);
    auto result = *service.coprocessor;
    result.status = coprocessor_binding_status::quiesced;
    result.streams_idle = true;
    result.mmio_idle = true;
    result.provider_idle = true;
    coprocessor_binding = result;
    return result;
  }

  coprocessor_binding_state
  contain_coprocessor(const loaded_service_state &service) override {
    rollback("contain_coprocessor:" + service.slot_id);
    auto result = *service.coprocessor;
    result.endpoint_id = 0;
    result.endpoint_generation = 0;
    result.status = coprocessor_binding_status::unbound;
    result.streams_idle = true;
    result.mmio_idle = true;
    result.provider_idle = true;
    coprocessor_binding.reset();
    return result;
  }

  void unbind_coprocessor(const loaded_service_state &service) override {
    rollback("unbind_coprocessor:" + service.slot_id);
    coprocessor_binding.reset();
  }

  void recover_coprocessor(const loaded_service_state &service) override {
    rollback("recover_coprocessor:" + service.slot_id);
    coprocessor_binding.reset();
  }

  bool clean() const {
    return images.empty() && services.empty() && contexts.empty() &&
           !frame.has_value() && !route.has_value() && !route_enabled &&
           !fallback_endpoint.has_value() && !coprocessor_binding.has_value();
  }

private:
  void forward(const std::string &operation) {
    operations.push_back(operation);
    if (operation == fail_forward) {
      throw std::runtime_error("injected " + operation);
    }
  }

  void rollback(const std::string &operation) {
    operations.push_back(operation);
    if (operation == fail_rollback || fail_rollbacks.count(operation) != 0) {
      throw std::runtime_error("injected rollback " + operation);
    }
  }
};

void assert_registry_clean(host_registry &registry) {
  const auto state = registry.snapshot();
  assert(state.services.empty());
  assert(
      std::all_of(state.slots.begin(), state.slots.end(), [](const auto &slot) {
        return !slot.loaded_service_id.has_value();
      }));
  assert(!registry.recovery_required());
  const auto retry = registry.reserve(request());
  registry.cancel(retry.handle);
}

} // namespace

int main() {
  const std::vector<std::string> forward_operations = {
      "load_image:slot-a",          "start_service:slot-a",
      "configure_scheduler:slot-a", "load_image:slot-b",
      "start_service:slot-b",       "configure_scheduler:slot-b",
      "initialize_frame",           "initialize_context:slot-a",
      "initialize_context:slot-b",  "install_route",
      "install_fallback",
  };

  for (const auto &failure : forward_operations) {
    host_registry registry(fleet(), 0x1000);
    fake_driver driver;
    driver.fail_forward = failure;
    bool rejected = false;
    try {
      admission_executor(registry, driver).admit(request());
    } catch (const transaction_error &error) {
      rejected = true;
      assert(error.rollback_failures().empty());
      assert(!error.recovery_required());
    }
    assert(rejected);
    assert(driver.clean());
    assert_registry_clean(registry);
  }

  {
    host_registry registry(fleet(), 0x2000);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(request());
    const auto view = registry.lookup(handle);
    assert(view.hardware_capability_id == 1);
    assert(view.plan.route_output_window_rounds == 3);
    assert(view.primary_service_id == "service-slot-a");
    assert(view.fallback_service_id ==
           std::optional<std::string>("service-slot-b"));
    assert(driver.route.has_value());
    assert(driver.route->capability_id == 1);
    assert(driver.route->context_id == 0x44);
    assert(driver.route->decoder_endpoint_id == 100);
    assert(driver.route->initial_round_id == 9);
    assert(driver.route->initial_route_version == 3);
    assert(driver.route->output_window_rounds == 3);
    assert(driver.fallback_endpoint == std::optional<std::uint32_t>(101));
    assert(driver.frame->qubit_count == 130);
    assert(driver.contexts.size() == 2);
    assert(view.resident_frame.has_value() &&
           view.resident_frame->frame_generation == 7);
    executor.release(handle);
    assert(!driver.route.has_value());
    assert(!driver.fallback_endpoint.has_value());
    assert(!driver.frame.has_value());
    assert(driver.contexts.empty());
    bool stale = false;
    try {
      (void)registry.lookup(handle);
    } catch (const registry_error &) {
      stale = true;
    }
    assert(stale);
  }

  {
    const std::vector<std::string> release_failures = {
        "remove_fallback",        "remove_route",           "fence_route",
        "release_context:slot-b", "release_context:slot-a", "release_frame"};
    for (const auto &failure : release_failures) {
      host_registry registry(fleet(), 0x2400);
      fake_driver driver;
      admission_executor executor(registry, driver);
      const auto handle = executor.admit(request());
      driver.fail_rollback = failure;
      bool rejected = false;
      try {
        executor.release(handle);
      } catch (const transaction_error &error) {
        rejected = true;
        assert(error.recovery_required());
        assert(!error.rollback_failures().empty());
      }
      assert(rejected);
      assert(registry.recovery_required());
      if (failure == "remove_route" || failure == "fence_route") {
        assert(std::none_of(driver.operations.begin(), driver.operations.end(),
                            [](const auto &operation) {
                              return operation.rfind("release_context", 0) ==
                                         0 ||
                                     operation == "release_frame";
                            }));
      }
      const auto state = registry.snapshot();
      assert(std::all_of(state.services.begin(), state.services.end(),
                         [](const auto &service) {
                           return service.health == service_health::quarantined;
                         }));
    }
  }

  {
    auto infrastructure = fleet();
    auto reuse_request = request();
    reuse_request.fallback.required = false;
    const auto planned =
        admission_planner().plan(infrastructure, reuse_request);
    assert(planned.accepted());
    loaded_service_state resident;
    resident.service_id = "resident-primary";
    resident.artifact_id = planned.plan->primary.artifact_id;
    resident.slot_id = planned.plan->primary.slot_id;
    resident.physical_slot = planned.plan->primary.physical_slot;
    resident.endpoint_id = planned.plan->primary.endpoint_id;
    resident.generation = 9;
    resident.health = service_health::healthy;
    resident.scheduler = planned.plan->primary.scheduler;
    infrastructure.slots[0].loaded_service_id = resident.service_id;
    infrastructure.services = {resident};
    host_registry registry(infrastructure, 0x2800);
    fake_driver driver;
    driver.images.insert("slot-a");
    driver.services.emplace(resident.service_id, resident);
    const auto handle =
        admission_executor(registry, driver).admit(reuse_request);
    assert(registry.lookup(handle).primary_service_id == "resident-primary");
    assert(std::none_of(driver.operations.begin(), driver.operations.end(),
                        [](const auto &operation) {
                          return operation.rfind("load_image", 0) == 0 ||
                                 operation.rfind("start_service", 0) == 0 ||
                                 operation.rfind("configure_scheduler", 0) == 0;
                        }));
  }

  {
    host_registry registry(fleet(), 0x3000);
    fake_driver driver;
    driver.return_unhealthy_service = true;
    bool rejected = false;
    try {
      admission_executor(registry, driver).admit(request());
    } catch (const transaction_error &error) {
      rejected = true;
      assert(error.rollback_failures().empty());
      assert(!error.recovery_required());
    }
    assert(rejected);
    assert(driver.clean());
    assert_registry_clean(registry);
  }

  {
    host_registry registry(fleet(), 0x4000);
    fake_driver driver;
    driver.fail_forward = "install_fallback";
    driver.fail_rollback = "remove_route";
    bool rejected = false;
    try {
      admission_executor(registry, driver).admit(request());
    } catch (const transaction_error &error) {
      rejected = true;
      assert(error.rollback_failures().size() == 1);
      assert(error.recovery_required());
    }
    assert(rejected);
    assert(registry.recovery_required());
    assert(driver.route.has_value());
    bool blocked = false;
    try {
      registry.reserve(request());
    } catch (const registry_error &error) {
      blocked = true;
      assert(error.result() == registry_result::invalid_state);
    }
    assert(blocked);
  }

  {
    host_registry registry(fleet(), 0x5000);
    fake_driver driver;
    driver.fail_forward = "install_route";
    driver.fail_rollback = "stop_service:slot-b";
    bool rejected = false;
    try {
      admission_executor(registry, driver).admit(request());
    } catch (const transaction_error &error) {
      rejected = true;
      assert(error.recovery_required());
    }
    assert(rejected);
    const auto state = registry.snapshot();
    const auto quarantined = std::find_if(
        state.services.begin(), state.services.end(), [](const auto &service) {
          return service.service_id == "service-slot-b";
        });
    assert(quarantined != state.services.end());
    assert(quarantined->health == service_health::quarantined);
    assert(driver.images.count("slot-b") == 1);
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5780);
    fake_driver driver;
    driver.fail_forward = "bind_coprocessor:slot-a";
    bool rejected = false;
    try {
      (void)admission_executor(registry, driver).admit(hybrid_request);
    } catch (const transaction_error &error) {
      rejected = !error.recovery_required();
    }
    assert(rejected);
    assert(driver.clean());
    assert_registry_clean(registry);
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5800);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(hybrid_request);
    const auto view = registry.lookup(handle);
    assert(view.plan.primary.coprocessor.has_value());
    assert(view.plan.primary.coprocessor->binding_generation == 1);
    executor.release(handle);
    auto state = registry.snapshot();
    assert(state.services.size() == 1);
    assert(state.services[0].coprocessor.has_value());
    assert(state.coprocessors[0].binding.has_value());
    assert(driver.coprocessor_binding.has_value());
    executor.evict(state.services[0].service_id);
    state = registry.snapshot();
    assert(state.services.empty());
    assert(!state.coprocessors[0].binding.has_value());
    assert(!driver.coprocessor_binding.has_value());
    assert(!registry.recovery_required());
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry first_registry(hybrid_fleet(), 0x5820);
    fake_driver driver;
    admission_executor first_executor(first_registry, driver);
    const auto handle = first_executor.admit(hybrid_request);
    first_executor.release(handle);
    host_registry registry(first_registry.snapshot(), 0x5821);
    driver.fail_forward = "verify_coprocessor:slot-a";
    bool rejected = false;
    try {
      (void)admission_executor(registry, driver).admit(hybrid_request);
    } catch (const transaction_error &error) {
      rejected = !error.recovery_required();
    }
    assert(rejected);
    assert(!registry.recovery_required());
    assert(registry.snapshot().services.size() == 1);
    assert(driver.coprocessor_binding.has_value());
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5840);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(hybrid_request);
    driver.fail_rollback = "remove_route";
    bool rejected = false;
    try {
      executor.release(handle);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    const auto state = registry.snapshot();
    assert(state.services.size() == 1);
    assert(state.services[0].health == service_health::quarantined);
    assert(state.services[0].coprocessor->status ==
           coprocessor_binding_status::quiesced);
    assert(state.coprocessors[0].binding->status ==
           coprocessor_binding_status::quiesced);
    assert(driver.coprocessor_binding->status ==
           coprocessor_binding_status::quiesced);
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5860);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(hybrid_request);
    driver.fail_rollbacks = {"remove_route", "quiesce_coprocessor:slot-a"};
    bool rejected = false;
    try {
      executor.release(handle);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    const auto state = registry.snapshot();
    assert(state.services.size() == 1);
    assert(state.services[0].health == service_health::quarantined);
    assert(!state.services[0].coprocessor.has_value());
    assert(!state.coprocessors[0].binding.has_value());
    assert(!driver.coprocessor_binding.has_value());
    assert(std::find(driver.operations.begin(), driver.operations.end(),
                     "contain_coprocessor:slot-a") != driver.operations.end());
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5880);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(hybrid_request);
    executor.release(handle);
    const auto service_id = registry.snapshot().services[0].service_id;
    driver.fail_rollback = "quiesce_coprocessor:slot-a";
    bool rejected = false;
    try {
      executor.evict(service_id);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    assert(registry.recovery_required());
    const auto contained = registry.snapshot();
    assert(contained.services.size() == 1);
    assert(contained.services[0].health == service_health::quarantined);
    assert(!contained.services[0].coprocessor.has_value());
    assert(!contained.coprocessors[0].binding.has_value());
    assert(driver.images.count("slot-a") == 1);
    assert(std::none_of(driver.operations.begin(), driver.operations.end(),
                        [](const auto &operation) {
                          return operation == "stop_service:slot-a" ||
                                 operation == "unload_image:slot-a";
                        }));
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x58c0);
    fake_driver driver;
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(hybrid_request);
    executor.release(handle);
    const auto service_id = registry.snapshot().services[0].service_id;
    driver.fail_rollback = "unbind_coprocessor:slot-a";
    bool rejected = false;
    try {
      executor.evict(service_id);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    const auto state = registry.snapshot();
    assert(state.services[0].health == service_health::quarantined);
    assert(state.services[0].coprocessor->status ==
           coprocessor_binding_status::quiesced);
    assert(state.coprocessors[0].binding->status ==
           coprocessor_binding_status::quiesced);
    assert(driver.coprocessor_binding->status ==
           coprocessor_binding_status::quiesced);
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5900);
    fake_driver driver;
    driver.fail_bind_after_effect = true;
    bool rejected = false;
    try {
      (void)admission_executor(registry, driver).admit(hybrid_request);
    } catch (const transaction_error &error) {
      rejected = !error.recovery_required();
    }
    assert(rejected);
    assert(!registry.recovery_required());
    assert(!driver.coprocessor_binding.has_value());
    assert(driver.images.empty());
    assert_registry_clean(registry);
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5980);
    fake_driver driver;
    driver.fail_bind_after_effect = true;
    driver.fail_bind_containment = true;
    bool rejected = false;
    try {
      (void)admission_executor(registry, driver).admit(hybrid_request);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    assert(registry.recovery_required());
    assert(driver.coprocessor_binding.has_value());
    assert(driver.images.count("slot-a") == 1);
    assert(std::find(driver.operations.begin(), driver.operations.end(),
                     "quiesce_routing") != driver.operations.end());
  }

  {
    auto hybrid_request = request();
    hybrid_request.fallback.required = false;
    host_registry registry(hybrid_fleet(), 0x5a00);
    fake_driver driver;
    driver.fail_forward = "install_route";
    driver.fail_rollback = "quiesce_coprocessor:slot-a";
    bool rejected = false;
    try {
      (void)admission_executor(registry, driver).admit(hybrid_request);
    } catch (const transaction_error &error) {
      rejected = error.recovery_required();
    }
    assert(rejected);
    assert(registry.recovery_required());
    assert(driver.images.count("slot-a") == 1);
    assert(driver.coprocessor_binding.has_value());
  }

  {
    auto invalid_request = request();
    invalid_request.resident_frame_qubits = 257;
    host_registry registry(fleet(), 0x6000);
    fake_driver driver;
    bool rejected = false;
    try {
      admission_executor(registry, driver).admit(invalid_request);
    } catch (const admission_error &error) {
      rejected = true;
      assert(error.failure().reason ==
             rejection_reason::frame_capacity_exceeded);
    }
    assert(rejected);
  }

  return 0;
}
