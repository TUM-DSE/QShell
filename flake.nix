{
  description = "QShell host-side control-plane and FPGA shell components";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";

    coyote = {
      url = "github:taugoust/Coyote";
      flake = false;
    };

    coyote-nix = {
      type = "github";
      owner = "TUM-DSE";
      repo = "coyote-nix";
      ref = "master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    doctor-cluster-xilinx.url = "git+ssh://git@github.com/TUM-DSE/doctor-cluster-xilinx.git";
  };

  outputs =
    inputs@{
      nixpkgs,
      flake-utils,
      coyote,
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

        source = ./.;
        coyoteRoot = coyote;

        doctor = doctorClusterXilinx.lib.mkXilinxContext { inherit pkgs system; };
        xilinxShareRoot = doctor.xilinxShareRoot;
        tools = coyoteNix.lib.mkTools {
          inherit pkgs coyoteRoot xilinxShareRoot;
          platforms = linuxSystems;
        };
        mkApp = coyoteNix.lib.mkApp;

        qshellHost = pkgs.stdenv.mkDerivation {
          pname = "qshell-host";
          version = "0.1.0";
          src = source;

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

        qshellShellSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/src/init_ip.tcl
            ./hw/src/vfpga_top.svh
            ./hw/src/hdl/00_qshell_pkg.sv
            ./hw/src/hdl/qshell_correction_router.sv
            ./hw/src/hdl/qshell_coyote_wrapper.sv
            ./hw/src/hdl/qshell_round_router.sv
            ./hw/src/hdl/qshell_shell.sv
          ];
        };

        qshellLoopbackServiceSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/src/hdl/qshell_loopback_service.sv
            ./hw/src/hdl/qshell_service_slot_0.sv
          ];
        };

        mkQshellHwSource =
          {
            name ? "qshell-hw-source",
            serviceSource ? null,
            serviceSources ? [ ],
          }:
          let
            allServiceSources = serviceSources ++ lib.optional (serviceSource != null) serviceSource;
          in
          pkgs.runCommand name { } ''
            mkdir -p "$out"
            cp -r ${qshellShellSource}/. "$out/"
            chmod -R u+w "$out"
            ${lib.concatMapStringsSep "\n" (src: ''
              cp -r ${src}/. "$out/"
              chmod -R u+w "$out"
            '') allServiceSources}
          '';

        qshellBoards = {
          u280 = {
            inherit (doctor.boards.u280) xilinxVersion simXilinxVersion;
          };
          v80 = {
            inherit (doctor.boards.v80) xilinxVersion simXilinxVersion;
          };
        };

        mkQshellCoyoteImage =
          {
            pnamePrefix,
            serviceSource ? null,
            serviceSources ? [ ],
            boards ? qshellBoards,
            projectName ? "qshell-fpga",
            version ? "0.1.0",
          }:
          coyoteNix.lib.mkCoyoteBoardPackages {
            inherit
              pkgs
              tools
              coyoteRoot
              xilinxShareRoot
              pnamePrefix
              projectName
              boards
              version
              ;
            hwSource = mkQshellHwSource {
              name = "${pnamePrefix}-hw-source";
              inherit serviceSource serviceSources;
            };
            xilinxShell = doctor.xilinxShell;
          };

        qshellLoopbackHwPackages = lib.optionalAttrs isX86_64 (mkQshellCoyoteImage {
          pnamePrefix = "qshell-loopback";
          serviceSource = qshellLoopbackServiceSource;
        });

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
              workspaceSuffix = board.board;
              projectName = "qshell-fpga.xpr";
              simset = "sim_1";
              top = "tb_user";
              mode = "behavioral";
              session = board.board;
            };
            shellHook = doctor.hostFpgaEnvShellFragment + qshellShellHook;
          };
      in
      {
        packages = {
          default = qshellHost;
          qshell-host = qshellHost;
          vivado = tools.vivado;
          hw_server = tools.hw_server;
          vitis_hls = tools.vitis_hls;
        }
        // qshellLoopbackHwPackages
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
        };

        devShells = {
          default = coyoteNix.lib.mkCoyoteDevShell {
            inherit pkgs tools coyoteRoot;
            packages = [
              qshellHost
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
        };

        lib = {
          inherit
            mkQshellCoyoteImage
            mkQshellHwSource
            qshellLoopbackServiceSource
            qshellShellSource
            ;
          boards = qshellBoards;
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
