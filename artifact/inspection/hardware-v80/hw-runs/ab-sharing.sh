#!/usr/bin/env bash
# Same-session A/B of sharing: previous shell (build C images) then the
# shortened-fast-path shell (build D images), each with A at p=0.005 and B.
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
img=$base/amy-deploy/images
run() {
  local tag=$1 shell=$2 app=$3
  echo "=== $(date -u +%T) $tag shell=$shell app=$app"
  SHELL_PDI=$img/$shell bash "$base/amy-deploy/redeploy.sh" "$img/$app" 2>&1 | tail -3
  export TAG=$tag
  bash "$base/hw-runs/run-a.sh" 0.005
  bash "$base/hw-runs/run-b.sh" 0.005 1 2 4
}
run c2- qshell-shell-direct-lookup-cyt_top.pdi helios-d9-stream-vfpga_c0_0.pdi
run d2- qshell-shell-fast-path-cyt_top.pdi helios-d9-fast-path-vfpga_c0_0.pdi
echo AB_SHARING_DONE
