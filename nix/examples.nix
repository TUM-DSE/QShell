# Examples (golden image configurations) and the hardware-test library.
q:
let
  inherit (q)
    boardFacts
    coyoteRoot
    doctor
    inputs
    lib
    pkgs
    qshellHost
    qshellV80PeerPackages
    qshellV80PeerPartnerPackages
    tools
    ;

  windowedDecoding = import ./windowed-decoding.nix {
    inherit pkgs lib coyoteRoot;
    inherit (inputs) uv2nix;
    pyproject-nix = inputs."pyproject-nix";
    pyproject-build-systems = inputs."pyproject-build-systems";
  };

  hardwareTest = import ./hardware-test.nix {
    inherit pkgs lib qshellHost;
    # The coyote-nix hardware tools (deploy-hw calls program-cli,
    # hot-reset and set-hugepages) and the site's Xilinx shell.
    boardTools = tools.all ++ [ doctor.xilinxShell ];
    inherit boardFacts;
    boardToolEnv =
      board:
      {
        COYOTE_NIX_IN_XILINX_DEVSHELL = "1";
        FPGA_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
      }
      // lib.optionalAttrs (doctor.boards ? ${board}) {
        FPGA_NIX_XILINX_VERSION = doctor.boards.${board}.xilinxVersion;
      };
  };

  # Golden image configurations: full builds whose 333 MHz static clock
  # must meet timing (nix build .#examples.<name>).
  examples = {
    v80-aurora-peer = hardwareTest.mkExample {
      name = "v80-aurora-peer";
      description = "V80 Aurora peer link: QShell peer image and its partner image";
      images = {
        qshell = qshellV80PeerPackages.qshell-v80-peer;
        partner = qshellV80PeerPartnerPackages.qshell-v80-peer-partner;
      };
    };
  };
  decoderCatalog = import ./decoder-catalog.nix { inherit pkgs lib; };
in
{
  inherit
    windowedDecoding
    hardwareTest
    decoderCatalog
    examples
    ;
}
