#include "qshell/evaluation.hpp"

#include <cassert>
#include <sstream>
#include <string>
#include <vector>

#ifndef QSHELL_SOURCE_DIR
#error "QSHELL_SOURCE_DIR must be defined"
#endif

int main() {
  using namespace qshell::evaluation;

  const std::string fixture =
      std::string(QSHELL_SOURCE_DIR) + "/tests/fixtures/evaluation/basic.json";
  const auto input = load_scenario(fixture);
  assert(input.format == 1);
  assert(input.name == "single-service-burst");
  assert(input.policy == deployment_policy::qshell);

  const auto first = simulator{}.run(input);
  const auto second = simulator{}.run(input);
  assert(first.requests == 1);
  assert(first.requests_admitted == 1);
  assert(first.requests_rejected == 0);
  assert(first.rounds_offered == 3);
  assert(first.rounds_completed == 3);
  assert(first.rounds_rejected == 0);
  assert(first.latencies_ns == second.latencies_ns);
  assert(first.latencies_ns.size() == 3);
  assert(first.latencies_ns[0] == 152);
  assert(first.latencies_ns[1] == 202);
  assert(first.latencies_ns[2] == 252);
  assert(first.mean_latency_ns == 202);
  assert(first.p99_latency_ns == 252);
  assert(first.deadline_misses == 2);
  assert(first.maximum_backlog == 1);
  assert(!first.backlog.empty());
  assert(first.backlog.back().queued_rounds == 0);
  assert(first.completed_deadline_misses == 2);

  std::ostringstream encoded;
  write_result_json(first, encoded);
  const auto json = encoded.str();
  assert(json.find("\"scenario\": \"single-service-burst\"") !=
         std::string::npos);
  assert(json.find("\"p99\": 252") != std::string::npos);
  assert(json.find("\"completed_deadline_misses\": 2") != std::string::npos);
  assert(json.find("\"queued_rounds\": 1") != std::string::npos);

  auto shared = input;
  shared.name = "shared-service";
  shared.policy = deployment_policy::qshell_time_share;
  shared.fleet.artifacts[0].contexts.maximum_contexts = 2;
  shared.fleet.artifacts[0].queue.kind = qshell::os::queue_kind::bounded;
  shared.fleet.artifacts[0].queue.maximum_streams = 2;
  shared.fleet.artifacts[0].queue.arbitration = "record_round_robin";
  shared.fleet.artifacts[0].queue.bound_formula = "qshell-conservative";
  shared.fleet.shell.maximum_route_capabilities = 2;
  shared.fleet.shell.maximum_queue_records = 8;
  shared.fleet.slots.resize(1);
  auto second_context = shared.contexts.front();
  second_context.request.context_id = 2;
  second_context.request.deadline_ns = 2000;
  second_context.request.allow_time_sharing = true;
  second_context.syndrome_arrivals_ns = {0, 200};
  shared.contexts.front().request.deadline_ns = 2000;
  shared.contexts.front().request.allow_time_sharing = true;
  shared.contexts.front().syndrome_arrivals_ns = {0, 200};
  shared.contexts.push_back(second_context);

  const auto shared_result = simulator{}.run(shared);
  assert(shared_result.requests_admitted == 2);
  assert(shared_result.requests_rejected == 0);
  assert(shared_result.rounds_completed == 4);
  assert(shared_result.rounds_rejected == 0);

  const auto fallback_fixture = std::string(QSHELL_SOURCE_DIR) +
                                "/tests/fixtures/evaluation/fallback.json";
  const auto fallback = load_scenario(fallback_fixture);
  assert(fallback.contexts[0].fallback_trigger_rounds ==
         std::vector<std::uint32_t>({1}));
  const auto fallback_result = simulator{}.run(fallback);
  assert(fallback_result.requests_admitted == 1);
  assert(fallback_result.rounds_completed == 3);
  assert(fallback_result.fallback_activations == 1);
  assert(fallback_result.latencies_ns ==
         std::vector<std::uint64_t>({152, 102, 102}));
  assert(fallback_result.deadline_misses == 0);

  auto protected_failure = fallback;
  protected_failure.contexts[0].primary_failure_rounds = {1};
  const auto protected_failure_result = simulator{}.run(protected_failure);
  assert(protected_failure_result.rounds_completed == 3);
  assert(protected_failure_result.deadline_misses == 0);
  assert(protected_failure_result.fallback_activations == 1);

  auto unprotected_failure = protected_failure;
  unprotected_failure.policy = deployment_policy::qshell_time_share;
  const auto unprotected_failure_result = simulator{}.run(unprotected_failure);
  assert(unprotected_failure_result.rounds_completed == 1);
  assert(unprotected_failure_result.rounds_rejected == 2);
  assert(unprotected_failure_result.deadline_misses == 2);
  assert(unprotected_failure_result.fallback_activations == 0);

  const auto paper_fixture = std::string(QSHELL_SOURCE_DIR) +
                             "/tests/fixtures/evaluation/paper-overload.json";
  const auto paper = load_scenario(paper_fixture);
  assert(paper.fleet.artifacts[0].service_name == "helios-d9");
  assert(paper.fleet.artifacts[0].code_family == "surface");
  assert(paper.fleet.artifacts[0].problem_sizes ==
         std::vector<std::uint32_t>({9}));
  assert(paper.fleet.artifacts[0].decoder_class == "union-find");
  assert(paper.fleet.artifacts[0].quality_class == "bounded");
  assert(paper.fleet.artifacts[0].timing.decoder_latency_ns == 160);
  assert(paper.fleet.artifacts[0].timing.service_rate_records_per_second ==
         6250000);
  assert(paper.contexts[0].request.problem_size == 9);
  assert(paper.fleet.artifacts[1].service_name == "helios-d9-spare");
  assert(paper.fleet.artifacts[1].code_family ==
         paper.fleet.artifacts[0].code_family);
  assert(paper.fleet.artifacts[1].problem_sizes ==
         paper.fleet.artifacts[0].problem_sizes);
  assert(paper.fleet.artifacts[1].decoder_class ==
         paper.fleet.artifacts[0].decoder_class);
  assert(paper.fleet.artifacts[1].quality_class ==
         paper.fleet.artifacts[0].quality_class);
  assert(paper.fleet.artifacts[1].timing.decoder_latency_ns == 160);
  assert(paper.fleet.artifacts[1].timing.service_rate_records_per_second ==
         6250000);
  assert(paper.contexts[0].fallback_on_predicted_miss);
  assert(paper.contexts[0].fallback_trigger_rounds.empty());

  auto predicted_fallback = fallback;
  predicted_fallback.contexts[0].fallback_trigger_rounds.clear();
  predicted_fallback.contexts[0].fallback_on_predicted_miss = true;
  predicted_fallback.contexts[0].syndrome_arrivals_ns = {0, 10, 20};
  const auto predicted_fallback_result = simulator{}.run(predicted_fallback);
  assert(predicted_fallback_result.rounds_completed == 3);
  assert(predicted_fallback_result.rounds_rejected == 0);
  assert(predicted_fallback_result.fallback_activations == 1);
  assert(predicted_fallback_result.deadline_misses == 0);

  auto overlapping_fallback = fallback;
  overlapping_fallback.contexts[0].syndrome_arrivals_ns = {0, 10};
  const auto overlapping_result = simulator{}.run(overlapping_fallback);
  assert(overlapping_result.rounds_completed == 2);
  assert(overlapping_result.latencies_ns ==
         std::vector<std::uint64_t>({102, 152}));

  auto queued_fallback = fallback;
  queued_fallback.contexts[0].syndrome_arrivals_ns = {0, 10, 20};
  queued_fallback.contexts[0].fallback_trigger_rounds = {2};
  const auto queued_fallback_result = simulator{}.run(queued_fallback);
  assert(queued_fallback_result.rounds_completed == 3);
  assert(queued_fallback_result.rounds_rejected == 0);
  assert(queued_fallback_result.latencies_ns ==
         std::vector<std::uint64_t>({152, 182, 242}));

  auto pipelined = input;
  pipelined.name = "pipelined-service";
  pipelined.fleet.artifacts[0].timing.decoder_latency_ns = 500;
  pipelined.contexts[0].request.deadline_ns = 2000;
  pipelined.contexts[0].syndrome_arrivals_ns = {0, 100};
  const auto pipelined_result = simulator{}.run(pipelined);
  assert(pipelined_result.rounds_completed == 2);
  assert(pipelined_result.latencies_ns ==
         std::vector<std::uint64_t>({552, 552}));

  auto sequential = input;
  sequential.name = "sequential-route-reuse";
  auto later_context = sequential.contexts.front();
  later_context.request.context_id = 2;
  later_context.request_time_ns = 1000;
  later_context.syndrome_arrivals_ns = {1000, 1050, 1100};
  sequential.contexts.push_back(later_context);
  const auto sequential_result = simulator{}.run(sequential);
  assert(sequential_result.requests_admitted == 2);
  assert(sequential_result.requests_rejected == 0);
  assert(sequential_result.rounds_completed == 6);

  auto blocked = input;
  blocked.name = "admission-rejection";
  auto blocked_context = blocked.contexts.front();
  blocked_context.request.context_id = 2;
  blocked_context.syndrome_arrivals_ns = {0, 50, 100};
  blocked.contexts.push_back(blocked_context);
  const auto blocked_result = simulator{}.run(blocked);
  assert(blocked_result.requests_admitted == 1);
  assert(blocked_result.requests_rejected == 1);
  assert(blocked_result.rounds_offered == 6);
  assert(blocked_result.rounds_completed + blocked_result.rounds_rejected ==
         blocked_result.rounds_offered);
  assert(blocked_result.request_rejections.size() == 1);

  auto static_baseline = input;
  static_baseline.policy = deployment_policy::static_full_device;
  const auto static_result = simulator{}.run(static_baseline);
  assert(static_result.requests_admitted == 1);
  assert(static_result.rounds_completed == 3);
  assert(static_result.latencies_ns ==
         std::vector<std::uint64_t>({120, 170, 220}));
  assert(static_result.deadline_misses == 1);

  auto generic_baseline = blocked;
  generic_baseline.policy = deployment_policy::generic_first_fit;
  const auto generic_result = simulator{}.run(generic_baseline);
  assert(generic_result.requests_admitted == 1);
  assert(generic_result.requests_rejected == 1);
  assert(generic_result.rounds_completed == 3);
  assert(generic_result.rounds_rejected == 3);
  assert(generic_result.latencies_ns ==
         std::vector<std::uint64_t>({120, 170, 220}));
  assert(generic_result.deadline_misses == 4);
  assert(generic_result.maximum_backlog == 1);
  assert(generic_result.rounds_completed + generic_result.rounds_rejected ==
         generic_result.rounds_offered);

  auto generic_first_fit = input;
  generic_first_fit.policy = deployment_policy::generic_first_fit;
  auto oversized = generic_first_fit.fleet.artifacts.front();
  oversized.artifact_id = "oversized";
  oversized.resources.luts = 2;
  generic_first_fit.fleet.artifacts.insert(
      generic_first_fit.fleet.artifacts.begin(), oversized);
  auto second_slot = generic_first_fit.fleet.slots.front();
  second_slot.slot_id = "slot-1";
  second_slot.physical_slot = 1;
  second_slot.service_endpoint_id = 101;
  generic_first_fit.fleet.slots.front().capacity.luts = 0;
  generic_first_fit.fleet.slots.push_back(second_slot);
  const auto first_fit_result = simulator{}.run(generic_first_fit);
  assert(first_fit_result.requests_admitted == 1);
  assert(first_fit_result.rounds_completed == 3);

  auto saturated = input;
  saturated.policy = deployment_policy::static_full_device;
  saturated.static_queue_records = 6;
  saturated.contexts[0].syndrome_arrivals_ns = {0, 0, 0, 0, 0, 0};
  const auto saturated_result = simulator{}.run(saturated);
  assert(saturated_result.rounds_completed == 6);
  assert(saturated_result.rounds_rejected == 0);
  assert(saturated_result.maximum_backlog == 5);

  auto explicit_trace = input;
  explicit_trace.trace_id = "sha256:explicit-test";
  explicit_trace.contexts[0].patch_id = "patch-0000";
  explicit_trace.contexts[0].request.deadline_ns = 1000;
  explicit_trace.contexts[0].explicit_events = {
      {"event-0000", "shard-0000/shot-000000", 0, 0, 1000},
      {"event-0001", "shard-0000/shot-000001", 1, 50, 1050},
      {"event-0002", "shard-0000/shot-000002", 2, 100, 1100},
  };
  const auto explicit_result = simulator{}.run(explicit_trace);
  assert(explicit_result.trace_id == explicit_trace.trace_id);
  assert(explicit_result.events.size() == 3);
  assert(explicit_result.events[0].event_id == "event-0000");
  assert(explicit_result.events[0].sample_id == "shard-0000/shot-000000");
  assert(explicit_result.events[0].patch_id == "patch-0000");
  assert(explicit_result.events[0].context_id == 1);
  assert(explicit_result.events[0].round_id == 0);
  assert(explicit_result.events[0].arrival_ns == 0);
  assert(explicit_result.events[0].deadline_ns == 1000);
  assert(explicit_result.events[0].status == "completed");
  assert(explicit_result.events[0].completion_ns == 152);
  assert(explicit_result.events[0].latency_ns == 152);
  assert(!explicit_result.events[0].deadline_missed);

  auto exact_deadline = explicit_trace;
  exact_deadline.policy = deployment_policy::static_full_device;
  exact_deadline.fleet.artifacts[0].timing.decoder_latency_ns = 980;
  exact_deadline.contexts[0].syndrome_arrivals_ns = {0};
  exact_deadline.contexts[0].explicit_events.resize(1);
  const auto exact_deadline_result = simulator{}.run(exact_deadline);
  assert(exact_deadline_result.rounds_completed == 1);
  assert(exact_deadline_result.completed_deadline_misses == 1);
  assert(exact_deadline_result.events[0].completion_ns == 1000);
  assert(exact_deadline_result.events[0].deadline_missed);

  std::ostringstream explicit_encoded;
  write_result_json(explicit_result, explicit_encoded);
  assert(explicit_encoded.str().find("\"event_id\": \"event-0000\"") !=
         std::string::npos);
  assert(explicit_encoded.str().find(
             "\"sample_id\": \"shard-0000/shot-000000\"") != std::string::npos);

  auto malformed = input;
  malformed.contexts[0].syndrome_arrivals_ns = {10, 5};
  bool rejected = false;
  try {
    (void)simulator{}.run(malformed);
  } catch (const simulation_error &) {
    rejected = true;
  }
  assert(rejected);

  return 0;
}
