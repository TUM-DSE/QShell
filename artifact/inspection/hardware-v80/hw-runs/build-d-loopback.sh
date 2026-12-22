#!/usr/bin/env bash
# Program the shortened-fast-path shell, take the V80 claim, and measure
# QShell alone with the shell's loopback partial. Run on amy inside
# `nix develop .#versal` of the coyote-master-toolchain QShell worktree.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
img=$base/amy-deploy/images
shell_pdi=$img/qshell-shell-fast-path-cyt_top.pdi
echo "=== $(date -u +%T) program shell and reserve V80"
sha256sum "$shell_pdi" "$img/loopback-fast-path-vfpga_c0_0.pdi"
FPGA_NIX_HUGEPAGES=768000 deploy-hw --hog=10h -v "$shell_pdi"
fpgahog status | grep -E "v80|Remaining" || true
lspci -nn -s "$FPGA_BDF"
export TAG=d-
LOOPBACK_PDI=$img/loopback-fast-path-vfpga_c0_0.pdi bash "$base/hw-runs/loopback.sh"
echo BUILD_D_LOOPBACK_DONE
