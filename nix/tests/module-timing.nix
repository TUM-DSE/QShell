# The module timing flows: Tcl scripts parse, their helpers pass their unit
# test, and every timing top elaborates.
q:
let
  inherit (q)
    lib
    pkgs
    ;

  mkVerilatorCheck = import ./verilator.nix { inherit pkgs lib; };
  timing = ../../hw/timing;
  shell = name: "hw/src/shell/hdl/qshell_${name}.sv";
  dispatcher = [
    "hw/src/control/hdl/qshell_route_config.sv"
    (shell "correction_ownership")
    "hw/src/abi/hdl/qshell_record_first_beat.sv"
    (shell "event_counter_bank")
    (shell "latency_statistics")
  ];
  lint = top: files: {
    mode = "lint";
    inherit top files;
    includes = [ "hw/src/abi/hdl" ];
  };
in
{
  qshell-module-timing-tcl =
    pkgs.runCommand "qshell-module-timing-tcl-contract" { nativeBuildInputs = [ pkgs.tcl ]; }
      ''
        for script in ${timing}/analyze_module.tcl ${timing}/place_module.tcl; do
          echo "if {![info complete [read [open $script]]]} { exit 1 }" | tclsh
        done
        tclsh ${timing}/tests/synthesis_analysis_helpers_test.tcl \
          ${timing}/synthesis_analysis_helpers.tcl
        touch $out
      '';

  qshell-module-timing-wrappers = mkVerilatorCheck {
    name = "qshell-module-timing-wrapper-check";
    headers = [ "hw/src/abi/hdl/qshell_abi_generated.svh" ];
    builds = [
      (lint "qshell_correction_router_timing_top" (
        dispatcher
        ++ [
          (shell "correction_router")
          "hw/timing/qshell_correction_router_timing_top.sv"
        ]
      ))
      (lint "qshell_latency_statistics_timing_top" [
        (shell "latency_statistics")
        "hw/timing/qshell_latency_statistics_timing_top.sv"
      ])
      (lint "qshell_route_dispatcher_timing_top" (
        dispatcher
        ++ [
          (shell "route_dispatcher")
          "hw/timing/qshell_route_dispatcher_timing_top.sv"
        ]
      ))
      (lint "qshell_record_scheduler" [
        (shell "latency_statistics")
        (shell "record_scheduler")
      ])
    ];
  };
}
