# Verilator tests of the resident service's stream paths: slot routing, record
# latency, the peer transport and Coyote's per-application host wrappers.
q:
let
  inherit (q)
    coyoteRoot
    lib
    pkgs
    ;

  mkVerilatorCheck = import ./verilator.nix { inherit pkgs lib; };

  coyotePackages = "${coyoteRoot}/hw/hdl/pkg";
  control = name: "hw/src/control/hdl/qshell_${name}.sv";
  shell = name: "hw/src/shell/hdl/qshell_${name}.sv";
  residentService = [
    "hw/tests/qshell_slot_test_pkg.sv"
    "${coyotePackages}/axi_intf.sv"
    (control "route_config")
    (control "frame_config")
    (shell "correction_ownership")
    "hw/src/abi/hdl/qshell_record_first_beat.sv"
    (control "control_target")
  ]
  ++ map shell [
    "event_counter_bank"
    "latency_statistics"
    "route_dispatcher"
    "record_scheduler"
    "correction_router"
    "pauli_frame_store"
    "residual_syndromes"
    "pauli_frame_commit"
    "slot_boundary_trace"
    "slot_boundary_trace_fifo"
    "slot_link"
    "stream_skid_stage"
    "dynamic_service"
  ]
  ++ [ "hw/src/app/service/hdl/qshell_loopback_service.sv" ];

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
  admissionFlags = mode: [
    "-GADMISSION_LATENCY=${admissionConstant "${mode}_scheduler_latency_cycles"}"
    "-GADMISSION_GAP=${admissionConstant "${mode}_scheduler_record_gap_cycles"}"
  ];

  # The resident service with loopback applications in `regions` regions
  # around `testbench`; `runs` are the plusargs of each run.
  mkResidentStreamCheck =
    {
      name,
      testbench,
      headers ? [ ],
      regionCounts ? [ 2 ],
      flags ? [ ],
      runs ? [ [ ] ],
    }:
    mkVerilatorCheck {
      inherit name;
      headers = [ "hw/src/abi/hdl/qshell_abi_generated.svh" ] ++ headers;
      builds = map (regions: {
        flags = [
          "-Wno-MULTIDRIVEN"
          "-DN_REGIONS=${toString regions}"
        ]
        ++ lib.optional (regions == 3 || regions == 5) "-DTEST_REGIONS_${toString regions}"
        ++ flags;
        includes = [
          coyotePackages
          "hw/src/abi/hdl"
          "hw/tests"
        ];
        files = residentService ++ [ "hw/tests/${testbench}" ];
        inherit runs;
      }) regionCounts;
    };

  # A device-free test script of hw/tests with the pinned Coyote source.
  mkCoyotePathCheck =
    name: scripts: verilator:
    pkgs.runCommand name {
      nativeBuildInputs = [
        pkgs.coreutils
        pkgs.diffutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.gnumake
        pkgs.python3
        pkgs.stdenv.cc
        verilator
      ];
      COYOTE_ROOT = coyoteRoot;
      src = lib.fileset.toSource {
        root = ../..;
        fileset = ../../hw;
      };
    } (lib.concatMapStrings (script: "bash $src/hw/tests/${script}\n") scripts + "touch $out\n");
in
{
  qshell-slot-routing = mkResidentStreamCheck {
    name = "qshell-slot-routing-systemverilog-check";
    testbench = "qshell_slot_routing_tb.sv";
    regionCounts = [
      2
      3
      5
    ];
    # Unsplit C++ functions: Verilator 5.040 loses the sync variable of a
    # fork in a task inlined into a split function.
    flags = [
      "--output-split-cfuncs"
      "0"
    ];
    runs = [
      [ ]
      [ "+STALE_TAIL_ONLY" ]
      [ "+RESET_TAIL_ONLY" ]
    ];
  };

  qshell-record-latency = mkResidentStreamCheck {
    name = "qshell-record-latency-systemverilog-check";
    testbench = "qshell_record_latency_tb.sv";
    headers = [ "hw/tests/qshell_record_latency_baseline.svh" ];
    regionCounts = [
      2
      3
      5
    ];
    flags = admissionFlags "exclusive";
  };

  qshell-record-latency-shared = mkResidentStreamCheck {
    name = "qshell-record-latency-shared-systemverilog-check";
    testbench = "qshell_record_latency_tb.sv";
    headers = [ "hw/tests/qshell_record_latency_baseline.svh" ];
    regionCounts = [
      2
      3
      5
    ];
    flags = [ "-GSHARED_SCHEDULER=1" ] ++ admissionFlags "shared";
  };

  qshell-stream-skid-stage = mkVerilatorCheck {
    name = "qshell-stream-skid-stage-check";
    builds =
      map
        (recordLock: {
          flags = [ "-GRECORD_LOCK=${toString recordLock}" ];
          files = [
            (shell "stream_skid_stage")
            "hw/tests/qshell_stream_skid_stage_tb.sv"
          ];
        })
        [
          0
          1
        ];
  };

  # QShell round trip over the Coyote Aurora peer transport, against a
  # behavioral model of two Aurora cores and a cable.
  qshell-peer-path = mkCoyotePathCheck "qshell-peer-path-check" [
    "run_qshell_peer_path_test.sh"
  ] pkgs.verilator;

  qshell-packed-coyote-path = mkCoyotePathCheck "qshell-packed-coyote-path-check" [
    "run_qshell_packed_coyote_path_test.sh"
  ] pkgs.verilator;

  # QShell with three regions behind Coyote's real per-application host
  # wrappers: credited wrappers stall, forwarding wrappers return every
  # correction of each packed batch. With one region and legacy return,
  # both wrappers return every correction under random backpressure.
  qshell-multislot-coyote-path = mkCoyotePathCheck "qshell-multislot-coyote-path-check" [
    "run_qshell_multislot_coyote_path_test.sh"
  ] pkgs.verilator;

  qshell-packed-return-parity = mkCoyotePathCheck "qshell-packed-return-parity-check" [
    "run_qshell_control_return_modes_test.sh"
    "run_qshell_record_latency_parity_test.sh"
  ] pkgs.verilator;
}
