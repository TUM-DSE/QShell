# Sliding-window decoding through the resident QShell RTL: the Verilator
# testbench (with and without residual-syndrome forwarding), the Python
# environment of the software decoder (Stim, qLDPC SI1000, PyMatching), the
# experiment command and its check.
{
  pkgs,
  lib,
  coyoteRoot,
  uv2nix,
  pyproject-nix,
  pyproject-build-systems,
}:
let
  python =
    let
      workspace = uv2nix.lib.workspace.loadWorkspace {
        workspaceRoot = ../tools/windowed-decoding;
      };
      overlay = workspace.mkPyprojectOverlay { sourcePreference = "wheel"; };
      pythonSet =
        (pkgs.callPackage pyproject-nix.build.packages { python = pkgs.python312; }).overrideScope
          (
            lib.composeManyExtensions [
              pyproject-build-systems.overlays.default
              overlay
              (final: prev: {
                # Sinter ships only a source distribution.
                sinter = prev.sinter.overrideAttrs (old: {
                  nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.setuptools ];
                });
                # Numba's wheel links against oneTBB.
                numba = prev.numba.overrideAttrs (old: {
                  buildInputs = (old.buildInputs or [ ]) ++ [ (pkgs.tbb_2022 or pkgs.tbb_2022_0) ];
                });
              })
            ]
          );
    in
    pythonSet.mkVirtualEnv "qshell-windowed-decoding-env" workspace.deps.default;

  source = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../hw/src/abi/hdl/qshell_abi_generated.svh
      ../hw/src/abi/hdl/qshell_record_first_beat.sv
      ../hw/src/control/hdl/qshell_route_config.sv
      ../hw/src/control/hdl/qshell_frame_config.sv
      ../hw/src/control/hdl/qshell_control_target.sv
      ../hw/src/shell/hdl
      ../hw/tests/qshell_slot_test_pkg.sv
      ../hw/tests/qshell_windowed_decoding_tb.sv
      ../hw/tests/qshell_windowed_decoding_peer.cpp
    ];
  };

  # Two regions serve the directed test; one region is the single-region
  # V80 shell, whose peer runs are the reference of hardware runs.
  mkSimulator =
    {
      forwarding,
      regions ? 2,
    }:
    pkgs.stdenv.mkDerivation {
      pname =
        "qshell-windowed-decoding-sim"
        + lib.optionalString (!forwarding) "-without-forwarding"
        + lib.optionalString (regions == 1) "-single-region";
      version = "0.1.0";
      src = source;
      nativeBuildInputs = [
        pkgs.verilator
        pkgs.python3
      ];
      buildPhase = ''
        runHook preBuild
        hdl=hw/src/shell/hdl
        verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
          -Wno-lint -Wno-style -j "$NIX_BUILD_CORES" \
          -DN_REGIONS=${toString regions} -DRESIDUAL_FORWARDING=${if forwarding then "1" else "0"} \
          -I${coyoteRoot}/hw/hdl/pkg -Ihw/src/abi/hdl -Ihw/tests \
          hw/tests/qshell_slot_test_pkg.sv ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
          hw/src/control/hdl/qshell_route_config.sv \
          hw/src/control/hdl/qshell_frame_config.sv \
          $hdl/qshell_correction_ownership.sv \
          hw/src/abi/hdl/qshell_record_first_beat.sv \
          hw/src/control/hdl/qshell_control_target.sv \
          $hdl/qshell_event_counter_bank.sv $hdl/qshell_latency_statistics.sv \
          $hdl/qshell_route_dispatcher.sv $hdl/qshell_record_scheduler.sv \
          $hdl/qshell_correction_router.sv $hdl/qshell_pauli_frame_store.sv \
          $hdl/qshell_residual_syndromes.sv $hdl/qshell_pauli_frame_commit.sv \
          $hdl/qshell_slot_boundary_trace.sv $hdl/qshell_slot_boundary_trace_fifo.sv \
          $hdl/qshell_slot_link.sv $hdl/qshell_stream_skid_stage.sv \
          $hdl/qshell_dynamic_service.sv \
          hw/tests/qshell_windowed_decoding_tb.sv \
          hw/tests/qshell_windowed_decoding_peer.cpp
        runHook postBuild
      '';
      installPhase = ''
        install -Dm755 obj_dir/Vtb $out/bin/qshell-windowed-decoding-sim
      '';
    };

  simulator = mkSimulator { forwarding = true; };
  simulatorWithoutForwarding = mkSimulator { forwarding = false; };
  simulatorSingleRegion = mkSimulator {
    forwarding = true;
    regions = 1;
  };

  experiment = pkgs.writeShellApplication {
    name = "qshell-windowed-decoding";
    runtimeInputs = [ python ];
    text = ''
      # qLDPC's numba kernels cache compiled code next to a writable root.
      export NUMBA_CACHE_DIR="''${NUMBA_CACHE_DIR:-''${TMPDIR:-/tmp}/numba}"
      exec python3 -I ${../tools/windowed-decoding/windowed_decoding.py} \
        --simulator ${simulator}/bin/qshell-windowed-decoding-sim "$@"
    '';
  };

  # Directed residual-forwarding checks on both shell builds, then a short
  # memory experiment through the RTL: every shot must match the software
  # shell model, and forwarding must beat windows without it.
  check =
    pkgs.runCommand "qshell-windowed-decoding-check"
      {
        nativeBuildInputs = [
          python
          pkgs.jq
        ];
      }
      ''
        export HOME="$TMPDIR" NUMBA_CACHE_DIR="$TMPDIR/numba"
        ${simulator}/bin/qshell-windowed-decoding-sim | tee directed.log
        grep -q 'QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=1' directed.log
        ${simulatorWithoutForwarding}/bin/qshell-windowed-decoding-sim | tee directed0.log
        grep -q 'QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=0' directed0.log
        python3 -I ${../tools/windowed-decoding/windowed_decoding.py} \
          --distance 3 --rounds 12 --p 0.004 --shots 400 --seed 7 \
          --simulator ${simulator}/bin/qshell-windowed-decoding-sim \
          --output report.json
        jq -e '[.rtl[] | .software_mismatches] | all(. == 0)' report.json
        jq -e '(.results | map({(.mode): .failures}) | add) as $f
               | $f.forward < $f.noforward' report.json
        install -Dm644 report.json $out/report.json
      '';
in
{
  inherit
    python
    simulator
    simulatorWithoutForwarding
    simulatorSingleRegion
    experiment
    check
    ;
}
