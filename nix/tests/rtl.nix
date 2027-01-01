# Verilator testbenches and C++ reference-model comparisons of the QShell RTL
# modules, one check per module.
q:
let
  inherit (q)
    coyoteRoot
    lib
    pkgs
    ;

  mkVerilatorCheck = import ./verilator.nix { inherit pkgs lib; };

  abi = "hw/src/abi/hdl";
  abiHeader = "${abi}/qshell_abi_generated.svh";
  firstBeat = "${abi}/qshell_record_first_beat.sv";
  control = name: "hw/src/control/hdl/qshell_${name}.sv";
  shell = name: "hw/src/shell/hdl/qshell_${name}.sv";
  test = name: "hw/tests/qshell_${name}";
  coyotePackages = "${coyoteRoot}/hw/hdl/pkg";
  # The C++ reference model the model test benches compare against.
  referenceModel = {
    files = [
      "src/abi.cpp"
      "src/reference_model.cpp"
    ];
    headers = [
      "include/qshell/abi.hpp"
      "include/qshell/qshell_abi_generated.hpp"
      "include/qshell/reference_model.hpp"
    ];
  };

  dispatcher = [
    (control "route_config")
    (shell "correction_ownership")
    firstBeat
    (shell "event_counter_bank")
    (shell "latency_statistics")
    (shell "route_dispatcher")
  ];
  correction = dispatcher ++ [ (shell "correction_router") ];
  scheduler = [
    (shell "latency_statistics")
    (shell "record_scheduler")
  ];
  frameCommit = [
    (control "frame_config")
    (shell "pauli_frame_store")
    (shell "residual_syndromes")
    (shell "pauli_frame_commit")
  ];
  modelTest = top: files: {
    mode = "model";
    top = "qshell_${top}_model_top";
    includes = [ abi ];
    files = files ++ [
      "${test top}_model_top.sv"
      "${test top}_model_test.cpp"
    ];
  };
in
{
  abi-systemverilog = mkVerilatorCheck {
    name = "qshell-abi-systemverilog-check";
    headers = [
      abiHeader
      (test "golden_fixtures.svh")
    ];
    builds = [
      {
        includes = [
          abi
          "hw/tests"
        ];
        files = [
          firstBeat
          "${abi}/qshell_record_parser.sv"
          (test "record_parser_tb.sv")
        ];
      }
    ];
  };

  qshell-loopback-service = mkVerilatorCheck {
    name = "qshell-loopback-service-systemverilog-check";
    headers = [
      abiHeader
      "hw/src/app/service/hdl/qshell_loopback_service.sv"
    ];
    builds = [
      {
        flags = [ "--assert" ];
        includes = [
          abi
          "hw/src/app/service/hdl"
        ];
        files = [ (test "loopback_service_tb.sv") ];
      }
    ];
  };

  qshell-route-dispatcher = mkVerilatorCheck {
    name = "qshell-route-dispatcher-systemverilog-check";
    headers = [ abiHeader ] ++ referenceModel.headers;
    builds = [
      {
        includes = [ abi ];
        files = dispatcher ++ [ (test "route_dispatcher_tb.sv") ];
      }
      (modelTest "route_dispatcher" (dispatcher ++ referenceModel.files))
    ];
  };

  qshell-record-scheduler = mkVerilatorCheck {
    name = "qshell-record-scheduler-systemverilog-check";
    inherit (referenceModel) headers;
    builds = [
      {
        files = [
          (shell "latency_statistics")
          (test "latency_statistics_tb.sv")
        ];
      }
      { files = scheduler ++ [ (test "record_scheduler_tb.sv") ]; }
      (modelTest "record_scheduler" (scheduler ++ referenceModel.files))
    ];
  };

  qshell-correction-validator = mkVerilatorCheck {
    name = "qshell-correction-validator-systemverilog-check";
    headers = [ abiHeader ] ++ referenceModel.headers;
    builds = [
      {
        includes = [ abi ];
        files = correction ++ [ (test "correction_validator_tb.sv") ];
      }
      (modelTest "correction" (correction ++ referenceModel.files))
    ];
  };

  qshell-pauli-frame-store = mkVerilatorCheck {
    name = "qshell-pauli-frame-store-systemverilog-check";
    builds = [
      {
        files = [
          (shell "pauli_frame_store")
          (test "pauli_frame_store_tb.sv")
        ];
      }
    ];
  };

  qshell-pauli-frame-commit = mkVerilatorCheck {
    name = "qshell-pauli-frame-commit-systemverilog-check";
    headers = [ abiHeader ];
    builds = [
      {
        includes = [ abi ];
        files = frameCommit ++ [ (test "pauli_frame_commit_tb.sv") ];
      }
    ];
  };

  qshell-slot-boundary-trace = mkVerilatorCheck {
    name = "qshell-slot-boundary-trace-systemverilog-check";
    builds =
      map
        (testbench: {
          files = [
            (shell "slot_boundary_trace")
            (shell "slot_boundary_trace_fifo")
            (test "${testbench}.sv")
          ];
        })
        [
          "slot_boundary_trace_tb"
          "slot_boundary_trace_fifo_tb"
        ];
  };

  qshell-service-lifecycle = mkVerilatorCheck {
    name = "qshell-service-lifecycle-systemverilog-check";
    headers = [ abiHeader ];
    builds = [
      {
        flags = [ "-Wno-MULTIDRIVEN" ];
        includes = [
          coyotePackages
          abi
        ];
        files = [
          (test "control_test_pkg.sv")
          "${coyotePackages}/axi_intf.sv"
          (control "route_config")
          (control "frame_config")
          (control "control_target")
          (test "service_lifecycle_tb.sv")
        ];
      }
    ];
  };

  qshell-control-systemverilog = mkVerilatorCheck {
    name = "qshell-control-systemverilog-check";
    headers = [ abiHeader ];
    builds = [
      {
        # A shell identity whose words differ, as a shell build defines it.
        flags = [
          "-Wno-MULTIDRIVEN"
          (
            "+define+QSHELL_SHELL_IDENTITY="
            + "f0e1d2c3b4a5968778695a4b3c2d1e0f00112233445566778899aabbccddeeff"
          )
        ];
        includes = [
          coyotePackages
          abi
        ];
        files = [
          (test "control_test_pkg.sv")
          "${coyotePackages}/axi_intf.sv"
          (control "route_config")
          (control "frame_config")
          (shell "correction_ownership")
          firstBeat
          (control "control_target")
          (shell "event_counter_bank")
          (shell "latency_statistics")
          (shell "route_dispatcher")
          (shell "record_scheduler")
          (shell "round_router")
          (shell "correction_router")
        ]
        ++ map shell [
          "pauli_frame_store"
          "residual_syndromes"
          "pauli_frame_commit"
          "slot_boundary_trace"
          "slot_boundary_trace_fifo"
          "slot_link"
          "stream_skid_stage"
          "dynamic_service"
        ]
        ++ [ (test "control_target_tb.sv") ];
      }
    ];
  };
}
