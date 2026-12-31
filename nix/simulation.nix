# Simulation runtimes of a QShell shell with an application, and xdb wrappers.
q:
let
  inherit (q)
    coyoteNix
    coyoteRevision
    coyoteRoot
    doctor
    lib
    pkgs
    qshellBoards
    qshellLoopbackAppHwSource
    qshellRevision
    qshellShellHwSource
    system
    tools
    xdb
    xdbRevision
    xilinxShareRoot
    ;

  isRelativeSourceDir =
    dir: dir != "" && !lib.hasPrefix "/" dir && !lib.hasInfix ".." dir && !lib.hasInfix " " dir;

  mkQshellSimulationPackage =
    {
      pname,
      hwSource,
      board,
      version ? "0.1.0",
      applicationSourceDirs ? [ "src" ],
      cmakeFlags ? [ ],
      provenance ? { },
    }:
    assert builtins.hasAttr board qshellBoards;
    assert applicationSourceDirs != [ ];
    assert lib.all isRelativeSourceDir applicationSourceDirs;
    let
      combinedHwSource = pkgs.runCommand "${pname}-combined-hw-source" { } ''
        mkdir -p "$out/application"
        cp -r ${qshellShellHwSource}/. "$out/"
        chmod -R u+w "$out"
        cp -r ${hwSource}/. "$out/application/"
      '';
      applicationSourceSpec = lib.concatStringsSep " " (
        map (path: "application/${path}") applicationSourceDirs
      );
      boardPackages = coyoteNix.lib.mkCoyoteBoardPackages {
        inherit
          pkgs
          tools
          coyoteRoot
          xilinxShareRoot
          version
          ;
        xilinxShell = doctor.xilinxShell;
        hwSource = combinedHwSource;
        pnamePrefix = pname;
        projectName = "qshell-fpga";
        boards = {
          ${board} = qshellBoards.${board} // {
            simPname = pname;
            simCmakeFlags = [
              "-DBUILD_APP:STRING=0"
              "-DBUILD_STATIC:STRING=0"
              "-DBUILD_SHELL:STRING=1"
              "-DEN_PR:STRING=1"
              "-DEN_SHELL_PBLOCK:STRING=${if board == "u280" then "1" else "0"}"
              "-DSIM_EXTERNAL_DYNAMIC_SERVICE:STRING=1"
              "-DQSHELL_APPLICATION_SOURCE_DIRS:STRING=${applicationSourceSpec}"
            ]
            ++ cmakeFlags;
          };
        };
      };
      runtime = boardPackages.${pname};
      simulationMetadata = {
        format = 1;
        kind = "qshell-custom-application-simulation";
        inherit
          applicationSourceDirs
          board
          provenance
          ;
        revisions = {
          qshell = qshellRevision;
          coyote = coyoteRevision;
          xdb = xdbRevision;
        };
        residentService = "qshell";
        residentServiceControlAbi = "qshell-control";
      };
    in
    runtime.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        cat > "$out/qshell-simulation.json" <<'EOF'
        ${builtins.toJSON simulationMetadata}
        EOF
      '';
      passthru = (old.passthru or { }) // {
        qshellSimulation = {
          inherit
            applicationSourceDirs
            board
            combinedHwSource
            provenance
            ;
          applicationHwSource = hwSource;
          residentService = "qshell";
          residentServiceControlAbi = "qshell-control";
        };
      };
    });

  qshellSimulationPackages = {
    qshell-u280-service-sim = mkQshellSimulationPackage {
      pname = "qshell-u280-service-sim";
      hwSource = qshellLoopbackAppHwSource;
      board = "u280";
      applicationSourceDirs = [ "src/app/service" ];
      provenance.application = "stable-loopback-config-0";
    };
    qshell-v80-service-sim = mkQshellSimulationPackage {
      pname = "qshell-v80-service-sim";
      hwSource = qshellLoopbackAppHwSource;
      board = "v80";
      applicationSourceDirs = [ "src/app/service" ];
      provenance.application = "stable-loopback-config-0";
    };
  };

  mkXdbWrapper =
    {
      name,
      board,
      package,
    }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [
        pkgs.git
        package
      ];
      text = ''
        repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
        export XDB_ROOT="''${XDB_ROOT:-$repo_root/.xdb}"
        export XDB_SIM_WORKSPACE="''${XDB_SIM_WORKSPACE:-$repo_root/.build/xdb-sim-${board}}"
        export XDB_SIM_SIMSET="''${XDB_SIM_SIMSET:-sim_1}"
        export XDB_SIM_TOP="''${XDB_SIM_TOP:-tb_user}"
        export XDB_SIM_MODE="''${XDB_SIM_MODE:-behavioral}"
        export XDB_SIM_SESSION="''${XDB_SIM_SESSION:-qshell-${board}}"
        exec xdb "$@"
      '';
      meta = {
        description = "Run pinned xdb for QShell ${board} simulation and debug";
        mainProgram = name;
        platforms = lib.platforms.linux;
      };
    };

  qshellXdbU280 = mkXdbWrapper {
    name = "qshell-xdb-u280";
    board = "u280";
    package = xdb.packages.${system}.xdb-ultrascale;
  };

  qshellXdbV80 = mkXdbWrapper {
    name = "qshell-xdb-v80";
    board = "v80";
    package = xdb.packages.${system}.xdb-versal;
  };

  # sim-loopback-<board>: the loopback app behind the resident service in
  # XSim, as an app and a check.
  simLoopback = lib.genAttrs [ "u280" "v80" ] (
    board:
    import ./sim-loopback.nix {
      inherit pkgs board xilinxShareRoot;
      simPackage = qshellSimulationPackages."qshell-${board}-service-sim";
      xdbWrapper = if board == "v80" then qshellXdbV80 else qshellXdbU280;
      inherit (tools) vivado;
      xilinxShell = doctor.xilinxShell;
      inherit (qshellBoards.${board}) simXilinxVersion;
      revisions = {
        qshell = qshellRevision;
        coyote = coyoteRevision;
        xdb = xdbRevision;
      };
    }
  );
in
{
  inherit
    mkQshellSimulationPackage
    qshellSimulationPackages
    mkXdbWrapper
    qshellXdbU280
    qshellXdbV80
    simLoopback
    ;
}
