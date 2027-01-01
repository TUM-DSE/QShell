# QShell shells (resident service in Coyote's dynamic layer) for U280 and V80.
q:
let
  inherit (q)
    coyoteNix
    coyoteRoot
    doctor
    pkgs
    qshellShellHwSource
    tools
    xilinxShareRoot
    ;

  qshellBoards = {
    u280 = {
      inherit (doctor.boards.u280) xilinxVersion simXilinxVersion;
    };
    v80 = {
      inherit (doctor.boards.v80) xilinxVersion simXilinxVersion;
    };
  };

  # The identity a QShell shell reports in its control registers: the
  # sha256 of the shell derivation built without an identity and without
  # provenance, so it covers every build input but not the QShell revision
  # string. `mkShell` is coyote-nix's mkCoyoteShellPackage (or a wrapper with
  # its arguments); the shell records the identity in its metadata
  # (provenance.shellIdentity), where applications built against it find it.
  shellIdentity =
    mkShell: args:
    builtins.hashString "sha256" (
      builtins.unsafeDiscardStringContext (mkShell (args // { provenance = { }; })).drvPath
    );
  shellIdentityFlag = identity: "-DQSHELL_SHELL_IDENTITY:STRING=${identity}";
  mkIdentifiedShellPackage =
    mkShell: args:
    let
      identity = shellIdentity mkShell args;
    in
    (mkShell (
      args
      // {
        cmakeFlags = (args.cmakeFlags or [ ]) ++ [ (shellIdentityFlag identity) ];
        provenance = (args.provenance or { }) // {
          shellIdentity = identity;
        };
      }
    ))
    // {
      qshellShellIdentity = identity;
    };

  mkQshellShellPackage =
    {
      board,
      regionConfiguration ? null,
      strict ? false,
      enforceTiming ? false,
      packedHostReturn ? false,
      slotTraceFifo ? false,
      residualForwarding ? false,
      # The V80 A72 lives in the static layer. A region shell then
      # regenerates its static synthesis with the A72 instead of reusing
      # the shipped checkpoint, which has no A72.
      a72 ? false,
      staticPath ? (if board == "v80" && !a72 then "${coyoteRoot}/hw/checkpoints" else null),
    }:
    if packedHostReturn && board != "v80" then
      throw "QShell packed host return is supported only for V80"
    else if a72 && (board != "v80" || regionConfiguration == null) then
      throw "QShell A72 shells require a V80 region configuration"
    else if a72 && staticPath != null then
      throw "QShell A72 shells generate their own static synthesis"
    else
      mkIdentifiedShellPackage coyoteNix.lib.mkCoyoteShellPackage {
        inherit
          pkgs
          tools
          coyoteRoot
          xilinxShareRoot
          board
          ;
        inherit (qshellBoards.${board}) xilinxVersion;
        xilinxShell = doctor.xilinxShell;
        hwSource = qshellShellHwSource;
        pname =
          "qshell-${board}"
          + pkgs.lib.optionalString (regionConfiguration != null) "-regions"
          + pkgs.lib.optionalString packedHostReturn "-packed"
          + pkgs.lib.optionalString slotTraceFifo "-trace-fifo"
          + pkgs.lib.optionalString residualForwarding "-residual-forwarding"
          + pkgs.lib.optionalString a72 "-a72"
          + "-shell";
        version = "0.1.0";
        # Region count does not require regenerating the V80 static IP.
        # Callers can select another compatible checkpoint directory.
        inherit strict staticPath;
        cmakeFlags =
          (if regionConfiguration == null then [ ] else regionConfiguration.layout.cmakeFlags)
          ++ pkgs.lib.optional packedHostReturn "-DQSHELL_PACKED_HOST_RETURN:BOOL=ON"
          ++ pkgs.lib.optional slotTraceFifo "-DQSHELL_SLOT_TRACE_FIFO:BOOL=ON"
          ++ pkgs.lib.optional residualForwarding "-DQSHELL_RESIDUAL_FORWARDING:BOOL=ON"
          ++ pkgs.lib.optionals a72 qshellV80A72.shellCmakeFlags;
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
        implementation = {
          inherit enforceTiming;
        }
        // pkgs.lib.optionalAttrs (regionConfiguration != null) {
          topology = regionConfiguration.layout.topology;
        };
        # The sources identify the shell. The QShell commit is not recorded,
        # so commits that leave them unchanged keep the shell and its apps.
        provenance = {
          inherit
            packedHostReturn
            slotTraceFifo
            a72
            ;
        }
        // pkgs.lib.optionalAttrs residualForwarding {
          inherit residualForwarding;
        }
        // {
          hardwareTraceObserver = slotTraceFifo;
          slotTraceBackend = if slotTraceFifo then "in-order-per-slot-fifo" else "disabled";
          service = "qshell";
          serviceAbi = "2";
          seedApplication = "qshell-loopback";
          slotTopology = {
            gatewayRegion = 0;
            endpointBinding = "privileged-dynamic";
            descriptors =
              if regionConfiguration != null then
                regionConfiguration.slotDescriptors
              else
                [
                  {
                    region = 0;
                    targetBoard = board;
                    slotClass = "proven-single-region-${board}";
                    resourceEnvelope = "existing-routed-floorplan";
                    streamAbi = "1";
                    controlAbi = "qshell-control";
                  }
                ];
            physicalLayout =
              if regionConfiguration == null then null else regionConfiguration.layout.description;
          };
        };
      };

  qshellShells = {
    u280 = mkQshellShellPackage { board = "u280"; };
    v80 = mkQshellShellPackage { board = "v80"; };
  };

  qshellV80RegionConfiguration = import ./v80-region-layout.nix {
    inherit pkgs;
    inherit (coyoteNix.lib) mkCoyoteRegionLayout;
  };

  # The A72 shell's slots are the same; only its service placement differs.
  qshellV80A72RegionConfiguration = import ./v80-region-layout.nix {
    inherit pkgs;
    inherit (coyoteNix.lib) mkCoyoteRegionLayout;
    a72 = true;
  };

  qshellV80RegionShell = mkQshellShellPackage {
    board = "v80";
    regionConfiguration = qshellV80RegionConfiguration;
    strict = true;
  };

  # Single-region V80 shell whose resident service forwards residual
  # syndromes between decoding windows (docs/design/windowed-decoding.md).
  qshellV80ResidualForwardingShell = mkQshellShellPackage {
    board = "v80";
    residualForwarding = true;
  };

  qshellV80PackedShell = mkQshellShellPackage {
    board = "v80";
    packedHostReturn = true;
    strict = true;
  };

  qshellV80RegionPackedShell = mkQshellShellPackage {
    board = "v80";
    regionConfiguration = qshellV80RegionConfiguration;
    packedHostReturn = true;
    strict = true;
  };

  # The A72 reaches each slot's 64 KiB Coyote user window through the
  # same control fabric as host BAR4: vFPGA i's control block starts at
  # 0x100000 + i * 0x40000 and its user window 0x20000 above that. The
  # A72 sees BAR4 offset x at 0x4_0000_0000 + x.
  qshellV80A72 = {
    shellCmakeFlags = [ "-DEN_APU:STRING=1" ];
    slotWindows = map (region: {
      region = region.region;
      hostBar4Offset = 1048576 + region.region * 262144 + 131072;
      a72Address = 17179869184 + 1048576 + region.region * 262144 + 131072;
      bytes = 65536;
    }) qshellV80A72RegionConfiguration.slotDescriptors;
  };

  qshellV80RegionPackedA72Shell = mkQshellShellPackage {
    board = "v80";
    regionConfiguration = qshellV80A72RegionConfiguration;
    packedHostReturn = true;
    a72 = true;
    strict = true;
  };

  qshellV80RegionPackedTraceFifoShell = mkQshellShellPackage {
    board = "v80";
    regionConfiguration = qshellV80RegionConfiguration;
    packedHostReturn = true;
    slotTraceFifo = true;
    strict = true;
  };
in
{
  inherit
    qshellBoards
    shellIdentity
    mkIdentifiedShellPackage
    mkQshellShellPackage
    qshellShells
    qshellV80RegionConfiguration
    qshellV80A72RegionConfiguration
    qshellV80RegionShell
    qshellV80ResidualForwardingShell
    qshellV80PackedShell
    qshellV80RegionPackedShell
    qshellV80A72
    qshellV80RegionPackedA72Shell
    qshellV80RegionPackedTraceFifoShell
    ;
}
