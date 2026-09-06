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
  bool corrupt_route_generation = false;
  bool corrupt_fallback_generation = false;
  std::map<std::uint32_t, service_record> services;
  std::optional<resident_frame_context> frame;
  std::optional<qshell::abi::install_route_body> route;
  bool route_enabled = false;
  std::optional<std::uint32_t> fallback_endpoint;
  std::vector<std::string> operations;
  bool quiesced = false;

  qshell::abi::set_service_state_body
  set_service_state(const qshell::abi::set_service_state_body &state) override {
    operations.push_back(
        state.quarantined
            ? "service_quarantined"
            : (state.available ? "service_available" : "service_unavailable"));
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
    route_enabled = true;
    return value;
  }

  void remove_route(std::uint32_t capability_id) override {
    operations.push_back("remove_route");
    assert(route->capability_id == capability_id);
    route_enabled = false;
    fallback_endpoint.reset();
  }

  void fence_route(std::uint32_t capability_id) override {
    operations.push_back("fence_route");
    assert(route.has_value() && route->capability_id == capability_id &&
           !route_enabled);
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
        services.at(route->decoder_endpoint_id).binding.service_generation +
        (corrupt_route_generation ? 1 : 0);
    if (fallback_endpoint.has_value()) {
      result.fallback_valid = true;
      result.fallback_endpoint_id = *fallback_endpoint;
      result.fallback_service_generation =
          services.at(*fallback_endpoint).binding.service_generation +
          (corrupt_fallback_generation ? 1 : 0);
    }
    return result;
  }

  bool set_quiesced(bool value) override {
    operations.push_back("set_quiesced");
    quiesced = value;
    return quiesced;
  }
};

class fake_coprocessors final : public coprocessor_control {
public:
  coprocessor_provider_state provider;
  coprocessor_binding_state binding;
  std::vector<std::string> operations;
  std::string fail_operation;
  std::size_t fail_occurrence = 1;
  std::string fail_after_operation;
  std::map<std::string, std::size_t> operation_counts;
  std::size_t quiesce_polls = 1;

  fake_coprocessors() {
    provider.endpoint_id = 1;
    provider.processor_class = "r5";
    provider.reachable_slots = {"slot-a"};
    provider.stream_abi = 1;
    provider.mmio_abi = 2;
    provider.runtime_abi = "baremetal";
    provider.firmware_abi = "fixture-provider-v1";
    provider.image_identity =
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    provider.maximum_packet_beats = 64;
    provider.available = true;
    provider.healthy = true;
    provider.endpoint_generation = 8;
    binding.logical_port = 0;
    binding.endpoint_generation = 0;
    binding.status = coprocessor_binding_status::unbound;
  }

  coprocessor_provider_state read_provider(std::uint16_t) override {
    operation("read_provider");
    return provider;
  }

  coprocessor_binding_state
  read_binding(const coprocessor_port_key &port) override {
    binding.physical_slot = port.physical_slot;
    operation("read_binding");
    if (binding.status == coprocessor_binding_status::quiescing &&
        quiesce_polls != 0 && --quiesce_polls == 0) {
      binding.status = coprocessor_binding_status::quiesced;
      binding.streams_idle = true;
      binding.mmio_idle = true;
      binding.provider_idle = true;
    }
    return binding;
  }

  void bind(const coprocessor_port_key &port, std::uint16_t endpoint_id,
            std::uint32_t expected_endpoint_generation) override {
    operation("bind");
    assert(endpoint_id == provider.endpoint_id &&
           expected_endpoint_generation == provider.endpoint_generation);
    binding.physical_slot = port.physical_slot;
    binding.endpoint_id = endpoint_id;
    binding.endpoint_generation = expected_endpoint_generation;
    ++binding.binding_generation;
    binding.status = coprocessor_binding_status::ready;
    binding.application_decoupled = false;
    post_operation("bind");
  }

  void quiesce(const coprocessor_port_key &,
               std::uint32_t expected_binding_generation) override {
    operation("quiesce");
    assert(expected_binding_generation == binding.binding_generation);
    binding.status = coprocessor_binding_status::quiescing;
    post_operation("quiesce");
  }

