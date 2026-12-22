# VERBATIM EXCERPT (parked, not runnable on its own) of the multi-slot session.sh
# sha256 203e5061439729647585d83d664c843aabb38046808d0849d6477a578621a215, the exact script run as rose-s3-full-2/run-20261222T224503Z.
# The full file, including the generic lifecycle these steps rely on, is in the
# coyote-nix draft PR under hardware-session/session.sh. Line numbers refer to it.

# ---- lines 188-209: reconfigure() and mixed()
reconfigure() { # $1 region, $2 app
  local pdi sum
  pdi=$(pj "[c for c in p['catalogue'] if c['region']==$1 and c['app']=='$2'][0]['pdi']")
  sum=$(pj "[c for c in p['catalogue'] if c['region']==$1 and c['app']=='$2'][0]['sha256']")
  echo "$sum  $pdi" | sha256sum -c --quiet - || { result RECONFIGURE "REFUSED: hash mismatch $pdi"; return 1; }
  root timeout 120 "$RECONF" --device 0 --vfpga "$1" "$pdi" || { result RECONFIGURE "FAIL region $1 $2"; return 1; }
  health "reconfigure-$1-$2"
  CURRENT[$1]=$2
}

mixed() { # $1 manifest (relative to $S), $2 output label, extra args...
  local m=$S/$1 o=$RUN/$2.jsonl
  root timeout 120 "$QSHELL" mixed-replay --manifest "$m" --packed-return --output "$o" "${@:3}" \
    || { result "$2" "FAIL (qshell exit; data mismatch or timeout)"; health "$2"; return 1; }
  health "$2"
  [ $DRY = 1 ] && return 0
  "$PY" -I "$HERE/check_results.py" mixed "$o" "$m" | tee "$RUN/$2.check.json"
  "$PY" -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["byte_exact"] else 1)' "$RUN/$2.check.json" \
    || { result "$2" "FAIL byte-exact (possibly timing-related: 250 MHz violations allowed by the gate)"; return 1; }
  result "$2" "PASS byte-exact $(pj_file "$RUN/$2.check.json" 'p["records"]') records"
}


# ---- lines 288-294: driver insert + qshell control-status (QShell control check)
step driver
gate "$SHELL_PKG" shell-before-insert || { [ $DRY = 1 ] && echo "DRY: real session stops here (gate rejected); continuing to print commands"; [ $DRY = 1 ]; }
insert_driver multislot
root timeout 30 "$QSHELL" control-status > "$RUN/control-status.txt" || { result CONTROL_STATUS FAIL; exit 1; }
health control-status; result CONTROL_STATUS PASS
root "$HUGE" 1024


# ---- lines 295-375: placement matrix, reduced exit, live RP1 swap, d9 latency, optional d13
# ---------------------------------------------------------------- placement matrix
declare -a CURRENT=(none none none)
step placement-matrix
nsteps=$(pj 'len(p["placement_steps"])')
for i in $(seq 0 $((nsteps - 1))); do
  name=$(pj "p['placement_steps'][$i]['name']")
  step "$name"
  for r in 0 1 2; do
    app=$(pj "p['placement_steps'][$i]['config'][$r]")
    [ "${CURRENT[$r]}" = "$app" ] || reconfigure "$r" "$app"
  done
  mixed "$(pj "p['placement_steps'][$i]['manifest']")" "$name" --setup
done
result PLACEMENT "PASS $(pj 'sorted({(c["app"], c["region"]) for c in p["catalogue"] if c["app"] != "d13"})')"

# A reduced plan (prepare.py --only-config) has no swap: it ends after the
# concurrent configuration, without swap, latency, d13 or baseline.
REDUCED=$(pj 'p["swap"] is None')
if [ "$REDUCED" = true ]; then
  result REDUCED "concurrent configuration only: no swap, latency, d13 or baseline"
  step unload-multislot
  unload_driver multislot
  step finished
  exit 0
fi

# ---------------------------------------------------------------- live RP1 swap
step live-swap
for r in 0 1 2; do app=$(pj "p['swap']['base'][$r]"); [ "${CURRENT[$r]}" = "$app" ] || reconfigure "$r" "$app"; done
mixed "$(pj 'p["swap"]["setup_manifest"]')" swap-before --setup
root timeout 120 "$QSHELL" mixed-replay --manifest "$S/$(pj 'p["swap"]["setup_manifest"]')" --setup --setup-only --packed-return
# Unaffected slots run ONE long byte-exact batch that spans the reconfiguration.
# A batch numbers its rounds from 0 on routes that are not re-set up during the
# swap, so a second batch would replay round IDs (QShell rejects it: 0x14).
swap_traffic() {
  printf 'batch-start %s\n' "$(date -u +%FT%T.%NZ)"
  mixed "$(pj 'p["swap"]["during_manifest"]')" during || return 1
  printf 'batch-end %s\n' "$(date -u +%FT%T.%NZ)"
}
swap_traffic > "$RUN/during-traffic.log" 2>&1 &
traffic_pid=$!
[ $DRY = 1 ] || sleep 2   # the batch is running (it lasts about 17 s)
kill -0 $traffic_pid 2>/dev/null || [ $DRY = 1 ] || { result SWAP "FAIL: traffic ended before the swap started"; exit 1; }
swap_start=$(date -u +%FT%T.%NZ)
step "swap-rp1-$(pj 'p["swap"]["target_app"]')-start"
reconfigure 1 "$(pj 'p["swap"]["target_app"]')"
swap_end=$(date -u +%FT%T.%NZ)
step swap-end
printf 'reconfigure-start %s\nreconfigure-end %s\n' "$swap_start" "$swap_end" >> "$RUN/swap-window.txt"
spanned=1; kill -0 $traffic_pid 2>/dev/null || spanned=0
wait $traffic_pid || { traffic_pid=""; result SWAP "FAIL: traffic batch failed"; exit 1; }; traffic_pid=""
if [ $DRY = 0 ] && [ $spanned = 0 ]; then
  result SWAP_TRAFFIC "FAIL: the byte-exact batch ended before the reconfiguration finished (no overlap evidence)"; exit 1
