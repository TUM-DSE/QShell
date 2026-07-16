{
  description = "QShell host control plane and resident Coyote dynamic service";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";

    coyote = {
      url = "github:taugoust/Coyote/63f4acb2c815bf8cdcd16432908cde3af7140cd6";
      flake = false;
    };

    coyote-nix = {
      url = "github:TUM-DSE/coyote-nix/91f9d4bc52ddbcaf3e0b724b8dc4885426e8c5d3";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    xdb = {
      url = "github:taugoust/xdb/2b37bb4c592906a972a21de91b50d08c0c736b2e";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    doctor-cluster-xilinx.url = "git+ssh://git@github.com/TUM-DSE/doctor-cluster-xilinx.git";
  };

  outputs =
    inputs@{
      nixpkgs,
      flake-utils,
      coyote,
      xdb,
      ...
    }:
    let
      coyoteNix = inputs."coyote-nix";
      doctorClusterXilinx = inputs."doctor-cluster-xilinx";
      linuxSystems = builtins.filter (
        system: builtins.match ".*-linux" system != null
      ) flake-utils.lib.defaultSystems;
    in
    flake-utils.lib.eachSystem linuxSystems (
      system:
      let
        lib = nixpkgs.lib;
        pkgs = nixpkgs.legacyPackages.${system};
        isX86_64 = pkgs.stdenv.hostPlatform.isx86_64;

        coyoteRoot = coyote;
        qshellRevision =
          if inputs.self ? rev then
            inputs.self.rev
          else if inputs.self ? dirtyRev then
            inputs.self.dirtyRev
          else
            "dirty";

        doctor = doctorClusterXilinx.lib.mkXilinxContext { inherit pkgs system; };
        xilinxShareRoot = doctor.xilinxShareRoot;
        tools = coyoteNix.lib.mkTools {
          inherit pkgs coyoteRoot xilinxShareRoot;
          platforms = linuxSystems;
        };
        mkApp = coyoteNix.lib.mkApp;

        qshellHostSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./CMakeLists.txt
            ./include
            ./src
            ./tests
          ];
        };

        qshellHost = pkgs.stdenv.mkDerivation {
          pname = "qshell-host";
          version = "0.1.0";
          src = qshellHostSource;

          nativeBuildInputs = [
            pkgs.cmake
            pkgs.ninja
            pkgs.pkg-config
            pkgs.patchelf
          ];
          buildInputs = [ pkgs.boost ];

          COYOTE_ROOT = coyoteRoot;

          cmakeFlags = [
            "-GNinja"
            "-DQSHELL_BUILD_CLI=ON"
            "-DBUILD_TESTING=ON"
          ];

          doCheck = true;
          checkPhase = ''
            runHook preCheck
            ctest --output-on-failure
            runHook postCheck
          '';

          postInstall = ''
            mkdir -p $out/lib $out/libexec
            mv $out/bin/qshell $out/libexec/qshell

            copied=0
            while IFS= read -r -d $'\0' lib_file; do
              cp -d "$lib_file" $out/lib/
              copied=$((copied + 1))
            done < <(find . \( -type f -o -type l \) -path '*/coyote/*.so*' -print0)

            if [ "$copied" -eq 0 ]; then
              echo "ERROR: no Coyote shared libraries were found under the build tree." >&2
              exit 1
            fi

            lib_path="$out/lib:${
              lib.makeLibraryPath [
                pkgs.boost
                pkgs.stdenv.cc.cc
              ]
            }"
            patchelf --set-rpath "$lib_path" $out/libexec/qshell

            for so in $out/lib/*.so*; do
              [ -e "$so" ] || continue
              if [ -f "$so" ]; then
                patchelf --set-rpath "$lib_path" "$so" || true
              fi
            done

            cat > $out/bin/qshell <<EOF
            #!${pkgs.runtimeShell}
            set -euo pipefail
            export LD_LIBRARY_PATH="$out/lib:\''${LD_LIBRARY_PATH:-}"
            exec $out/libexec/qshell "\$@"
            EOF
            chmod +x $out/bin/qshell
          '';

          meta = {
            description = "QShell host-side control-plane library and CLI";
            mainProgram = "qshell";
            platforms = lib.platforms.linux;
          };
        };

        qshellAbiSource = lib.fileset.toSource {
          root = ./hw;
          fileset = ./hw/src/abi;
        };

        qshellShellHwSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/floorplans
            ./hw/src/abi
            ./hw/src/shell
            ./hw/src/app/service
          ];
        };

        qshellLoopbackAppHwSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/src/abi
            ./hw/src/app/service
          ];
        };

        qshellBoards = {
          u280 = {
            inherit (doctor.boards.u280) xilinxVersion simXilinxVersion;
          };
          v80 = {
            inherit (doctor.boards.v80) xilinxVersion simXilinxVersion;
          };
        };

        mkQshellShellPackage =
          board:
          coyoteNix.lib.mkCoyoteShellPackage {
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
            pname = "qshell-${board}-shell";
            version = "0.1.0";
            provenance = {
              inherit qshellRevision;
              service = "qshell-pass-through";
              serviceAbi = "1";
              seedApplication = "qshell-loopback";
            };
          };

        qshellShells = {
          u280 = mkQshellShellPackage "u280";
          v80 = mkQshellShellPackage "v80";
        };

        mkQshellAppPackage =
          {
            pname,
            hwSource,
            board,
            version ? "0.1.0",
            cmakeFlags ? [ ],
            provenance ? { },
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
            shellPackage = qshellShells.${board};
            provenance = {
              inherit qshellRevision;
              qshellService = "qshell-pass-through";
              qshellServiceAbi = "1";
              caller = provenance;
            };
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
          };
        };

        simulationBoardPackages = coyoteNix.lib.mkCoyoteBoardPackages {
          inherit
            pkgs
            tools
            coyoteRoot
            xilinxShareRoot
            ;
          xilinxShell = doctor.xilinxShell;
          hwSource = qshellShellHwSource;
          pnamePrefix = "qshell-service-simulation";
          projectName = "qshell-fpga";
          version = "0.1.0";
          boards = lib.mapAttrs (
            board: cfg:
            cfg
            // {
              simPname = "qshell-${board}-service-sim";
              simCmakeFlags = [
                "-DBUILD_APP:STRING=0"
                "-DBUILD_STATIC:STRING=0"
                "-DBUILD_SHELL:STRING=1"
                "-DEN_PR:STRING=1"
                "-DEN_SHELL_PBLOCK:STRING=${if board == "u280" then "1" else "0"}"
                "-DSIM_EXTERNAL_DYNAMIC_SERVICE:STRING=1"
              ];
            }
          ) qshellBoards;
        };

        qshellSimulationPackages = {
          qshell-u280-service-sim = simulationBoardPackages.qshell-u280-service-sim;
          qshell-v80-service-sim = simulationBoardPackages.qshell-v80-service-sim;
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

        coyoteDriverPackages = lib.optionalAttrs isX86_64 (
          coyoteNix.lib.mkCoyoteDriverPackages {
            inherit pkgs coyoteRoot;
            inherit (doctor) driverKernels targetPlatforms;
          }
        );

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

        twoStagePackageApiCheck =
          assert qshellShells.u280.coyoteTwoStage.kind == "shell";
          assert qshellShells.u280.coyoteTwoStage.board == "u280";
          assert qshellShells.v80.coyoteTwoStage.kind == "shell";
          assert qshellShells.v80.coyoteTwoStage.board == "v80";
          assert qshellLoopbackApps.u280.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.u280.coyoteTwoStage.shellPackage == qshellShells.u280;
          assert qshellLoopbackApps.v80.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.v80.coyoteTwoStage.shellPackage == qshellShells.v80;
          pkgs.runCommand "qshell-two-stage-package-api" { } ''
            mkdir -p "$out"
            cat > "$out/contract" <<'EOF'
            qshell-u280-shell -> qshell-loopback-u280-app
            qshell-v80-shell -> qshell-loopback-v80-app
            EOF
          '';
      in
      {
        packages = {
          default = qshellHost;
          qshell-host = qshellHost;
          vivado = tools.vivado;
          hw_server = tools.hw_server;
          vitis_hls = tools.vitis_hls;
        }
        // lib.optionalAttrs isX86_64 {
          qshell-u280-shell = qshellShells.u280;
          qshell-v80-shell = qshellShells.v80;
          qshell-loopback-u280-app = qshellLoopbackApps.u280;
          qshell-loopback-v80-app = qshellLoopbackApps.v80;
          inherit (qshellSimulationPackages)
            qshell-u280-service-sim
            qshell-v80-service-sim
            ;
          qshell-xdb-u280 = qshellXdbU280;
          qshell-xdb-v80 = qshellXdbV80;
        }
        // coyoteDriverPackages;

        apps = {
          default = {
            type = "app";
            program = "${qshellHost}/bin/qshell";
            meta.description = "Run the QShell host-side CLI";
          };

          qshell = {
            type = "app";
            program = "${qshellHost}/bin/qshell";
            meta.description = "Run the QShell host-side CLI";
          };

          program-cli = mkApp tools.program-cli "program-cli";
          deploy-hw = mkApp tools.deploy-hw "deploy-hw";
          unload-driver = mkApp tools.unload-driver "unload-driver";
          hot-reset = mkApp tools.hot-reset "hot-reset";
          insert-driver = mkApp tools.insert-driver "insert-driver";
          set-hugepages = mkApp tools.set-hugepages "set-hugepages";
          vivado = mkApp tools.vivado "vivado";
          hw_server = mkApp tools.hw_server "hw_server";
          vitis_hls = mkApp tools.vitis_hls "vitis_hls";
        }
        // lib.optionalAttrs isX86_64 {
          xdb = mkApp qshellXdbU280 "qshell-xdb-u280";
          xdb-u280 = mkApp qshellXdbU280 "qshell-xdb-u280";
          xdb-v80 = mkApp qshellXdbV80 "qshell-xdb-v80";
        };

        devShells = {
          default = coyoteNix.lib.mkCoyoteDevShell {
            inherit pkgs tools coyoteRoot;
            packages = [
              qshellHost
              qshellXdbU280
              pkgs.cmake
              pkgs.ninja
              pkgs.pkg-config
              pkgs.stdenv.cc
              pkgs.clang-tools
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
        }
        // lib.optionalAttrs isX86_64 {
          ultrascale = mkXilinxDevShell doctor.boards.u280;
          versal = mkXilinxDevShell doctor.boards.v80;
          xilinx = mkXilinxDevShell doctor.boards.u280;
        };

        checks = {
          cpp-tests = qshellHost;
        }
        // lib.optionalAttrs isX86_64 {
          two-stage-package-api = twoStagePackageApiCheck;
        };

        lib = {
          inherit
            mkQshellAppPackage
            qshellAbiSource
            qshellLoopbackAppHwSource
            qshellShellHwSource
            ;
          boards = qshellBoards;
          applicationContract = {
            serviceName = "qshell-pass-through";
            serviceAbi = "1";
            recordAbi = 1;
            coyoteExternalServiceInterface = 1;
            hostStreams = 1;
            peerStreams = false;
            serviceMmio = false;
          };
          shellPackages = qshellShells;
        };

        formatter = pkgs.nixfmt-rfc-style;
      }
    );

  nixConfig = {
    extra-sandbox-paths = [
      "/share/xilinx"
      "/bin/touch=/run/current-system/sw/bin/touch"
      "/bin/lscpu=/run/current-system/sw/bin/lscpu"
    ];
  };
}
