# Development shells: the default (host build, simulation and board tools), the
# per-architecture Xilinx shells and the ABI generator shell.
q:
let
  inherit (q)
    coyoteNix
    coyoteRoot
    doctor
    pkgs
    qshellHost
    qshellXdbU280
    qshellXdbV80
    tools
    treefmtEval
    ;

  qshellShellHook = ''
    export REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  '';

  mkXilinxDevShell =
    board:
    let
      xdbWrapper = if board.board == "v80" then qshellXdbV80 else qshellXdbU280;
    in
    coyoteNix.lib.mkCoyoteDevShell {
      inherit
        pkgs
        tools
        coyoteRoot
        board
        ;
      withXilinx = true;
      xilinxShell = doctor.xilinxShell;
      packages = [
        qshellHost
        xdbWrapper
        tools.checkXilinxEnv
        tools.program-cli
        tools.deploy-hw
        tools.unload-driver
        tools.hot-reset
        tools.insert-driver
        tools.set-hugepages
        tools.gen-verible-filelist
      ];
      sim = {
        workspaceSuffix = "qshell-${board.board}";
        projectName = "qshell-fpga.xpr";
        simset = "sim_1";
        top = "tb_user";
        mode = "behavioral";
        session = "qshell-${board.board}";
      };
      shellHook = doctor.hostFpgaEnvShellFragment + qshellShellHook;
    };
in
{
  abi = pkgs.mkShell {
    packages = [
      pkgs.python3
      pkgs.gitMinimal
    ];
  };
  default = coyoteNix.lib.mkCoyoteDevShell {
    inherit pkgs tools coyoteRoot;
    packages = [
      qshellHost
      qshellXdbU280
      treefmtEval.config.build.wrapper
      pkgs.cmake
      pkgs.ninja
      pkgs.pkg-config
      pkgs.stdenv.cc
      pkgs.clang-tools
      pkgs.python3
      pkgs.verilator
      pkgs.gdb
      tools.checkXilinxEnv
      tools.program-cli
      tools.deploy-hw
      tools.unload-driver
      tools.hot-reset
      tools.insert-driver
      tools.set-hugepages
      tools.gen-verible-filelist
    ];
    shellHook = qshellShellHook;
  };
  ultrascale = mkXilinxDevShell doctor.boards.u280;
  versal = mkXilinxDevShell doctor.boards.v80;
  xilinx = mkXilinxDevShell doctor.boards.u280;
}