fi
result SWAP_TRAFFIC "PASS one byte-exact batch on regions 0+2 running from before $swap_start until after $swap_end (during-traffic.log, swap-window.txt)"
mixed "$(pj 'p["swap"]["after_manifest"]')" swap-after --setup
result SWAP PASS

# ---------------------------------------------------------------- latency (d9 in region 1)
step d9-latency-multislot
root timeout 120 "$QSHELL" mixed-replay --manifest "$S/$(pj 'p["swap"]["after_manifest"]')" --setup --setup-only --packed-return
mapfile -t LAT_ARGS < <(pjl 'p["latency"]["multislot_replay"]')
SHOTS=$(pj 'p["latency"]["shots"]')
root timeout 900 "$QSHELL" replay --payloads "$(pj 'p["latency"]["payloads"]')" --output "$RUN/d9-latency-multislot.jsonl" --limit "$SHOTS" "${LAT_ARGS[@]}" \
  || { result LATENCY_MULTISLOT FAIL; health latency; exit 1; }
health latency
if [ $DRY = 0 ]; then
  mapfile -t SHARDS < <(pjl 'p["latency"]["rtl_shards"]')
  "$PY" -I "$HERE/check_results.py" latency "$RUN/d9-latency-multislot.jsonl" "$(pj 'p["latency"]["summarize"]')" "${SHARDS[@]}" | tee "$RUN/d9-latency-multislot.check.json"
  "$PY" -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["byte_exact"] else 1)' "$RUN/d9-latency-multislot.check.json" \
    || { result LATENCY_MULTISLOT "FAIL byte-exact vs RTL (possibly timing-related)"; exit 1; }
  result LATENCY_MULTISLOT "PASS $(cat "$RUN/d9-latency-multislot.check.json")"
fi

# ---------------------------------------------------------------- optional d13 (reported separately)
if [ "$(pj 'p["d13"] is not None')" = true ]; then
  step d13-optional
  for r in 0 1 2; do app=$(pj "p['d13']['config'][$r]"); [ "${CURRENT[$r]}" = "$app" ] || reconfigure "$r" "$app" || { result D13 "FAIL reconfigure (optional)"; break; }; done
  mixed "$(pj 'p["d13"]["manifest"]')" d13-optional --setup || result D13 "FAIL (optional, reported separately)"
fi


# ---- lines 379-396: dd7/pm01 baseline latency
# ---------------------------------------------------------------- baseline: dd7 shell + pm01 d9
if [ "${SKIP_BASELINE:-0}" != 1 ]; then
  step baseline-dd7-pm01
  gate "$(pj 'p["baseline"]["shell"]')" baseline
  program_and_rescan "$(pj 'p["baseline"]["pdi"]')" baseline
  insert_driver baseline
  root timeout 120 "$RECONF" --device 0 --vfpga 0 "$(pj 'p["baseline"]["app_pdi"]')"; health baseline-reconfigure
  mapfile -t BASE_ARGS < <(pjl 'p["latency"]["baseline_replay"]')
  root timeout 900 "$BASE_QSHELL" replay --payloads "$(pj 'p["latency"]["payloads"]')" --output "$RUN/d9-latency-baseline.jsonl" --limit "$SHOTS" "${BASE_ARGS[@]}" \
    || { result LATENCY_BASELINE FAIL; health baseline; exit 1; }
  health baseline
  if [ $DRY = 0 ]; then
    "$PY" -I "$HERE/check_results.py" latency "$RUN/d9-latency-baseline.jsonl" "$(pj 'p["latency"]["summarize"]')" "${SHARDS[@]}" | tee "$RUN/d9-latency-baseline.check.json"
    result LATENCY_BASELINE "$(cat "$RUN/d9-latency-baseline.check.json")"
  fi
  unload_driver baseline
fi
checked ARCHIVED_BASELINE "$("$PY" -c 'import json,sys; d=json.load(open(sys.argv[1])); print({k: d[k] for k in ("service_round_trip_ns_per_record","host_round_trip_ns")})' "$(pj 'p["latency"]["archived_baseline_summary"]')")"
