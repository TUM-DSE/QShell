# V80 R5 co-processor static layer, shell and loopback application.
q:
let
  inherit (q)
    coyoteNix
    coyoteNixRevision
    coyoteRevision
    coyoteRoot
    doctor
    inputs
    pkgs
    plmTools
    qshellBoards
    qshellProviderShellHwSource
    qshellRevision
    qshellV80CoprocessorStaticHwSource
    system
    tools
    xilinxShareRoot
    ;

  qshellV80CoprocessorPcieGeneration = 5;

  qshellV80CoprocessorProjectPreflight = coyoteNix.lib.mkCoyoteHwStagePackage {
    inherit
      pkgs
      tools
      coyoteRoot
      xilinxShareRoot
      ;
    xilinxShell = doctor.xilinxShell;
    hwSource = qshellProviderShellHwSource;
    pname = "qshell-v80-coprocessor-project-preflight";
    requiresVitisHls = false;
    platform = "v80";
    coyotePlatform = "versal";
    xilinxVersion = qshellBoards.v80.xilinxVersion;
    cmakeFlags = [
      "-DCYT_DIR:PATH=${coyoteRoot}"
      "-DBUILD_APP:STRING=0"
      "-DBUILD_STATIC:STRING=1"
      "-DBUILD_SHELL:STRING=0"
      "-DEN_PR:STRING=0"
      "-DEN_SHELL_PBLOCK:STRING=0"
      "-DSCLK_F:STRING=333"
      "-DEN_V80_R5_PLATFORM:STRING=1"
      "-DEN_V80_R5_PROVIDER:STRING=1"
      "-DEN_RPU_DIRECT_CTRL:STRING=1"
      "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
      "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
    ];
    buildCommands =
      let
        logs = name: "-log \"$build_dir/${name}.log\" -journal \"$build_dir/${name}.jou\"";
        applicationCheck = ../hw/checks/check_coprocessor_application_project.tcl;
        applicationProject = "$build_dir/qshell-fpga_config_0/user_c0_0/qshell-fpga.xpr";
      in
      [
        "make project"
        (
          "vivado -mode tcl -source \"$build_dir/check_v80_r5_platform.tcl\" -notrace "
          + logs "platform-design-check"
        )
        (
          "vivado -mode tcl -source \"$build_dir/check_v80_r5_provider_project.tcl\" -notrace "
          + logs "provider-project-design-check"
        )
        (
          "vivado -mode tcl ${logs "application-project-design-check"}"
          + " -source \"${applicationCheck}\" -notrace -tclargs \"${applicationProject}\""
        )
      ];
    expectedPaths = [
      "qshell-fpga_static/qshell-fpga.xpr"
      "qshell-fpga_shell/qshell-fpga.xpr"
      "qshell-fpga_config_0/user_c0_0/qshell-fpga.xpr"
    ];
    extraInstallPhase = ''
      mkdir -p "$out/metadata"
      cp "$build_dir/export.cmake" "$out/metadata/export.cmake"
      cp "$build_dir/base.tcl" "$out/metadata/base.tcl"
      cp "$build_dir/platform-design-check.log" \
        "$out/logs/platform-design-check.log"
      cp "$build_dir/provider-project-design-check.log" \
        "$out/logs/provider-project-design-check.log"
      cp "$build_dir/application-project-design-check.log" \
        "$out/logs/application-project-design-check.log"
      printf '%s\n' \
        'QShell V80 co-processor project generation and block-design validation passed' \
        > "$out/metadata/result"
    '';
    description = "QShell V80 co-processor static, shell, and application project preflight";
  };

  mkQshellV80CoprocessorStaticPackages =
    {
      pnamePrefix,
      finalPname,
      synthesisPackage ? null,
      routedCmakeFlags ? [ ],
    }:
    coyoteNix.lib.mkCoyoteBoardPackages {
      inherit
        pkgs
        tools
        coyoteRoot
        xilinxShareRoot
        pnamePrefix
        ;
      xilinxShell = doctor.xilinxShell;
      hwSource = qshellV80CoprocessorStaticHwSource;
      projectName = "qshell-fpga";
      requiresVitisHls = false;
      boards.v80 = {
        xilinxVersion = qshellBoards.v80.xilinxVersion;
        staticBuild = true;
        inherit finalPname routedCmakeFlags;
        cmakeFlags = [
          "-DCYT_DIR:PATH=${coyoteRoot}"
          "-DBUILD_APP:STRING=0"
          "-DBUILD_STATIC:STRING=1"
          "-DBUILD_SHELL:STRING=0"
          "-DEN_PR:STRING=0"
          "-DEN_SHELL_PBLOCK:STRING=1"
          "-DSCLK_F:STRING=333"
          "-DEN_V80_R5_PLATFORM:STRING=1"
          "-DEN_V80_R5_PROVIDER:STRING=1"
          "-DEN_RPU_DIRECT_CTRL:STRING=1"
          "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
          "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
          "-DQSHELL_STATIC_ONLY_BUILD:BOOL=ON"
        ];
      }
      // pkgs.lib.optionalAttrs (synthesisPackage != null) {
        inherit synthesisPackage;
      };
    };

  qshellV80CoprocessorStaticPackages = mkQshellV80CoprocessorStaticPackages {
    pnamePrefix = "qshell-v80-coprocessor-static";
    finalPname = "qshell-v80-coprocessor-static-build";
    routedCmakeFlags = [
      "-DIMPLEMENTATION_ROUTE_DIRECTIVE:STRING=AlternateCLBRouting"
    ];
  };

  qshellV80CoprocessorStaticSynthesis =
    qshellV80CoprocessorStaticPackages.qshell-v80-coprocessor-static-v80-synth;

  qshellV80CoprocessorStaticNetDelayPackages = mkQshellV80CoprocessorStaticPackages {
    pnamePrefix = "qshell-v80-coprocessor-static-net-delay";
    finalPname = "qshell-v80-coprocessor-static-net-delay-build";
    synthesisPackage = qshellV80CoprocessorStaticSynthesis;
    routedCmakeFlags = [
      "-DIMPLEMENTATION_PLACE_DIRECTIVE:STRING=ExtraNetDelay_high"
      "-DIMPLEMENTATION_PHYS_OPT_DIRECTIVE:STRING=AggressiveFanoutOpt"
    ];
  };

  qshellV80CoprocessorStaticSpreadPackages = mkQshellV80CoprocessorStaticPackages {
    pnamePrefix = "qshell-v80-coprocessor-static-spread";
    finalPname = "qshell-v80-coprocessor-static-spread-build";
    synthesisPackage = qshellV80CoprocessorStaticSynthesis;
    routedCmakeFlags = [
      "-DIMPLEMENTATION_PLACE_DIRECTIVE:STRING=SSI_SpreadLogic_high"
      "-DIMPLEMENTATION_PHYS_OPT_DIRECTIVE:STRING=Explore"
    ];
  };

  qshellV80CoprocessorStaticBuild =
    qshellV80CoprocessorStaticPackages.qshell-v80-coprocessor-static-build;

  qshellV80CoprocessorStatic = coyoteNix.lib.mkCoyoteV80StaticCheckpointPackage {
    inherit pkgs;
    staticPackage = qshellV80CoprocessorStaticBuild;
    pcieGeneration = qshellV80CoprocessorPcieGeneration;
    pname = "qshell-v80-coprocessor-static";
  };

  # Vivado 2025.1 can crash while constructing the multithreaded HART
  # routing netlist for this DFX design. Keep physical implementation
  # single-threaded so the routed image remains reproducible.
  qshellV80CoprocessorImplementation = {
    resources.cores = 1;
    directives = {
      place = "";
      physOpt = "";
      route = "AlternateCLBRouting";
      postRoutePhysOpt = "";
      finalRoute = "";
    };
  };

  mkQshellV80CoprocessorShell =
    implementation:
    {
      residualForwarding ? false,
    }:
    let
      coprocessorStatic =
        if residualForwarding then
          inputs.r5-mover-static.packages.${system}.qshell-v80-coprocessor-static
        else
          qshellV80CoprocessorStatic;
    in
    coyoteNix.lib.mkCoyoteShellPackage {
      inherit
        pkgs
        tools
        coyoteRoot
        xilinxShareRoot
        ;
      xilinxShell = doctor.xilinxShell;
      hwSource = qshellProviderShellHwSource;
      pname =
        "qshell-v80-coprocessor"
        + pkgs.lib.optionalString residualForwarding "-residual-forwarding"
        + "-shell";
      imageTools = plmTools;
      requiresVitisHls = false;
      board = "v80";
      xilinxVersion = qshellBoards.v80.xilinxVersion;
      staticPath = "${coprocessorStatic}/checkpoints";
      cmakeFlags = [
        "-DCYT_DIR:PATH=${coyoteRoot}"
        "-DSCLK_F:STRING=333"
        "-DEN_V80_R5_PROVIDER:STRING=1"
        "-DEN_V80_R5_PLATFORM:STRING=0"
        "-DEN_RPU_DIRECT_CTRL:STRING=1"
        "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
        "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
      ]
      ++ pkgs.lib.optional residualForwarding "-DQSHELL_RESIDUAL_FORWARDING:BOOL=ON";
      inherit implementation;
      synthesisAnalysis = {
        enable = true;
        enforce = false;
        rejectSetupWnsBelow = 0.0;
        passSetupWnsAtLeast = 0.5;
        maximumLogicLevels = null;
        maxPaths = 100;
        maxFanoutNets = 100;
      };
      timingOracle = {
        enforce = false;
        rejectRqaBelow = 3;
        passRqaAtLeast = 4;
        maxPaths = 100;
      };
      provenance = {
        inherit qshellRevision;
        service = "qshell-resident";
        serviceAbi = "2";
        controlAbi = "qshell-control";
        controlAbiVersion = "1";
        recordAbi = "2";
        seedApplication = "qshell-coprocessor-loopback";
        provider = "v80-r5-0";
        coprocessorPorts = "1";
        slotTopology = {
          gatewayRegion = 0;
          endpointBinding = "privileged-dynamic";
          descriptors = [
            {
              region = 0;
              targetBoard = "v80";
              slotClass = "proven-single-region-v80";
              resourceEnvelope = "existing-routed-floorplan";
              streamAbi = "1";
              controlAbi = "qshell-control";
              coprocessorLogicalPorts = [ 0 ];
            }
          ];
        };
        providerCoyoteRevision = coyoteRevision;
        providerCoyoteNixRevision = coyoteNixRevision;
        staticPackage = toString coprocessorStatic;
      }
      // pkgs.lib.optionalAttrs residualForwarding {
        inherit residualForwarding;
      };
    };

  qshellV80CoprocessorShell = mkQshellV80CoprocessorShell qshellV80CoprocessorImplementation { };

  # The R5 shell with residual-syndrome forwarding (docs/design/windowed-decoding.md).
  qshellV80CoprocessorResidualForwardingShell =
    mkQshellV80CoprocessorShell qshellV80CoprocessorImplementation
      { residualForwarding = true; };

  qshellV80CoprocessorApp = coyoteNix.lib.mkCoyoteAppPackage {
    inherit
      pkgs
      tools
      coyoteRoot
      xilinxShareRoot
      ;
    xilinxShell = doctor.xilinxShell;
    hwSource = qshellProviderShellHwSource;
    pname = "qshell-coprocessor-loopback-v80-app";
    requiresVitisHls = false;
    board = "v80";
    shellPackage = qshellV80CoprocessorShell;
    cmakeFlags = [
      "-DCYT_DIR:PATH=${coyoteRoot}"
      "-DSCLK_F:STRING=333"
      "-DN_COPROCESSOR_PORTS:STRING=1"
      "-DEN_V80_R5_PLATFORM:STRING=0"
      "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
    ];
    provenance = {
      inherit qshellRevision;
      application = "qshell-coprocessor-loopback";
      service = "qshell-resident";
      serviceAbi = "2";
      recordAbi = "2";
      controlAbi = "qshell-control";
      coprocessorPorts = "1";
      provider = "v80-r5-0";
    };
  };
in
{
  inherit
    qshellV80CoprocessorPcieGeneration
    qshellV80CoprocessorProjectPreflight
    mkQshellV80CoprocessorStaticPackages
    qshellV80CoprocessorStaticPackages
    qshellV80CoprocessorStaticSynthesis
    qshellV80CoprocessorStaticNetDelayPackages
    qshellV80CoprocessorStaticSpreadPackages
    qshellV80CoprocessorStaticBuild
    qshellV80CoprocessorStatic
    qshellV80CoprocessorImplementation
    mkQshellV80CoprocessorShell
    qshellV80CoprocessorShell
    qshellV80CoprocessorResidualForwardingShell
    qshellV80CoprocessorApp
    ;
}
