#!/usr/bin/env bash
# Load the streaming Helios app on the shortened-fast-path shell (already
# programmed and claimed by build-d-loopback.sh) and rerun A and B.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
img=$base/amy-deploy/images
sha256sum "$img/helios-d9-fast-path-vfpga_c0_0.pdi"
reconfigure-app --device 0 --vfpga 0 "$img/helios-d9-fast-path-vfpga_c0_0.pdi"
export TAG=d-
bash "$base/hw-runs/run-a.sh" 0.001 0.003 0.005 0.01
bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
echo BUILD_D_HELIOS_DONE
