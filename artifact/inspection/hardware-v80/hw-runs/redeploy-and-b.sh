#!/usr/bin/env bash
# Recover the blocked output stream by reprogramming, rebuild the host tool,
# then run experiment B for k = 1, 2, 4 at p = 0.005.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
wt=/home/theo/research/qshell-project/qshell/.worktrees/coyote-master-toolchain
cd "$wt"
nix develop .#versal -c bash "$base/amy-deploy/redeploy.sh" "$base/amy-deploy/images/helios-d9-vfpga_c0_0.pdi" 2>&1 | tail -6
echo "$(nix build .#qshell-host --no-link --print-out-paths)/bin/qshell" > "$base/hw-runs/qshell-bin"
cat "$base/hw-runs/qshell-bin"
bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
