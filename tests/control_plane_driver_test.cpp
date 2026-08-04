#include "qshell/control_plane_driver.hpp"

#include <algorithm>
#include <cassert>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace {

using namespace qshell::os;
using qshell::resident_frame_context;
using qshell::route_binding;
using qshell::service_binding;

struct service_record {
  service_binding binding;
  std::optional<qshell::abi::service_scheduler_policy_body> scheduler;
  std::size_t reset_polls = 0;
};

class fake_control final : public resident_control {
public:
  bool wrong_physical_slot = false;
  bool stall_lifecycle = false;
  bool corrupt_scheduler_response = false;
  std::map<std::uint32_t, service_record> services;
  std::optional<resident_frame_context> frame;
  std::optional<qshell::abi::install_route_body> route;
  std::optional<std::uint32_t> fallback_endpoint;
  std::vector<std::string> operations;

  qshell::abi::set_service_state_body
  set_service_state(const qshell::abi::set_service_state_body &state) override {
    operations.push_back(state.available ? "service_available"
                                         : "service_unavailable");
    auto [record, inserted] = services.try_emplace(state.endpoint_id);
    if (inserted) {
      record->second.binding.endpoint_id = state.endpoint_id;
      record->second.binding.physical_slot =
          static_cast<std::uint16_t>(state.endpoint_id - 100);
      record->second.binding.service_generation = 1;
    } else if (record->second.binding.available != state.available ||
               record->second.binding.quarantined != state.quarantined) {
      ++record->second.binding.service_generation;
    }
    record->second.binding.available = state.available;
    record->second.binding.quarantined = state.quarantined;
    if (state.quarantined) {
      record->second.binding.lifecycle = 5;
    } else if (state.available) {
      record->second.binding.lifecycle = 2;
      record->second.reset_polls = stall_lifecycle ? 100 : 2;
    } else {
      record->second.binding.lifecycle = 0;
      record->second.reset_polls = 0;
    }
    return state;
  }

  service_binding read_service_binding(std::uint32_t endpoint_id) override {
    operations.push_back("read_service_binding");
    auto &record = services.at(endpoint_id);
    if (record.reset_polls != 0) {
      --record.reset_polls;
      if (record.reset_polls == 0) {
        record.binding.lifecycle = 3;
      }
    }
    auto result = record.binding;
    if (wrong_physical_slot) {
      ++result.physical_slot;
    }
    return result;
  }

  qshell::abi::service_scheduler_policy_body configure_service_scheduler(
      const qshell::abi::service_scheduler_policy_body &policy) override {
    operations.push_back("configure_scheduler");
    auto &record = services.at(policy.endpoint_id);
    if (!record.scheduler.has_value() ||
        record.scheduler->mode != policy.mode ||
        record.scheduler->max_streams != policy.max_streams ||
        record.scheduler->max_records_per_stream !=
            policy.max_records_per_stream ||
        record.scheduler->max_record_beats != policy.max_record_beats ||
        record.scheduler->service_interval_cycles !=
            policy.service_interval_cycles) {
      ++record.binding.service_generation;
    }
    record.scheduler = policy;
    record.binding.scheduler_configured = true;
    auto result = policy;
    if (corrupt_scheduler_response) {
      ++result.max_streams;
    }
    return result;
  }

  resident_frame_context
  initialize_frame_context(std::uint32_t context_id,
                           std::uint16_t qubit_count) override {
    operations.push_back("initialize_frame");
    frame = resident_frame_context{context_id, qubit_count, 0, 7};
    return *frame;
  }

  void release_frame_context(std::uint32_t context_id,
                             std::uint32_t frame_generation) override {
    operations.push_back("release_frame");
    assert(frame->context_id == context_id &&
           frame->frame_generation == frame_generation);
    frame.reset();
  }

  qshell::abi::install_route_body
  install_route(const qshell::abi::install_route_body &value) override {
    operations.push_back("install_route");
    route = value;
    return value;
  }

  void remove_route(std::uint32_t capability_id) override {
    operations.push_back("remove_route");
    assert(route->capability_id == capability_id);
    route.reset();
  }

  void install_route_fallback(std::uint32_t capability_id,
                              std::uint32_t endpoint_id) override {
    operations.push_back("install_fallback");
    assert(route->capability_id == capability_id);
    fallback_endpoint = endpoint_id;
  }

  void remove_route_fallback(std::uint32_t capability_id) override {
    operations.push_back("remove_fallback");
    assert(route->capability_id == capability_id);
    fallback_endpoint.reset();
  }

  route_binding read_route_binding(std::uint32_t capability_id) override {
    operations.push_back("read_route_binding");
    if (!route.has_value() || route->capability_id != capability_id) {
      throw std::runtime_error("route absent");
    }
    route_binding result;
    result.capability_id = capability_id;
    result.active_endpoint_id = route->decoder_endpoint_id;
    result.active_route_version = route->initial_route_version;
    result.active_service_generation =
        services.at(route->decoder_endpoint_id).binding.service_generation;
    if (fallback_endpoint.has_value()) {
      result.fallback_valid = true;
      result.fallback_endpoint_id = *fallback_endpoint;
      result.fallback_service_generation =
          services.at(*fallback_endpoint).binding.service_generation;
    }
    return result;
  }
};

class fake_images final : public image_backend {
public:
  std::vector<std::string> operations;

  void load(const service_plan &plan) override {
    operations.push_back("load:" + plan.slot_id);
  }

  service_image_identity identify(const service_plan &plan) override {
    operations.push_back("identify:" + plan.slot_id);
    return {"service-" + plan.slot_id, plan.artifact_id, plan.slot_id,
            plan.endpoint_id};
  }

