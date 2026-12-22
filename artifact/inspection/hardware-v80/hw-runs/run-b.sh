#!/usr/bin/env bash
# Experiment B: k routes time-share one Helios d9 behind QShell's bounded
# scheduler; each transfer delivers one syndrome per route at the same round
# boundary. Runs on amy as root. Usage: run-b.sh <p> <k> [<k> ...]
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
q=$(cat "$base/hw-runs/qshell-bin")
cd "$base"
p=$1; shift
for k in "$@"; do
  out="hw-runs/${TAG:-}b-d9-p$p-k$k.jsonl"
  echo "=== $(date -u +%T) p=$p k=$k -> $out"
  sudo -n "$q" replay --setup --spin --routes "$k" --mode bounded \
    --payloads "d9-r8-payloads/p$p/payloads.txt" --output "$out" \
    --syndrome-schema 65537 --correction-schema 65538 --response-bytes 276 \
    --timeout-ms 1000
  sudo -n chown theo:users "$out"
done
echo "=== $(date -u +%T) DONE"
