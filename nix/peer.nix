# V80 images with the Coyote Aurora peer link.
q:
let
  inherit (q)
    coyoteNix
    coyoteRoot
    doctor
    pkgs
    qshellBoards
    qshellShellHwSource
    tools
    xilinxShareRoot
    ;

  # V80 QShell with the Coyote peer link on QSFP3, and the partner image
  # that bridges a host stream to the same link. The cage's pins are
  # top-level ports, so both are flat images built with their static
  # layer (Gen4 host link, 333 MHz static clock).
  qshellV80PeerCmakeFlags = [
    "-DCYT_DIR:PATH=${coyoteRoot}"
    "-DBUILD_APP:STRING=0"
    "-DBUILD_STATIC:STRING=1"
    "-DBUILD_SHELL:STRING=0"
    "-DSCLK_F:STRING=333"
    "-DPCIE_GEN:STRING=4"
    "-DEN_PEER:STRING=1"
    "-DPEER_BACKEND:STRING=aurora_gtm"
    "-DPEER_QSFP:STRING=3"
  ];

  # Flat peer image of the QShell hardware tree `hwSource`; an
  # application composed into that tree selects itself through
  # QSHELL_APPLICATION_SOURCE_DIRS in `cmakeFlags`.
  mkQshellV80PeerPackages =
    {
      pname,
      hwSource ? qshellShellHwSource,
      cmakeFlags ? [ ],
    }:
    coyoteNix.lib.mkCoyoteBoardPackages {
      inherit
        pkgs
        tools
        coyoteRoot
        xilinxShareRoot
        hwSource
        ;
      xilinxShell = doctor.xilinxShell;
      pnamePrefix = pname;
      projectName = "qshell-fpga";
      requiresVitisHls = false;
      boards.v80 = {
        xilinxVersion = qshellBoards.v80.xilinxVersion;
        staticBuild = true;
        finalPname = pname;
        cmakeFlags = qshellV80PeerCmakeFlags ++ cmakeFlags;
      };
    };

  qshellV80PeerPackages = mkQshellV80PeerPackages { pname = "qshell-v80-peer"; };

  qshellV80PeerPartnerPackages = coyoteNix.lib.mkCoyoteBoardPackages {
    inherit
      pkgs
      tools
      coyoteRoot
      xilinxShareRoot
      ;
    xilinxShell = doctor.xilinxShell;
    hwSource = "${coyoteRoot}/examples/17_peer_bridge/hw";
    pnamePrefix = "qshell-v80-peer-partner";
    projectName = "example_17_peer_bridge";
    requiresVitisHls = false;
    boards.v80 = {
      xilinxVersion = qshellBoards.v80.xilinxVersion;
      staticBuild = true;
      finalPname = "qshell-v80-peer-partner";
      cmakeFlags = qshellV80PeerCmakeFlags;
    };
  };
in
{
  inherit
    qshellV80PeerCmakeFlags
    mkQshellV80PeerPackages
    qshellV80PeerPackages
    qshellV80PeerPartnerPackages
    ;
}
