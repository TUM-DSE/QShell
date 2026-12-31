# Flake checks.
q:
let
  t =
    q
    // import ./configuration.nix q
    // import ./contracts.nix q
    // import ./rtl.nix q
    // import ./resident-stream.nix q
    // import ./package-api.nix q
    // import ./floorplan.nix q
    // import ./module-timing.nix q
    // import ./resident-service-simulation.nix q
    // import ./examples.nix q;
  inherit (t)
    abiGeneratedCheck
    abiSystemVerilogCheck
    buildConfigurationCheck
    contractFormattingCheck
    controlSystemVerilogCheck
    coprocessorStaticSourceRenderCheck
    correctionSystemVerilogCheck
    coyoteNix
    coyotePathVerilator
    coyoteRoot
    coyoteSourceChecks
    decoderCatalogCheck
    decoderContractCheck
    evaluationFigures
    evaluationFixtureResults
    examplesEvaluateCheck
    hardwareTestCheck
    hostForwardConfigurationCheck
    loopbackServiceSystemVerilogCheck
    moduleTimingPackageApiCheck
    moduleTimingTclContractCheck
    moduleTimingWrapperCheck
    multislotCoyotePathCheck
    packedCoyotePathCheck
    packedReturnParityCheck
    paperEvaluationResults
    pauliFrameCommitSystemVerilogCheck
    pauliFrameStoreSystemVerilogCheck
    peerPathCheck
    pkgs
    qdmaWrWrapperSystemVerilogCheck
    qshellEvaluation
    qshellHost
    quickTimecheckAppContractCheck
    recordLatencySharedSystemVerilogCheck
    recordLatencySystemVerilogCheck
    recordSchedulerSynthesisCheck
    recordSchedulerSystemVerilogCheck
    residentServiceControlSimulationCheck
    routeDispatcherSystemVerilogCheck
    serviceLifecycleSystemVerilogCheck
    slotBoundaryTraceSystemVerilogCheck
    slotRoutingSystemVerilogCheck
    streamSkidStageCheck
    twoStagePackageApiCheck
    v80DfxResourceContractCheck
    windowedDecoding
    ;

in
{
  cpp-tests = qshellHost;
  portable-evaluator = qshellEvaluation;
  evaluation-fixture-results = evaluationFixtureResults;
  paper-evaluation-results = paperEvaluationResults;
  evaluation-figures = evaluationFigures;
  build-configuration = buildConfigurationCheck;
  abi-generated = abiGeneratedCheck;
  abi-systemverilog = abiSystemVerilogCheck;
  qshell-loopback-service = loopbackServiceSystemVerilogCheck;
  decoder-contracts = decoderContractCheck;
  contract-formatting = contractFormattingCheck;
  coyote-route-validation = coyoteSourceChecks.routeValidationContract;
  coyote-resident-control-render = coyoteSourceChecks.renderContract;
  coyote-resident-control-splitter = coyoteSourceChecks.splitterSimulation;
  coyote-resident-control-host-api = coyoteSourceChecks.hostApiCompile;
  coyote-qdma-wr-wrapper = qdmaWrWrapperSystemVerilogCheck;
  coyote-qdma-rd-wrapper = coyoteSourceChecks.qdmaReadWrapperSimulation;
  qshell-control-systemverilog = controlSystemVerilogCheck;
  qshell-correction-validator = correctionSystemVerilogCheck;
  qshell-route-dispatcher = routeDispatcherSystemVerilogCheck;
  qshell-record-scheduler = recordSchedulerSystemVerilogCheck;
  qshell-v80-dfx-resource-contract = v80DfxResourceContractCheck;
  qshell-module-timing-tcl = moduleTimingTclContractCheck;
  qshell-module-timing-wrappers = moduleTimingWrapperCheck;
  qshell-pauli-frame-store = pauliFrameStoreSystemVerilogCheck;
  qshell-pauli-frame-commit = pauliFrameCommitSystemVerilogCheck;
  qshell-service-lifecycle = serviceLifecycleSystemVerilogCheck;
  qshell-stream-skid-stage = streamSkidStageCheck;
  qshell-peer-path = peerPathCheck;
  # The pinned Coyote's peer transport behavior and wire contract.
  coyote-peer-transport =
    (coyoteNix.lib.mkCoyoteSourceChecks {
      pkgs = pkgs // {
        verilator = coyotePathVerilator;
      };
      inherit coyoteRoot;
    }).peerTransportSimulation;
  qshell-slot-routing = slotRoutingSystemVerilogCheck;
  qshell-slot-boundary-trace = slotBoundaryTraceSystemVerilogCheck;
  qshell-record-latency = recordLatencySystemVerilogCheck;
  qshell-record-latency-shared = recordLatencySharedSystemVerilogCheck;
  qshell-packed-coyote-path = packedCoyotePathCheck;
  qshell-multislot-coyote-path = multislotCoyotePathCheck;
  qshell-packed-return-parity = packedReturnParityCheck;
  qshell-windowed-decoding = windowedDecoding.check;
  coyote-r5-provider-simulation = coyoteSourceChecks.r5ProviderSimulation;
  coyote-r5-provider-stack-lint = coyoteSourceChecks.r5ProviderStackLint;
  coyote-r5-storage-structure =
    pkgs.runCommand "coyote-r5-storage-structure"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${coyoteRoot}/tests/coprocessor_ports/r5_packet_validity_structure_test.py
        touch "$out"
      '';
  qshell-record-scheduler-synthesis = recordSchedulerSynthesisCheck;
  qshell-coprocessor-static-source-render = coprocessorStaticSourceRenderCheck;
  qshell-host-forward-configuration = hostForwardConfigurationCheck;
  qshell-quick-timecheck-app-contract = quickTimecheckAppContractCheck;
  qshell-module-timing-package-api = moduleTimingPackageApiCheck;
  qshell-resident-service-control-simulation = residentServiceControlSimulationCheck;
  two-stage-package-api = twoStagePackageApiCheck;
  hardware-test-tools = hardwareTestCheck;
  decoder-catalog = decoderCatalogCheck;
  examples-evaluate = examplesEvaluateCheck;
}
