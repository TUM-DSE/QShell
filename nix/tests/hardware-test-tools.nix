# Device-free check of the hardware-test layer at its public boundaries: the
# timing verdict on passing and failing reports, a dry run of a hardware test
# against fixture packages with stand-in board tools, the result checker on
# known-pass and known-fail outputs, and the QDMA gate on clean and faulted
# register snapshots.
{
  pkgs,
  lib,
  hardwareTest,
  qshellHost,
}:
let
  fixtures = ../../tests/fixtures/hardware-test;

  mkFixtureImage =
    name: wns:
    pkgs.runCommand "hardware-test-fixture-${name}" { } ''
      mkdir -p "$out/bitstreams/config_0" "$out/reports"
      echo full-image > "$out/bitstreams/cyt_top.pdi"
      for region in 0 1; do
        echo "partial $region" > "$out/bitstreams/config_0/vfpga_c0_$region.pdi"
      done
      sed 's/@WNS@/${wns}/' ${fixtures}/timing-summary.rpt.in > "$out/reports/shell_timing_summary.rpt"
    '';
  passingImage = mkFixtureImage "passing" " 0.004";
  failingImage = mkFixtureImage "failing" "-0.100";

  example = hardwareTest.mkExample {
    name = "fixture";
    images.shell = passingImage;
  };

  # Records the arguments of each board tool; claim answers like the real tool.
  standInTools = pkgs.runCommand "hardware-test-stand-in-tools" { } ''
    mkdir -p "$out/bin"
    for tool in claim deploy-hw insert-driver unload-driver reconfigure-app; do
      cat > "$out/bin/$tool" <<EOF
    #!${pkgs.runtimeShell}
    echo "$tool \$*" >> "\$TOOL_LOG"
    # program-cli needs the Xilinx environment instead of a flake dev shell.
    [ "\''${COYOTE_NIX_IN_XILINX_DEVSHELL:-}" = 1 ] || { echo "$tool: no Xilinx environment" >&2; exit 1; }
    if [ "$tool" = claim ] && [ "\''${1:-}" != release ]; then
      echo fixture-token
    fi
    EOF
      chmod +x "$out/bin/$tool"
    done
  '';

  hex = name: lines: pkgs.writeText "${name}.hex" (lib.concatMapStrings (l: l + "\n") lines);
  fixtureApplications = {
    a = {
      syndromeSchema = 7;
      correctionSchema = 8;
      responseBound = 64;
      requests = hex "a-requests" [
        "01"
        "02"
      ];
      expected = hex "a-expected" [
        "a1"
        "a2"
      ];
    };
    b = {
      syndromeSchema = 9;
      correctionSchema = 10;
      responseBound = 64;
      requests = hex "b-requests" [
        "03"
        "04"
      ];
      expected = hex "b-expected" [
        "b1"
        "b2"
      ];
    };
  };
  test = hardwareTest.mkHardwareTest {
    name = "fixture";
    board = "fixture-board";
    images.shell = {
      inherit example;
      image = "shell";
      regions = 2;
    };
    applications = fixtureApplications;
    partials =
      lib.concatMap
        (region: [
          {
            image = "shell";
            inherit region;
            application = "a";
            package = passingImage;
          }
          {
            image = "shell";
            inherit region;
            application = "b";
            package = passingImage;
          }
        ])
        [
          0
          1
        ];
    steps = [
      {
        name = "place-a-b";
        image = "shell";
        place = [
          "a"
          "b"
        ];
      }
      {
        name = "swap";
        swap = {
          base = [
            "a"
            "a"
          ];
          region = 1;
          application = "b";
          repeat = 3;
        };
      }
      {
        name = "latency";
        latency = {
          place = [
            "a"
            "b"
          ];
          region = 1;
          mode = "exclusive";
          payloads = hex "latency-requests" [
            "03"
            "04"
            "03"
          ];
          expected = hex "latency-expected" [
            "b1"
            "b2"
            "b1"
          ];
          records = 3;
        };
      }
    ];
    tools = [ standInTools ];
  };
  # A decoder-service scenario on the same image.
  serviceTest = hardwareTest.mkHardwareTest {
    name = "fixture-service";
    board = "fixture-board";
    images.shell = {
      inherit example;
      image = "shell";
      regions = 2;
    };
    applications = fixtureApplications;
    partials = [ ];
    steps = [
      {
        name = "service";
        image = "shell";
        service = {
          catalog = pkgs.writeTextDir "index.json" "{}";
          actions = [
            { start = "fresh"; }
            {
              request = "a";
              family = "f";
              distance = 3;
              decode = "a";
              expect.reconfigured = true;
            }
            {
              request = "b";
              family = "f";
              distance = 3;
              expect.sharesWith = "a";
            }
            {
              request = "c";
              family = "f";
              distance = 5;
              expect.refused = true;
            }
            { crash = "a"; }
            { stop = "kill"; }
            { start = "restart"; }
            {
              request = "d";
              family = "f";
              distance = 3;
              expect = {
                reconfigured = false;
                sameSlotAs = "b";
              };
            }
            { stop = "term"; }
            { start = "foreign-state"; }
          ];
        };
      }
    ];
    tools = [ standInTools ];
  };
  partnerImage = mkFixtureImage "partner" " 0.010";
  peerTest = hardwareTest.mkHardwareTest {
    name = "fixture-peer";
    board = "fixture-board";
    images = {
      shell = {
        inherit example;
        image = "shell";
      };
      partner = {
        example = hardwareTest.mkExample {
          name = "fixture-partner";
          images.partner = partnerImage;
        };
        image = "partner";
        role = "partner";
        control = false;
      };
    };
    applications.a = {
      syndromeSchema = 7;
      correctionSchema = 8;
      responseBound = 64;
      requests = hex "a-requests" [
        "01"
        "02"
      ];
      expected = hex "a-expected" [
        "a1"
        "a2"
      ];
    };
    partials = [ ];
    steps = [
      {
        name = "link";
        link = {
          board = "shell";
          partner = "partner";
          soakSeconds = 5;
        };
      }
      {
        name = "decode";
        decode = {
          board = "shell";
          partner = "partner";
          application = "a";
          payloads = hex "peer-requests" [
            "01"
            "02"
          ];
          expected = hex "peer-expected" [
            "a1"
            "a2"
          ];
          records = 2;
          window = 2;
        };
      }
    ];
    tools = [ standInTools ];
  };
