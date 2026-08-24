#include "qshell/host_os.hpp"

#include <algorithm>
#include <cassert>
#include <cstdint>
#include <limits>
#include <string>
#include <vector>

namespace {

using namespace qshell::os;

decoder_contract make_artifact(std::string id = "artifact-primary",
                               std::string decoder = "mwpm",
                               std::string quality = "exact") {
  decoder_contract artifact;
  artifact.artifact_id = std::move(id);
  artifact.source_revision = "0123456789abcdef";
  artifact.shell_compatibility_id = "shell-contract";
  artifact.service_name = "decoder";
  artifact.service_family = "fixture";
  artifact.quality_class = std::move(quality);
  artifact.code_family = "surface";
  artifact.problem_sizes = {3, 5};
  artifact.decoder_class = std::move(decoder);
  artifact.targets = {"u280"};
  artifact.slot_classes = {"small"};
  artifact.resources = {100, 200, 1, 0, 2};
  artifact.syndrome = {0x10001, "syndrome", 4096, true};
  artifact.correction = {0x30001, "correction", 88, true};
  artifact.contexts = {context_kind::single, 1, true};
  artifact.queue = {queue_kind::exclusive, 1, 2, "none", {}};
  artifact.timing = {true, 250000000, 100, 50000000, 0, "worst_case"};
  artifact.lifecycle = {{"identify", "quiesce", "reset", "health"}, true, true};
  artifact.record_abi = 2;
  artifact.control_abi = 1;
  return artifact;
}

slot_state make_slot(std::string id, std::uint32_t endpoint) {
  slot_state slot;
  slot.slot_id = std::move(id);
  slot.physical_slot = static_cast<std::uint16_t>(endpoint - 100);
  slot.fpga_id = "fpga-0";
  slot.slot_class = "small";
  slot.service_endpoint_id = endpoint;
  slot.capacity = {1000, 1000, 10, 10, 10};
  return slot;
}

decoder_request make_request() {
  decoder_request request;
  request.context_id = 0x44;
  request.code_family = "surface";
  request.problem_size = 3;
  request.decoder_class = "mwpm";
  request.quality_classes = {"exact"};
  request.syndrome_schema_id = 0x10001;
  request.correction_schema_id = 0x30001;
  request.maximum_syndrome_payload_bytes = 64;
  request.maximum_correction_payload_bytes = 48;
  request.source_endpoint_id = 10;
  request.correction_endpoint_id = 11;
  request.deadline_ns = 1000;
  request.queue_limit_records = 2;
  return request;
}

fleet_snapshot make_fleet() {
  fleet_snapshot fleet;
  fleet.shell.fpga_id = "fpga-0";
  fleet.shell.target = "u280";
  fleet.shell.compatibility_id = "shell-contract";
  fleet.shell.timing_bounded = true;
  fleet.shell.clock_hz = 250000000;
  fleet.shell.dispatch_cycles = 3;
  fleet.shell.return_cycles = 5;
  fleet.shell.maximum_route_capabilities = 4;
  fleet.shell.maximum_queue_records = 8;
  fleet.shell.maximum_record_beats = 65;
  fleet.endpoints = {
      {10, true, false, true, 20, {0x10001}, {}},
      {11, false, true, true, 10, {}, {0x30001}},
      {12, true, false, true, 30, {0x10001}, {}},
      {13, false, true, true, 15, {}, {0x30001}},
  };
  fleet.artifacts = {make_artifact()};
  fleet.slots = {make_slot("slot-a", 100), make_slot("slot-b", 101)};
  return fleet;
}

loaded_service_state load_primary(fleet_snapshot &fleet, queue_kind kind,
                                  bool with_route) {
  auto &artifact = fleet.artifacts.front();
  if (kind == queue_kind::bounded) {
    artifact.contexts = {context_kind::banked, 3, true};
    artifact.queue = {queue_kind::bounded, 3, 2, "record_round_robin",
                      "qshell-conservative"};
  }

  loaded_service_state service;
  service.service_id = "service-primary";
  service.artifact_id = artifact.artifact_id;
  service.slot_id = "slot-a";
  service.endpoint_id = 100;
  service.generation = 7;
  service.health = service_health::healthy;
  service.scheduler = {kind, kind == queue_kind::bounded ? 3u : 1u, 2, 2, 5};
  if (with_route) {
    service.admitted_routes.push_back({1, 12, 13, 400, 2});
  }
  fleet.slots[0].loaded_service_id = service.service_id;
  fleet.services.push_back(service);
  return service;
}

void expect_failure(const admission_result &result, rejection_reason reason) {
  assert(!result.accepted());
  assert(result.failure.reason == reason);
  assert(std::string(to_string(reason)) != "unknown");
}

std::vector<std::string> replay_admission_trace() {
  admission_planner planner;
  auto fleet = make_fleet();
  std::vector<std::string> trace;
  const auto record = [&](const admission_result &result,
                          std::uint64_t deadline_ns) {
    assert(result.accepted());
    assert(result.plan->primary.timing.total_ns < deadline_ns);
    trace.push_back(
        std::to_string(static_cast<int>(result.plan->primary.kind)) + ":" +
        result.plan->primary.slot_id + ":" +
        std::to_string(result.plan->primary.timing.queue_ns));
    if (result.plan->fallback.has_value()) {
      assert(result.plan->fallback->timing.total_ns < deadline_ns);
      trace.push_back("fallback:" + result.plan->fallback->slot_id);
    }
  };

  auto request = make_request();
  record(planner.plan(fleet, request), request.deadline_ns);

  load_primary(fleet, queue_kind::bounded, false);
  record(planner.plan(fleet, request), request.deadline_ns);

  fleet.services[0].admitted_routes.push_back({1, 10, 11, 1000, 2});
  request.context_id = 0x43;
  request.allow_time_sharing = true;
  request.deadline_ns = 300;
  const auto shared = planner.plan(fleet, request);
  assert(shared.accepted());
  assert(shared.plan->primary.kind == candidate_kind::loaded_shared);
  assert(shared.plan->primary.timing.queue_ns == 68);
  record(shared, request.deadline_ns);

  fleet.services[0].health = service_health::faulted;
  request.context_id = 0x44;
  request.deadline_ns = 1000;
  const auto recovered = planner.plan(fleet, request);
  assert(recovered.accepted());
  assert(recovered.plan->primary.kind == candidate_kind::cached_placement);
  assert(recovered.plan->primary.slot_id == "slot-b");
  record(recovered, request.deadline_ns);

  fleet = make_fleet();
  fleet.artifacts.push_back(
      make_artifact("artifact-fallback", "union-find", "bounded"));
  request = make_request();
  request.fallback.required = true;
  request.fallback.decoder_classes = {"union-find"};
  request.fallback.quality_classes = {"bounded"};
  record(planner.plan(fleet, request), request.deadline_ns);
  return trace;
}

} // namespace

