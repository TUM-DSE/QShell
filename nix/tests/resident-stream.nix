# Verilator tests of the resident service's stream paths.
q:
let
  inherit (q)
    coyotePathVerilator
    coyoteRoot
    lib
    pkgs
    ;

  # A constant of the host admission model, which the record-latency test
  # holds the RTL to.
  admissionConstant =
    name:
    let
      lines = lib.splitString "\n" (builtins.readFile ../../include/qshell/reference_model.hpp);
      values = lib.concatMap (
        line:
        let
          m = builtins.match " *inline constexpr std::size_t ${name} = ([0-9]+);" line;
        in
        if m == null then [ ] else m
      ) lines;
    in
    assert lib.length values == 1;
    builtins.head values;
  admissionParameters =
    mode:
    "-GADMISSION_LATENCY=${admissionConstant "${mode}_scheduler_latency_cycles"}"
    + " -GADMISSION_GAP=${admissionConstant "${mode}_scheduler_record_gap_cycles"}";

  mkResidentStreamCheck =
    {
      name,
      testbench,
      supportFiles ? [ ],
      regionCounts ? [ 2 ],
      testParameters ? "",
      extraRuns ? [ ],
    }:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions (
            [
              ../../hw/src/abi/hdl/qshell_abi_generated.svh
              ../../hw/src/abi/hdl/qshell_record_first_beat.sv
              ../../hw/src/control/hdl/qshell_route_config.sv
              ../../hw/src/control/hdl/qshell_frame_config.sv
              ../../hw/src/control/hdl/qshell_control_target.sv
              ../../hw/src/shell/hdl/qshell_correction_ownership.sv
              ../../hw/src/shell/hdl/qshell_event_counter_bank.sv
              ../../hw/src/shell/hdl/qshell_latency_statistics.sv
              ../../hw/src/shell/hdl/qshell_route_dispatcher.sv
              ../../hw/src/shell/hdl/qshell_record_scheduler.sv
              ../../hw/src/shell/hdl/qshell_correction_router.sv
              ../../hw/src/shell/hdl/qshell_pauli_frame_store.sv
              ../../hw/src/shell/hdl/qshell_residual_syndromes.sv
              ../../hw/src/shell/hdl/qshell_pauli_frame_commit.sv
              ../../hw/src/shell/hdl/qshell_dynamic_service.sv
              ../../hw/src/shell/hdl/qshell_slot_link.sv
              ../../hw/src/shell/hdl/qshell_stream_skid_stage.sv
              ../../hw/src/shell/hdl/qshell_slot_boundary_trace.sv
              ../../hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
              ../../hw/src/app/service/hdl/qshell_loopback_service.sv
              ../../hw/tests/qshell_slot_test_pkg.sv
              testbench
            ]
            ++ supportFiles
          );
        };
      }
      ''
        for regions in ${lib.concatMapStringsSep " " toString regionCounts}; do
          rm -rf obj_dir
          verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
            -j "$NIX_BUILD_CORES" -DN_REGIONS=$regions ${testParameters} \
            $(if [ "$regions" = 3 ]; then echo -DTEST_REGIONS_3; fi) \
            $(if [ "$regions" = 5 ]; then echo -DTEST_REGIONS_5; fi) \
            -I${coyoteRoot}/hw/hdl/pkg \
            -I"$src/hw/src/abi/hdl" \
            -I"$src/hw/tests" \
            "$src/hw/tests/qshell_slot_test_pkg.sv" \
            ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
            "$src/hw/src/control/hdl/qshell_route_config.sv" \
            "$src/hw/src/control/hdl/qshell_frame_config.sv" \
            "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
            "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
            "$src/hw/src/control/hdl/qshell_control_target.sv" \
            "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
            "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
            "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
            "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
            "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
            "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
            "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
            "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
            "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
            "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
            "$src/hw/src/shell/hdl/qshell_slot_link.sv" \
            "$src/hw/src/shell/hdl/qshell_stream_skid_stage.sv" \
            "$src/hw/src/shell/hdl/qshell_dynamic_service.sv" \
            "$src/hw/src/app/service/hdl/qshell_loopback_service.sv" \
            "$src/hw/tests/${builtins.baseNameOf testbench}"
          ./obj_dir/Vtb
          ${lib.concatMapStringsSep "\n" (plusarg: "./obj_dir/Vtb ${plusarg}") extraRuns}
        done
        touch "$out"
      '';

  # QShell round trip over the Coyote Aurora peer transport, against a
  # behavioral model of two Aurora cores and a cable.
  peerPathCheck =
    pkgs.runCommand "qshell-peer-path-check"
      {
        nativeBuildInputs = [
          coyotePathVerilator
          pkgs.stdenv.cc
          pkgs.python3
          pkgs.gnumake
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl
            ../../hw/src/control/hdl
            ../../hw/src/shell/hdl
            ../../hw/src/app/service/hdl/qshell_loopback_service.sv
            ../../hw/tests/qshell_peer_test_pkg.sv
            ../../hw/tests/qshell_peer_path_tb.sv
            ../../hw/tests/run_qshell_peer_path_test.sh
          ];
        };
      }
      ''
        cp -r "$src" source
        chmod -R u+w source
        COYOTE_ROOT=${coyoteRoot} bash source/hw/tests/run_qshell_peer_path_test.sh | tee log
        grep -q '^PASS qshell_peer_path_tb' log
        touch "$out"
      '';

  streamSkidStageCheck =
    pkgs.runCommand "qshell-stream-skid-stage-check"
      {
        nativeBuildInputs = [
          pkgs.verilator
          pkgs.stdenv.cc
          pkgs.python3
        ];
      }
      ''
        for record_lock in 0 1; do
          verilator --binary --timing --top-module tb -Wno-fatal \
            -j "$NIX_BUILD_CORES" -GRECORD_LOCK=$record_lock \
            --Mdir obj_$record_lock \
            ${../../hw/src/shell/hdl/qshell_stream_skid_stage.sv} \
            ${../../hw/tests/qshell_stream_skid_stage_tb.sv}
          ./obj_$record_lock/Vtb
        done
        touch "$out"
      '';

  slotRoutingSystemVerilogCheck = mkResidentStreamCheck {
    name = "qshell-slot-routing-systemverilog-check";
    testbench = ../../hw/tests/qshell_slot_routing_tb.sv;
    regionCounts = [
      2
      3
      5
    ];
    extraRuns = [
      "+STALE_TAIL_ONLY"
      "+RESET_TAIL_ONLY"
    ];
  };

  recordLatencySystemVerilogCheck = mkResidentStreamCheck {
    name = "qshell-record-latency-systemverilog-check";
    testbench = ../../hw/tests/qshell_record_latency_tb.sv;
    supportFiles = [ ../../hw/tests/qshell_record_latency_baseline.svh ];
    regionCounts = [
      2
      3
      5
    ];
    testParameters = admissionParameters "exclusive";
  };

  recordLatencySharedSystemVerilogCheck = mkResidentStreamCheck {
    name = "qshell-record-latency-shared-systemverilog-check";
    testbench = ../../hw/tests/qshell_record_latency_tb.sv;
    supportFiles = [ ../../hw/tests/qshell_record_latency_baseline.svh ];
    regionCounts = [
      2
      3
      5
    ];
    testParameters = "-GSHARED_SCHEDULER=1 ${admissionParameters "shared"}";
  };

  packedCoyotePathCheck =
    pkgs.runCommand "qshell-packed-coyote-path-check"
      {
        COYOTE_ROOT = coyoteRoot;
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gnumake
          pkgs.stdenv.cc
          coyotePathVerilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [ ../../hw/tests ];
        };
      }
      ''
        export COYOTE_ROOT=${coyoteRoot}
        bash "$src/hw/tests/run_qshell_packed_coyote_path_test.sh"
        touch "$out"
      '';

  # QShell with three regions behind Coyote's real per-application host
  # wrappers: credited wrappers stall, forwarding wrappers return every
  # correction of each packed batch. With one region and legacy return,
  # both wrappers return every correction under random backpressure.
  multislotCoyotePathCheck =
    pkgs.runCommand "qshell-multislot-coyote-path-check"
      {
        COYOTE_ROOT = coyoteRoot;
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.gnumake
          pkgs.python3
          pkgs.stdenv.cc
          coyotePathVerilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [ ../../hw ];
        };
      }
      ''
        export COYOTE_ROOT=${coyoteRoot}
        bash "$src/hw/tests/run_qshell_multislot_coyote_path_test.sh"
        touch "$out"
      '';

  packedReturnParityCheck =
    pkgs.runCommand "qshell-packed-return-parity-check"
      {
        COYOTE_ROOT = coyoteRoot;
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gnumake
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [ ../../hw ];
        };
      }
      ''
        export COYOTE_ROOT=${coyoteRoot}
        bash "$src/hw/tests/run_qshell_control_return_modes_test.sh"
        bash "$src/hw/tests/run_qshell_record_latency_parity_test.sh"
        touch "$out"
      '';
in
{
  inherit
    mkResidentStreamCheck
    peerPathCheck
    streamSkidStageCheck
    slotRoutingSystemVerilogCheck
    recordLatencySystemVerilogCheck
    recordLatencySharedSystemVerilogCheck
    packedCoyotePathCheck
    multislotCoyotePathCheck
    packedReturnParityCheck
    ;
}
