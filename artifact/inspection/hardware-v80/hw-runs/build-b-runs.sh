#!/usr/bin/env bash
# Reprogram the shell with the direct-ownership-lookup build, load the matching
# wide Helios app, and rerun A and B.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
SHELL_PDI="$base/amy-deploy/images/qshell-shell-direct-lookup-cyt_top.pdi" \
  bash "$base/amy-deploy/redeploy.sh" "$base/amy-deploy/images/helios-d9-wide-direct-lookup-vfpga_c0_0.pdi"
export TAG=b-wide-
bash "$base/hw-runs/run-a.sh" 0.001 0.003 0.005 0.01
bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
echo BUILD_B_RUNS_DONE