  void stop(const loaded_service_state &service) override {
    operations.push_back("stop:" + service.slot_id);
  }

  void unload(const service_plan &plan) override {
    operations.push_back("unload:" + plan.slot_id);
  }
};

class fake_contexts final : public context_backend {
public:
  std::vector<std::pair<std::string, std::uint32_t>> active;

  void initialize(const loaded_service_state &service,
                  const decoder_request &request,
                  const std::optional<resident_frame_binding> &frame) override {
    assert(frame.has_value() && frame->frame_generation == 7);
    active.emplace_back(service.service_id, request.context_id);
  }

  void release(const loaded_service_state &service,
               std::uint32_t context_id) override {
    active.erase(std::remove(active.begin(), active.end(),
                             std::make_pair(service.service_id, context_id)),
                 active.end());
  }
};

decoder_contract artifact(std::string id, std::string decoder,
                          std::string quality, std::uint32_t window) {
  decoder_contract value;
  value.artifact_id = std::move(id);
  value.shell_compatibility_id = "shell";
  value.service_name = "fixture";
  value.service_family = "fixture";
  value.quality_class = std::move(quality);
  value.code_family = "surface";
  value.problem_sizes = {3};
  value.decoder_class = std::move(decoder);
  value.targets = {"u280"};
  value.slot_classes = {"small"};
  value.resources = {10, 10, 0, 0, 0};
  value.syndrome = {0x10001, "syndrome", 64, true};
  value.correction = {0x30001, "frame", 88, true};
  value.contexts = {context_kind::single, 1, true};
  value.queue = {queue_kind::exclusive, 1, 1, "none", {}};
  value.timing = {true, 250000000, 100, 50000000, window, "worst_case"};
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
      artifact("primary", "mwpm", "exact", 1),
      artifact("fallback", "union-find", "bounded", 3),
  };
  slot_state first;
  first.slot_id = "slot-a";
  first.physical_slot = 0;
  first.fpga_id = "fpga-0";
  first.slot_class = "small";
  first.service_endpoint_id = 100;
  first.capacity = {100, 100, 10, 10, 10};
  auto second = first;
  second.slot_id = "slot-b";
  second.physical_slot = 1;
  second.service_endpoint_id = 101;
  value.slots = {first, second};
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

} // namespace

int main() {
  {
    host_registry registry(fleet(), 0x1234);
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control_plane_driver driver(control, images, contexts, 4);
    admission_executor executor(registry, driver);
    const auto handle = executor.admit(request());
    const auto view = registry.lookup(handle);
    assert(view.primary_service_id == "service-slot-a");
    assert(view.fallback_service_id ==
           std::optional<std::string>("service-slot-b"));
    assert(view.plan.primary.service_generation == 3);
    assert(view.plan.fallback->service_generation == 3);
    assert(control.services.at(100).binding.physical_slot == 0);
    assert(control.services.at(101).binding.physical_slot == 1);
    assert(control.services.at(100).binding.lifecycle == 3);
    assert(control.services.at(101).binding.lifecycle == 3);
    assert(control.frame.has_value() && control.frame->qubit_count == 130);
    assert(control.route.has_value() &&
           control.route->output_window_rounds == 3);
    assert(control.fallback_endpoint == std::optional<std::uint32_t>(101));
    assert(contexts.active.size() == 2);
    executor.release(handle);
    assert(!control.route.has_value());
    assert(!control.fallback_endpoint.has_value());
    assert(!control.frame.has_value());
    assert(contexts.active.empty());
  }

  {
    auto plan = admission_planner().plan(fleet(), request()).plan->primary;
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control_plane_driver driver(control, images, contexts);
    driver.load_image(plan);
    const auto started = driver.start_service(plan);
    const auto healthy = driver.configure_scheduler(started, plan.scheduler);
    plan.service_id = healthy.service_id;
    plan.service_generation = healthy.generation;
    assert(driver.verify_loaded_service(plan).generation == healthy.generation);
    ++control.services.at(plan.endpoint_id).binding.service_generation;
    bool rejected = false;
    try {
      (void)driver.verify_loaded_service(plan);
    } catch (const registry_error &error) {
      rejected = error.result() == registry_result::stale_generation;
    }
    assert(rejected);
  }

  {
    const auto plan =
        admission_planner().plan(fleet(), request()).plan->primary;
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control.wrong_physical_slot = true;
    control_plane_driver driver(control, images, contexts);
    driver.load_image(plan);
    bool rejected = false;
    try {
      (void)driver.start_service(plan);
    } catch (const registry_error &) {
      rejected = true;
    }
    assert(rejected);
  }

  {
    const auto plan =
        admission_planner().plan(fleet(), request()).plan->primary;
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control_plane_driver driver(control, images, contexts, 1);
    driver.load_image(plan);
    const auto service = driver.start_service(plan);
    control.stall_lifecycle = true;
    bool rejected = false;
    try {
      (void)driver.configure_scheduler(service, plan.scheduler);
    } catch (const registry_error &) {
      rejected = true;
    }
    assert(rejected);
  }

  {
    const auto plan =
        admission_planner().plan(fleet(), request()).plan->primary;
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control_plane_driver driver(control, images, contexts);
    driver.load_image(plan);
    const auto service = driver.start_service(plan);
    control.corrupt_scheduler_response = true;
    bool rejected = false;
    try {
      (void)driver.configure_scheduler(service, plan.scheduler);
    } catch (const registry_error &) {
      rejected = true;
    }
    assert(rejected);
  }

  return 0;
}
