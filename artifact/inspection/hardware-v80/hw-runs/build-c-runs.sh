#!/usr/bin/env bash
# Load the streaming-adapter Helios app on the already-programmed
# direct-lookup shell and rerun A and B.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
reconfigure-app --device 0 --vfpga 0 "$base/amy-deploy/images/helios-d9-stream-vfpga_c0_0.pdi"
export TAG=c-
bash "$base/hw-runs/run-a.sh" 0.001 0.003 0.005 0.01
bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
echo BUILD_C_RUNS_DONE
