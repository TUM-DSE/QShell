#!/usr/bin/env bash
# Reprogram the fast-path shell, take the V80 claim, load Helios d13 and
# replay all four SI1000 points. Run on amy inside `nix develop .#versal`.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
img=$base/amy-deploy/images
shell_pdi=$img/qshell-shell-fast-path-cyt_top.pdi
echo "=== $(date -u +%T) program shell and reserve V80"
sha256sum "$shell_pdi"
FPGA_NIX_HUGEPAGES=768000 deploy-hw --hog=10h -v "$shell_pdi"
fpgahog status | grep -E "v80|Remaining" || true
lspci -nn -s "$FPGA_BDF"
bash "$base/hw-runs/run-d13.sh"
echo DEPLOY_D13_DONE