  void unbind(const coprocessor_port_key &,
              std::uint32_t expected_binding_generation) override {
    operation("unbind");
    assert(expected_binding_generation == binding.binding_generation);
    binding.endpoint_id = 0;
    binding.endpoint_generation = 0;
    binding.status = coprocessor_binding_status::unbound;
    binding.streams_idle = true;
    binding.mmio_idle = true;
    binding.provider_idle = true;
    post_operation("unbind");
  }

  void recover(const coprocessor_port_key &,
               std::uint32_t expected_binding_generation) override {
    operation("recover");
    assert(expected_binding_generation == binding.binding_generation);
    binding.endpoint_id = 0;
    binding.endpoint_generation = 0;
    binding.status = coprocessor_binding_status::unbound;
    binding.streams_idle = true;
    binding.mmio_idle = true;
    binding.provider_idle = true;
    post_operation("recover");
  }

  coprocessor_binding_state
  contain(const coprocessor_port_key &port, std::uint16_t expected_endpoint_id,
          std::uint32_t expected_endpoint_generation) override {
    operation("contain");
    binding.physical_slot = port.physical_slot;
    if (binding.status != coprocessor_binding_status::unbound &&
        (binding.endpoint_id != expected_endpoint_id ||
         binding.endpoint_generation != expected_endpoint_generation)) {
      throw std::runtime_error("unexpected co-processor owns logical port");
    }
    binding.endpoint_id = 0;
    binding.endpoint_generation = 0;
    binding.status = coprocessor_binding_status::unbound;
    binding.application_decoupled = false;
    binding.streams_idle = true;
    binding.mmio_idle = true;
    binding.provider_idle = true;
    post_operation("contain");
    return binding;
  }

private:
  void operation(const std::string &name) {
    operations.push_back(name);
    const auto occurrence = ++operation_counts[name];
    if (name == fail_operation && occurrence == fail_occurrence) {
      throw std::runtime_error("injected " + name);
    }
  }

