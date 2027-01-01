#!/usr/bin/env bash
# Device-free check of the hardware-test layer (see hardware-test-tools.nix).
# Environment: HARDWARE_TEST_TOOLS (tools/hardware-test), PASSING_IMAGE and
# FAILING_IMAGE (fixture images), EXAMPLE (example of the passing image), TEST
# and PEER_TEST (fixture hardware tests), PLAN and SPEC (TEST's plan and spec),
# APU_TEST and APU_PLAN (fixture A72 hardware test and its plan), R5_TEST and
# R5_PLAN (fixture R5 co-processor test and its plan), R5_BIND_FIRST_SPEC (a
# spec that binds before loading firmware) and SERVICE_TEST and SERVICE_PLAN
# (fixture decoder-service test and its plan).
set -euo pipefail
tools=$HARDWARE_TEST_TOOLS

# Timing verdict: 333 MHz decides; the example records it.
python3 -I $tools/timing_verdict.py "$PASSING_IMAGE" >/dev/null
if python3 -I $tools/timing_verdict.py "$FAILING_IMAGE" >failing.json; then
  echo "a 333 MHz setup violation passed the timing verdict" >&2
  exit 1
fi
jq -e '.pass == false and (.reports[0].reasons[0] | test("333 MHz"))' failing.json >/dev/null
jq -e '.pass and .images.shell.reports[0].clock_250.wns == 0.163' "$EXAMPLE"/timing.json >/dev/null

# Dry run: no board command runs; the order of the lifecycle is kept.
export TOOL_LOG=$PWD/tools.log
echo fake >driver.ko
"$TEST"/bin/qshell-hardware-test-fixture --dry-run --bdf 0000:01:00.0 --driver driver.ko \
  --out dry >/dev/null
jq -e '.test == "fixture" and .pass == null and .stopped == null' dry/report.json >/dev/null
log=dry/commands.log
order() { grep -n -m1 -F -- "$1" "$log" | cut -d: -f1; }
claim=$(order 'claim --board fixture-board')
deploy=$(order 'deploy-hw --board fixture-board')
gate=$(order 'qdma bar0 snapshot shell-pre-driver')
insert=$(order 'insert-driver --board fixture-board')
unload=$(order 'unload-driver --board fixture-board')
[ "$claim" -lt "$deploy" ] && [ "$deploy" -lt "$gate" ] && [ "$gate" -lt "$insert" ] &&
  [ "$insert" -lt "$unload" ]
board='--board fixture-board --bdf 0000:01:00.0'
grep -q -- "deploy-hw $board --no-driver .*cyt_top.pdi --dry-run" tools.log
grep -q -- "insert-driver $board --driver .*driver.ko --dry-run" tools.log
grep -q '^DRY .*reconfigure-app --device 0 --vfpga 1 .*vfpga_c0_1.pdi' "$log"
grep -q '^DRY (background) .*qshell mixed-replay --manifest .*swap-during.tsv' "$log"
replay='qshell mixed-replay --manifest .*latency.tsv --packed-return'
grep -q "^DRY .*$replay --setup --mode exclusive --setup-only" "$log"
grep -q '^DRY .*qshell replay --payloads .*latency-requests.hex .*--limit 3 .*--mode exclusive' \
  "$log"
latency='.steps[] | select(.name == "latency")'
jq -e "$latency"' | .mode == "exclusive" and .scheduler == "exclusive"' dry/report.json >/dev/null
if grep -q '^RUN .*\(qshell\|reconfigure-app\)' "$log"; then
  echo "a dry run ran a board command" >&2
  exit 1
fi

# Peer link: the partner is programmed before the board; the partner image
# runs no QShell control check.
: >"$TOOL_LOG"
"$PEER_TEST"/bin/qshell-hardware-test-fixture-peer --dry-run --bdf 0000:01:00.0 --driver driver.ko \
  --partner-driver driver.ko --partner-bdf 0000:02:00.0 --out peer >/dev/null
plog=peer/commands.log
[ "$(grep -n -m1 'deploy-hw .*partner/bitstreams' tools.log | cut -d: -f1)" -lt \
  "$(grep -n -m1 'deploy-hw .*passing/bitstreams' tools.log | cut -d: -f1)" ]
