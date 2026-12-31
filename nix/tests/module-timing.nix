# Module timing flows.
q:
let
  inherit (q)
    lib
    pkgs
    qshellModuleSynthesisPolicy
    qshellModuleTimingMutatedCorrection
    qshellModuleTimingPackages
    qshellModuleTimingRetunedLatency
    ;

  moduleTimingTclContractCheck =
    pkgs.runCommand "qshell-module-timing-tcl-contract"
      {
        nativeBuildInputs = [
          pkgs.gnugrep
          pkgs.tcl
        ];
        script = ../../hw/timing/analyze_module.tcl;
        placementScript = ../../hw/timing/place_module.tcl;
        helpers = ../../hw/timing/synthesis_analysis_helpers.tcl;
        helperTest = ../../hw/timing/tests/synthesis_analysis_helpers_test.tcl;
      }
      ''
        tclsh <<'EOF'
        foreach path [list $::env(script) $::env(placementScript)] {
            set fd [open $path r]
            set contents [read $fd]
            close $fd
            if {![info complete $contents]} {
                puts stderr "module timing Tcl is not syntactically complete: $path"
                exit 1
            }
        }
        foreach {valid expected} {true true false false} {
            set rendered [expr {$valid ? "true" : "false"}]
            if {$rendered ne $expected} {
                puts stderr "module timing JSON boolean expression is invalid"
                exit 1
            }
        }
        EOF
        tclsh "$helperTest" "$helpers" \
          | grep -F 'QSHELL_MODULE_SYNTHESIS_HELPERS_PASS' >/dev/null
        grep -F 'set_property include_dirs' "$script" >/dev/null
        grep -F '[current_fileset]' "$script" >/dev/null
        grep -F 'read_verilog -sv' "$script" >/dev/null
        if grep -E 'read_verilog.*-include_dirs' "$script"; then
          echo 'read_verilog uses unsupported -include_dirs instead of the fileset property' >&2
          exit 1
        fi
        grep -F 'synth_design -mode out_of_context' "$script" >/dev/null
        grep -F 'report_timing_summary -return_string' "$script" >/dev/null
        grep -F 'report_utilization -hierarchical' "$script" >/dev/null
        grep -F 'report_high_fanout_nets' "$script" >/dev/null
        grep -F 'assessmentScope' "$script" >/dev/null
        grep -F 'module-out-of-context' "$script" >/dev/null
        grep -F 'open_checkpoint' "$placementScript" >/dev/null
        grep -F 'opt_design' "$placementScript" >/dev/null
        grep -F 'place_design' "$placementScript" >/dev/null
        grep -F 'module-out-of-context-placement' "$placementScript" >/dev/null
        if grep -E '^[[:space:]]*(route_design|write_bitstream|write_device_image)([[:space:]]|$)' \
             "$placementScript"; then
          echo 'module placement flow contains a forbidden route/image command' >&2
          exit 1
        fi
        if grep -F '? \"true\" : \"false\"' "$script"; then
          echo 'module timing flow escapes quotes inside a braced Tcl expression' >&2
          exit 1
        fi
        if grep -E '^[[:space:]]*(link_design|opt_design|place_design|phys_opt_design|route_design|write_bitstream|write_device_image)([[:space:]]|$)' \
          "$script"; then
          echo 'module timing flow contains a forbidden implementation command' >&2
          exit 1
        fi
        touch "$out"
      '';

  moduleTimingWrapperCheck =
    pkgs.runCommand "qshell-module-timing-wrapper-check"
      {
        nativeBuildInputs = [ pkgs.verilator ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/abi/hdl/qshell_record_first_beat.sv
            ../../hw/src/control/hdl/qshell_route_config.sv
            ../../hw/src/shell/hdl/qshell_correction_ownership.sv
            ../../hw/src/shell/hdl/qshell_event_counter_bank.sv
            ../../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../../hw/src/shell/hdl/qshell_correction_router.sv
            ../../hw/src/shell/hdl/qshell_route_dispatcher.sv
            ../../hw/src/shell/hdl/qshell_record_scheduler.sv
            ../../hw/timing/qshell_correction_router_timing_top.sv
            ../../hw/timing/qshell_latency_statistics_timing_top.sv
            ../../hw/timing/qshell_route_dispatcher_timing_top.sv
          ];
        };
      }
      ''
        common=(
          -Wno-fatal
          --lint-only
          -I"$src/hw/src/abi/hdl"
        )
        verilator "''${common[@]}" \
          --top-module qshell_correction_router_timing_top \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
          "$src/hw/timing/qshell_correction_router_timing_top.sv"
        verilator "''${common[@]}" \
          --top-module qshell_latency_statistics_timing_top \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/timing/qshell_latency_statistics_timing_top.sv"
        verilator "''${common[@]}" \
          --top-module qshell_route_dispatcher_timing_top \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/timing/qshell_route_dispatcher_timing_top.sv"
        verilator "''${common[@]}" \
          --top-module qshell_record_scheduler \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
        touch "$out"
      '';

  moduleTimingPackageApiCheck =
    assert qshellModuleTimingPackages.correction-router.policy == qshellModuleSynthesisPolicy;
    assert qshellModuleTimingPackages.latency-statistics.top == "qshell_latency_statistics_timing_top";
    assert qshellModuleTimingPackages.route-dispatcher.top == "qshell_route_dispatcher_timing_top";
    assert qshellModuleTimingPackages.record-scheduler.top == "qshell_record_scheduler";
    assert
      qshellModuleTimingPackages.latency-statistics.raw.drvPath
      == qshellModuleTimingRetunedLatency.raw.drvPath;
    assert
      qshellModuleTimingPackages.latency-statistics.analysis.drvPath
      != qshellModuleTimingRetunedLatency.analysis.drvPath;
    assert
      qshellModuleTimingPackages.correction-router.raw.drvPath
      != qshellModuleTimingMutatedCorrection.raw.drvPath;
    pkgs.runCommand "qshell-module-timing-package-api" { } ''
      correction_source=${qshellModuleTimingPackages.correction-router.source}
      latency_source=${qshellModuleTimingPackages.latency-statistics.source}
      route_source=${qshellModuleTimingPackages.route-dispatcher.source}
      scheduler_source=${qshellModuleTimingPackages.record-scheduler.source}

      test -f "$correction_source/src/shell/hdl/qshell_correction_router.sv"
      test ! -e "$correction_source/src/shell/hdl/qshell_route_dispatcher.sv"
      test ! -e "$correction_source/src/shell/hdl/qshell_record_scheduler.sv"
      test -f "$latency_source/src/shell/hdl/qshell_latency_statistics.sv"
      test ! -e "$latency_source/src/shell/hdl/qshell_correction_router.sv"
      test ! -e "$latency_source/src/shell/hdl/qshell_route_dispatcher.sv"
      test ! -e "$latency_source/src/shell/hdl/qshell_record_scheduler.sv"
      test -f "$route_source/src/shell/hdl/qshell_route_dispatcher.sv"
      test ! -e "$route_source/src/shell/hdl/qshell_correction_router.sv"
      test ! -e "$route_source/src/shell/hdl/qshell_record_scheduler.sv"
      test -f "$scheduler_source/src/shell/hdl/qshell_latency_statistics.sv"
      test -f "$scheduler_source/src/shell/hdl/qshell_record_scheduler.sv"
      test ! -e "$scheduler_source/src/shell/hdl/qshell_correction_router.sv"
      test ! -e "$scheduler_source/src/shell/hdl/qshell_route_dispatcher.sv"
      mkdir -p "$out"
      cat > "$out/contract" <<'EOF'
      Focused source closures exclude unrelated resident modules.
      Representative correction-router mutation changes only its raw derivation.
      Policy changes preserve raw Vivado evidence and reclassify separately.
      EOF
    '';
in
{
  inherit
    moduleTimingTclContractCheck
    moduleTimingWrapperCheck
    moduleTimingPackageApiCheck
    ;
}
