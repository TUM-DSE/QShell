#!/usr/bin/env bash
# Measure QShell's complete per-record overhead with the shell's one-register
# loopback application in vFPGA 0: a 47-byte request (Helios d9 request size,
# 2 beats each way) and a 228-byte one (Helios d9 response size, 5 beats).
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
q=$(cat "$base/hw-runs/qshell-bin")
cd "$base"
reconfigure-app --device 0 --vfpga 0 "${LOOPBACK_PDI:-$base/amy-deploy/images/loopback-direct-lookup-vfpga_c0_0.pdi}"
for n in ${LOOPBACK_SIZES:-47 228}; do
  out="hw-runs/${TAG:-}loopback-$n.jsonl"
  echo "=== $(date -u +%T) payload $n -> $out"
  sudo -n "$q" replay --setup --spin \
    --payloads "loopback-payloads/req$n.txt" --output "$out" \
    --syndrome-schema 65537 --correction-schema 1 --response-bytes $((48 + n)) \
    --timeout-ms 1000
  sudo -n chown theo:users "$out"
done
echo LOOPBACK_DONE
