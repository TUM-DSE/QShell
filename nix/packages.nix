# Package outputs: host tools, images and their build stages, simulation
# runtimes and the Coyote drivers.
q:
let
  inherit (q)
    lib
    coyoteDriverPackages
    evaluationFigures
    evaluationFixtureResults
    formatContracts
    hardwareTest
    mkQshellModuleTimingPackage
    paperEvaluationResults
    qshellEvaluation
    qshellHost
    qshellLoopbackApps
    qshellModuleTimingPackages
    qshellResidualForwardingAreaDefinitions
    qshellShells
    qshellSimulationPackages
    qshellU280ModuleTimingPackages
    qshellV80CoprocessorApp
    qshellV80CoprocessorProjectPreflight
    qshellV80CoprocessorResidualForwardingShell
    qshellV80CoprocessorShell
    qshellV80CoprocessorStatic
    qshellV80CoprocessorStaticNetDelayPackages
    qshellV80CoprocessorStaticPackages
    qshellV80CoprocessorStaticSpreadPackages
    qshellV80CoprocessorStaticSynthesis
    qshellV80PackedShell
    qshellV80PeerPackages
    qshellV80PeerPartnerPackages
    qshellV80RegionPackedA72Shell
    qshellV80RegionPackedShell
    qshellV80RegionPackedTraceFifoShell
    qshellV80RegionShell
    qshellV80ResidualForwardingShell
    qshellXdbU280
    qshellXdbV80
    recordSchedulerPlacementCheck
    tools
    updateGeneratedAbi
    windowedDecoding
    ;

  # "<prefix>-<suffix>" = the shell's coyoteTwoStage stage, for each suffix.
  shellStages =
    prefix: shell: suffixes:
    lib.mapAttrs' (
      suffix: stage: lib.nameValuePair "${prefix}-${suffix}" shell.coyoteTwoStage.stages.${stage}
    ) (lib.getAttrs suffixes shellStageNames);
  shellStageNames = {
    resident-synth = "residentShellSynthesis";
    synthesis-analysis = "synthesisAnalysis";
    synthesis-check = "synthesisGate";
    synth = "synth";
    timing-oracle = "timingOracle";
    timing-check = "timingGate";
    dynamic = "dynamic";
  };
  allShellStages = lib.attrNames shellStageNames;

  # "qshell-<board>-<module>-<suffix>" of out-of-context module timing packages.
  moduleTiming =
    board: packages: suffixes:
    lib.concatMapAttrs (
      module: package:
      lib.mapAttrs' (
        suffix: attr: lib.nameValuePair "qshell-${board}-${module}-${suffix}" package.${attr}
      ) suffixes
    ) packages;
  analysisAndPlacement = {
    synthesis-analysis = "analysis";
    placement-analysis = "placement";
  };

  area = lib.mapAttrs mkQshellModuleTimingPackage qshellResidualForwardingAreaDefinitions;

  loopbackV80 = qshellLoopbackApps.v80.coyoteTwoStage.stages;
  loopbackPlacement = lib.concatMapAttrs (candidate: stages: {
    "qshell-loopback-v80-place-${candidate}" = stages.place;
    "qshell-loopback-v80-diagnosis-${candidate}" = stages.diagnosis;
  }) loopbackV80.placementCandidates;

  # Routed static layers of the co-processor shell's implementation variants.
  staticRoute =
    variant:
    {
      "" = qshellV80CoprocessorStaticPackages;
      "-net-delay" = qshellV80CoprocessorStaticNetDelayPackages;
      "-spread" = qshellV80CoprocessorStaticSpreadPackages;
    }
    .${variant}."qshell-v80-coprocessor-static${variant}-v80-routed";
