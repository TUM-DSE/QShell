# Loopback applications linked against the QShell shells.
q:
let
  inherit (q)
    coyoteNix
    coyoteRoot
    doctor
    pkgs
    qshellLoopbackAppHwSource
    qshellRevision
    qshellShells
    tools
    xilinxShareRoot
    ;

  mkQshellAppPackage =
    {
      pname,
      hwSource,
      board,
      version ? "0.1.0",
      cmakeFlags ? [ ],
      provenance ? { },
      implementation ? { },
      shellPackage ? qshellShells.${board},
      strict ? false,
    }:
    coyoteNix.lib.mkCoyoteAppPackage {
      inherit
        pkgs
        tools
        coyoteRoot
        hwSource
        xilinxShareRoot
        pname
        version
        board
        cmakeFlags
        ;
      xilinxShell = doctor.xilinxShell;
      inherit shellPackage strict;
      provenance = {
        inherit qshellRevision;
        qshellService = "qshell";
        qshellServiceAbi = "2";
        caller = provenance;
      };
      inherit implementation;
    };

  qshellLoopbackApps = {
    u280 = mkQshellAppPackage {
      pname = "qshell-loopback-u280-app";
      hwSource = qshellLoopbackAppHwSource;
      board = "u280";
      provenance.application = "stable-loopback-config-0";
    };
    v80 = mkQshellAppPackage {
      pname = "qshell-loopback-v80-app";
      hwSource = qshellLoopbackAppHwSource;
      board = "v80";
      provenance.application = "stable-loopback-config-0";
      implementation.placementPortfolio = {
        candidates = [
          {
            id = "balanced";
            placeDirective = "SSI_BalanceSLRs";
            physOptDirective = "AggressiveExplore";
            resources = {
              cores = 4;
              ramMiB = 65536;
              scratchMiB = 131072;
              licenses = [ "vivado-implementation" ];
            };
          }
          {
            id = "spread";
            placeDirective = "SSI_SpreadLogic_high";
            physOptDirective = "Explore";
            resources = {
              cores = 4;
              ramMiB = 65536;
              scratchMiB = 131072;
              licenses = [ "vivado-implementation" ];
            };
          }
          {
            id = "net-delay";
            placeDirective = "ExtraNetDelay_high";
            physOptDirective = "AggressiveFanoutOpt";
            resources = {
              cores = 4;
              ramMiB = 65536;
              scratchMiB = 131072;
              licenses = [ "vivado-implementation" ];
            };
          }
        ];
        routeCandidates = [ ];
        recommendationPolicy = {
          schemaVersion = 1;
          api = "coyote-nix.placement-recommendation-policy/v1";
          maxRouteCandidates = 2;
          weights = {
            rqa = 1000000;
            setupSlackPerPs = 1;
            logicLevelPenalty = 100;
            congestionPenalty = 1000;
          };
        };
      };
    };
  };
in
{
  inherit
    mkQshellAppPackage
    qshellLoopbackApps
    ;
}
