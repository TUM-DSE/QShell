{
  description = "QShell ASPLOS'27 artifact: RTL decoding, workload and capacity models, plots";

  inputs = {
    # Toolchain: Verilator, Python 3.12, fonts and the container image.
    nixpkgs.url = "github:NixOS/nixpkgs/a4bf06618f0b5ee50f14ed8f0da77d34ecc19160";

    # Python environment from python/uv.lock (Stim 1.16.0, qLDPC 0.3.3, PyMatching 2.3.1).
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

    # Helios RTL used for the logical-error and queueing experiments. The
    # finite-memory graph is applied as helios/finite-memory.patch.
    helios = {
      url = "git+ssh://git@github.com/TUM-DSE/helios-coyote.git?rev=be0190548bb32b7f0348c977a9985ab03257ff37";
      flake = false;
    };

    # MicroBlossom revision of the routed V80 d=9 image whose implementation
    # reports feed the capacity model; its RTL is the Fig. 7 V80 d=9 bench.
    microblossom = {
      url = "github:taugoust/micro-blossom/aba2ba6cc07ce136548c72a9cffae8f981bdfdab";
      flake = false;
    };

    # MicroBlossom revisions of the other Fig. 7 benches (nix/latency.nix):
    # the V80 d=3 image (also the U280 d=3 RTL), the Rust primal and graphs,
    # and the R5 service firmware logic.
    microblossom-v80-d3 = {
      url = "github:taugoust/micro-blossom/05789990760da81319f1bbfa7f28d7bcc4a8ba0d";
      flake = false;
    };
    microblossom-host = {
      url = "github:taugoust/micro-blossom/f7e3ce599cf25017b0f77d67a0ba3b458b22c1a5";
      flake = false;
    };
    microblossom-r5 = {
      url = "github:taugoust/micro-blossom/b736bd2ad03748af18b1a046dbdb34de41922601";
      flake = false;
    };

    # Docker image builder (layers copied straight to Docker or a registry).
    nix2container = {
      url = "github:nlewo/nix2container/1271f0b785a74d44a01a81d32eece568e0a1296d";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Coyote revision of this branch's QShell flake: AXI-Lite interface and
    # host headers of the Table 3 automation bench (nix/automation.nix).
    coyote = {
      url = "github:TUM-DSE/coyote/07c5e570871a18a107f3b9e120143103d0dc6736";
      flake = false;
    };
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

      heliosSim = import ./nix/helios-sim.nix {
        inherit pkgs;
        helios = inputs.helios;
        distance = 9;
      };

      # The QShell runtime and RTL of this branch (the repository root).
      automationBench = import ./nix/automation.nix {
        inherit pkgs;
        qshell = self.sourceInfo.outPath;
        coyote = inputs.coyote;
      };

      latencyLanes = import ./nix/latency.nix {
        inherit pkgs;
        inherit (inputs) helios;
        microblossomV80D3 = inputs.microblossom-v80-d3;
        microblossomHost = inputs.microblossom-host;
        microblossomR5 = inputs.microblossom-r5;
        microblossomD9Rev = inputs.microblossom.rev;
        microblossomR5Rev = inputs.microblossom-r5.rev;
      };

      fontsConf = pkgs.makeFontsConf { fontDirectories = [ pkgs.libertine ]; };

      evaluation = pkgs.runCommand "qshell-artifact-evaluation" { } ''
        mkdir -p "$out/share/qshell-artifact"
        cp -r ${./evaluation} "$out/share/qshell-artifact/evaluation"
        cp -r ${./reference} "$out/share/qshell-artifact/reference"
        cp -r ${./inspection} "$out/share/qshell-artifact/inspection"
        cp ${./README.md} "$out/share/qshell-artifact/README.md"
      '';

      share = "${evaluation}/share/qshell-artifact";

      provenance = pkgs.writeText "qshell-artifact-provenance.json" (
        builtins.toJSON {
          qshell = self.rev or "dirty";
          helios = inputs.helios.rev;
          helios_patch_sha256 = builtins.hashFile "sha256" ./helios/finite-memory.patch;
          microblossom = inputs.microblossom.rev;
          nixpkgs = nixpkgs.rev;
          verilator = pkgs.verilator.version;
          python = python.interpreter.version;
        }
      );

      mkCommand =
        name: script:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            python.env
            heliosSim
            pkgs.coreutils
          ];
          text = ''
            export QSHELL_ARTIFACT_SHARE=${share}
            export QSHELL_ARTIFACT_PROVENANCE=${provenance}
            export QSHELL_HELIOS_SIM=${lib.getExe heliosSim}
            export QSHELL_LATENCY_LANES=${latencyLanes}/share/qshell-artifact/latency-lanes.json
            export QSHELL_AUTOMATION_BENCH=${automationBench}/bin/automation-bench
            export FONTCONFIG_FILE=${fontsConf}
            export LIBERTINE_FONT_DIR=${pkgs.libertine}/share/fonts/opentype/public
            export MPLCONFIGDIR="''${MPLCONFIGDIR:-''${TMPDIR:-/tmp}/matplotlib}"
            export NUMBA_CACHE_DIR="''${NUMBA_CACHE_DIR:-''${TMPDIR:-/tmp}/numba}"
            mkdir -p "$MPLCONFIGDIR" "$NUMBA_CACHE_DIR"
            exec python3 -E -s ${share}/evaluation/${script} "$@"
          '';
        };

      evaluateRtl = mkCommand "evaluate-rtl" "evaluate_rtl.py";
      plotEvaluation = mkCommand "plot-evaluation" "plot_evaluation.py";
      evaluateLatency = mkCommand "evaluate-latency" "evaluate_latency.py";
      evaluateAutomation = mkCommand "evaluate-automation" "evaluate_automation.py";

      commands = [
        evaluateRtl
        evaluateLatency
        evaluateAutomation
        plotEvaluation
      ];

      docker = import ./nix/docker-image.nix {
        inherit
          pkgs
          commands
          fontsConf
          self
          ;
        nix2container = inputs.nix2container.packages.${system}.nix2container;
        runtime = [
          python.env
          heliosSim
          latencyLanes
          automationBench
          pkgs.libertine
        ];
        heliosRev = inputs.helios.rev;
      };
      inherit (docker) image;
    in
    {
      packages.${system} = {
        default = pkgs.symlinkJoin {
          name = "qshell-artifact";
          paths = commands;
        };
        inherit
          heliosSim
          evaluateRtl
          evaluateLatency
          evaluateAutomation
          plotEvaluation
          latencyLanes
          automationBench
          image
          ;
        load-docker-artifact = docker.load;
        push-docker-artifact = docker.push;
        python = python.env;
      };

      checks.${system} = {
        # Unit tests of the models and plotting inputs; no RTL simulation.
        models =
          pkgs.runCommand "qshell-artifact-model-tests"
            {
              nativeBuildInputs = [ python.env ];
            }
            ''
              export HOME=$TMPDIR MPLCONFIGDIR=$TMPDIR/mpl NUMBA_CACHE_DIR=$TMPDIR/numba
              cp -r ${./evaluation} evaluation
              cp -r ${./reference} reference
              mkdir inspection
              cp -r ${./inspection/implementation-reports} inspection/implementation-reports
              cd evaluation
              python3 -m pytest -q -p no:cacheprovider tests
              touch "$out"
            '';
        # All eight Fig. 7 lanes reproduce the submitted cycle counts.
        latency =
          pkgs.runCommand "qshell-artifact-latency"
            {
              nativeBuildInputs = [ python.env ];
            }
            ''
              export HOME=$TMPDIR MPLCONFIGDIR=$TMPDIR/mpl FONTCONFIG_FILE=${fontsConf}
              export LIBERTINE_FONT_DIR=${pkgs.libertine}/share/fonts/opentype/public
              export QSHELL_ARTIFACT_SHARE=${share}
              export QSHELL_LATENCY_LANES=${latencyLanes}/share/qshell-artifact/latency-lanes.json
              python3 ${./evaluation}/evaluate_latency.py --output run --jobs $NIX_BUILD_CORES
              python3 -c 'import json,sys; c=json.load(open("run/latency/comparison.json")); sys.exit(not all(x["match"] for x in c))'
              touch "$out"
            '';
        # The runtime completes reuse and route installation against the resident RTL.
        automation =
          pkgs.runCommand "qshell-artifact-automation"
            {
              nativeBuildInputs = [ python.env ];
            }
            ''
              export HOME=$TMPDIR QSHELL_ARTIFACT_SHARE=${share}
              export QSHELL_AUTOMATION_BENCH=${automationBench}/bin/automation-bench
              python3 ${./evaluation}/evaluate_automation.py --output run --repetitions 20
              touch "$out"
            '';
        # Zero syndrome and every elementary error of the d=9 graph through the RTL.
        helios-elementary =
          pkgs.runCommand "qshell-artifact-helios-elementary"
            {
              nativeBuildInputs = [
                python.env
                heliosSim
              ];
            }
            ''
              python3 ${./evaluation}/finite_memory_codec.py prepare --distance 9 --out vectors
              ${lib.getExe heliosSim} +input=$PWD/vectors/requests.txt +output=$PWD/vectors/responses.txt
              python3 ${./evaluation}/finite_memory_codec.py validate --directory vectors
              touch "$out"
            '';
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          python.env
          heliosSim
          pkgs.verilator
        ];
      };
    };
}
