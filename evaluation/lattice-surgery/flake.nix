{
  description = "QShell lattice surgery: d=3 ZZ measurement through the A72 MicroBlossom in RTL";

  inputs = {
    # Pinned toolchain and Python lock (Stim 1.16.0, qLDPC 0.3.3, PyMatching 2.3.1).
    nixpkgs.url = "github:NixOS/nixpkgs/a4bf06618f0b5ee50f14ed8f0da77d34ecc19160";
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix/e3b599ca2e7fcf93d4edf65d7f19bbf6491724f3";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix/7ae60727d4fc2e41aefd30da665e4f92ba8298f1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs/7c06967eca687f3482624250428cc12f43c92523";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.uv2nix.follows = "uv2nix";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    # A72 decoder (aarch64, run under qemu), Verilator accelerator co-simulation, graph
    # conversion and the minimum-weight reference.
    microblossom.url = "github:taugoust/micro-blossom/302f4eada43cc11e570e37d13cbe88f9d8df3267";
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = pkgs.lib;
      python = import ./nix/python.nix {
        inherit pkgs;
        inherit (inputs) uv2nix pyproject-nix pyproject-build-systems;
      };
      mb = inputs.microblossom.packages.${system};
      simTools = mb.microblossom-a72-sim-tools;
      sources = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          (lib.fileset.fileFilter (file: file.hasExt "py") ./.)
          ./qshell-lane
        ];
      };
      command =
        name: script: extra:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            python.env
            pkgs.coreutils
            pkgs.util-linux # taskset
          ];
          text = ''
            export MPLCONFIGDIR="''${MPLCONFIGDIR:-''${TMPDIR:-/tmp}/matplotlib}"
            export NUMBA_CACHE_DIR="''${NUMBA_CACHE_DIR:-''${TMPDIR:-/tmp}/numba}"
            mkdir -p "$MPLCONFIGDIR" "$NUMBA_CACHE_DIR"
            exec python3 -E -s ${sources}/${script} ${extra} "$@"
          '';
        };
      qshellLane = pkgs.writeShellApplication {
        name = "lattice-surgery-qshell-lane";
        runtimeInputs = [
          python.env
          pkgs.coreutils
          pkgs.util-linux
          pkgs.verilator
          pkgs.jdk11
          pkgs.gnumake
          pkgs.stdenv.cc
          pkgs.python3
        ];
        runtimeEnv = {
          QSHELL_LANE_JAR = "${mb.microblossom-scala}/share/java/microblossom.jar";
          QSHELL_LANE_RTL = "${inputs.microblossom}/src/qshell/rtl";
          QSHELL_LANE_ABI = "${qshellAbiSource}/src/abi/hdl/qshell_abi_generated.svh";
          QSHELL_LANE_DECODER = "${simTools}/bin/microblossom_qshell_bench_decode";
        };
        text = ''exec python3 -E -s ${sources}/qshell_lane.py "$@"'';
      };
      qshellAbiSource = inputs.microblossom.inputs.qshell.lib.${system}.qshellAbiSource;
      tools = lib.concatStringsSep " " [
        "--e2e ${mb.microblossom-a72-sim-e2e}/bin/microblossom-a72-sim-e2e"
        "--graph-tool ${simTools}/bin/microblossom_graph_from_initializer"
      ];
    in
    {
      packages.${system} = {
        python = python.env;
        lattice-surgery-sweep = command "lattice-surgery-sweep" "run.py" tools;
        lattice-surgery-experiment = command "lattice-surgery-experiment" "experiment.py" "";
        lattice-surgery-latency = command "lattice-surgery-latency" "latency.py" "";
        lattice-surgery-report = command "lattice-surgery-report" "report.py" "";
        lattice-surgery-qshell-lane = qshellLane;
        inherit (mb) microblossom-a72-sim-e2e microblossom-a72-sim-tools;
      };

      checks.${system}.circuit =
        pkgs.runCommand "lattice-surgery-circuit-check" { nativeBuildInputs = [ python.env ]; }
          ''
            export HOME=$TMPDIR NUMBA_CACHE_DIR=$TMPDIR/numba MPLCONFIGDIR=$TMPDIR/mpl
            cp ${sources}/*.py .
            python3 -m pytest -q -p no:cacheprovider test_lattice_surgery.py
            touch "$out"
          '';

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          python.env
          mb.microblossom-a72-sim-e2e
          mb.microblossom-a72-sim-tools
        ];
      };
    };
}