in
{
  default = qshellHost;
  qshell-host = qshellHost;
  qshell-timing-verdict = hardwareTest.timingVerdict;
  qshell-windowed-decoding = windowedDecoding.experiment;
  qshell-windowed-decoding-sim = windowedDecoding.simulator;
  qshell-windowed-decoding-sim-single-region = windowedDecoding.simulatorSingleRegion;
  qshell-evaluator = qshellEvaluation;
  qshell-evaluation-fixture-results = evaluationFixtureResults;
  qshell-paper-evaluation-results = paperEvaluationResults;
  qshell-evaluation-figures = evaluationFigures;
  update-generated-abi = updateGeneratedAbi;
  format-contracts = formatContracts;
  inherit (tools) vivado hw_server vitis_hls;

  qshell-v80-residual-forwarding-synthesis-analysis = area.residual-forwarding.analysis;
  qshell-v80-residual-forwarding-baseline-synthesis-analysis =
    area.residual-forwarding-baseline.analysis;
  qshell-u280-record-scheduler-placement-analysis = recordSchedulerPlacementCheck;

  qshell-u280-shell = qshellShells.u280;
  qshell-v80-shell = qshellShells.v80;

  qshell-v80-peer-synth = qshellV80PeerPackages.qshell-v80-peer-v80-synth;
  qshell-v80-peer-route = qshellV80PeerPackages.qshell-v80-peer-v80-routed;
  qshell-v80-peer = qshellV80PeerPackages.qshell-v80-peer;
  qshell-v80-peer-partner-synth = qshellV80PeerPartnerPackages.qshell-v80-peer-partner-v80-synth;
  qshell-v80-peer-partner-route = qshellV80PeerPartnerPackages.qshell-v80-peer-partner-v80-routed;
  qshell-v80-peer-partner = qshellV80PeerPartnerPackages.qshell-v80-peer-partner;

  qshell-v80-regions-shell = qshellV80RegionShell;
  qshell-v80-packed-shell = qshellV80PackedShell;
  qshell-v80-residual-forwarding-shell = qshellV80ResidualForwardingShell;
  qshell-v80-regions-packed-shell = qshellV80RegionPackedShell;
  qshell-v80-regions-packed-a72-shell = qshellV80RegionPackedA72Shell;
  qshell-v80-regions-packed-trace-fifo-shell = qshellV80RegionPackedTraceFifoShell;

  qshell-v80-coprocessor-project-preflight = qshellV80CoprocessorProjectPreflight;
  qshell-v80-coprocessor-static-synth = qshellV80CoprocessorStaticSynthesis;
  qshell-v80-coprocessor-static-route = staticRoute "";
  qshell-v80-coprocessor-static-route-net-delay = staticRoute "-net-delay";
  qshell-v80-coprocessor-static-route-spread = staticRoute "-spread";
  qshell-v80-coprocessor-static = qshellV80CoprocessorStatic;
  qshell-v80-coprocessor-shell = qshellV80CoprocessorShell;
  qshell-v80-coprocessor-residual-forwarding-shell = qshellV80CoprocessorResidualForwardingShell;
  qshell-v80-r5-project-preflight = qshellV80CoprocessorProjectPreflight;
  qshell-v80-r5-static = qshellV80CoprocessorStatic;
  qshell-v80-r5-shell-config-opt =
    qshellV80CoprocessorShell.coyoteTwoStage.physical.units.config_0.opt;
  qshell-v80-r5-shell = qshellV80CoprocessorShell;
  qshell-coprocessor-loopback-v80-app = qshellV80CoprocessorApp;

  qshell-loopback-u280-app = qshellLoopbackApps.u280;
  qshell-loopback-v80-app = qshellLoopbackApps.v80;
  qshell-loopback-v80-placement-recommendation = loopbackV80.placementRecommendation;

  inherit (qshellSimulationPackages)
    qshell-u280-service-sim
    qshell-v80-service-sim
    ;
  qshell-xdb-u280 = qshellXdbU280;
  qshell-xdb-v80 = qshellXdbV80;
}
// shellStages "qshell-u280-shell" qshellShells.u280 allShellStages
// shellStages "qshell-v80-shell" qshellShells.v80 allShellStages
// shellStages "qshell-v80-r5-shell" qshellV80CoprocessorShell allShellStages
// shellStages "qshell-v80-regions-shell" qshellV80RegionShell [
  "synth"
  "timing-oracle"
  "timing-check"
]
// moduleTiming "v80" qshellModuleTimingPackages (
  analysisAndPlacement // { synthesis-check = "gate"; }
)
// moduleTiming "u280" (lib.getAttrs [
  "correction-router"
  "route-dispatcher"
] qshellU280ModuleTimingPackages) analysisAndPlacement
// loopbackPlacement
// coyoteDriverPackages
