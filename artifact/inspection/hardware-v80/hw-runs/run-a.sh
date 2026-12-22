#!/usr/bin/env bash
# Experiment A: per-shot routed latency of Helios d9 behind QShell on the V80,
# one shot at a time, for each SI1000 point. Runs on amy as root (control path).
# Usage: run-a.sh <p> [<p> ...]
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
q=$(cat "$base/hw-runs/qshell-bin")
cd "$base"
for p in "$@"; do
  out="hw-runs/${TAG:-}a-d9-p$p-k1.jsonl"
  echo "=== $(date -u +%T) p=$p -> $out"
  sudo -n "$q" replay --setup --spin \
    --payloads "d9-r8-payloads/p$p/payloads.txt" --output "$out" \
    --syndrome-schema 65537 --correction-schema 65538 --response-bytes 276 \
    --timeout-ms 1000
  sudo -n chown theo:users "$out"
done
echo "=== $(date -u +%T) DONE"
