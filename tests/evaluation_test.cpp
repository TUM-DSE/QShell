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
  assert(first.maximum_backlog == 3);

  std::ostringstream encoded;
  write_result_json(first, encoded);
  const auto json = encoded.str();
  assert(json.find("\"scenario\": \"single-service-burst\"") !=
         std::string::npos);
  assert(json.find("\"p99\": 252") != std::string::npos);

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

  auto pipelined = input;
  pipelined.name = "pipelined-service";
  pipelined.fleet.artifacts[0].timing.decoder_latency_ns = 500;
  pipelined.contexts[0].request.deadline_ns = 2000;
  pipelined.contexts[0].syndrome_arrivals_ns = {0, 100};
  const auto pipelined_result = simulator{}.run(pipelined);
  assert(pipelined_result.rounds_completed == 2);
  assert(pipelined_result.latencies_ns ==
         std::vector<std::uint64_t>({552, 552}));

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

  auto baseline = input;
  baseline.policy = deployment_policy::static_full_device;
  bool baseline_rejected = false;
  try {
    (void)simulator{}.run(baseline);
  } catch (const simulation_error &) {
    baseline_rejected = true;
  }
  assert(baseline_rejected);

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
