# One self-checking XSim run of the loopback application behind the resident
# QShell service: service magic, a service CSR write and readback, one record
# through the service and the loopback, and its completion. `app` is the
# command (`sim-loopback-<board>`); `check` runs it in the build sandbox.
{
  pkgs,
  board,
  simPackage,
  xdbWrapper,
  vivado,
  xilinxShell,
  xilinxShareRoot,
  simXilinxVersion,
}:
let
  name = "sim-loopback-${board}";
  xdb = "${xdbWrapper}/bin/${xdbWrapper.meta.mainProgram}";

  # A one-beat QSH2 syndrome record: 48-byte header and 16 payload bytes
  # (record ABI, docs/contracts/record-abi.md). Class syndrome, END_OF_ROUND,
  # context 0x1234, round 1, schema 1, source 0x80000001, destination 0,
  # capability 1, route version 0, sequence 0.
  syndrome =
    "5153483202010100300000001000000034120000010000000100000001000080"
    + "000000000100000000000000000000000011223344556677"
    + "8899aabbccddeeff";
  # The loopback returns it as a correction: class 2, schema 1, source and
  # destination swapped, sequence 0; payload and the other fields unchanged.
  correction =
    "5153483202020100300000001000000034120000010000000100000000000000"
    + "010000800100000000000000000000000011223344556677"
    + "8899aabbccddeeff";
  zeros = builtins.concatStringsSep "" (builtins.genList (_: "00") 64);

  app = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      vivado
      xilinxShell
    ];
    meta = {
      description = "Run the QShell ${board} loopback simulation and check its result";
      mainProgram = name;
    };
    runtimeEnv = {
      inherit name board;
      XDB = xdb;
      SIM_PACKAGE = simPackage;
      SYNDROME = syndrome;
      CORRECTION = correction;
      ZEROS = zeros;
      SIM_XILINX_VERSION = simXilinxVersion;
      DEFAULT_XILINX_SHELL = "${xilinxShell}/bin/xilinx-shell";
      DEFAULT_XILINX_SHARE_ROOT = toString xilinxShareRoot;
      DEFAULT_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
    };
    text = builtins.readFile ./scripts/sim-loopback.sh;
  };

  check =
    pkgs.runCommand "${name}-check"
      {
        nativeBuildInputs = [ app ];
        __impureHostDeps = [ (toString xilinxShareRoot) ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        ${name} --out "$TMPDIR/run"
        mkdir -p "$out"
        cp "$TMPDIR/run"/*.json "$out/"
      '';
in
{
  inherit app check;
}