admit='qshell peer-admit --contexts 1 --queue-limit 2'
grep -q "^DRY \[board@.*$admit .*--initial-round 0 --reset-epoch" "$plog"
grep -q '^DRY \[partner@.*qshell peer-partner .*--responses .*decode-responses.txt' "$plog"
# Loopback records of one size: 2 rounds on each of 4 contexts, after the
# decode step's rounds.
grep -q '^DRY \[board@.*qshell peer-admit --contexts 4 --queue-limit 2 --initial-round 2$' "$plog"
partner_loopback='qshell peer-partner --contexts 4 --window 2 --records 2'
partner_loopback+=' --payload-min 4112 --payload-max 4112 --seed 1 --output .*loopback.json'
grep -q "^DRY \[partner@.*$partner_loopback --initial-round 2" "$plog"
[ "$(grep -c 'control-status' "$plog")" = 1 ]

# An A72 image: identity, U-Boot, the boot tool and the console step, in
# this order after programming; no host driver.
: >"$TOOL_LOG"
"$APU_TEST"/bin/qshell-hardware-test-fixture-apu --dry-run --bdf 0000:01:00.0 \
  --console /dev/ttyFIXTURE --out apu >/dev/null
alog=apu/commands.log
aorder() { grep -n -m1 -F -- "$1" "$alog" | cut -d: -f1; }
[ "$(aorder 'claim --board')" -lt "$(aorder 'deploy-hw --board')" ]
[ "$(aorder 'deploy-hw --board')" -lt "$(aorder 'qdma bar0 snapshot apu-pre-driver')" ]
[ "$(aorder 'qdma bar0 snapshot apu-pre-driver')" -lt "$(aorder 'identity BAR4+0x120008 == 240123c0,00000001')" ]
[ "$(aorder 'identity BAR4')" -lt "$(aorder 'apu_console.py prompt /dev/ttyFIXTURE')" ]
[ "$(aorder 'apu_console.py prompt')" -lt "$(aorder 'coyote-v80-apu-boot --bdf 0000:01:00.0 --tty /dev/ttyFIXTURE')" ]
[ "$(aorder 'coyote-v80-apu-boot')" -lt "$(aorder 'decode-tool --cases cases')" ]
grep -q 'deploy-hw .*cyt_top_apu.pdi --dry-run' tools.log
if grep -q 'insert-driver\|unload-driver' tools.log || grep -q control-status "$alog"; then
  echo "an image without a host driver got one" >&2
  exit 1
fi

# The console copy must match the A72's file: a kernel message inside the
# transfer, or a lost line, stops the run.
python3 -I - $tools <<'EOF'
import hashlib, sys
sys.path.insert(0, sys.argv[1])
import run
body = "weight 8\nweight 24\n"
digest = hashlib.sha256(body.encode()).hexdigest()
frame = ("coyote-a72:~# ( decode ) > f 2>&1; echo QSHELL_CONSOLE_EXIT=$?; ...\r\n"
         "QSHELL_CONSOLE_EXIT=0\r\n" f"QSHELL_CONSOLE_SHA256={digest} LINES=2\r\n"
         "QSHELL_CONSOLE_BEGIN\r\n{}QSHELL_CONSOLE_END\r\ncoyote-a72:~# ")
assert run.console_transfer(frame.format(body.replace("\n", "\r\n"))) == (0, body)
for bad in (body.replace("24", "24 random: crng init done"), "weight 8\n"):
    try:
        run.console_transfer(frame.format(bad.replace("\n", "\r\n")))
    except run.Stop:
        continue
    raise SystemExit("a corrupted console copy was accepted")
EOF

# An R5 co-processor image: the driver first, then the partial, the firmware
# over JTAG, the halted bind and the route, the host program, and the unbind
# before the driver is unloaded.
: >"$TOOL_LOG"
"$R5_TEST"/bin/qshell-hardware-test-fixture-r5 --dry-run --bdf 0000:01:00.0 --driver driver.ko \
  --jtag-serial FIXTURE-JTAG --out r5 >/dev/null
