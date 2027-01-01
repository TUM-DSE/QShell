# Usage: fixture-image.sh <out> <wns> <timing-summary template>
# A two-region image with stand-in bitstreams and a timing summary whose
# 333 MHz setup WNS is <wns>.
set -euo pipefail
out=$1 wns=$2 template=$3
mkdir -p "$out/bitstreams/config_0" "$out/reports"
echo full-image >"$out/bitstreams/cyt_top.pdi"
for region in 0 1; do
  echo "partial $region" >"$out/bitstreams/config_0/vfpga_c0_$region.pdi"
done
sed "s/@WNS@/$wns/" "$template" >"$out/reports/shell_timing_summary.rpt"