in
pkgs.runCommand "qshell-hardware-test-tools-check"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.jq
      qshellHost
    ];
  }
  ''
    set -euo pipefail
    tools=${../../tools/hardware-test}

    # Timing verdict: 333 MHz decides; the example records it.
    python3 -I $tools/timing_verdict.py ${passingImage} > /dev/null
    if python3 -I $tools/timing_verdict.py ${failingImage} > failing.json; then
      echo "a 333 MHz setup violation passed the timing verdict" >&2; exit 1
    fi
    jq -e '.pass == false and (.reports[0].reasons[0] | test("333 MHz"))' failing.json > /dev/null
    jq -e '.pass and .images.shell.reports[0].clock_250.wns == 0.163' ${example}/timing.json > /dev/null

    # Dry run: no board command runs; the order of the lifecycle is kept.
    export TOOL_LOG=$PWD/tools.log
    echo fake > driver.ko
    ${test}/bin/qshell-hardware-test-fixture --dry-run --bdf 0000:01:00.0 --driver driver.ko --out dry > /dev/null
    jq -e '.test == "fixture" and .pass == null and .stopped == null' dry/report.json > /dev/null
    log=dry/commands.log
    order() { grep -n -m1 -F -- "$1" "$log" | cut -d: -f1; }
    claim=$(order 'claim --board fixture-board'); deploy=$(order 'deploy-hw --board fixture-board')
    gate=$(order 'qdma bar0 snapshot shell-pre-driver'); insert=$(order 'insert-driver --board fixture-board')
    unload=$(order 'unload-driver --board fixture-board')
    [ "$claim" -lt "$deploy" ] && [ "$deploy" -lt "$gate" ] && [ "$gate" -lt "$insert" ] && [ "$insert" -lt "$unload" ]
    grep -q -- 'deploy-hw --board fixture-board --bdf 0000:01:00.0 --no-driver .*cyt_top.pdi --dry-run' tools.log
    grep -q -- 'insert-driver --board fixture-board --bdf 0000:01:00.0 --driver .*driver.ko --dry-run' tools.log
    grep -q '^DRY .*reconfigure-app --device 0 --vfpga 1 .*vfpga_c0_1.pdi' "$log"
    grep -q '^DRY (background) .*qshell mixed-replay --manifest .*swap-during.tsv' "$log"
    grep -q '^DRY .*qshell mixed-replay --manifest .*latency.tsv --packed-return --setup --mode exclusive --setup-only' "$log"
    grep -q '^DRY .*qshell replay --payloads .*latency-requests.hex .*--limit 3 .*--mode exclusive' "$log"
    jq -e '.steps[] | select(.name == "latency") | .mode == "exclusive" and .scheduler == "exclusive"' dry/report.json > /dev/null
    if grep -q '^RUN .*\(qshell\|reconfigure-app\)' "$log"; then
      echo "a dry run ran a board command" >&2; exit 1
    fi

    # Peer link: the partner is programmed before the board; the partner image
    # runs no QShell control check.
    : > "$TOOL_LOG"
    ${peerTest}/bin/qshell-hardware-test-fixture-peer --dry-run --bdf 0000:01:00.0 --driver driver.ko \
      --partner-driver driver.ko --partner-bdf 0000:02:00.0 --out peer > /dev/null
    plog=peer/commands.log
    [ "$(grep -n -m1 'deploy-hw .*partner/bitstreams' tools.log | cut -d: -f1)" -lt \
      "$(grep -n -m1 'deploy-hw .*passing/bitstreams' tools.log | cut -d: -f1)" ]
    grep -q '^DRY \[board@.*qshell peer-admit --contexts 1 --queue-limit 2 .*--initial-round 0 --reset-epoch' "$plog"
    grep -q '^DRY \[partner@.*qshell peer-partner .*--responses .*decode-responses.txt' "$plog"
    [ "$(grep -c 'control-status' "$plog")" = 1 ]

    # A plan whose image misses 333 MHz is refused before any claim.
    : > "$TOOL_LOG"
    jq --arg v $PWD/failing.json '.images.shell.verdict = $v' ${test.plan}/plan.json > refused-plan.json
    if ${test}/bin/qshell-hardware-test-fixture --plan refused-plan.json --dry-run --bdf 0000:01:00.0 \
        --driver driver.ko --out refused > /dev/null; then
      echo "an image failing 333 MHz was accepted" >&2; exit 1
    fi
    jq -e '.stopped | test("333 MHz")' refused/report.json > /dev/null
    if grep -q claim "$TOOL_LOG"; then echo "claimed before refusing the image" >&2; exit 1; fi

    # Result checker on the generated plan: known pass, then known fail.
    mkdir pass
    row() { echo "{\"round\":$1,\"responses\":[{\"endpoint\":2,\"payload\":\"$2\"},{\"endpoint\":1,\"payload\":\"$3\"}]}"; }
    setup='{"kind":"setup","streams":2,"setup":true}'
    { echo "$setup"; row 0 b1 a1; row 1 b2 a2; } > pass/place-a-b.jsonl
    { echo "$setup"; row 0 a1 a1; row 1 a2 a2; } > pass/swap-before.jsonl
    { echo "$setup"; for i in 0 1 2 3 4 5; do
        p=$([ $((i % 2)) = 0 ] && echo a1 || echo a2); echo "{\"round\":$i,\"responses\":[{\"endpoint\":1,\"payload\":\"$p\"}]}"
      done; } > pass/swap-during.jsonl
    { echo "$setup"; row 0 b1 a1; row 1 b2 a2; } > pass/swap-after.jsonl
    echo '{"traffic_start":1,"event_start":2,"event_end":3,"traffic_end":4}' > pass/swap-window.json
    { echo '{"kind":"setup","routes":1,"scheduler":"exclusive"}'
      for p in b1 b2 b1; do
        echo "{\"group\":0,\"host_ns\":5000,\"service_samples\":1,\"service_cycles\":100,\"routes\":[{\"payload\":\"$p\"}]}"
      done; } > pass/latency.jsonl
    qshell check-results --plan ${test.plan}/plan.json --results pass --report pass.json > /dev/null
    jq -e '.pass and ([.checks[] | select(.pass)] | length) == 6' pass.json > /dev/null
    jq -e '.checks[] | select(.name == "latency") | .latency_ns.service_round_trip_per_record.p50 == 400' pass.json > /dev/null
    jq -e '.checks[] | select(.name == "latency") | .mode == "exclusive" and .scheduler == "exclusive"' pass.json > /dev/null

    # The scheduler the replay read from the board must be the declared one.
    cp -r pass bounded
    sed -i '1s/"exclusive"/"bounded"/' bounded/latency.jsonl
    if qshell check-results --plan ${test.plan}/plan.json --results bounded --report bounded.json > /dev/null; then
      echo "a latency step in an undeclared scheduler mode passed" >&2; exit 1
    fi
    jq -e '.checks[] | select(.name == "latency") | .pass == false and .scheduler == "bounded"' bounded.json > /dev/null

    # A latency step without a declared mode is refused at plan time.
    jq '(.steps[] | select(.name == "latency") | .latency) |= del(.mode)' ${pkgs.writeText "fixture-spec.json" (builtins.toJSON test.spec)} > no-mode.json
    if python3 -I $tools/plan.py no-mode.json no-mode-plan 2> no-mode.err; then
      echo "a latency step without a scheduler mode was planned" >&2; exit 1
    fi
    grep -q 'latency needs mode' no-mode.err

    cp -r pass fail
    sed -i 's/"b2"/"b3"/' fail/place-a-b.jsonl
    head -n 3 fail/swap-during.jsonl > during && mv during fail/swap-during.jsonl
    if qshell check-results --plan ${test.plan}/plan.json --results fail --report fail.json > /dev/null; then
      echo "a mismatching run passed the result checker" >&2; exit 1
    fi
    jq -e '(.checks[] | select(.name == "place-a-b") | .mismatches == 1 and .missing == 0)
       and (.checks[] | select(.name == "swap-during") | .missing == 4)' fail.json > /dev/null

    # Decoder service: a dry run touches no board and lists every action.
    ${serviceTest}/bin/qshell-hardware-test-fixture-service --dry-run --bdf 0000:01:00.0 \
      --driver driver.ko --out service-dry > /dev/null
    [ "$(grep -c '^DRY service service ' service-dry/commands.log)" = 10 ]
    if grep -q '^RUN .*qshell' service-dry/commands.log; then
      echo "a service dry run ran a board command" >&2; exit 1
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
      echo "{\"index\":8,\"kind\":\"stop\",\"exit\":0}"
      echo "{\"index\":9,\"kind\":\"start\",\"exit\":1,\"ready\":false,\"message\":\"refusing\"}"
    } > service-pass/service-events.jsonl
    { echo '{"kind":"setup","routes":1}'
      for p in a1 a2; do echo "{\"group\":0,\"host_ns\":1,\"routes\":[{\"payload\":\"$p\"}]}"; done
    } > service-pass/service-a.jsonl
    qshell check-results --plan ${serviceTest.plan}/plan.json --results service-pass --report service-pass.json > /dev/null
    jq -e '.pass and ([.checks[] | select(.kind == "service") | .actions[] | select(.pass)] | length) == 10' service-pass.json > /dev/null
    # A restart that lost a decoder, a request that should have been refused
    # and a crashed client whose route stays are each caught.
    cp -r service-pass service-fail
    sed -i -e '7s/"decoder":"x"/"decoder":"y"/2' \
      -e '4s/.*/{"index":3,"kind":"request","response":{"ok":true,"route":'"$(route 3 1 false true)"'},"list":'"$(list "$(route 3 1 false true)")"'}/' \
      -e '5s/.*/{"index":4,"kind":"crash","exit":137,"list":'"$(list "$(route 1 0 false true)")"'}/' \
      service-fail/service-events.jsonl
    if qshell check-results --plan ${serviceTest.plan}/plan.json --results service-fail --report service-fail.json > /dev/null; then
      echo "a failing service scenario passed" >&2; exit 1
    fi
    jq -e '[.checks[] | select(.kind == "service") | .actions[] | select(.pass | not) | .index] == [3, 4, 6]' service-fail.json > /dev/null

    # QDMA gate: strict; a sticky or new error bit fails.
    regs() { echo "SOURCE sysfs"; for r in GLBL_ERR_STAT FAB_THR_LOG C2H_ERR_STAT C2H_FATAL_ERR_STAT GLBL_TRQ_ERR_STS GLBL_DSC_ERR_STS; do
        echo "REG $r 0x0000 0x$([ "$r" = "''${1:-}" ] && echo 00000040 || echo 00000000)"; done; }
    regs > clean.txt; regs C2H_ERR_STAT > c2h.txt
    python3 -I $tools/qdma_gate.py check clean.txt > /dev/null
    python3 -I $tools/qdma_gate.py delta clean.txt clean.txt > /dev/null
    if python3 -I $tools/qdma_gate.py check c2h.txt > /dev/null; then echo "sticky C2H error accepted" >&2; exit 1; fi
    if python3 -I $tools/qdma_gate.py delta clean.txt c2h.txt > /dev/null; then echo "new C2H error accepted" >&2; exit 1; fi

    touch "$out"
  ''
