#!/usr/bin/env bash
# Usage: run_workloads.sh <out> <fixtures> <qshell-revision>
# Replays the low, nominal and overload workloads through every policy, and
# the routed-context and with/without-fallback sweeps over the overload
# workload, with qshell-evaluate. Writes every scenario and raw result, and
# plot-data/{dynamic,backlog,routing}.json plus results.json. Fails when a
# result breaks round or request accounting.
set -euo pipefail
out=$1 fixtures=$2 revision=$3
mkdir -p "$out/scenarios/dynamic" "$out/results/dynamic" \
  "$out/scenarios/routing" "$out/results/routing" "$out/plot-data"

# evaluate <scenario> <result> <jq object merged into the result>
evaluate() {
  echo "evaluating $(basename "$1" .json)" >&2
  qshell-evaluate "$1" "$2.raw"
  jq "$3" "$2.raw" >"$2"
  rm "$2.raw"
}

for workload in low nominal overload; do
  for policy in static generic qshell qshell-timeshare qshell-fallback; do
    scenario="$out/scenarios/dynamic/$workload-$policy.json"
    result="$out/results/dynamic/$workload-$policy.json"
    jq --arg policy "$policy" '.policy = $policy' "$fixtures/workload-$workload.json" >"$scenario"
    evaluate "$scenario" "$result" ". + {workload: \"$workload\"}"
    jq -e '
      .rounds.offered == (.rounds.completed + .rounds.rejected) and
      (.backlog | length) > 0 and
      (.latency_ns | has("mean") and has("p99") and has("samples"))
    ' "$result" >/dev/null
  done
done

# routing <name> <policy> <contexts> <streams> <result fields>
routing() {
  scenario="$out/scenarios/routing/$1.json"
  jq --arg name "routing-$1" --arg policy "$2" \
    --argjson contexts "$3" --argjson streams "$4" '
      .name = $name |
      .policy = $policy |
      .platform.slots = 10 |
      .service.max_streams = $streams |
      .service.queue_records = 1 |
      .fallback_service.max_streams = $streams |
      .fallback_service.queue_records = 1 |
      .workload.contexts = $contexts |
      .workload.rounds_per_context = 16 |
      .workload.request_spacing_ns = 0 |
      .workload.round_spacing_ns = 800 |
      del(.workload.fallback_trigger_round) |
      del(.workload.primary_failure_round) |
      .workload.fallback_on_predicted_miss = true
    ' "$fixtures/workload-overload.json" >"$scenario"
  evaluate "$scenario" "$out/results/routing/$1.json" ". + $5"
}

for contexts in 1 2 4 8 16 32 64; do
  fields="{contexts: $contexts, slots: 10, experiment:"
  routing "dedicated-$contexts" qshell "$contexts" 1 "$fields \"dedicated\"}"
  routing "fallback-$contexts" qshell-fallback "$contexts" "$contexts" "$fields \"fallback\"}"
  routing "timeshared-$contexts" qshell-timeshare "$contexts" "$contexts" "$fields \"timeshared\"}"
done
for contexts in 8 16 32 48 64; do
  fields="{contexts: $contexts, slots: 10, experiment:"
  routing "without-fallback-$contexts" qshell-timeshare "$contexts" "$contexts" \
    "$fields \"without-fallback\"}"
  routing "with-fallback-$contexts" qshell-fallback "$contexts" "$contexts" \
    "$fields \"with-fallback\"}"
done

# bundle <experiment> <results...>
bundle() {
  experiment=$1
  shift
  jq -s --arg revision "$revision" --arg experiment "$experiment" \
    '{format: 1, qshell_revision: $revision, experiment: $experiment, results: .}' "$@"
}
bundle dynamic-workloads "$out"/results/dynamic/*.json >"$out/plot-data/dynamic.json"
bundle routing-fallback "$out"/results/routing/*.json >"$out/plot-data/routing.json"
jq --arg revision "$revision" '{
  format: 1,
  qshell_revision: $revision,
  experiment: "overload-backlog",
  results: [.results[] | select(.scenario == "workload-overload")]
}' "$out/plot-data/dynamic.json" >"$out/plot-data/backlog.json"

jq -e '
  [.results[] |
    (.rounds.offered == (.rounds.completed + .rounds.rejected)) and
    (.requests.total == (.requests.admitted + .requests.rejected)) and
    ((.requests.rejection_reasons | length) == .requests.rejected) and
    ((.latency_ns.samples | length) == .rounds.completed) and
    (.rounds.deadline_misses == (.rounds.rejected + .rounds.completed_deadline_misses)) and
    (.rounds.completed_deadline_misses ==
      ([.latency_ns.samples[] | select(. >= 1000)] | length)) and
    (if .requests.admitted == 0 then
      .rounds.completed == 0 and .rounds.rejected == .rounds.offered and
      .fallback_activations == 0 and
      (.requests.rejection_reasons | all(. == "deadline_not_met"))
     else .fallback_activations <= .requests.admitted end)
  ] | all
' "$out/plot-data/routing.json" >/dev/null
# Admission control: admitted routes of the fallback sweeps meet every deadline.
jq -e '[.results[] | select(.experiment | endswith("-fallback")) |
  .rounds.completed_deadline_misses == 0] | all' "$out/plot-data/routing.json" >/dev/null

jq -s --arg revision "$revision" \
  '{format: 1, qshell_revision: $revision, dynamic: .[0].results, routing: .[1].results}' \
  "$out/plot-data/dynamic.json" "$out/plot-data/routing.json" >"$out/results.json"