int main() {
  admission_planner planner;

  {
    auto fleet = make_fleet();
    const auto result = planner.plan(fleet, make_request());
    assert(result.accepted());
    assert(result.plan->primary.kind == candidate_kind::cached_placement);
    assert(result.plan->primary.slot_id == "slot-a");
    assert(result.plan->primary.endpoint_id == 100);
    assert(result.plan->primary.timing.peer_ns == 20);
    assert(result.plan->primary.timing.dispatch_ns == 12);
    assert(result.plan->primary.timing.queue_ns == 0);
    assert(result.plan->primary.timing.decoder_ns == 100);
    assert(result.plan->primary.timing.return_ns == 30);
    assert(result.plan->primary.timing.total_ns == 162);
    assert(result.plan->primary.timing.slack_ns == 838);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::exclusive, false);
    const auto result = planner.plan(fleet, make_request());
    assert(result.accepted());
    assert(result.plan->primary.kind == candidate_kind::loaded_dedicated);
    assert(result.plan->primary.service_id == "service-primary");
    assert(result.plan->primary.service_generation == 7);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::bounded, true);
    auto request = make_request();
    request.allow_time_sharing = true;
    request.deadline_ns = 300;
    const auto result = planner.plan(fleet, request);
    assert(result.accepted());
    assert(result.plan->primary.kind == candidate_kind::loaded_shared);
    // (2 streams * 2 records - 1) * max(2 beats, 5 cycles) + 2 = 17.
    assert(result.plan->primary.timing.queue_ns == 68);
    assert(result.plan->primary.timing.total_ns == 230);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::bounded, true);
    fleet.services[0].admitted_routes[0].deadline_ns = 220;
    auto request = make_request();
    request.allow_time_sharing = true;
    request.deadline_ns = 300;
    const auto result = planner.plan(fleet, request);
    assert(result.accepted());
    // Sharing would violate the old route's deadline, so place a new service.
    assert(result.plan->primary.kind == candidate_kind::cached_placement);
    assert(result.plan->primary.slot_id == "slot-b");
    assert(result.plan->primary.timing.queue_ns == 28);
  }

  {
    auto fleet = make_fleet();
    auto request = make_request();
    request.deadline_ns = 162;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::deadline_not_met);
  }

  {
    auto fleet = make_fleet();
    fleet.artifacts.push_back(
        make_artifact("artifact-fallback", "union-find", "bounded"));
    auto request = make_request();
    request.fallback.required = true;
    request.fallback.decoder_classes = {"union-find"};
    request.fallback.quality_classes = {"bounded"};
    const auto result = planner.plan(fleet, request);
    assert(result.accepted());
    assert(result.plan->primary.slot_id != result.plan->fallback->slot_id);
    assert(result.plan->primary.endpoint_id !=
           result.plan->fallback->endpoint_id);
    assert(result.plan->fallback->artifact_id == "artifact-fallback");
  }

  {
    auto fleet = make_fleet();
    fleet.slots.resize(1);
    auto request = make_request();
    request.fallback.required = true;
    request.fallback.decoder_classes = {"union-find"};
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::decoder_class_mismatch);
  }

  {
    auto fleet = make_fleet();
    std::reverse(fleet.slots.begin(), fleet.slots.end());
    const auto result = planner.plan(fleet, make_request());
    assert(result.accepted());
    assert(result.plan->primary.slot_id == "slot-a");
  }

  {
    auto fleet = make_fleet();
    fleet.slots[0].capacity.luts = 99;
    fleet.slots.resize(1);
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::resource_capacity_exceeded);
  }

  {
    auto fleet = make_fleet();
    fleet.artifacts[0].auxiliary = {auxiliary_kind::hard_cpu, true, "cpu-0",
                                    "fixture-runtime", "exclusive"};
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::auxiliary_unavailable);
    fleet.slots[0].auxiliary_resources = {"cpu-0"};
    const auto result = planner.plan(fleet, make_request());
    assert(result.accepted());
    assert(result.plan->primary.slot_id == "slot-a");
  }

  {
    auto fleet = make_fleet();
    auto request = make_request();
    request.correction_schema_id = 0xdead;
    fleet.endpoints[1].correction_schema_ids.push_back(0xdead);
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::correction_schema_mismatch);
  }

  {
    auto fleet = make_fleet();
    fleet.endpoints[0].transport = "peer";
    fleet.endpoints[0].backend = "aurora_qsfp1";
    fleet.endpoints[0].operational = false;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::endpoint_unavailable);
    fleet.endpoints[0].operational = true;
    fleet.endpoints[0].transport_generation = 0;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::endpoint_unavailable);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::bounded, true);
    fleet.slots.resize(1);
    fleet.endpoints[2].transport_generation = 2;
    auto request = make_request();
    request.allow_time_sharing = true;
    assert(!planner.plan(fleet, request).accepted());
  }

  {
    auto fleet = make_fleet();
    fleet.endpoints[0].timing_bounded = false;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::endpoint_timing_unbounded);
  }

  {
    auto fleet = make_fleet();
    fleet.endpoints[0].transport_bound_ns =
        std::numeric_limits<std::uint64_t>::max();
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::timing_overflow);
  }

  {
    auto fleet = make_fleet();
    fleet.services.clear();
    for (std::uint32_t index = 0; index < 4; ++index) {
      loaded_service_state service;
      service.service_id = "occupied-" + std::to_string(index);
      service.admitted_routes.push_back({index + 1, 10, 11, 1000, 1});
      fleet.services.push_back(service);
    }
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::stream_capacity_exceeded);
  }

  {
    auto fleet = make_fleet();
    auto request = make_request();
    request.source_endpoint_id = 99;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::source_endpoint_not_found);
    request = make_request();
    request.correction_endpoint_id = 99;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::correction_endpoint_not_found);
    request = make_request();
    fleet.endpoints[0].may_source_syndromes = false;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::endpoint_unauthorized);
    fleet.endpoints[0].may_source_syndromes = true;
    fleet.endpoints[0].syndrome_schema_ids.clear();
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::endpoint_schema_mismatch);
  }

  {
    auto fleet = make_fleet();
    fleet.artifacts[0].shell_compatibility_id = "other-shell";
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::shell_incompatible);
    fleet = make_fleet();
    fleet.artifacts[0].targets = {"v80"};
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::target_incompatible);
    fleet = make_fleet();
    fleet.artifacts[0].slot_classes = {"large"};
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::slot_class_incompatible);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::exclusive, false);
    fleet.slots.resize(1);
    fleet.services[0].health = service_health::quarantined;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::service_unhealthy);
    fleet.services[0].health = service_health::healthy;
    fleet.services[0].generation = 0;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::service_generation_invalid);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::bounded, true);
    fleet.slots.resize(1);
    auto request = make_request();
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::time_sharing_disallowed);
    request.allow_time_sharing = true;
    request.queue_limit_records = 3;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::queue_capacity_exceeded);
    request.queue_limit_records = 2;
    fleet.artifacts[0].contexts.maximum_contexts = 1;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::context_capacity_exceeded);
    fleet.artifacts[0].contexts.maximum_contexts = 3;
    fleet.services[0].scheduler.maximum_streams = 1;
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::stream_capacity_exceeded);
  }

  {
    auto fleet = make_fleet();
    load_primary(fleet, queue_kind::exclusive, false);
    fleet.slots.resize(1);
    fleet.services[0].scheduler.service_interval_cycles = 0;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::queue_model_invalid);
    fleet = make_fleet();
    fleet.shell.timing_bounded = false;
    expect_failure(planner.plan(fleet, make_request()),
                   rejection_reason::timing_bound_missing);
  }

  {
    auto fleet = make_fleet();
    fleet.artifacts.push_back(
        make_artifact("artifact-fallback", "union-find", "bounded"));
    fleet.artifacts[0].auxiliary = {auxiliary_kind::hard_cpu, true, "cpu-0",
                                    "fixture-runtime", "exclusive"};
    fleet.artifacts[1].auxiliary = {auxiliary_kind::hard_cpu, true, "cpu-0",
                                    "fixture-runtime", "exclusive"};
    fleet.slots[0].auxiliary_resources = {"cpu-0"};
    fleet.slots[1].auxiliary_resources = {"cpu-0"};
    auto request = make_request();
    request.fallback.required = true;
    request.fallback.decoder_classes = {"union-find"};
    request.fallback.quality_classes = {"bounded"};
    expect_failure(planner.plan(fleet, request),
                   rejection_reason::auxiliary_unavailable);
  }

  const auto first_replay = replay_admission_trace();
  const auto second_replay = replay_admission_trace();
  assert(first_replay == second_replay);
  assert(first_replay.size() == 6);

  return 0;
}
