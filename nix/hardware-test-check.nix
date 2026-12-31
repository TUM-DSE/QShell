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
  fixtures = ../tests/fixtures/hardware-test;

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
  test = hardwareTest.mkHardwareTest {
    name = "fixture";
    board = "fixture-board";
    images.shell = {
      inherit example;
      image = "shell";
      regions = 2;
    };
    applications = {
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
  # An image whose PDI boots the A72 (no host driver); its console step's
  # output becomes a file compared with an expected file.
  apuBoot = pkgs.runCommand "hardware-test-fixture-apu-boot" { } ''
    mkdir -p "$out/bitstreams"
    echo apu-image > "$out/bitstreams/cyt_top_apu.pdi"
  '';
  apuTest = hardwareTest.mkHardwareTest {
    name = "fixture-apu";
    board = "fixture-board";
    images.apu = {
      example = hardwareTest.mkExample {
        name = "fixture-apu";
        images.image = passingImage;
        extras.boot-image = apuBoot;
      };
      image = "image";
      pdi = "${apuBoot}/bitstreams/cyt_top_apu.pdi";
      driver = false;
      apu = {
        linux = pkgs.emptyDirectory;
        bootTool = pkgs.writeShellScriptBin "coyote-v80-apu-boot" "exit 1";
      };
      identity = {
        bar = 4;
        offset = "0x120008";
        words = pkgs.writeText "identity" "240123c0,00000001\n";
      };
    };
    applications = { };
    partials = [ ];
    steps = [
      {
        name = "decode";
        image = "apu";
        console = {
          command = "decode-tool --cases cases";
          # P.weights: the transferred output's lines that start with "weight".
          process = pkgs.writeShellScript "fixture-process" ''
            grep '^weight' "$1" > "$2.weights"
            echo '{"p50_ns": 42}' > "$2.json"
          '';
          outputs.weights = pkgs.writeText "weights" "weight 8\nweight 24\n";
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
    tools=${../tools/hardware-test}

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
    grep -q '^DRY .*qshell replay --payloads .*latency-requests.hex .*--limit 3' "$log"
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

    # An A72 image: identity, U-Boot, the boot tool and the console step, in
    # this order after programming; no host driver.
    : > "$TOOL_LOG"
    ${apuTest}/bin/qshell-hardware-test-fixture-apu --dry-run --bdf 0000:01:00.0 \
      --console /dev/ttyFIXTURE --out apu > /dev/null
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
      echo "an image without a host driver got one" >&2; exit 1
    fi

    # The console copy must match the A72's file (r03: a kernel message landed
    # inside a transfer).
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

    mkdir apu-pass apu-fail
    printf 'weight 8\nweight 24\n' > apu-pass/decode.weights
    echo '{"p50_ns": 42}' > apu-pass/decode.json
    printf 'weight 8\nweight 26\n' > apu-fail/decode.weights
    qshell check-results --plan ${apuTest.plan}/plan.json --results apu-pass --report apu-pass.json > /dev/null
    jq -e '.pass and .checks[0].summary.p50_ns == 42 and .checks[0].files[0].byte_exact' apu-pass.json > /dev/null
    if qshell check-results --plan ${apuTest.plan}/plan.json --results apu-fail --report apu-fail.json > /dev/null; then
      echo "a differing console output passed the result checker" >&2; exit 1
    fi
    jq -e '.checks[0].files[0].first_different_line == 2' apu-fail.json > /dev/null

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
    { echo '{"kind":"setup","routes":1}'
      for p in b1 b2 b1; do
        echo "{\"group\":0,\"host_ns\":5000,\"service_samples\":1,\"service_cycles\":100,\"routes\":[{\"payload\":\"$p\"}]}"
      done; } > pass/latency.jsonl
    qshell check-results --plan ${test.plan}/plan.json --results pass --report pass.json > /dev/null
    jq -e '.pass and ([.checks[] | select(.pass)] | length) == 6' pass.json > /dev/null
    jq -e '.checks[] | select(.name == "latency") | .latency_ns.service_round_trip_per_record.p50 == 400' pass.json > /dev/null

    cp -r pass fail
    sed -i 's/"b2"/"b3"/' fail/place-a-b.jsonl
    head -n 3 fail/swap-during.jsonl > during && mv during fail/swap-during.jsonl
    if qshell check-results --plan ${test.plan}/plan.json --results fail --report fail.json > /dev/null; then
      echo "a mismatching run passed the result checker" >&2; exit 1
    fi
    jq -e '(.checks[] | select(.name == "place-a-b") | .mismatches == 1 and .missing == 0)
       and (.checks[] | select(.name == "swap-during") | .missing == 4)' fail.json > /dev/null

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
