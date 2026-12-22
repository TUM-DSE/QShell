#!/usr/bin/env bash
# Helios d13 behind the shortened-fast-path shell: load the d13 app partial
# and replay each SI1000 point one shot at a time.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
q=$(cat "$base/hw-runs/qshell-bin")
cd "$base"
sha256sum amy-deploy/images/helios-d13-fast-path-vfpga_c0_0.pdi
reconfigure-app --device 0 --vfpga 0 amy-deploy/images/helios-d13-fast-path-vfpga_c0_0.pdi
for p in 0.001 0.003 0.005 0.01; do
  out="hw-runs/d13-a-p$p-k1.jsonl"
  echo "=== $(date -u +%T) p=$p -> $out"
  sudo -n "$q" replay --setup --spin \
    --payloads "d13-r12-payloads/p$p/payloads.txt" --output "$out" \
    --syndrome-schema 65537 --correction-schema 65538 --response-bytes 779 \
    --timeout-ms 1000
  sudo -n chown theo:users "$out"
done
echo D13_RUNS_DONE