rlog=r5/commands.log
rorder() { grep -n -m1 -F -- "$1" "$rlog" | cut -d: -f1; }
previous=0
for line in 'insert-driver --board' 'reconfigure-app --device 0 --vfpga 0' \
  'hw_server -s TCP:127.0.0.1:3123' 'r5_plm_query.tcl tcp:127.0.0.1:3123 FIXTURE-JTAG' \
  'r5_targets.tcl' 'r5_load.tcl tcp:127.0.0.1:3123 FIXTURE-JTAG R5 VERSAL PEER' \
  '--operation provider' 'r5_bind_halted.tcl tcp:127.0.0.1:3123 FIXTURE-JTAG R5' \
  '--operation bind --port 0 --endpoint 1' 'route-tool configure' \
  'decode-tool --round 1' 'route-tool teardown' '--operation quiesce --port 0' \
  '--operation unbind --port 0' 'unload-driver --board'; do
  at=$(rorder "$line")
  if [ -z "$at" ] || [ "$at" -le "$previous" ]; then
    echo "R5 dry run: '$line' missing or out of order" >&2
    exit 1
  fi
  previous=$at
done
grep -q -- '--window-offset 4096 --name v80-r5-0 --processor-class r5' "$rlog"
grep -q "^DRY .*r5_load.tcl .*/firmware/r5.elf" "$rlog"
grep -q "^DRY .*decode-tool --round 1 .*r5/decode" "$rlog"
# A bind before any firmware is refused when the test is planned.
if python3 -I $tools/plan.py "$R5_BIND_FIRST_SPEC" bind-first-plan 2>bind-first.err; then
  echo "a bind without a loaded firmware was planned" >&2
  exit 1
fi
grep -q 'bind needs a loaded firmware' bind-first.err
# The host step's files are checked byte for byte.
mkdir r5-pass
printf 'case-a 0102\n' >r5-pass/decode.records
qshell check-results --plan "$R5_PLAN"/plan.json --results r5-pass --report r5-pass.json >/dev/null
jq -e '.pass and .checks[0].files[0].byte_exact' r5-pass.json >/dev/null

# The unbind waits until the binding is quiesced and idle, and retries an
# unbind the provider refuses as not idle; it gives up after its timeout.
python3 -I - $tools <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import run


def provider(answers):
    calls = []

    def control(operation):
        calls.append(operation)
        return answers[operation].pop(0)

    return control, calls


idle = {"streams_idle": "1", "mmio_idle": "1", "provider_idle": "1"}
control, calls = provider({
    "quiesce": [{"result": "0"}],
    "binding": [
        {"binding_state": "2", **idle},
        {"binding_state": "3", **idle, "provider_idle": "0"},
        {"binding_state": "3", **idle},
        {"binding_state": "3", **idle},
        {"binding_state": "0", **idle},
    ],
    "unbind": [{"result": "4"}, {"result": "0"}],
})
assert run.quiesce_and_unbind(control, 5, sleep=lambda _: None) == 2, calls
assert calls == ["quiesce", "binding", "binding", "binding", "unbind", "binding", "unbind",
                 "binding"], calls

now = [0.0]


def clock():
    now[0] += 1.0
    return now[0]


control, _ = provider({
    "quiesce": [{"result": "0"}],
    "binding": [{"binding_state": "2", **idle}] * 20,
    "unbind": [],
})
try:
    run.quiesce_and_unbind(control, 5, sleep=lambda _: None, clock=clock)
except run.Stop as e:
    assert "not quiesced and idle" in str(e)
else:
    raise SystemExit("an unbind went ahead on a binding that never quiesced")
EOF

mkdir apu-pass apu-fail
printf 'weight 8\nweight 24\n' >apu-pass/decode.weights
echo '{"p50_ns": 42}' >apu-pass/decode.json
printf 'weight 8\nweight 26\n' >apu-fail/decode.weights
qshell check-results --plan "$APU_PLAN"/plan.json --results apu-pass --report apu-pass.json >/dev/null
jq -e '.pass and .checks[0].summary.p50_ns == 42 and .checks[0].files[0].byte_exact' apu-pass.json >/dev/null
if qshell check-results --plan "$APU_PLAN"/plan.json --results apu-fail --report apu-fail.json >/dev/null; then
  echo "a differing console output passed the result checker" >&2
  exit 1
fi
jq -e '.checks[0].files[0].first_different_line == 2' apu-fail.json >/dev/null

# A plan whose image misses 333 MHz is refused before any claim.
: >"$TOOL_LOG"
jq --arg v $PWD/failing.json '.images.shell.verdict = $v' "$PLAN"/plan.json >refused-plan.json
if "$TEST"/bin/qshell-hardware-test-fixture --plan refused-plan.json --dry-run --bdf 0000:01:00.0 \
  --driver driver.ko --out refused >/dev/null; then
  echo "an image failing 333 MHz was accepted" >&2
  exit 1
