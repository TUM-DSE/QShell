# Examples (golden image configurations with a timing verdict) and hardware
# tests (plan from RTL simulation, run on a board with the coyote-nix tools).
{
  pkgs,
  lib,
  qshellHost,
  # Packages providing claim, deploy-hw, insert-driver, unload-driver and
  # reconfigure-app on the board host.
  boardTools,
  # Board facts per host: { <host>.fpgas.<board> = { bdf; rootPort; otherFpgas; ... }; }.
  boardFacts,
  # Environment the board tools need on every board host, per board name
  # (program-cli: the Xilinx shell and version instead of a flake dev shell).
  boardToolEnv ? (_board: { }),
}:
let
  toolsDir = ../tools/hardware-test;
  python = pkgs.python3;

  # 333 MHz must pass; everything else, the 250 MHz clock included, is reported.
  timingVerdict = pkgs.writeShellApplication {
    name = "qshell-timing-verdict";
    runtimeInputs = [ python ];
    text = ''exec python3 -I ${toolsDir}/timing_verdict.py "$@"'';
  };

  factsFile = pkgs.writeText "board-facts.json" (
    builtins.toJSON (
      lib.mapAttrs (_: host: {
        fpgas = lib.mapAttrs (
          _: fpga:
          lib.filterAttrs (
            name: _:
            builtins.elem name [
              "bdf"
              "rootPort"
              "otherFpgas"
              "board"
              "uarts"
            ]
          ) fpga
        ) (host.fpgas or { });
      }) boardFacts
    )
  );

  # A fixed image configuration: its images and their timing verdicts. The
  # build fails when an image misses 333 MHz. `extras` are further artifacts of
  # the configuration (boot images, firmware) without a timing report.
  mkExample =
    {
      name,
      images,
      extras ? { },
      description ? "",
    }:
    pkgs.runCommand "qshell-example-${name}"
      {
        nativeBuildInputs = [ python ];
        passthru = { inherit images extras; };
        meta.description = description;
      }
      ''
        mkdir -p "$out/images" "$out/timing" "$out/extras"
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (extra: package: ''ln -s ${package} "$out/extras/${extra}"'') extras
        )}
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (image: package: ''
            ln -s ${package} "$out/images/${image}"
            python3 -I ${toolsDir}/timing_verdict.py ${package} --json "$out/timing/${image}.json" > /dev/null || true
          '') images
        )}
        python3 -I - "$out" ${lib.escapeShellArg name} <<'EOF'
        import json, sys
        from pathlib import Path
        out, name = Path(sys.argv[1]), sys.argv[2]
        images = {}
        for path in sorted((out / "timing").glob("*.json")):
            v = json.loads(path.read_text())
            images[path.stem] = {
                "package": v["package"], "pass": v["pass"], "error": v.get("error"),
                "reports": [{"report": r["report"], "pass": r["pass"],
                             "clock_333": {k: r["clock_333"][k] for k in ("wns", "setup_failing", "whs", "hold_failing")},
                             "clock_250": None if r["clock_250"] is None else
                                 {k: r["clock_250"][k] for k in ("wns", "tns", "setup_failing")},
                             "reasons": r["reasons"], "reported": r["reported"]} for r in v["reports"]]}
        summary = {"example": name, "pass": all(i["pass"] for i in images.values()), "images": images}
        (out / "timing.json").write_text(json.dumps(summary, indent=1) + "\n")
        print(json.dumps(summary, indent=1))
        sys.exit(0 if summary["pass"] else 1)
        EOF
      '';

  # A hardware test. `images` name full images of examples, `partials` the
  # per-region partial images, `applications` the stream identity and the
  # RTL-simulated expected results of each application, `steps` what runs:
  #   { name; image ? previous; place = [ app-per-region ]; }
  #   { name; swap = { base; region; application; repeat ? 2048; }; }
  #   { name; latency = { place; region; payloads; expected; records; baseline ? step; setup ? "mixed"; }; }
  #   { name; link = { board; partner; soakSeconds; }; }
  #   { name; decode = { board; partner; application; payloads; expected; records; contexts ? 1; window ? 1; }; }
  #   { name; image ? previous; console = { command; process; outputs; timeoutSeconds ? 1800; }; }
  # A console step runs `command` on the A72 Linux of an image with `apu`. Its
  # output comes back over the console, checked against the A72's sha256;
  # `process` (a program, or a program and its first arguments) then gets the
  # copy and an output prefix P and writes P.<name> for every `outputs.<name>`
  # (an expected file, compared byte for byte) and optionally P.json, which is
  # reported with the check.
  #
  # An image entry is { example; image; regions ? 1; role ? "board";
  # control ? driver; qdmaKnown ? { }; pdi ? <image>/bitstreams/cyt_top.pdi;
  # driver ? true; apu ? null; identity ? null; }. With `driver = false` no host
  # driver is loaded and the QDMA registers are read through the BAR after every
  # step. `apu = { linux; bootTool; mailbox ? 16; console ? "uart0";
  # prompt ? "coyote-a72:"; ubootPrompt ? "Versal>"; }` boots the board's A72:
  # U-Boot on the board facts' UART with role `console`, then Linux (`linux`:
  # Image, DTB, initramfs.cpio) pushed by the coyote-nix boot tool. `identity =
  # { bar; offset; words; }` (`words`: a file of comma-separated hex words) must
  # read back from the BAR after programming, before anything else touches the
  # image.
  mkHardwareTest =
    {
      name,
      board,
      images,
      applications,
      partials,
      steps,
      drivers ? { },
      sourceEndpoint ? 100,
      qshell ? qshellHost,
      tools ? boardTools,
      toolEnv ? boardToolEnv board,
      facts ? factsFile,
    }:
    let
      spec = {
        inherit name board steps;
        source_endpoint = sourceEndpoint;
        images = lib.mapAttrs (
          _: i:
          let
            package = i.example.images.${i.image};
          in
          {
            package = "${package}";
            pdi = i.pdi or "${package}/bitstreams/cyt_top.pdi";
            verdict = "${i.example}/timing/${i.image}.json";
            regions = i.regions or 1;
            # "board", or "partner" for the far end of a peer link.
            role = i.role or "board";
            driver = i.driver or true;
            # The image runs QShell (qshell control-status after the driver).
            control = i.control or (i.driver or true);
            apu =
              if i ? apu then
                {
                  linux = "${i.apu.linux}";
                  boot_tool = lib.getExe i.apu.bootTool;
                  mailbox = i.apu.mailbox or 16;
                  console = i.apu.console or "uart0";
                  prompt = i.apu.prompt or "coyote-a72:";
                  uboot_prompt = i.apu.ubootPrompt or "Versal>";
                }
              else
                null;
            identity =
              if i ? identity then
                {
                  bar = i.identity.bar;
                  offset = i.identity.offset;
                  words = "${i.identity.words}";
                }
              else
                null;
            # QDMA error bits this image is known to raise, as exact register
            # values ({ C2H_ERR_STAT = "0x40"; }): reported, not stopping.
            qdma_known = i.qdmaKnown or { };
          }
        ) images;
        applications = lib.mapAttrs (_: a: {
          syndrome_schema = a.syndromeSchema;
          correction_schema = a.correctionSchema;
          response_bound = a.responseBound;
          requests = "${a.requests}";
          expected = "${a.expected}";
        }) applications;
        partials = map (p: {
          inherit (p) image region application;
          pdi = p.pdi or "${p.package}/bitstreams/config_0/vfpga_c0_${toString p.region}.pdi";
        }) partials;
        drivers = lib.mapAttrs (_: d: "${d}") drivers;
      };
      plan = pkgs.runCommand "qshell-hardware-test-${name}-plan" { nativeBuildInputs = [ python ]; } ''
        python3 -I ${toolsDir}/plan.py ${pkgs.writeText "${name}-spec.json" (builtins.toJSON spec)} "$out"
      '';
    in
    pkgs.writeShellApplication {
      name = "qshell-hardware-test-${name}";
      runtimeInputs = [
        python
        qshell
        pkgs.kmod
        pkgs.openssh
        pkgs.pciutils
      ]
      ++ tools;
      text = ''
        export QSHELL_HARDWARE_TEST_PLAN=${plan}/plan.json
        export QSHELL_HARDWARE_TEST_FACTS=${facts}
        ${lib.concatStrings (lib.mapAttrsToList (n: v: "export ${n}=${lib.escapeShellArg v}\n") toolEnv)}
        # Passed on to board tools on other hosts.
        export QSHELL_HARDWARE_TEST_TOOL_ENV=${lib.escapeShellArg (lib.concatStringsSep " " (lib.attrNames toolEnv))}
        QSHELL_HARDWARE_TEST_SELF=$(readlink -f "$0")
        export QSHELL_HARDWARE_TEST_SELF
        exec python3 -I ${toolsDir}/run.py "$@"
      '';
      derivationArgs.passthru = { inherit plan spec; };
    };
in
{
  inherit
    mkExample
    mkHardwareTest
    timingVerdict
    factsFile
    ;
}
