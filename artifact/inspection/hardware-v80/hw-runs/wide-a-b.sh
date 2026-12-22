#!/usr/bin/env bash
# Load the wide-interface Helios d9 app into vFPGA 0 and rerun A and B.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
reconfigure-app --device 0 --vfpga 0 "$base/amy-deploy/images/helios-d9-wide-vfpga_c0_0.pdi"
export TAG=wide-
bash "$base/hw-runs/run-a.sh" 0.001 0.003 0.005 0.01
bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
echo WIDE_AB_DONE
