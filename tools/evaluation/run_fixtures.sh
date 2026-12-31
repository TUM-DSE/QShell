#!/usr/bin/env bash
# Usage: run_fixtures.sh <out> <fixtures> <qshell-revision>
# Runs the comparison fixture under every policy and the fallback fixture
# through qshell-evaluate; fails when a result breaks round accounting or the
# fallback fixture, whose bounds exceed its deadline, is admitted.
set -euo pipefail
out=$1 fixtures=$2 revision=$3
mkdir -p "$out/scenarios" "$out/results"
for policy in static generic qshell qshell-timeshare; do
  jq --arg policy "$policy" '.policy = $policy' "$fixtures/comparison.json" \
    >"$out/scenarios/$policy.json"
  qshell-evaluate "$out/scenarios/$policy.json" "$out/results/$policy.json"
done
cp "$fixtures/fallback.json" "$out/scenarios/qshell-fallback.json"
qshell-evaluate "$out/scenarios/qshell-fallback.json" "$out/results/qshell-fallback.json"

for result in "$out"/results/*.json; do
  jq -e '.rounds.offered == (.rounds.completed + .rounds.rejected)' "$result" >/dev/null
done
# Primary/fallback bounds 460/410 ns exceed the 200 ns deadline: nothing is admitted.
jq -e '
  .requests.admitted == 0 and .requests.rejected == .requests.total and
  .requests.rejection_reasons == ["deadline_not_met"] and
  .rounds.completed == 0 and .rounds.rejected == .rounds.offered and
  .rounds.deadline_misses == .rounds.rejected and
  .rounds.completed_deadline_misses == 0 and
  .fallback_activations == 0 and (.latency_ns.samples | length) == 0
' "$out/results/qshell-fallback.json" >/dev/null
jq -s --arg revision "$revision" '{format: 1, qshell_revision: $revision, results: .}' \
  "$out"/results/*.json >"$out/results.json"