  void post_operation(const std::string &name) {
    if (name == fail_after_operation) {
      throw std::runtime_error("injected post-effect " + name);
    }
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

service_plan hybrid_plan() {
  service_plan plan;
  plan.artifact_id = "hybrid";
  plan.slot_id = "slot-a";
  plan.physical_slot = 0;
  plan.endpoint_id = 100;
  plan.coprocessor = coprocessor_selection{
      0,
      1,
      8,
      1,
      2,
      "baremetal",
      "fixture-provider-v1",
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      4,
      0,
  };
  return plan;
}

loaded_service_state hybrid_service(const service_plan &plan) {
  loaded_service_state service;
  service.service_id = "hybrid-service";
  service.artifact_id = plan.artifact_id;
  service.slot_id = plan.slot_id;
  service.physical_slot = plan.physical_slot;
  service.endpoint_id = plan.endpoint_id;
  service.generation = 3;
  service.health = service_health::healthy;
  return service;
}

class fake_coyote_control_io final : public coyote::CoprocessorControlIo {
public:
  coyote::CoprocessorControlCommand last;
  coyote::CoprocessorBinding binding;

  coyote::CoprocessorControlResponse
  transact(const coyote::CoprocessorControlCommand &command) override {
    last = command;
    coyote::CoprocessorControlResponse response;
    if (command.opcode ==
        coyote::CoprocessorControlCommand::Opcode::get_provider) {
      coyote::CoprocessorProvider provider;
      provider.endpoint_id = 1;
      provider.name = "v80-r5-0";
      provider.processor_class = "r5";
      provider.stream_abi = 1;
      provider.mmio_abi = 1;
      provider.runtime_abi = "baremetal";
      provider.firmware_abi = "coyote-r5-provider-mmio-v1";
      provider.generation = 8;
      provider.maximum_packet_beats = 4;
      provider.live_runtime_abi = 1;
      provider.live_firmware_abi = 1;
      provider.image_identity =
          "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
      response.provider = provider;
    } else if (command.opcode ==
               coyote::CoprocessorControlCommand::Opcode::bind) {
      binding.state = coyote::CoprocessorState::ready;
      binding.endpoint_id = command.endpoint_id;
      binding.endpoint_generation = command.endpoint_generation;
      ++binding.binding_generation;
      response.binding = binding;
    } else if (command.opcode ==
               coyote::CoprocessorControlCommand::Opcode::read_binding) {
      response.binding = binding;
    }
    return response;
  }
};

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
    fake_coyote_control_io io;
    coyote::cCoprocessorControl raw(io);
    coyote_coprocessor_control control(raw, {"slot-a"}, 0, 4);
    const auto provider = control.read_provider(1);
    assert(provider.endpoint_id == 1);
    assert(provider.endpoint_generation == 8);
    assert(provider.image_identity ==
           "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
    const coprocessor_port_key port{0, 0};
    const auto unbound = control.read_binding(port);
    assert(unbound.status == coprocessor_binding_status::unbound);
    control.bind(port, 1, 8);
    const auto bound = control.read_binding(port);
    assert(bound.status == coprocessor_binding_status::ready);
    assert(bound.endpoint_id == 1);
    assert(bound.endpoint_generation == 8);
    assert(bound.binding_generation == 1);
  }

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

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    control_plane_driver driver(control, images, contexts, coprocessors, 4);
    auto plan = hybrid_plan();
    loaded_service_state service;
    service.service_id = "hybrid-service";
    service.artifact_id = plan.artifact_id;
    service.slot_id = plan.slot_id;
    service.physical_slot = plan.physical_slot;
    service.endpoint_id = plan.endpoint_id;
    service.generation = 3;
    service.health = service_health::healthy;

    service.coprocessor = driver.bind_coprocessor(plan, service);
    assert(service.coprocessor->binding_generation == 1);
    plan.coprocessor->binding_generation = 1;
    assert(driver.verify_coprocessor(plan, service).binding_generation == 1);
    coprocessors.quiesce_polls = 2;
    service.coprocessor = driver.quiesce_coprocessor(service);
    assert(service.coprocessor->status == coprocessor_binding_status::quiesced);
    driver.unbind_coprocessor(service);
    assert(coprocessors.binding.status == coprocessor_binding_status::unbound);
    coprocessors.binding.endpoint_id = 1;
    coprocessors.binding.endpoint_generation = 8;
    coprocessors.binding.status = coprocessor_binding_status::faulted;
    service.coprocessor->status = coprocessor_binding_status::faulted;
    const auto recovered = driver.quiesce_coprocessor(service);
    assert(recovered.status == coprocessor_binding_status::unbound);
    assert(std::find(coprocessors.operations.begin(),
                     coprocessors.operations.end(),
                     "recover") != coprocessors.operations.end());
  }

  {
    for (const auto &operation :
         {std::string("read_provider"), std::string("read_binding")}) {
      fake_control control;
      fake_images images;
      fake_contexts contexts;
      fake_coprocessors coprocessors;
      coprocessors.fail_operation = operation;
      control_plane_driver driver(control, images, contexts, coprocessors);
      const auto plan = hybrid_plan();
      const auto service = hybrid_service(plan);
      bool rejected = false;
      try {
        (void)driver.bind_coprocessor(plan, service);
      } catch (const std::runtime_error &) {
        rejected = true;
      }
      assert(rejected);
      assert(coprocessors.binding.status ==
             coprocessor_binding_status::unbound);
    }
  }