fi
jq -e '.stopped | test("333 MHz")' refused/report.json >/dev/null
if grep -q claim "$TOOL_LOG"; then
  echo "claimed before refusing the image" >&2
  exit 1
fi

# Result checker on the generated plan: known pass, then known fail.
mkdir pass
response() { echo "{\"endpoint\":$1,\"payload\":\"$2\"}"; }
row() { echo "{\"round\":$1,\"responses\":[$(response 2 "$2"),$(response 1 "$3")]}"; }
setup='{"kind":"setup","streams":2,"setup":true}'
{
  echo "$setup"
  row 0 b1 a1
  row 1 b2 a2
} >pass/place-a-b.jsonl
{
  echo "$setup"
  row 0 a1 a1
  row 1 a2 a2
} >pass/swap-before.jsonl
{
  echo "$setup"
  for i in 0 1 2 3 4 5; do
    p=$([ $((i % 2)) = 0 ] && echo a1 || echo a2)
    echo "{\"round\":$i,\"responses\":[{\"endpoint\":1,\"payload\":\"$p\"}]}"
  done
} >pass/swap-during.jsonl
{
  echo "$setup"
  row 0 b1 a1
  row 1 b2 a2
} >pass/swap-after.jsonl
echo '{"traffic_start":1,"event_start":2,"event_end":3,"traffic_end":4}' >pass/swap-window.json
{
  echo '{"kind":"setup","routes":1,"scheduler":"exclusive"}'
  sample='{"group":0,"host_ns":5000,"service_samples":1,"service_cycles":100,"routes":'
  for p in b1 b2 b1; do
    echo "$sample[{\"payload\":\"$p\"}]}"
  done
} >pass/latency.jsonl
qshell check-results --plan "$PLAN"/plan.json --results pass --report pass.json >/dev/null
jq -e '.pass and ([.checks[] | select(.pass)] | length) == 6' pass.json >/dev/null
latency='.checks[] | select(.name == "latency")'
jq -e "$latency"' | .latency_ns.service_round_trip_per_record.p50 == 400' pass.json >/dev/null
jq -e "$latency"' | .mode == "exclusive" and .scheduler == "exclusive"' pass.json >/dev/null

# The scheduler the replay read from the board must be the declared one.
cp -r pass bounded
sed -i '1s/"exclusive"/"bounded"/' bounded/latency.jsonl
if qshell check-results --plan "$PLAN"/plan.json --results bounded --report bounded.json \
  >/dev/null; then
  echo "a latency step in an undeclared scheduler mode passed" >&2
  exit 1
fi
jq -e "$latency"' | .pass == false and .scheduler == "bounded"' bounded.json >/dev/null

# A latency step without a declared mode is refused at plan time.
jq '(.steps[] | select(.name == "latency") | .latency) |= del(.mode)' "$SPEC" >no-mode.json
if python3 -I $tools/plan.py no-mode.json no-mode-plan 2>no-mode.err; then
  echo "a latency step without a scheduler mode was planned" >&2
  exit 1
fi
grep -q 'latency needs mode' no-mode.err

cp -r pass fail
sed -i 's/"b2"/"b3"/' fail/place-a-b.jsonl
head -n 3 fail/swap-during.jsonl >during && mv during fail/swap-during.jsonl
if qshell check-results --plan "$PLAN"/plan.json --results fail --report fail.json >/dev/null; then
  echo "a mismatching run passed the result checker" >&2
  exit 1
fi
jq -e '(.checks[] | select(.name == "place-a-b") | .mismatches == 1 and .missing == 0)
   and (.checks[] | select(.name == "swap-during") | .missing == 4)' fail.json >/dev/null

# Decoder service: a dry run touches no board and lists every action.
"$SERVICE_TEST"/bin/qshell-hardware-test-fixture-service --dry-run --bdf 0000:01:00.0 \
  --driver driver.ko --out service-dry >/dev/null
[ "$(grep -c '^DRY service service ' service-dry/commands.log)" = 10 ]
if grep -q '^RUN .*qshell' service-dry/commands.log; then
  echo "a service dry run ran a board command" >&2
  exit 1
