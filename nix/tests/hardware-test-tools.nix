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
      bash ${./fixture-image.sh} $out ${lib.escapeShellArg wns} ${fixtures}/timing-summary.rpt.in
    '';
  passingImage = mkFixtureImage "passing" " 0.004";
  failingImage = mkFixtureImage "failing" "-0.100";

  example = hardwareTest.mkExample {
    name = "fixture";
    images.shell = passingImage;
  };

  standInTool = pkgs.writeShellScript "stand-in-tool" (builtins.readFile ./stand-in-tool.sh);
  standInTools = pkgs.runCommand "hardware-test-stand-in-tools" { } ''
    mkdir -p $out/bin
    for tool in claim deploy-hw insert-driver unload-driver reconfigure-app; do
      ln -s ${standInTool} $out/bin/$tool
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
      {
        name = "loopback";
        loopback = {
          board = "shell";
          partner = "partner";
          recordBytes = 4160;
          records = 8;
          contexts = 4;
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
  # An image whose shell publishes an R5 provider, and an R5 firmware package:
  # firmware load, bind with a route, a host program, unbind.
  r5Image = pkgs.runCommand "hardware-test-fixture-r5" { } ''
    bash ${./fixture-image.sh} $out " 0.004" ${fixtures}/timing-summary.rpt.in
    mkdir -p $out/metadata
    cp ${./fixture-r5-shell.json} $out/metadata/shell.json
  '';
  r5Firmware = pkgs.runCommand "hardware-test-fixture-r5-firmware" { } ''
    mkdir -p $out/firmware $out/metadata
    echo r5-elf > $out/firmware/r5.elf
    cp ${./fixture-r5-platform-contract.json} $out/metadata/platform-contract.json
    sha=$(sha256sum $out/firmware/r5.elf | cut -d' ' -f1)
    sed "s/@ELF_SHA256@/$sha/" ${./fixture-r5-firmware.json} > $out/metadata/firmware.json
  '';
  r5Steps = [
    {
      name = "load";
      image = "r5";
      firmware = {
        package = r5Firmware;
        place = [ "decoder" ];
      };
    }
    {
      name = "bind";
      image = "r5";
      bind.route = {
        configure = [
          "route-tool"
          "configure"
        ];
        teardown = [
          "route-tool"
          "teardown"
        ];
      };
    }
    {
      name = "decode";
      host = {
        command = [
          "decode-tool"
          "--round"
          "1"
        ];
        outputs.records = pkgs.writeText "records" "case-a 0102\n";
      };
    }
    {
      name = "unbind";
      unbind = { };
    }
  ];
  mkR5Test =
    name: steps:
    hardwareTest.mkHardwareTest {
      inherit name steps;
      board = "fixture-board";
      images.r5 = {
        example = hardwareTest.mkExample {
          name = "fixture-r5";
          images.shell = r5Image;
        };
        image = "shell";
      };
      # Placed only: no requests to replay.
      applications.decoder = { };
      partials = [
        {
          image = "r5";
          region = 0;
          application = "decoder";
          package = r5Image;
        }
      ];
      tools = [ standInTools ];
    };
  r5Test = mkR5Test "fixture-r5" r5Steps;
  # Bind needs a loaded firmware: refused when planned.
  r5BindFirst = (mkR5Test "fixture-r5-bind-first" (lib.drop 1 r5Steps)).spec;
in
pkgs.runCommand "qshell-hardware-test-tools-check"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.jq
      qshellHost
    ];
    HARDWARE_TEST_TOOLS = ../../tools/hardware-test;
    PASSING_IMAGE = passingImage;
    FAILING_IMAGE = failingImage;
    EXAMPLE = example;
    TEST = test;
    PEER_TEST = peerTest;
    PLAN = test.plan;
    SERVICE_TEST = serviceTest;
    SERVICE_PLAN = serviceTest.plan;
    APU_TEST = apuTest;
    APU_PLAN = apuTest.plan;
    R5_TEST = r5Test;
    R5_PLAN = r5Test.plan;
    R5_BIND_FIRST_SPEC = pkgs.writeText "bind-first-spec.json" (builtins.toJSON r5BindFirst);
    SPEC = pkgs.writeText "fixture-spec.json" (builtins.toJSON test.spec);
  }
  ''
    bash ${./hardware-test-tools.sh}
    touch $out
  ''