  {
    const std::vector<std::pair<std::string, std::size_t>> failures = {
        {"bind", 1}, {"read_binding", 2}, {"read_provider", 2}};
    for (const auto &[operation, occurrence] : failures) {
      fake_control control;
      fake_images images;
      fake_contexts contexts;
      fake_coprocessors coprocessors;
      coprocessors.fail_operation = operation;
      coprocessors.fail_occurrence = occurrence;
      control_plane_driver driver(control, images, contexts, coprocessors);
      const auto plan = hybrid_plan();
      const auto service = hybrid_service(plan);
      bool contained = false;
      try {
        (void)driver.bind_coprocessor(plan, service);
      } catch (const coprocessor_lifecycle_error &error) {
        contained = !error.binding_may_remain();
      }
      assert(contained);
      assert(coprocessors.binding.status ==
             coprocessor_binding_status::unbound);
      assert(std::find(coprocessors.operations.begin(),
                       coprocessors.operations.end(),
                       "contain") != coprocessors.operations.end());
    }
  }

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    coprocessors.fail_after_operation = "bind";
    control_plane_driver driver(control, images, contexts, coprocessors);
    const auto plan = hybrid_plan();
    const auto service = hybrid_service(plan);
    bool contained = false;
    try {
      (void)driver.bind_coprocessor(plan, service);
    } catch (const coprocessor_lifecycle_error &error) {
      contained = !error.binding_may_remain();
    }
    assert(contained);
    assert(coprocessors.binding.status == coprocessor_binding_status::unbound);
  }

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    coprocessors.fail_operation = "read_provider";
    coprocessors.fail_occurrence = 2;
    coprocessors.fail_after_operation = "contain";
    control_plane_driver driver(control, images, contexts, coprocessors);
    const auto plan = hybrid_plan();
    const auto service = hybrid_service(plan);
    bool contained = false;
    try {
      (void)driver.bind_coprocessor(plan, service);
    } catch (const coprocessor_lifecycle_error &error) {
      contained = !error.binding_may_remain();
    }
    assert(contained);
    assert(coprocessors.binding.status == coprocessor_binding_status::unbound);
  }

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    coprocessors.fail_after_operation = "bind";
    coprocessors.fail_operation = "contain";
    control_plane_driver driver(control, images, contexts, coprocessors);
    const auto plan = hybrid_plan();
    const auto service = hybrid_service(plan);
    bool uncertain = false;
    try {
      (void)driver.bind_coprocessor(plan, service);
    } catch (const coprocessor_lifecycle_error &error) {
      uncertain = error.binding_may_remain();
    }
    assert(uncertain);
    assert(coprocessors.binding.status == coprocessor_binding_status::ready);
  }

  {
    for (const auto &operation :
         {std::string("quiesce"), std::string("unbind"), std::string("recover"),
          std::string("contain")}) {
      fake_control control;
      fake_images images;
      fake_contexts contexts;
      fake_coprocessors coprocessors;
      control_plane_driver driver(control, images, contexts, coprocessors, 4);
      const auto plan = hybrid_plan();
      auto service = hybrid_service(plan);
      service.coprocessor = driver.bind_coprocessor(plan, service);
      if (operation == "recover") {
        coprocessors.binding.status = coprocessor_binding_status::faulted;
        service.coprocessor->status = coprocessor_binding_status::faulted;
      }
      coprocessors.fail_after_operation = operation;
      if (operation == "quiesce") {
        const auto contained = driver.quiesce_coprocessor(service);
        assert(contained.status == coprocessor_binding_status::quiesced);
      } else if (operation == "unbind") {
        service.coprocessor = driver.quiesce_coprocessor(service);
        driver.unbind_coprocessor(service);
        assert(coprocessors.binding.status ==
               coprocessor_binding_status::unbound);
      } else if (operation == "recover") {
        const auto contained = driver.quiesce_coprocessor(service);
        assert(contained.status == coprocessor_binding_status::unbound);
      } else {
        const auto contained = driver.contain_coprocessor(service);
        assert(contained.status == coprocessor_binding_status::unbound);
      }
    }
  }

  {
    for (const auto &operation :
         {std::string("quiesce"), std::string("unbind"), std::string("recover"),
          std::string("contain")}) {
      fake_control control;
      fake_images images;
      fake_contexts contexts;
      fake_coprocessors coprocessors;
      control_plane_driver driver(control, images, contexts, coprocessors, 2);
      const auto plan = hybrid_plan();
      auto service = hybrid_service(plan);
      service.coprocessor = driver.bind_coprocessor(plan, service);
      if (operation == "unbind") {
        service.coprocessor = driver.quiesce_coprocessor(service);
      } else if (operation == "recover") {
        coprocessors.binding.status = coprocessor_binding_status::faulted;
        service.coprocessor->status = coprocessor_binding_status::faulted;
      }
      coprocessors.fail_operation = operation;
      bool rejected = false;
      try {
        if (operation == "quiesce" || operation == "recover") {
          (void)driver.quiesce_coprocessor(service);
        } else if (operation == "unbind") {
          driver.unbind_coprocessor(service);
        } else {
          (void)driver.contain_coprocessor(service);
        }
      } catch (const registry_error &) {
        rejected = true;
      }
      assert(rejected);
    }
  }

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    auto plan = hybrid_plan();
    plan.service_id = "hybrid-service";
    plan.service_generation = 3;
    plan.coprocessor->binding_generation = 5;
    service_record record;
    record.binding.endpoint_id = 100;
    record.binding.physical_slot = 0;
    record.binding.service_generation = 3;
    record.binding.lifecycle = 3;
    record.binding.available = true;
    record.binding.scheduler_configured = true;
    control.services.emplace(100, record);
    coprocessors.binding.logical_port = 0;
    coprocessors.binding.physical_slot = 0;
    coprocessors.binding.endpoint_id = 1;
    coprocessors.binding.endpoint_generation = 8;
    coprocessors.binding.binding_generation = 5;
    coprocessors.binding.status = coprocessor_binding_status::ready;
    control_plane_driver driver(control, images, contexts, coprocessors);
    auto service = driver.verify_loaded_service(plan);
    service.coprocessor = driver.verify_coprocessor(plan, service);
    assert(service.coprocessor->binding_generation == 5);
  }

  {
    for (const auto &operation :
         {std::string("read_provider"), std::string("read_binding")}) {
      fake_control control;
      fake_images images;
      fake_contexts contexts;
      fake_coprocessors coprocessors;
      auto plan = hybrid_plan();
      plan.service_id = "hybrid-service";
      plan.service_generation = 3;
      plan.coprocessor->binding_generation = 5;
      auto service = hybrid_service(plan);
      service.coprocessor =
          coprocessor_binding_state{0,
                                    1,
                                    8,
                                    5,
                                    coprocessor_binding_status::ready,
                                    service.service_id,
                                    false,
                                    true,
                                    true,
                                    true,
                                    0};
      coprocessors.binding = *service.coprocessor;
      coprocessors.fail_operation = operation;
      control_plane_driver driver(control, images, contexts, coprocessors);
      bool rejected = false;
      try {
        (void)driver.verify_coprocessor(plan, service);
      } catch (const std::runtime_error &) {
        rejected = true;
      }
      assert(rejected);
    }
  }

  {
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    fake_coprocessors coprocessors;
    control_plane_driver driver(control, images, contexts, coprocessors, 2);
    auto plan = hybrid_plan();
    loaded_service_state service;
    service.service_id = "hybrid-service";
    service.artifact_id = plan.artifact_id;
    service.slot_id = plan.slot_id;
    service.physical_slot = plan.physical_slot;
    service.endpoint_id = plan.endpoint_id;
    service.generation = 3;
    service.coprocessor = driver.bind_coprocessor(plan, service);
    coprocessors.quiesce_polls = 100;
    bool timed_out = false;
    try {
      (void)driver.quiesce_coprocessor(service);
    } catch (const registry_error &error) {
      timed_out = error.result() == registry_result::busy;
    }
    assert(timed_out);
  }

  {
    auto plan = admission_planner().plan(fleet(), request()).plan->primary;
    fake_control control;
    fake_images images;
    fake_contexts contexts;
    control_plane_driver driver(control, images, contexts);
    driver.load_image(plan);
    auto service = driver.start_service(plan);
    service = driver.configure_scheduler(service, plan.scheduler);
    qshell::abi::install_route_body route;
    route.capability_id = 7;
    route.context_id = 1;
    route.source_endpoint_id = 10;
    route.decoder_endpoint_id = service.endpoint_id;
    route.correction_endpoint_id = 11;
    route.syndrome_schema_id = 1;
    route.correction_schema_id = 2;
    route.initial_route_version = 1;
    route.queue_limit_records = 1;
    control.corrupt_route_generation = true;
    bool rejected = false;
    try {
      driver.install_route(route, service.generation);
    } catch (const route_authority_error &error) {
      rejected = !error.authority_may_remain();
    }
    assert(rejected);
    assert(!control.route.has_value());
    control.corrupt_route_generation = false;

    const auto quarantined = driver.quarantine_service(service);
    assert(quarantined.health == service_health::quarantined);
    assert(quarantined.generation != service.generation);
  }

  return 0;
}