fi
# The checker judges each action from the recorded events.
mkdir service-pass
slots='[{"region":0,"decoder":"x"},{"region":1,"decoder":null}]'
route() { echo "{\"capability\":$1,\"region\":$2,\"decoder\":\"x\",\"artifact_id\":\"aa\",\"shared\":$3,\"reconfigured\":$4,\"reconfigure_ns\":0}"; }
list() { echo "{\"slots\":$slots,\"routes\":[$1]}"; }
{
  echo "{\"index\":0,\"kind\":\"start\",\"ready\":{\"ready\":true,\"slots\":$slots}}"
  echo "{\"index\":1,\"kind\":\"request\",\"response\":{\"ok\":true,\"route\":$(route 1 0 false true)},\"decoded\":{\"decoded\":2},\"list\":$(list "$(route 1 0 false true)")}"
  echo "{\"index\":2,\"kind\":\"request\",\"response\":{\"ok\":true,\"route\":$(route 2 0 true false)},\"list\":$(list "$(route 1 0 false true),$(route 2 0 true false)")}"
  echo "{\"index\":3,\"kind\":\"request\",\"response\":{\"ok\":false,\"error\":\"refused\",\"message\":\"full\"},\"exit\":4,\"list\":$(list "")}"
  echo "{\"index\":4,\"kind\":\"crash\",\"exit\":137,\"list\":$(list "$(route 2 0 true false)")}"
  echo "{\"index\":5,\"kind\":\"stop\",\"exit\":137,\"before\":$(list "")}"
  echo "{\"index\":6,\"kind\":\"start\",\"before\":$(list ""),\"ready\":{\"ready\":true,\"slots\":$slots}}"
  echo "{\"index\":7,\"kind\":\"request\",\"response\":{\"ok\":true,\"route\":$(route 1 0 false false)},\"list\":$(list "$(route 1 0 false false)")}"
  echo '{"index":8,"kind":"stop","exit":0}'
  echo '{"index":9,"kind":"start","exit":1,"ready":false,"message":"refusing"}'
} >service-pass/service-events.jsonl
{
  echo '{"kind":"setup","routes":1}'
  for p in a1 a2; do echo "{\"group\":0,\"host_ns\":1,\"routes\":[{\"payload\":\"$p\"}]}"; done
} >service-pass/service-a.jsonl
qshell check-results --plan "$SERVICE_PLAN"/plan.json --results service-pass --report service-pass.json >/dev/null
jq -e '.pass and ([.checks[] | select(.kind == "service") | .actions[] | select(.pass)] | length) == 10' service-pass.json >/dev/null
# A restart that lost a decoder, a request that should have been refused
# and a crashed client whose route stays are each caught.
cp -r service-pass service-fail
sed -i -e '7s/"decoder":"x"/"decoder":"y"/2' \
  -e '4s/.*/{"index":3,"kind":"request","response":{"ok":true,"route":'"$(route 3 1 false true)"'},"list":'"$(list "$(route 3 1 false true)")"'}/' \
  -e '5s/.*/{"index":4,"kind":"crash","exit":137,"list":'"$(list "$(route 1 0 false true)")"'}/' \
  service-fail/service-events.jsonl
if qshell check-results --plan "$SERVICE_PLAN"/plan.json --results service-fail --report service-fail.json >/dev/null; then
  echo "a failing service scenario passed" >&2
  exit 1
fi
jq -e '[.checks[] | select(.kind == "service") | .actions[] | select(.pass | not) | .index] == [3, 4, 6]' service-fail.json >/dev/null

# QDMA gate: strict; a sticky or new error bit fails.
regs() {
  echo "SOURCE sysfs"
  for r in GLBL_ERR_STAT FAB_THR_LOG C2H_ERR_STAT C2H_FATAL_ERR_STAT GLBL_TRQ_ERR_STS \
    GLBL_DSC_ERR_STS; do
    echo "REG $r 0x0000 0x$([ "$r" = "${1:-}" ] && echo 00000040 || echo 00000000)"
  done
}
regs >clean.txt
regs C2H_ERR_STAT >c2h.txt
python3 -I $tools/qdma_gate.py check clean.txt >/dev/null
python3 -I $tools/qdma_gate.py delta clean.txt clean.txt >/dev/null
if python3 -I $tools/qdma_gate.py check c2h.txt >/dev/null; then
  echo "sticky C2H error accepted" >&2
  exit 1
fi
if python3 -I $tools/qdma_gate.py delta clean.txt c2h.txt >/dev/null; then
  echo "new C2H error accepted" >&2
  exit 1
fi
