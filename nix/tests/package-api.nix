# Package attribute checks.
q:
let
  inherit (q)
    coyoteNix
    coyoteRevision
    coyoteRoot
    pkgs
    qshellLoopbackApps
    qshellShells
    qshellSimulationPackages
    qshellV80CoprocessorApp
    qshellV80CoprocessorShell
    qshellV80CoprocessorStatic
    qshellV80CoprocessorStaticBuild
    qshellV80CoprocessorStaticHwSource
    quickTimecheckScripts
    ;

  requiredImmutableShellStages = [
    "synthesisAnalysis"
    "synthesisGate"
    "timingOracle"
    "timingGate"
    "link"
    "opt"
    "place"
    "route"
    "validate"
    "validationGate"
    "finalize"
  ];

  hasRequiredImmutableShellStages =
    package:
    builtins.all (
      stage: builtins.hasAttr stage package.coyoteTwoStage.stages
    ) requiredImmutableShellStages;

  twoStagePackageApiCheck =
    assert toString coyoteRoot == toString coyoteNix.lib.defaultCoyote;
    assert coyoteNix.lib.defaultCoyoteRevision == coyoteRevision;
    assert qshellShells.u280.coyoteTwoStage.kind == "shell";
    assert qshellShells.u280.coyoteTwoStage.board == "u280";
    assert !qshellShells.u280.coyoteTwoStage.timingOracle.canonicalBuildDependency;
    assert !qshellShells.u280.coyoteTwoStage.timingOracle.policy.enforce;
    assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
    assert qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enable;
    assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enforce;
    assert hasRequiredImmutableShellStages qshellShells.u280;
    assert qshellShells.v80.coyoteTwoStage.kind == "shell";
    assert qshellShells.v80.coyoteTwoStage.board == "v80";
    assert
      qshellShells.v80.coyoteTwoStage.timingOracle.policy == {
        enforce = false;
        maxPaths = 100;
        passRqaAtLeast = 4;
        rejectRqaBelow = 3;
      };
    assert
      qshellShells.v80.coyoteTwoStage.synthesisAnalysis.policy == {
        enable = true;
        enforce = false;
        maxFanoutNets = 100;
        maximumLogicLevels = null;
        maxPaths = 100;
        passSetupWnsAtLeast = 0.5;
        rejectSetupWnsBelow = 0.0;
      };
    assert !qshellShells.v80.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
    assert !qshellShells.v80.coyoteTwoStage.timingOracle.canonicalBuildDependency;
    assert hasRequiredImmutableShellStages qshellShells.v80;
    assert qshellLoopbackApps.u280.coyoteTwoStage.kind == "app";
    assert qshellLoopbackApps.u280.coyoteTwoStage.shellPackage == qshellShells.u280;
    assert qshellLoopbackApps.v80.coyoteTwoStage.kind == "app";
    assert qshellLoopbackApps.v80.coyoteTwoStage.shellPackage == qshellShells.v80;
    assert
      qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.api
      == "coyote-nix.placement-portfolio/v1";
    assert qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.routeCandidates == [ ];
    assert toString qshellV80CoprocessorStaticBuild.src == toString qshellV80CoprocessorStaticHwSource;
    assert qshellV80CoprocessorStatic.coyoteV80StaticCheckpoints.pcieGeneration == 5;
    assert qshellV80CoprocessorShell.coyoteTwoStage.kind == "shell";
    assert qshellV80CoprocessorShell.coyoteTwoStage.board == "v80";
    assert !qshellV80CoprocessorShell.coyoteTwoStage.timingOracle.canonicalBuildDependency;
    assert !qshellV80CoprocessorShell.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
    assert
      qshellV80CoprocessorShell.coyoteTwoStage.synthesisAnalysis.policy
      == qshellShells.v80.coyoteTwoStage.synthesisAnalysis.policy;
    assert hasRequiredImmutableShellStages qshellV80CoprocessorShell;
    assert qshellV80CoprocessorApp.coyoteTwoStage.kind == "app";
    assert qshellV80CoprocessorApp.coyoteTwoStage.shellPackage == qshellV80CoprocessorShell;
    assert qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.board == "u280";
    assert qshellSimulationPackages.qshell-v80-service-sim.qshellSimulation.board == "v80";
    assert
      qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.residentServiceControlAbi
      == "qshell-control";
    pkgs.runCommand "qshell-two-stage-package-api" { } ''
      test -f ${qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.combinedHwSource}/application/src/app/service/vfpga_top.svh
      test -f ${qshellSimulationPackages.qshell-v80-service-sim.qshellSimulation.combinedHwSource}/application/src/app/service/vfpga_top.svh
      grep -F 'set(UCLK_F 250 CACHE STRING "User clock frequency")' \
        ${coyoteRoot}/cmake/FindCoyoteHW.cmake >/dev/null
      grep -F 'period_calc("1000.0 / ''${UCLK_F}" UCLK_P)' \
        ${coyoteRoot}/cmake/FindCoyoteHW.cmake >/dev/null
      mkdir -p "$out"
      cat > "$out/contract" <<'EOF'
      qshell-u280-shell -> qshell-loopback-u280-app
      qshell-v80-shell -> qshell-loopback-v80-app
      qshell-v80-coprocessor-static -> qshell-v80-coprocessor-shell -> qshell-coprocessor-loopback-v80-app
      qshell-v80-r5-shell: report 4 ns timing and require route/DRC/partition acceptance
      mkQshellSimulationPackage(resident service, downstream application)
      EOF
    '';

  quickTimecheckAppContractCheck = pkgs.runCommand "qshell-quick-timecheck-app-contract" { } ''
    set -euo pipefail
    u280=${quickTimecheckScripts.u280}/bin/quick-timecheck-u280
    v80=${quickTimecheckScripts.v80}/bin/quick-timecheck-v80
    v80_r5=${quickTimecheckScripts.v80-r5}/bin/quick-timecheck-v80-r5

    grep -F 'qshell-u280-shell-synthesis-check' "$u280" >/dev/null
    grep -F 'qshell-v80-correction-router-synthesis-check' "$v80" >/dev/null
    grep -F 'qshell-v80-shell-synthesis-check' "$v80" >/dev/null
    grep -F 'qshell-v80-r5-shell-synthesis-check' "$v80_r5" >/dev/null
    for script in "$u280" "$v80" "$v80_r5"; do
      if grep -E 'timing-oracle|timing-check|shell-dynamic' "$script" >/dev/null; then
        echo "quick timecheck must stop before linked implementation" >&2
        exit 1
      fi
    done
    touch "$out"
  '';
in
{
  inherit
    requiredImmutableShellStages
    hasRequiredImmutableShellStages
    twoStagePackageApiCheck
    quickTimecheckAppContractCheck
    ;
}
