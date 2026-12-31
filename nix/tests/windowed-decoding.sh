# Usage: windowed-decoding.sh <simulator> <simulator-without-forwarding> <windowed_decoding.py> <out>
# Directed residual-forwarding tests of both shell builds, then a short memory
# experiment through the RTL: every shot matches the software shell model, and
# forwarding beats windows without it.
set -euo pipefail
with=$1 without=$2 experiment=$3 out=$4
export HOME="$TMPDIR" NUMBA_CACHE_DIR="$TMPDIR/numba"
"$with" | tee directed.log
grep -q 'QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=1' directed.log
"$without" | tee directed0.log
grep -q 'QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=0' directed0.log
python3 -I "$experiment" --distance 3 --rounds 12 --p 0.004 --shots 400 --seed 7 \
  --simulator "$with" --output report.json
jq -e '[.rtl[] | .software_mismatches] | all(. == 0)' report.json
jq -e '(.results | map({(.mode): .failures}) | add) as $f | $f.forward < $f.noforward' report.json
install -Dm644 report.json "$out/report.json"
