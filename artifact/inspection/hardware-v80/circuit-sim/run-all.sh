#!/usr/bin/env bash
# RTL reference responses for every hardware shot: 4 noise points x 50k shots,
# split into 50 shards per point and run 60 at a time.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p shards
for p in 0.001 0.003 0.005 0.01; do
  tail -n +2 ../d9-r8-payloads/p$p/sim-requests.txt | split -d -a 2 -l 1000 - shards/p$p-
done
ls shards/p*-?? | xargs -P 60 -I{} sh -c '{ wc -l < {}; cat {}; } > {}.req && ./obj_dir/Vhelios_circuit_tb +input=$PWD/{}.req +output=$PWD/{}.resp > {}.log 2>&1'
grep -L PASS shards/*.log || true
echo RTL_ALL_DONE
