# Three application RPs; QShell stays in the configurable services layer.
{
  pkgs,
  coyoteNix,
  coyoteRoot,
  tools,
  xilinxShareRoot,
  xilinxShell,
  hwSource,
  staticHwSource,
  qshellRevision,
  floorplan,
  placementHints ? null,
}:
let
  topology = {
    configurations = 1;
    regions = 3;
  };
  platformFlags = [
    "-DCYT_DIR:PATH=${coyoteRoot}"
    "-DPCIE_GEN:STRING=4"
    "-DSCLK_F:STRING=333"
    "-DACLK_F:STRING=250"
    "-DNR_SD:STRING=3"
    "-DEN_DEBUG_RESET_COPIES:BOOL=ON"
    "-DEN_APP_RESET_COPIES:BOOL=ON"
    "-DEN_SHELL_PBLOCK:STRING=0"
  ];
  flags = platformFlags ++ [ "-DQSHELL_APPLICATION_FLOORPLAN:FILEPATH=${floorplan}" ];
  common = {
    inherit
      pkgs
      tools
      coyoteRoot
      xilinxShareRoot
      xilinxShell
      hwSource
      ;
    xilinxVersion = "2025.1";
    requiresVitisHls = false;
  };
  slotTopology = {
    gatewayRegion = 0;
    endpointBinding = "privileged-dynamic";
    qualification = "experimental-layout";
    floorplanSha256 = builtins.hashFile "sha256" floorplan;
    descriptors =
      pkgs.lib.imap0
        (region: slotClass: {
          inherit region slotClass;
          targetBoard = "v80";
          resourceEnvelope = "v80-small-medium-large";
          streamAbi = "1";
          controlAbi = "qshell-control";
          # A class is not an authorization to relocate a partial image.
          physicalTarget = "inst_shell/inst_dynamic/inst_user_wrapper_${toString region}";
        })
        [
          "small"
          "medium"
          "large"
        ];
  };
  # Each application debug hub needs a complete 2 MiB NoC aperture. The
  # bundled single-region static checkpoint cannot address sibling hubs.
  staticSynthesis = coyoteNix.lib.mkCoyoteHwStagePackage (
    common
    // {
      pname = "qshell-v80-slots-static-synthesis";
      # Static-only configuration never registers resident RTL or seed logic.
      hwSource = staticHwSource;
      platform = "v80";
      coyotePlatform = "versal";
      cores = 1;
      checkTimingLog = false;
      cmakeFlags = platformFlags ++ [
        "-DBUILD_STATIC:STRING=1"
        "-DBUILD_SHELL:STRING=0"
        "-DBUILD_APP:STRING=0"
        "-DN_REGIONS:STRING=${toString topology.regions}"
        "-DN_CONFIG:STRING=${toString topology.configurations}"
        "-DQSHELL_STATIC_ONLY_BUILD:BOOL=ON"
      ];
      buildCommands = [
        ''vivado -mode batch -source "$build_dir/cr_static.tcl" -notrace''
        ''vivado -mode batch -source "$build_dir/synth_static.tcl" -notrace''
      ];
      expectedPaths = [ "checkpoints/static/static_synthed.dcp" ];
      extraInstallPhase = ''
        mkdir -p "$out/checkpoints" "$out/reports"
        cp "$build_dir/checkpoints/static/static_synthed.dcp" \
          "$out/checkpoints/static_synthed_v80_gen4.dcp"
        cp "$build_dir/reports/static/static_synthed.rpt" "$out/reports/"
        cp "$build_dir/base.tcl" "$build_dir/export.cmake" "$out/metadata/"
      '';
      description = "V80 static synthesis with per-application debug address space";
    }
  );
  shell = coyoteNix.lib.mkCoyoteShellPackage (
    common
    // {
      pname = "qshell-v80-slots-shell";
      inherit placementHints;
      board = "v80";
      staticPath = "${staticSynthesis}/checkpoints";
      cmakeFlags = flags ++ [
        "-DEN_USER_HOST_OUTPUT_REG:BOOL=ON"
        "-DNR_DH_S0:STRING=3"
        "-DNR_DH_S1:STRING=3"
      ];
      implementation = {
        inherit topology;
        resources.cores = 8;
        enforceTiming = false;
      };
      synthesisAnalysis = {
        enable = true;
        enforce = false;
      };
      timingOracle.enforce = false;
      provenance = {
        inherit qshellRevision slotTopology;
        service = "qshell";
        serviceAbi = "2";
        seedApplication = "qshell-loopback";
      };
    }
  );
  project = coyoteNix.lib.mkCoyoteHwStagePackage (
    common
    // {
      pname = "qshell-v80-slots-project";
      platform = "v80";
      coyotePlatform = "versal";
      cmakeFlags = flags ++ [
        "-DBUILD_STATIC:STRING=0"
        "-DBUILD_SHELL:STRING=1"
        "-DBUILD_APP:STRING=0"
        "-DN_REGIONS:STRING=3"
        "-DN_CONFIG:STRING=1"
      ];
      buildCommands = [
        "make project"
        ''vivado -mode batch -source ${coyoteNix}/nix/tools/coyote-app-elaboration.tcl -notrace -tclargs "$build_dir/base.tcl" "$build_dir/reports/app-elaboration" v80 xcv80-lsva4737-2MHP-e-S 0 1 1''
      ];
      expectedPaths = [
        "reports/app-elaboration/complete"
        "reports/app-elaboration/units.tsv"
      ];
      extraInstallPhase = ''
        mkdir -p "$out/metadata" "$out/reports"
        cp "$build_dir/base.tcl" "$build_dir/export.cmake" "$out/metadata/"
        cp -r "$build_dir/reports/app-elaboration" "$out/reports/"
        cp ${pkgs.writeText "slot-topology.json" (builtins.toJSON slotTopology)} "$out/metadata/slot-topology.json"
      '';
      description = "Three-region V80 QShell project and application elaboration";
    }
  );
in
{
  inherit
    shell
    project
    slotTopology
    staticSynthesis
    ;
}
