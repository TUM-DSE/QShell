{
  description = "QShell host control plane and resident Coyote dynamic service";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    # Check-local compiler for Coyote's interface-sized queue parameters.
    verilator-nixpkgs.url = "github:NixOS/nixpkgs/0c88e1f2bdb93d5999019e99cb0e61e1fe2af4c5";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    coyote = {
      url = "github:TUM-DSE/coyote/704e9cb31a7f9cc81265ceca965b219224b3967e";
      flake = false;
    };
    # Coyote for host software only (qshell-host and reconfigure-app); FPGA
    # images keep `coyote`. Same tree as `coyote` plus the host library's
    # device-namespace selection, so host programs find the nodes of the legacy
    # (coyote_fpga_*) and of the isolated (coyote_<family>_fpga_*) driver
    # without COYOTE_DEVICE_PREFIX. Let it follow `coyote` once `coyote`
    # includes that change.
    host-coyote = {
      url = "github:TUM-DSE/coyote/bb2f2cd305df3a519b5cb77ddffcdc3a02cf609b";
      flake = false;
    };
    # Coyote of the V80 peer partner image only (example 17, the host bridge
    # that holds each record before sending it). Its peer transport is the
    # same as `coyote`'s, so the partner links with QShell's peer image.
    peer-partner-coyote = {
      url = "github:TUM-DSE/coyote/d325d1dc1ef3c9b908561b5c59f9d0e1186fc236";
      flake = false;
    };
    coyote-nix = {
      url = "github:TUM-DSE/coyote-nix/d86ee5ef2adbb91310448b278f14890d402fa825";
      inputs.coyote.follows = "coyote";
      inputs.coyoteDriver.follows = "coyote";
      inputs.site.follows = "doctor-cluster-xilinx";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    xdb = {
      url = "github:taugoust/xdb/resident-service-simulation-control";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    doctor-cluster-xilinx.url = "github:TUM-DSE/doctor-cluster-xilinx";
    # Board facts for the hardware tools' --board lookup only (PCIe address,
    # root port, rescan method, UARTs, other FPGAs). Images keep
    # doctor-cluster-xilinx; fold this into it once that input carries the
    # same facts.
    board-facts = {
      url = "github:TUM-DSE/doctor-cluster-xilinx/develop";
      inputs.doctor-cluster-config.follows = "doctor-cluster-xilinx/doctor-cluster-config";
      inputs.flake-utils.follows = "flake-utils";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # The R5 provider static checkpoint excludes the resident QShell service, so
    # the residual-forwarding R5 shell reuses the PL-mover shell's static build
    # (same Coyote and coyote-nix revisions).
    r5-mover-static = {
      url = "github:TUM-DSE/QShell/081b68a1bd87981b0506a9fa12bd6a8996fb4179";
      inputs.coyote.follows = "coyote";
      inputs.coyote-nix.follows = "coyote-nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.doctor-cluster-xilinx.follows = "doctor-cluster-xilinx";
    };

    # Python environment of the windowed-decoding experiment
    # (tools/windowed-decoding/uv.lock: Stim, qLDPC, PyMatching).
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
  };

  outputs =
    inputs@{
      nixpkgs,
      verilator-nixpkgs,
      flake-utils,
      coyote,
      xdb,
      ...
    }:
    let
      coyoteNix = inputs."coyote-nix";
      doctorClusterXilinx = inputs."doctor-cluster-xilinx";
      # Coyote and the Xilinx tools only exist on x86_64-linux.
      systems = [ "x86_64-linux" ];
    in
    flake-utils.lib.eachSystem systems (
      system:
      let
        lib = nixpkgs.lib;
        pkgs = nixpkgs.legacyPackages.${system};
        coyotePathVerilator = verilator-nixpkgs.legacyPackages.${system}.verilator;

        coyoteRoot = coyote;
        hostCoyoteRoot = inputs.host-coyote;
        peerPartnerCoyoteRoot = inputs.peer-partner-coyote;
        inputRevision =
          input:
          if input ? rev then
            input.rev
          else if input ? dirtyRev then
            input.dirtyRev
          else
            "dirty";
        qshellRevision = inputRevision inputs.self;
        coyoteRevision = inputRevision coyote;
        coyoteNixRevision = inputRevision coyoteNix;
        xdbRevision = inputRevision xdb;

        doctor = doctorClusterXilinx.lib.mkXilinxContext { inherit pkgs system; };
        xilinxShareRoot = doctor.xilinxShareRoot;
        boardFacts = inputs.board-facts.lib.hosts;
        tools = coyoteNix.lib.mkTools {
          inherit
            pkgs
            coyoteRoot
            xilinxShareRoot
            boardFacts
            ;
          platforms = systems;
        };
        # The same tools with the Vivado 2025.1 xilplmi sparse-IPI repair declared as
        # tool data. Only the R5 shell image stage uses it (mkQshellV80CoprocessorShell).
        plmTools = coyoteNix.lib.mkTools {
          inherit pkgs coyoteRoot xilinxShareRoot;
          platforms = systems;
          toolDataOverlay = {
            version = "2025.1";
            root = coyoteNix.packages.${system}.xilplmi-sparse-ipi-tool-data;
          };
        };
        coyoteSourceChecks = coyoteNix.lib.mkCoyoteSourceChecks {
          inherit pkgs coyoteRoot;
        };
        qshellFakeXilinxTools = pkgs.runCommand "qshell-fake-xilinx-tools" { } ''
          mkdir -p "$out/bin"
          for tool in vivado xsc vitis_hls; do
            cat > "$out/bin/$tool" <<'EOF'
          #!${pkgs.runtimeShell}
          exit 0
          EOF
            chmod +x "$out/bin/$tool"
          done
        '';
        mkApp = coyoteNix.lib.mkApp;
        diagramTools = import ./nix/generate-diagram.nix { inherit pkgs; };
        inherit (diagramTools) generateDiagram;
        architectureDiagram = generateDiagram ./docs/qshell-overview-standalone.tex;
        updateArchitectureDiagram = pkgs.writeShellApplication {
          name = "update-architecture-diagram";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.git
          ];
          text = ''
            repository_root="$(git rev-parse --show-toplevel)"
            install -m644 \
              ${architectureDiagram}/qshell-overview.svg \
              "$repository_root/docs/qshell-overview.svg"
          '';
        };
        treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";
          programs.clang-format.enable = true;
          programs.nixfmt = {
            enable = true;
            package = pkgs.nixfmt-rfc-style;
          };
          programs.ruff-format.enable = true;
          programs.shfmt.enable = true;
          settings.global.excludes = [
            "app"
            "docs/context/**"
            "include/qshell/qshell_abi_generated.hpp"
            "tests/generated/**"
            "v80-app"
            "v80-shell"
            "vitis_hls.log"
          ];
        };

        qshellEvaluationSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./CMakeLists.txt
            ./include/qshell/abi.hpp
            ./include/qshell/evaluation.hpp
            ./include/qshell/host_os.hpp
            ./include/qshell/qshell_abi_generated.hpp
            ./include/qshell/reference_model.hpp
            ./src/abi.cpp
            ./src/evaluate.cpp
            ./src/evaluation.cpp
            ./src/evaluation_io.cpp
            ./src/host_os.cpp
            ./src/reference_model.cpp
            ./tests/evaluation_test.cpp
            ./tests/fixtures/evaluation
          ];
        };

        qshellHostSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./CMakeLists.txt
            ./contracts
            ./include
            ./src
            ./tests
          ];
        };

        qshellEvaluation = pkgs.stdenv.mkDerivation {
          pname = "qshell-evaluator";
          version = "0.1.0";
          src = qshellEvaluationSource;

          nativeBuildInputs = [
            pkgs.cmake
            pkgs.ninja
          ];
          buildInputs = [ pkgs.nlohmann_json ];

          cmakeFlags = [
            "-GNinja"
            "-DQSHELL_EVALUATION_ONLY=ON"
            "-DQSHELL_BUILD_CLI=ON"
            "-DBUILD_TESTING=ON"
          ];

          doCheck = true;
          checkPhase = ''
            runHook preCheck
            ctest --output-on-failure
            runHook postCheck
          '';

          meta = {
            description = "Portable QShell trace-driven evaluator";
            mainProgram = "qshell-evaluate";
            platforms = lib.platforms.unix;
          };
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
          buildInputs = [
            pkgs.boost
            pkgs.nlohmann_json
          ];

          COYOTE_ROOT = hostCoyoteRoot;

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
            mv $out/bin/qshell-evaluate $out/libexec/qshell-evaluate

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
            patchelf --set-rpath "$lib_path" $out/libexec/qshell-evaluate

            for so in $out/lib/*.so*; do
              [ -e "$so" ] || continue
              if [ -f "$so" ]; then
                patchelf --set-rpath "$lib_path" "$so" || true
              fi
            done

            for program in qshell qshell-evaluate; do
              cat > $out/bin/$program <<EOF
            #!${pkgs.runtimeShell}
            set -euo pipefail
            export LD_LIBRARY_PATH="$out/lib:\''${LD_LIBRARY_PATH:-}"
            exec $out/libexec/$program "\$@"
            EOF
              chmod +x $out/bin/$program
            done
          '';

          meta = {
            description = "QShell host-side control-plane library and CLI";
            mainProgram = "qshell";
            platforms = lib.platforms.linux;
          };
        };

        evaluationFixtureResults =
          pkgs.runCommand "qshell-evaluation-fixture-results"
            {
              nativeBuildInputs = [
                pkgs.jq
                qshellEvaluation
              ];
            }
            ''
              mkdir -p "$out/scenarios" "$out/results"
              for policy in static generic qshell qshell-timeshare; do
                jq --arg policy "$policy" '.policy = $policy' \
                  ${./tests/fixtures/evaluation/comparison.json} \
                  > "$out/scenarios/$policy.json"
                qshell-evaluate "$out/scenarios/$policy.json" \
                  "$out/results/$policy.json"
              done
              cp ${./tests/fixtures/evaluation/fallback.json} \
                "$out/scenarios/qshell-fallback.json"
              qshell-evaluate "$out/scenarios/qshell-fallback.json" \
                "$out/results/qshell-fallback.json"

              for result in "$out"/results/*.json; do
                jq -e \
                  '.rounds.offered == (.rounds.completed + .rounds.rejected)' \
                  "$result" >/dev/null
              done
              # This unchanged tight toy profile now rejects admission:
              # primary/fallback bounds 460/410 ns exceed its 200 ns deadline.
              jq -e '
                .requests.admitted == 0 and .requests.rejected == .requests.total and
                .requests.rejection_reasons == ["deadline_not_met"] and
                .rounds.completed == 0 and .rounds.rejected == .rounds.offered and
                .rounds.deadline_misses == .rounds.rejected and
                .rounds.completed_deadline_misses == 0 and
                .fallback_activations == 0 and (.latency_ns.samples | length) == 0
              ' "$out/results/qshell-fallback.json" >/dev/null
              jq -s --arg qshell_revision '${qshellRevision}' \
                '{format: 1, qshell_revision: $qshell_revision, results: .}' \
                "$out"/results/*.json > "$out/results.json"
            '';

        evaluationPlotPython = pkgs.python3.withPackages (ps: [
          ps.matplotlib
          ps.seaborn
        ]);
        evaluationFigureFonts = pkgs.makeFontsConf {
          fontDirectories = [ pkgs.libertine ];
        };

        paperEvaluationResults =
          pkgs.runCommand "qshell-paper-evaluation-results"
            {
              nativeBuildInputs = [
                pkgs.jq
                qshellEvaluation
              ];
            }
            ''
              set -euo pipefail
              mkdir -p "$out/scenarios/dynamic" "$out/results/dynamic" \
                "$out/scenarios/routing" "$out/results/routing" "$out/plot-data"

              for workload in low nominal overload; do
                case "$workload" in
                  low) request_spacing_ns=6400 ;;
                  nominal) request_spacing_ns=3200 ;;
                  overload) request_spacing_ns=1600 ;;
                esac
                source=${./tests/fixtures/evaluation}/paper-$workload.json
                jq -e --argjson spacing "$request_spacing_ns" '
                  .platform.slots == 10 and
                  .workload.contexts == 64 and
                  .workload.rounds_per_context == 32 and
                  .workload.round_spacing_ns == 1000 and
                  .workload.deadline_ns == 1000 and
                  .workload.request_spacing_ns == $spacing and
                  .fallback_service.service_name == "synthetic-surface-d9-spare" and
                  .fallback_service.code_family == .service.code_family and
                  .fallback_service.problem_size == .service.problem_size and
                  .fallback_service.decoder_class == .service.decoder_class and
                  .fallback_service.quality_class == .service.quality_class and
                  .fallback_service.decoder_latency_ns == .service.decoder_latency_ns and
                  .fallback_service.service_rate_records_per_second ==
                    .service.service_rate_records_per_second and
                  .workload.fallback_on_predicted_miss == true
                ' "$source" >/dev/null
                for policy in static generic qshell qshell-timeshare qshell-fallback; do
                  scenario="$out/scenarios/dynamic/$workload-$policy.json"
                  result="$out/results/dynamic/$workload-$policy.json"
                  jq --arg policy "$policy" '.policy = $policy' "$source" > "$scenario"
                  echo "evaluating dynamic $workload $policy" >&2
                  qshell-evaluate "$scenario" "$result.raw"
                  jq --arg workload "$workload" '. + {workload: $workload}' \
                    "$result.raw" > "$result"
                  rm "$result.raw"
                  jq -e '
                    .rounds.offered == (.rounds.completed + .rounds.rejected) and
                    (.backlog | length) > 0 and
                    (.latency_ns | has("mean") and has("p99") and has("samples"))
                  ' "$result" >/dev/null
                done
                reference=$(jq -S 'del(.policy)' \
                  "$out/scenarios/dynamic/$workload-static.json")
                for scenario in "$out/scenarios/dynamic/$workload-"*.json; do
                  test "$(jq -S 'del(.policy)' "$scenario")" = "$reference"
                done
              done

              for contexts in 1 2 4 8 16 32 64; do
                for mode in dedicated fallback timeshared; do
                  case "$mode" in
                    dedicated)
                      policy=qshell
                      slots=10
                      streams=1
                      ;;
                    fallback)
                      policy=qshell-fallback
                      slots=10
                      streams=$contexts
                      ;;
                    timeshared)
                      policy=qshell-timeshare
                      slots=10
                      streams=$contexts
                      ;;
                  esac
                  scenario="$out/scenarios/routing/$mode-$contexts.json"
                  result="$out/results/routing/$mode-$contexts.json"
                  jq --arg policy "$policy" --arg mode "$mode" \
                    --argjson contexts "$contexts" --argjson slots "$slots" \
                    --argjson streams "$streams" '
                      .name = ("routing-" + $mode + "-" + ($contexts | tostring)) |
                      .policy = $policy |
                      .platform.slots = $slots |
                      .service.max_streams = $streams |
                      .service.queue_records = 1 |
                      .fallback_service.max_streams = $streams |
                      .fallback_service.queue_records = 1 |
                      .workload.contexts = $contexts |
                      .workload.rounds_per_context = 16 |
                      .workload.request_spacing_ns = 0 |
                      .workload.round_spacing_ns = 800 |
                      del(.workload.fallback_trigger_round) |
                      del(.workload.primary_failure_round) |
                      .workload.fallback_on_predicted_miss = true
                    ' ${./tests/fixtures/evaluation/paper-overload.json} > "$scenario"
                  echo "evaluating routing $mode $contexts" >&2
                  qshell-evaluate "$scenario" "$result.raw"
                  jq --arg experiment "$mode" --argjson contexts "$contexts" \
                    --argjson slots "$slots" \
                    '. + {experiment: $experiment, contexts: $contexts, slots: $slots}' \
                    "$result.raw" > "$result"
                  rm "$result.raw"
                done
              done

              for contexts in 8 16 32 48 64; do
                for fallback in without with; do
                  if [ "$fallback" = with ]; then
                    policy=qshell-fallback
                  else
                    policy=qshell-timeshare
                  fi
                  scenario="$out/scenarios/routing/$fallback-fallback-$contexts.json"
                  result="$out/results/routing/$fallback-fallback-$contexts.json"
                  jq --arg policy "$policy" --arg fallback "$fallback" \
                    --argjson contexts "$contexts" '
                      .name = ("routing-" + $fallback + "-fallback-" + ($contexts | tostring)) |
                      .policy = $policy |
                      .platform.slots = 10 |
                      .service.max_streams = $contexts |
                      .service.queue_records = 1 |
                      .fallback_service.max_streams = $contexts |
                      .fallback_service.queue_records = 1 |
                      .workload.contexts = $contexts |
                      .workload.rounds_per_context = 16 |
                      .workload.request_spacing_ns = 0 |
                      .workload.round_spacing_ns = 800 |
                      del(.workload.fallback_trigger_round) |
                      del(.workload.primary_failure_round) |
                      .workload.fallback_on_predicted_miss = true
                    ' ${./tests/fixtures/evaluation/paper-overload.json} > "$scenario"
                  echo "evaluating routing $fallback fallback $contexts" >&2
                  qshell-evaluate "$scenario" "$result.raw"
                  jq --arg experiment "$fallback-fallback" \
                    --argjson contexts "$contexts" \
                    '. + {experiment: $experiment, contexts: $contexts, slots: 10}' \
                    "$result.raw" > "$result"
                  rm "$result.raw"
                done
              done

              jq -s --arg qshell_revision '${qshellRevision}' '
                {
                  format: 1,
                  qshell_revision: $qshell_revision,
                  experiment: "dynamic-workloads",
                  results: .
                }
              ' "$out"/results/dynamic/*.json > "$out/plot-data/dynamic.json"
              jq -s --arg qshell_revision '${qshellRevision}' '
                {
                  format: 1,
                  qshell_revision: $qshell_revision,
                  experiment: "routing-fallback",
                  results: .
                }
              ' "$out"/results/routing/*.json > "$out/plot-data/routing.json"
              jq --arg qshell_revision '${qshellRevision}' '
                {
                  format: 1,
                  qshell_revision: $qshell_revision,
                  experiment: "overload-backlog",
                  results: [.results[] | select(.scenario == "paper-overload")]
                }
              ' "$out/plot-data/dynamic.json" > "$out/plot-data/backlog.json"
              jq -e '
                (.results | length) == 15 and
                ([.results[].scenario] | unique | length) == 3 and
                ([.results[].policy] | unique | length) == 5
              ' "$out/plot-data/dynamic.json" >/dev/null
              jq -e '
                (.results | length) == 31 and
                ([.results[] | [.experiment, .contexts]] | unique | length) == 31 and
                ([.results[] |
                  select(.rounds.offered != (.rounds.completed + .rounds.rejected))] |
                  length) == 0 and
                ([.results[].slots] | all(. == 10)) and
                ([.results[] |
                  (.requests.total == (.requests.admitted + .requests.rejected)) and
                  ((.requests.rejection_reasons | length) == .requests.rejected) and
                  ((.latency_ns.samples | length) == .rounds.completed) and
                  (.rounds.deadline_misses ==
                    (.rounds.rejected + .rounds.completed_deadline_misses)) and
                  (.rounds.completed_deadline_misses ==
                    ([.latency_ns.samples[] | select(. >= 1000)] | length)) and
                  (if .requests.admitted == 0 then
                    .rounds.completed == 0 and .rounds.rejected == .rounds.offered and
                    .fallback_activations == 0 and
                    (.requests.rejection_reasons | all(. == "deadline_not_met"))
                   else .fallback_activations <= .requests.admitted end)
                ] | all) and
                # The new L/gap bound admits at most five streams per service:
                # n=6 costs (5*80+7)*2 + 190 = 1004 ns > 1000 ns.
                # Five streams at 800 ns rounds do not overload a 160 ns service;
                # neither variant needs activation or misses a completed round.
                ([.results[] | select(.experiment == "with-fallback" or
                                         .experiment == "without-fallback") |
                  .fallback_activations == 0 and
                  .rounds.completed_deadline_misses == 0] | all)
              ' "$out/plot-data/routing.json" >/dev/null
              jq -e '(.results | length) == 5' \
                "$out/plot-data/backlog.json" >/dev/null
              jq -s --arg qshell_revision '${qshellRevision}' '
                {
                  format: 1,
                  qshell_revision: $qshell_revision,
                  dynamic: .[0].results,
                  routing: .[1].results
                }
              ' "$out/plot-data/dynamic.json" "$out/plot-data/routing.json" \
                > "$out/results.json"
            '';

        evaluationFigures =
          pkgs.runCommand "qshell-evaluation-figures"
            {
              nativeBuildInputs = [ evaluationPlotPython ];
            }
            ''
              set -euo pipefail
              work="$TMPDIR/qshell-evaluation-plots"
              mkdir -p "$work" "$out/figures"
              cp ${./tools/evaluation/common.py} "$work/common.py"
              cp ${./tools/evaluation/plots.py} "$work/plots.py"
              export SOURCE_DATE_EPOCH=0
              export HOME=$TMPDIR
              export FONTCONFIG_FILE=${evaluationFigureFonts}
              export LIBERTINE_FONT_DIR=${pkgs.libertine}/share/fonts/opentype/public
              export MPLCONFIGDIR=$TMPDIR/matplotlib
              export QSHELL_EVALUATION_RESULTS=${paperEvaluationResults}
              export QSHELL_EVALUATION_OUTPUT="$out/figures"
              mkdir -p "$MPLCONFIGDIR"
              cd "$work"
              python plots.py
              for figure in \
                dynamic_workload_latency.pdf \
                dynamic_workload_deadline_misses.pdf \
                dynamic_workload_backlog.pdf \
                routing_fallback.pdf; do
                test -s "$out/figures/$figure"
              done
            '';

        qshellAbiSource = lib.fileset.toSource {
          root = ./hw;
          fileset = ./hw/src/abi;
        };

        qshellContractSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./abi
            ./contracts
            ./docs/contracts
            ./tools/generate_abi.py
            ./tools/update_generated_abi.sh
            ./include/qshell/qshell_abi_generated.hpp
            ./tests/generated/qshell_golden_fixtures.hpp
            ./hw/src/abi/hdl/qshell_abi_generated.svh
            ./hw/tests/qshell_golden_fixtures.svh
          ];
        };

        qshellShellHwSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/floorplans
            ./hw/src/abi
            ./hw/src/control
            ./hw/src/shell
            ./hw/src/app/service
          ];
        };

        qshellProviderShellHwSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/floorplans
            ./hw/src/abi
            ./hw/src/control
            ./hw/src/shell
            ./hw/src/app/service
            ./hw/src/app/coprocessor-loopback
          ];
        };

        qshellV80CoprocessorStaticHwSource = lib.fileset.toSource {
          root = ./hw;
          fileset = lib.fileset.unions [
            ./hw/CMakeLists.txt
            ./hw/static-fixture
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
              pname = "qshell-${board}${
                if regionConfiguration == null then "" else "-regions"
              }${pkgs.lib.optionalString packedHostReturn "-packed"}${pkgs.lib.optionalString slotTraceFifo "-trace-fifo"}${pkgs.lib.optionalString residualForwarding "-residual-forwarding"}${pkgs.lib.optionalString a72 "-a72"}-shell";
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
              provenance = {
                inherit
                  qshellRevision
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

        qshellV80RegionConfiguration = import ./nix/v80-region-layout.nix {
          inherit pkgs;
          inherit (coyoteNix.lib) mkCoyoteRegionLayout;
        };
        # The A72 shell's slots are the same; only its service placement differs.
        qshellV80A72RegionConfiguration = import ./nix/v80-region-layout.nix {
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
        # syndromes between decoding windows (docs/windowed-decoding.md).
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

        # V80 QShell with the Coyote peer link on QSFP3, and the partner image
        # that bridges a host stream to the same link. The cage's pins are
        # top-level ports, so both are flat images built with their static
        # layer (Gen4 host link, 333 MHz static clock).
        qshellV80PeerCmakeFlagsFor = root: [
          "-DCYT_DIR:PATH=${root}"
          "-DBUILD_APP:STRING=0"
          "-DBUILD_STATIC:STRING=1"
          "-DBUILD_SHELL:STRING=0"
          "-DSCLK_F:STRING=333"
          "-DPCIE_GEN:STRING=4"
          "-DEN_PEER:STRING=1"
          "-DPEER_BACKEND:STRING=aurora_gtm"
          "-DPEER_QSFP:STRING=3"
        ];
        qshellV80PeerCmakeFlags = qshellV80PeerCmakeFlagsFor coyoteRoot;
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
            xilinxShareRoot
            ;
          coyoteRoot = peerPartnerCoyoteRoot;
          xilinxShell = doctor.xilinxShell;
          hwSource = "${peerPartnerCoyoteRoot}/examples/17_peer_bridge/hw";
          pnamePrefix = "qshell-v80-peer-partner";
          projectName = "example_17_peer_bridge";
          requiresVitisHls = false;
          boards.v80 = {
            xilinxVersion = qshellBoards.v80.xilinxVersion;
            staticBuild = true;
            finalPname = "qshell-v80-peer-partner";
            cmakeFlags = qshellV80PeerCmakeFlagsFor peerPartnerCoyoteRoot;
          };
        };

        qshellV80CoprocessorPcieGeneration = 5;
        qshellV80CoprocessorProjectPreflight = coyoteNix.lib.mkCoyoteHwStagePackage {
          inherit
            pkgs
            tools
            coyoteRoot
            xilinxShareRoot
            ;
          xilinxShell = doctor.xilinxShell;
          hwSource = qshellProviderShellHwSource;
          pname = "qshell-v80-coprocessor-project-preflight";
          requiresVitisHls = false;
          platform = "v80";
          coyotePlatform = "versal";
          xilinxVersion = qshellBoards.v80.xilinxVersion;
          cmakeFlags = [
            "-DCYT_DIR:PATH=${coyoteRoot}"
            "-DBUILD_APP:STRING=0"
            "-DBUILD_STATIC:STRING=1"
            "-DBUILD_SHELL:STRING=0"
            "-DEN_PR:STRING=0"
            "-DEN_SHELL_PBLOCK:STRING=0"
            "-DSCLK_F:STRING=333"
            "-DEN_V80_R5_PLATFORM:STRING=1"
            "-DEN_V80_R5_PROVIDER:STRING=1"
            "-DEN_RPU_DIRECT_CTRL:STRING=1"
            "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
            "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
          ];
          buildCommands = [
            "make project"
            "vivado -mode tcl -source \"$build_dir/check_v80_r5_platform.tcl\" -notrace -log \"$build_dir/platform-design-check.log\" -journal \"$build_dir/platform-design-check.jou\""
            "vivado -mode tcl -source \"$build_dir/check_v80_r5_provider_project.tcl\" -notrace -log \"$build_dir/provider-project-design-check.log\" -journal \"$build_dir/provider-project-design-check.jou\""
            "vivado -mode tcl -log \"$build_dir/application-project-design-check.log\" -journal \"$build_dir/application-project-design-check.jou\" -source \"${./hw/checks/check_coprocessor_application_project.tcl}\" -notrace -tclargs \"$build_dir/qshell-fpga_config_0/user_c0_0/qshell-fpga.xpr\""
          ];
          expectedPaths = [
            "qshell-fpga_static/qshell-fpga.xpr"
            "qshell-fpga_shell/qshell-fpga.xpr"
            "qshell-fpga_config_0/user_c0_0/qshell-fpga.xpr"
          ];
          extraInstallPhase = ''
            mkdir -p "$out/metadata"
            cp "$build_dir/export.cmake" "$out/metadata/export.cmake"
            cp "$build_dir/base.tcl" "$out/metadata/base.tcl"
            cp "$build_dir/platform-design-check.log" \
              "$out/logs/platform-design-check.log"
            cp "$build_dir/provider-project-design-check.log" \
              "$out/logs/provider-project-design-check.log"
            cp "$build_dir/application-project-design-check.log" \
              "$out/logs/application-project-design-check.log"
            printf '%s\n' \
              'QShell V80 co-processor project generation and block-design validation passed' \
              > "$out/metadata/result"
          '';
          description = "QShell V80 co-processor static, shell, and application project preflight";
        };

        mkQshellV80CoprocessorStaticPackages =
          {
            pnamePrefix,
            finalPname,
            synthesisPackage ? null,
            routedCmakeFlags ? [ ],
          }:
          coyoteNix.lib.mkCoyoteBoardPackages {
            inherit
              pkgs
              tools
              coyoteRoot
              xilinxShareRoot
              pnamePrefix
              ;
            xilinxShell = doctor.xilinxShell;
            hwSource = qshellV80CoprocessorStaticHwSource;
            projectName = "qshell-fpga";
            requiresVitisHls = false;
            boards.v80 = {
              xilinxVersion = qshellBoards.v80.xilinxVersion;
              staticBuild = true;
              inherit finalPname routedCmakeFlags;
              cmakeFlags = [
                "-DCYT_DIR:PATH=${coyoteRoot}"
                "-DBUILD_APP:STRING=0"
                "-DBUILD_STATIC:STRING=1"
                "-DBUILD_SHELL:STRING=0"
                "-DEN_PR:STRING=0"
                "-DEN_SHELL_PBLOCK:STRING=1"
                "-DSCLK_F:STRING=333"
                "-DEN_V80_R5_PLATFORM:STRING=1"
                "-DEN_V80_R5_PROVIDER:STRING=1"
                "-DEN_RPU_DIRECT_CTRL:STRING=1"
                "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
                "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
                "-DQSHELL_STATIC_ONLY_BUILD:BOOL=ON"
              ];
            }
            // pkgs.lib.optionalAttrs (synthesisPackage != null) {
              inherit synthesisPackage;
            };
          };
        qshellV80CoprocessorStaticPackages = mkQshellV80CoprocessorStaticPackages {
          pnamePrefix = "qshell-v80-coprocessor-static";
          finalPname = "qshell-v80-coprocessor-static-build";
          routedCmakeFlags = [
            "-DIMPLEMENTATION_ROUTE_DIRECTIVE:STRING=AlternateCLBRouting"
          ];
        };
        qshellV80CoprocessorStaticSynthesis =
          qshellV80CoprocessorStaticPackages.qshell-v80-coprocessor-static-v80-synth;
        qshellV80CoprocessorStaticNetDelayPackages = mkQshellV80CoprocessorStaticPackages {
          pnamePrefix = "qshell-v80-coprocessor-static-net-delay";
          finalPname = "qshell-v80-coprocessor-static-net-delay-build";
          synthesisPackage = qshellV80CoprocessorStaticSynthesis;
          routedCmakeFlags = [
            "-DIMPLEMENTATION_PLACE_DIRECTIVE:STRING=ExtraNetDelay_high"
            "-DIMPLEMENTATION_PHYS_OPT_DIRECTIVE:STRING=AggressiveFanoutOpt"
          ];
        };
        qshellV80CoprocessorStaticSpreadPackages = mkQshellV80CoprocessorStaticPackages {
          pnamePrefix = "qshell-v80-coprocessor-static-spread";
          finalPname = "qshell-v80-coprocessor-static-spread-build";
          synthesisPackage = qshellV80CoprocessorStaticSynthesis;
          routedCmakeFlags = [
            "-DIMPLEMENTATION_PLACE_DIRECTIVE:STRING=SSI_SpreadLogic_high"
            "-DIMPLEMENTATION_PHYS_OPT_DIRECTIVE:STRING=Explore"
          ];
        };
        qshellV80CoprocessorStaticBuild =
          qshellV80CoprocessorStaticPackages.qshell-v80-coprocessor-static-build;
        qshellV80CoprocessorStatic = coyoteNix.lib.mkCoyoteV80StaticCheckpointPackage {
          inherit pkgs;
          staticPackage = qshellV80CoprocessorStaticBuild;
          pcieGeneration = qshellV80CoprocessorPcieGeneration;
          pname = "qshell-v80-coprocessor-static";
        };
        # Vivado 2025.1 can crash while constructing the multithreaded HART
        # routing netlist for this DFX design. Keep physical implementation
        # single-threaded so the routed image remains reproducible.
        qshellV80CoprocessorImplementation = {
          resources.cores = 1;
          directives = {
            place = "";
            physOpt = "";
            route = "AlternateCLBRouting";
            postRoutePhysOpt = "";
            finalRoute = "";
          };
        };
        mkQshellV80CoprocessorShell =
          implementation:
          {
            residualForwarding ? false,
          }:
          let
            coprocessorStatic =
              if residualForwarding then
                inputs.r5-mover-static.packages.${system}.qshell-v80-coprocessor-static
              else
                qshellV80CoprocessorStatic;
          in
          coyoteNix.lib.mkCoyoteShellPackage {
            inherit
              pkgs
              tools
              coyoteRoot
              xilinxShareRoot
              ;
            xilinxShell = doctor.xilinxShell;
            hwSource = qshellProviderShellHwSource;
            pname = "qshell-v80-coprocessor${pkgs.lib.optionalString residualForwarding "-residual-forwarding"}-shell";
            imageTools = plmTools;
            requiresVitisHls = false;
            board = "v80";
            xilinxVersion = qshellBoards.v80.xilinxVersion;
            staticPath = "${coprocessorStatic}/checkpoints";
            cmakeFlags = [
              "-DCYT_DIR:PATH=${coyoteRoot}"
              "-DSCLK_F:STRING=333"
              "-DEN_V80_R5_PROVIDER:STRING=1"
              "-DEN_V80_R5_PLATFORM:STRING=0"
              "-DEN_RPU_DIRECT_CTRL:STRING=1"
              "-DEN_V80_R5_PROVIDER_MOVER:STRING=1"
              "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
            ]
            ++ pkgs.lib.optional residualForwarding "-DQSHELL_RESIDUAL_FORWARDING:BOOL=ON";
            inherit implementation;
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
            provenance = {
              inherit qshellRevision;
              service = "qshell-resident";
              serviceAbi = "2";
              controlAbi = "qshell-control";
              controlAbiVersion = "1";
              recordAbi = "2";
              seedApplication = "qshell-coprocessor-loopback";
              provider = "v80-r5-0";
              coprocessorPorts = "1";
              slotTopology = {
                gatewayRegion = 0;
                endpointBinding = "privileged-dynamic";
                descriptors = [
                  {
                    region = 0;
                    targetBoard = "v80";
                    slotClass = "proven-single-region-v80";
                    resourceEnvelope = "existing-routed-floorplan";
                    streamAbi = "1";
                    controlAbi = "qshell-control";
                    coprocessorLogicalPorts = [ 0 ];
                  }
                ];
              };
              providerCoyoteRevision = coyoteRevision;
              providerCoyoteNixRevision = coyoteNixRevision;
              staticPackage = toString coprocessorStatic;
            }
            // pkgs.lib.optionalAttrs residualForwarding {
              inherit residualForwarding;
            };
          };
        qshellV80CoprocessorShell = mkQshellV80CoprocessorShell qshellV80CoprocessorImplementation { };
        # The R5 shell with residual-syndrome forwarding (docs/windowed-decoding.md).
        qshellV80CoprocessorResidualForwardingShell =
          mkQshellV80CoprocessorShell qshellV80CoprocessorImplementation
            { residualForwarding = true; };
        qshellV80CoprocessorNonstrictProfile = {
          id = "non-strict-4ns";
          enforceTiming = false;
          targetUserClockFrequencyMHz = 250;
          targetUserClockPeriodNs = 4.0;
        };
        qshellV80CoprocessorShellNonstrict =
          (mkQshellV80CoprocessorShell (qshellV80CoprocessorImplementation // { enforceTiming = false; }) { })
          .overrideAttrs
            (old: {
              passthru = (old.passthru or { }) // {
                qshellPhysicalProfile = qshellV80CoprocessorNonstrictProfile;
              };
            });

        qshellV80CoprocessorApp = coyoteNix.lib.mkCoyoteAppPackage {
          inherit
            pkgs
            tools
            coyoteRoot
            xilinxShareRoot
            ;
          xilinxShell = doctor.xilinxShell;
          hwSource = qshellProviderShellHwSource;
          pname = "qshell-coprocessor-loopback-v80-app";
          requiresVitisHls = false;
          board = "v80";
          shellPackage = qshellV80CoprocessorShell;
          cmakeFlags = [
            "-DCYT_DIR:PATH=${coyoteRoot}"
            "-DSCLK_F:STRING=333"
            "-DN_COPROCESSOR_PORTS:STRING=1"
            "-DEN_V80_R5_PLATFORM:STRING=0"
            "-DPCIE_GEN:STRING=${toString qshellV80CoprocessorPcieGeneration}"
          ];
          provenance = {
            inherit qshellRevision;
            application = "qshell-coprocessor-loopback";
            service = "qshell-resident";
            serviceAbi = "2";
            recordAbi = "2";
            controlAbi = "qshell-control";
            coprocessorPorts = "1";
            provider = "v80-r5-0";
          };
        };

        qshellModuleSynthesisPolicy = {
          rejectSetupWnsBelow = 0.0;
          passSetupWnsAtLeast = 0.5;
          maximumLogicLevels = null;
          maxPaths = 100;
          maxFanoutNets = 100;
        };

        mkQshellModuleTimingSource =
          fileset:
          lib.fileset.toSource {
            root = ./hw;
            fileset = lib.fileset.unions (
              [
                ./hw/timing/analyze_module.tcl
                ./hw/timing/place_module.tcl
                ./hw/timing/synthesis_analysis_helpers.tcl
              ]
              ++ fileset
            );
          };

        qshellModuleTimingDefinitions = {
          correction-router = {
            top = "qshell_correction_router_timing_top";
            source = mkQshellModuleTimingSource [
              ./hw/src/abi/hdl/qshell_abi_generated.svh
              ./hw/src/abi/hdl/qshell_record_first_beat.sv
              ./hw/src/shell/hdl/qshell_correction_ownership.sv
              ./hw/src/shell/hdl/qshell_event_counter_bank.sv
              ./hw/src/shell/hdl/qshell_latency_statistics.sv
              ./hw/src/shell/hdl/qshell_correction_router.sv
              ./hw/timing/qshell_correction_router_timing_top.sv
            ];
            manifest = [
              "src/shell/hdl/qshell_correction_ownership.sv"
              "src/abi/hdl/qshell_record_first_beat.sv"
              "src/shell/hdl/qshell_event_counter_bank.sv"
              "src/shell/hdl/qshell_latency_statistics.sv"
              "src/shell/hdl/qshell_correction_router.sv"
              "timing/qshell_correction_router_timing_top.sv"
            ];
          };
          latency-statistics = {
            top = "qshell_latency_statistics_timing_top";
            source = mkQshellModuleTimingSource [
              ./hw/src/shell/hdl/qshell_latency_statistics.sv
              ./hw/timing/qshell_latency_statistics_timing_top.sv
            ];
            manifest = [
              "src/shell/hdl/qshell_latency_statistics.sv"
              "timing/qshell_latency_statistics_timing_top.sv"
            ];
          };
          route-dispatcher = {
            top = "qshell_route_dispatcher_timing_top";
            source = mkQshellModuleTimingSource [
              ./hw/src/abi/hdl/qshell_abi_generated.svh
              ./hw/src/abi/hdl/qshell_record_first_beat.sv
              ./hw/src/control/hdl/qshell_route_config.sv
              ./hw/src/shell/hdl/qshell_correction_ownership.sv
              ./hw/src/shell/hdl/qshell_event_counter_bank.sv
              ./hw/src/shell/hdl/qshell_latency_statistics.sv
              ./hw/src/shell/hdl/qshell_route_dispatcher.sv
              ./hw/timing/qshell_route_dispatcher_timing_top.sv
            ];
            manifest = [
              "src/control/hdl/qshell_route_config.sv"
              "src/shell/hdl/qshell_correction_ownership.sv"
              "src/abi/hdl/qshell_record_first_beat.sv"
              "src/shell/hdl/qshell_event_counter_bank.sv"
              "src/shell/hdl/qshell_latency_statistics.sv"
              "src/shell/hdl/qshell_route_dispatcher.sv"
              "timing/qshell_route_dispatcher_timing_top.sv"
            ];
          };
          record-scheduler = {
            top = "qshell_record_scheduler";
            source = mkQshellModuleTimingSource [
              ./hw/src/shell/hdl/qshell_latency_statistics.sv
              ./hw/src/shell/hdl/qshell_record_scheduler.sv
            ];
            manifest = [
              "src/shell/hdl/qshell_latency_statistics.sv"
              "src/shell/hdl/qshell_record_scheduler.sv"
            ];
          };
        };

        # Area of residual-syndrome forwarding: the frame commit with its
        # residual store and two slot-input stages, against the same boundary
        # built without forwarding.
        qshellResidualForwardingAreaDefinitions =
          lib.genAttrs [ "residual-forwarding" "residual-forwarding-baseline" ]
            (name: {
              top =
                if name == "residual-forwarding" then
                  "qshell_residual_forwarding_timing_top"
                else
                  "qshell_residual_forwarding_baseline_timing_top";
              source = mkQshellModuleTimingSource [
                ./hw/src/abi/hdl/qshell_abi_generated.svh
                ./hw/src/control/hdl/qshell_frame_config.sv
                ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                ./hw/src/shell/hdl/qshell_residual_syndromes.sv
                ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                ./hw/timing/qshell_residual_forwarding_timing_top.sv
              ];
              manifest = [
                "src/control/hdl/qshell_frame_config.sv"
                "src/shell/hdl/qshell_pauli_frame_store.sv"
                "src/shell/hdl/qshell_residual_syndromes.sv"
                "src/shell/hdl/qshell_pauli_frame_commit.sv"
                "timing/qshell_residual_forwarding_timing_top.sv"
              ];
            });

        qshellModuleTimingPlatforms = {
          v80 = {
            board = "v80";
            architecture = "versal";
            part = "xcv80-lsva4737-2MHP-e-S";
            clockPeriodNs = 3.003;
            xilinxVersion = qshellBoards.v80.xilinxVersion;
          };
          u280 = {
            board = "u280";
            architecture = "ultrascale_plus";
            part = "xcu280-fsvh2892-2L-e";
            clockPeriodNs = 4.000;
            xilinxVersion = qshellBoards.u280.xilinxVersion;
          };
        };
        mkQshellModuleTimingPackageFor =
          platform: moduleName: definition:
          let
            inherit (definition) top source manifest;
            policy = definition.policy or qshellModuleSynthesisPolicy;
            rawManifest = pkgs.writeText "qshell-${moduleName}-sources.txt" (
              lib.concatStringsSep "\n" manifest + "\n"
            );
            maximumLogicLevelsArg =
              if policy.maximumLogicLevels == null then "null" else toString policy.maximumLogicLevels;
            raw = pkgs.stdenvNoCC.mkDerivation {
              pname = "qshell-${platform.board}-${moduleName}-synthesis-analysis-raw";
              version = "0.1.0";
              src = source;
              dontUnpack = true;
              dontConfigure = true;
              dontFixup = true;
              nativeBuildInputs = [
                doctor.xilinxShell
                pkgs.jq
                tools.vivado
              ];
              COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
              COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
              COYOTE_NIX_XILINX_VERSION = platform.xilinxVersion;
              COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
              __impureHostDeps = [ (toString xilinxShareRoot) ];
              buildPhase = ''
                runHook preBuild
                export HOME="$TMPDIR/home"
                mkdir -p "$HOME" module-analysis
                vivado -mode batch \
                  -source "$src/timing/analyze_module.tcl" \
                  -tclargs \
                    "$src" \
                    ${rawManifest} \
                    '${top}' \
                    '${platform.part}' \
                    '${toString platform.clockPeriodNs}' \
                    "$PWD/module-analysis" \
                    '${toString policy.maxPaths}' \
                    '${toString policy.maxFanoutNets}'
                runHook postBuild
              '';
              installPhase = ''
                runHook preInstall
                mkdir -p "$out" "$out/metadata" "$out/logs"
                cp -R module-analysis/checkpoints module-analysis/reports "$out/"
                if [ -f vivado.log ]; then
                  install -m0644 vivado.log "$out/logs/vivado.log"
                fi
                if [ -f vivado.jou ]; then
                  install -m0644 vivado.jou "$out/logs/vivado.jou"
                fi
                install -m0644 ${rawManifest} "$out/metadata/sources.txt"
                jq --arg source '${toString source}' \
                   --arg module '${moduleName}' \
                  '. + {provenance: {hardwareSource: $source, module: $module}}' \
                  "$out/reports/summary.json" \
                  > "$out/metadata/raw-analysis.json"
                runHook postInstall
              '';
              passthru.qshellModuleSynthesisAnalysis = {
                schemaVersion = 1;
                scope = "module-out-of-context";
                board = platform.board;
                inherit
                  moduleName
                  top
                  source
                  policy
                  ;
                rawMetadata = "metadata/raw-analysis.json";
              };
              meta = {
                description = "QShell ${platform.board} ${moduleName} out-of-context synthesis analysis";
                platforms = [ "x86_64-linux" ];
              };
            };
            packageMetadata = pkgs.writeText "qshell-${moduleName}-synthesis-package.json" (
              builtins.toJSON {
                schemaVersion = 1;
                api = "qshell.module-synthesis-analysis/v1";
                kind = "qshell-module-synthesis-assessment-package";
                predictiveOnly = true;
                board = platform.board;
                fpgaArchitecture = platform.architecture;
                fpgaPart = platform.part;
                targetClockPeriodNs = platform.clockPeriodNs;
                inherit moduleName top policy;
                provenance.hardwareSource = toString source;
              }
            );
            analysis =
              pkgs.runCommand "qshell-${platform.board}-${moduleName}-synthesis-analysis"
                {
                  nativeBuildInputs = [
                    pkgs.bash
                    pkgs.jq
                  ];
                  passthru.qshellModuleSynthesisAnalysis = {
                    schemaVersion = 1;
                    api = "qshell.module-synthesis-analysis/v1";
                    board = platform.board;
                    inherit
                      moduleName
                      top
                      source
                      policy
                      raw
                      ;
                    metadata = "metadata/synthesis-analysis.json";
                    classification = "metadata/classification";
                  };
                }
                ''
                  mkdir -p "$out/metadata"
                  ln -s ${raw}/checkpoints "$out/checkpoints"
                  ln -s ${raw}/reports "$out/reports"
                  if [ -d ${raw}/logs ]; then
                    ln -s ${raw}/logs "$out/logs"
                  fi
                  bash ${coyoteNix.outPath}/nix/tools/assess-synthesis-analysis-result.sh \
                    ${raw}/metadata/raw-analysis.json \
                    "$TMPDIR/assessment.json" \
                    '${toString policy.rejectSetupWnsBelow}' \
                    '${toString policy.passSetupWnsAtLeast}' \
                    '${maximumLogicLevelsArg}'
                  jq -s '.[0] + { package: .[1] }' \
                    "$TMPDIR/assessment.json" \
                    ${packageMetadata} \
                    > "$out/metadata/synthesis-analysis.json"
                  bash ${coyoteNix.outPath}/nix/tools/check-synthesis-assessment-result.sh \
                    --validate-only "$out/metadata/synthesis-analysis.json"
                  jq -r '.classification' "$out/metadata/synthesis-analysis.json" \
                    > "$out/metadata/classification"
                '';
            gate =
              pkgs.runCommand "qshell-${platform.board}-${moduleName}-synthesis-analysis-gate"
                {
                  nativeBuildInputs = [
                    pkgs.bash
                    pkgs.jq
                  ];
                }
                ''
                  assessment=${analysis}/metadata/synthesis-analysis.json
                  COYOTE_SYNTHESIS_ANALYSIS_PATH=${analysis} \
                    bash ${coyoteNix.outPath}/nix/tools/check-synthesis-assessment-result.sh \
                      "$assessment"
                  mkdir -p "$out/metadata"
                  cp "$assessment" "$out/metadata/synthesis-analysis.json"
                  cp ${analysis}/metadata/classification \
                    "$out/metadata/classification"
                '';
            placement = pkgs.stdenvNoCC.mkDerivation {
              pname = "qshell-${platform.board}-${moduleName}-placement-analysis";
              version = "0.1.0";
              dontUnpack = true;
              dontConfigure = true;
              dontFixup = true;
              nativeBuildInputs = [
                doctor.xilinxShell
                tools.vivado
              ];
              COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
              COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
              COYOTE_NIX_XILINX_VERSION = platform.xilinxVersion;
              COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
              __impureHostDeps = [ (toString xilinxShareRoot) ];
              buildPhase = ''
                runHook preBuild
                export HOME="$TMPDIR/home"
                mkdir -p "$HOME" module-placement
                vivado -mode batch \
                  -source "${source}/timing/place_module.tcl" \
                  -tclargs \
                    "${raw}/checkpoints/${top}.dcp" \
                    "$PWD/module-placement" \
                    '${toString policy.maxPaths}' \
                    '${toString policy.maxFanoutNets}'
                runHook postBuild
              '';
              installPhase = ''
                runHook preInstall
                mkdir -p "$out" "$out/logs"
                cp -R module-placement/checkpoints module-placement/reports "$out/"
                if [ -f vivado.log ]; then
                  install -m0644 vivado.log "$out/logs/vivado.log"
                fi
                if [ -f vivado.jou ]; then
                  install -m0644 vivado.jou "$out/logs/vivado.jou"
                fi
                runHook postInstall
              '';
              passthru.qshellModulePlacementAnalysis = {
                schemaVersion = 1;
                scope = "module-out-of-context-placement";
                board = platform.board;
                inherit
                  moduleName
                  top
                  source
                  raw
                  policy
                  ;
                metadata = "reports/summary.json";
              };
              meta = {
                description = "QShell ${platform.board} ${moduleName} out-of-context placement analysis";
                platforms = [ "x86_64-linux" ];
              };
            };
          in
          {
            inherit
              raw
              analysis
              gate
              placement
              source
              policy
              top
              ;
            module = moduleName;
          };

        mkQshellModuleTimingPackage = mkQshellModuleTimingPackageFor qshellModuleTimingPlatforms.v80;
        qshellModuleTimingPackages = lib.mapAttrs mkQshellModuleTimingPackage qshellModuleTimingDefinitions;
        qshellU280ModuleTimingPackages = lib.mapAttrs (mkQshellModuleTimingPackageFor qshellModuleTimingPlatforms.u280) qshellModuleTimingDefinitions;
        qshellModuleTimingRetunedLatency = mkQshellModuleTimingPackage "latency-statistics" (
          qshellModuleTimingDefinitions.latency-statistics
          // {
            policy = qshellModuleSynthesisPolicy // {
              rejectSetupWnsBelow = -0.25;
              passSetupWnsAtLeast = 0.75;
            };
          }
        );
        qshellMutatedCorrectionTimingSource =
          pkgs.runCommand "qshell-correction-router-representative-source-mutation" { }
            ''
              cp -R ${qshellModuleTimingDefinitions.correction-router.source} "$out"
              chmod u+w "$out/src/shell/hdl/qshell_correction_router.sv"
              printf '\n// Representative focused timing-cache mutation.\n' \
                >> "$out/src/shell/hdl/qshell_correction_router.sv"
            '';
        qshellModuleTimingMutatedCorrection = mkQshellModuleTimingPackage "correction-router" (
          qshellModuleTimingDefinitions.correction-router // { source = qshellMutatedCorrectionTimingSource; }
        );

        mkQshellAppPackage =
          {
            pname,
            hwSource,
            board,
            version ? "0.1.0",
            cmakeFlags ? [ ],
            provenance ? { },
            implementation ? { },
            shellPackage ? qshellShells.${board},
            strict ? false,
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
            inherit shellPackage strict;
            provenance = {
              inherit qshellRevision;
              qshellService = "qshell";
              qshellServiceAbi = "2";
              caller = provenance;
            };
            inherit implementation;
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
            implementation.placementPortfolio = {
              candidates = [
                {
                  id = "balanced";
                  placeDirective = "SSI_BalanceSLRs";
                  physOptDirective = "AggressiveExplore";
                  resources = {
                    cores = 4;
                    ramMiB = 65536;
                    scratchMiB = 131072;
                    licenses = [ "vivado-implementation" ];
                  };
                }
                {
                  id = "spread";
                  placeDirective = "SSI_SpreadLogic_high";
                  physOptDirective = "Explore";
                  resources = {
                    cores = 4;
                    ramMiB = 65536;
                    scratchMiB = 131072;
                    licenses = [ "vivado-implementation" ];
                  };
                }
                {
                  id = "net-delay";
                  placeDirective = "ExtraNetDelay_high";
                  physOptDirective = "AggressiveFanoutOpt";
                  resources = {
                    cores = 4;
                    ramMiB = 65536;
                    scratchMiB = 131072;
                    licenses = [ "vivado-implementation" ];
                  };
                }
              ];
              routeCandidates = [ ];
              recommendationPolicy = {
                schemaVersion = 1;
                api = "coyote-nix.placement-recommendation-policy/v1";
                maxRouteCandidates = 2;
                weights = {
                  rqa = 1000000;
                  setupSlackPerPs = 1;
                  logicLevelPenalty = 100;
                  congestionPenalty = 1000;
                };
              };
            };
          };
        };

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
          assert lib.all (
            path: path != "" && !lib.hasPrefix "/" path && !lib.hasInfix ".." path && !lib.hasInfix " " path
          ) applicationSourceDirs;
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

        # The isolated per-platform drivers (coyote_driver_versal,
        # coyote_driver_ultrascale_plus). driverVariant = "legacy" builds
        # coyote_driver.
        coyoteDriverPackages = coyoteNix.lib.mkCoyoteDriverPackages {
          inherit pkgs coyoteRoot;
          inherit (doctor) driverKernels targetPlatforms;
          driverVariant = combo: combo.targetPlatform;
        };

        # coyote-nix's reconfigure-app, compiled against the host Coyote library.
        reconfigureApp = tools.reconfigure-app.overrideAttrs (old: {
          buildPhase =
            builtins.replaceStrings [ (toString coyoteRoot) ] [ (toString hostCoyoteRoot) ]
              old.buildPhase;
        });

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

        updateGeneratedAbi = pkgs.writeShellApplication {
          name = "update-generated-abi";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.git
            pkgs.python3
          ];
          text = ''
            QSHELL_ROOT="$(git rev-parse --show-toplevel)"
            export QSHELL_ROOT
            exec bash "$QSHELL_ROOT/tools/update_generated_abi.sh" "$@"
          '';
        };

        formatContracts = pkgs.writeShellApplication {
          name = "format-contracts";
          runtimeInputs = [
            pkgs.clang-tools
            pkgs.git
          ];
          text = ''
            root="$(git rev-parse --show-toplevel)"
            clang-format -i \
              "$root/include/qshell/abi.hpp" \
              "$root/include/qshell/admission_executor.hpp" \
              "$root/include/qshell/control.hpp" \
              "$root/include/qshell/control_plane_driver.hpp" \
              "$root/include/qshell/decoder_catalog.hpp" \
              "$root/include/qshell/evaluation.hpp" \
              "$root/include/qshell/host_os.hpp" \
              "$root/include/qshell/reference_model.hpp" \
              "$root/include/qshell/registry.hpp" \
              "$root/src/abi.cpp" \
              "$root/src/admission_executor.cpp" \
              "$root/src/control.cpp" \
              "$root/src/control_plane_driver.cpp" \
              "$root/src/decoder_catalog.cpp" \
              "$root/src/evaluate.cpp" \
              "$root/src/evaluation.cpp" \
              "$root/src/evaluation_io.cpp" \
              "$root/src/host_os.cpp" \
              "$root/src/reference_model.cpp" \
              "$root/src/registry.cpp" \
              "$root/tests/abi_test.cpp" \
              "$root/tests/admission_executor_test.cpp" \
              "$root/tests/control_test.cpp" \
              "$root/tests/control_plane_driver_test.cpp" \
              "$root/tests/decoder_catalog_test.cpp" \
              "$root/tests/evaluation_test.cpp" \
              "$root/tests/host_os_test.cpp" \
              "$root/tests/reference_model_test.cpp" \
              "$root/tests/registry_test.cpp"
          '';
        };

        buildConfigurationCheck =
          pkgs.runCommand "qshell-build-configuration-check"
            {
              nativeBuildInputs = [
                pkgs.cmake
                pkgs.ninja
                pkgs.stdenv.cc
                (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
              ];
            }
            ''
              python3 ${./hw/tests/build_configuration_test.py} \
                ${qshellShellHwSource} ${coyoteRoot} "$out"
            '';

        abiGeneratedCheck =
          pkgs.runCommand "qshell-abi-generated-check"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
                pkgs.diffutils
                pkgs.git
                pkgs.gnugrep
                pkgs.python3
              ];
              src = qshellContractSource;
            }
            ''
              export QSHELL_ROOT="$src"
              bash "$src/tools/update_generated_abi.sh" --check
              if grep -R -n -E 'abi_v[0-9]|QSHELL_V[0-9]|_v[0-9]|_V[0-9]|qshell-control-v[0-9]' \
                  "$src/abi" "$src/contracts" "$src/docs/contracts" \
                  "$src/include" "$src/hw" "$src/tests" "$src/tools"; then
                echo "version-suffixed QShell ABI symbol remains" >&2
                exit 1
              fi
              if grep -R -n -E '\bqshell_pkg\b|QSHELL_RECORD_ABI_VERSION|QSHELL_ABI_(LSB|W)|QSHELL_FLAG_CORRECTION' \
                  "$src/abi" "$src/contracts" "$src/docs/contracts" \
                  "$src/include" "$src/hw" "$src/tests" "$src/tools"; then
                echo "legacy QShell ABI compatibility definition remains" >&2
                exit 1
              fi
              touch "$out"
            '';

        decoderContractCheck =
          pkgs.runCommand "qshell-decoder-contract-check"
            {
              nativeBuildInputs = [ pkgs.python3Packages.jsonschema ];
              src = qshellContractSource;
            }
            ''
              python3 - "$src" <<'PY'
              import copy
              import json
              import pathlib
              import sys
              import jsonschema

              root = pathlib.Path(sys.argv[1])
              schema = json.loads((root / "contracts/decoder-contract.schema.json").read_text())
              validator = jsonschema.Draft202012Validator(schema)
              fixtures = sorted((root / "contracts/fixtures").glob("*.json"))
              assert {path.name for path in fixtures} == {
                  "loopback.json",
                  "synthetic-exclusive-d3.json",
                  "synthetic-host-assisted-d3.json",
                  "hybrid-coprocessor.json",
              }
              values = []
              for fixture in fixtures:
                  value = json.loads(fixture.read_text())
                  validator.validate(value)
                  values.append(value)

              generic = copy.deepcopy(values[0])
              generic["service"]["family"] = "future-decoder-family"
              validator.validate(generic)

              by_name = {value["service"]["name"]: value for value in values}
              invalid_values = []
              unknown = copy.deepcopy(values[0])
              unknown["unknown"] = True
              invalid_values.append(unknown)
              wrong_class = copy.deepcopy(values[0])
              wrong_class["correction_interface"]["record_classes"] = ["syndrome"]
              invalid_values.append(wrong_class)
              unbounded_exclusive = copy.deepcopy(by_name["synthetic-exclusive-d3"])
              unbounded_exclusive["queue_model"]["max_streams"] = 2
              invalid_values.append(unbounded_exclusive)
              version_two_without_coprocessor = copy.deepcopy(by_name["qshell-loopback"])
              version_two_without_coprocessor["contract_version"] = 2
              invalid_values.append(version_two_without_coprocessor)
              missing_coprocessor = copy.deepcopy(by_name["hybrid-coprocessor-fixture"])
              del missing_coprocessor["auxiliary"]["coprocessor"]
              invalid_values.append(missing_coprocessor)
              for invalid in invalid_values:
                  assert not validator.is_valid(invalid)
              PY
              touch "$out"
            '';

        abiSystemVerilogCheck =
          pkgs.runCommand "qshell-abi-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/abi/hdl/qshell_record_first_beat.sv
                  ./hw/src/abi/hdl/qshell_record_parser.sv
                  ./hw/tests/qshell_golden_fixtures.svh
                  ./hw/tests/qshell_record_parser_tb.sv
                ];
              };
            }
            ''
              if grep -E '\$countones|function automatic int low_valid_bytes' \
                   "$src/hw/src/abi/hdl/qshell_record_parser.sv"; then
                echo 'record parser regressed to wide keep-byte arithmetic' >&2
                exit 1
              fi
              verilator --binary --timing --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" -I"$src/hw/tests" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/abi/hdl/qshell_record_parser.sv" \
                "$src/hw/tests/qshell_record_parser_tb.sv"
              ./obj_dir/Vtb
              touch "$out"
            '';

        loopbackServiceSystemVerilogCheck =
          pkgs.runCommand "qshell-loopback-service-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/app/service/hdl/qshell_loopback_service.sv
                  ./hw/tests/qshell_loopback_service_tb.sv
                ];
              };
            }
            ''
              verilator --binary --timing --assert --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" \
                -I"$src/hw/src/app/service/hdl" \
                "$src/hw/tests/qshell_loopback_service_tb.sv"
              ./obj_dir/Vtb
              touch "$out";
            '';

        qdmaWrWrapperSystemVerilogCheck = coyoteSourceChecks.qdmaWriteWrapperSimulation;

        routeDispatcherSystemVerilogCheck =
          pkgs.runCommand "qshell-route-dispatcher-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/abi/hdl/qshell_record_first_beat.sv
                  ./hw/src/control/hdl/qshell_route_config.sv
                  ./hw/src/shell/hdl/qshell_correction_ownership.sv
                  ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                  ./hw/tests/qshell_route_dispatcher_tb.sv
                  ./hw/tests/qshell_route_dispatcher_model_top.sv
                  ./hw/tests/qshell_route_dispatcher_model_test.cpp
                  ./include/qshell/abi.hpp
                  ./include/qshell/qshell_abi_generated.hpp
                  ./include/qshell/reference_model.hpp
                  ./src/abi.cpp
                  ./src/reference_model.cpp
                ];
              };
            }
            ''
              route_dispatcher="$src/hw/src/shell/hdl/qshell_route_dispatcher.sv"
              grep -E '\(\*[[:space:]]*ram_style[[:space:]]*=[[:space:]]*"block"[[:space:]]*\*\)' \
                "$route_dispatcher" >/dev/null
              grep -F 'module qshell_route_record_memory' "$route_dispatcher" >/dev/null
              grep -F 'memory[write_address] <= write_data' "$route_dispatcher" >/dev/null
              grep -F 'read_data <= memory[read_address]' "$route_dispatcher" >/dev/null
              grep -F 'always_comb begin : record_memory_control' \
                "$route_dispatcher" >/dev/null
              grep -F 'state <= ST_ROUTE_SCAN;' "$route_dispatcher" >/dev/null
              grep -F 'ingress_route_scan_index <= ingress_route_scan_index + 1' \
                "$route_dispatcher" >/dev/null
              grep -F 'state <= ST_DECIDE;' "$route_dispatcher" >/dev/null
              grep -F 'state <= ST_REJECT;' "$route_dispatcher" >/dev/null
              grep -F 'config_phase <= CONFIG_LOOKUP;' "$route_dispatcher" >/dev/null
              grep -F 'config_phase <= CONFIG_EXECUTE;' "$route_dispatcher" >/dev/null
              if grep -F 'state == ST_VALIDATE ? captured_first_beat' \
                "$route_dispatcher" >/dev/null; then
                echo 'ingress state regressed into first-beat authorization data selection' >&2
                exit 1
              fi
              grep -F 'always_ff @(posedge aclk) begin : scan_correction_ownership' \
                "$route_dispatcher" >/dev/null
              if grep -F 'always_comb begin : correction_ownership_lookup' \
                "$route_dispatcher" >/dev/null; then
                echo 'correction ownership regressed to one-cycle parallel lookup' >&2
                exit 1
              fi
              if grep -F 'ownership_age' "$route_dispatcher" >/dev/null; then
                echo 'ownership retention regressed to parallel age updates' >&2
                exit 1
              fi
              grep -F 'ownership_valid[index][expire_slot]' \
                "$route_dispatcher" >/dev/null
              grep -F 'ownership_memory_write_data.expected_sequence <= ' \
                "$route_dispatcher" >/dev/null
              grep -F ') inst_ownership_memory (' "$route_dispatcher" >/dev/null
              grep -F '.DATA_W(OWNERSHIP_RECORD_W)' \
                "$route_dispatcher" >/dev/null
              if grep -E 'ownership_record_t ownership_memory[[:space:]]*$' \
                "$route_dispatcher" >/dev/null; then
                echo 'ownership metadata regressed to inferred struct-field LUTRAM' >&2
                exit 1
              fi
              grep -F 'OWNERSHIP_LOOKUP_WAIT' "$route_dispatcher" >/dev/null
              grep -F 'always_ff @(posedge aclk) begin : scan_release_context' \
                "$route_dispatcher" >/dev/null
              if grep -E 'logic \[31:0\] ownership_(capability|context|round|route_version)\[' \
                "$route_dispatcher"; then
                echo 'ownership metadata regressed to parallel register arrays' >&2
                exit 1
              fi
              if grep -F "ownership_expected_sequence[index][owner] <= '0" \
                "$route_dispatcher" >/dev/null; then
                echo 'ownership sequence payload regressed to parallel reset' >&2
                exit 1
              fi
              if grep -E 'logic[[:space:]]+\[[^]]+\][[:space:]]+beat_(data|keep|last)\[' \
                "$route_dispatcher" >/dev/null; then
                echo 'route records regressed to unpacked register-array storage' >&2
                exit 1
              fi

              verilator --binary --timing --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/tests/qshell_route_dispatcher_tb.sv"
              ./obj_dir/Vtb

              verilator --cc --exe --build --top-module qshell_route_dispatcher_model_top \
                -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/tests/qshell_route_dispatcher_model_top.sv" \
                "$src/hw/tests/qshell_route_dispatcher_model_test.cpp" \
                "$src/src/abi.cpp" "$src/src/reference_model.cpp"
              ./obj_model/Vqshell_route_dispatcher_model_top
              touch "$out"
            '';

        recordSchedulerSystemVerilogCheck =
          pkgs.runCommand "qshell-record-scheduler-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
                  ./hw/tests/qshell_latency_statistics_tb.sv
                  ./hw/tests/qshell_record_scheduler_tb.sv
                  ./hw/tests/qshell_record_scheduler_model_top.sv
                  ./hw/tests/qshell_record_scheduler_model_test.cpp
                  ./include/qshell/abi.hpp
                  ./include/qshell/qshell_abi_generated.hpp
                  ./include/qshell/reference_model.hpp
                  ./src/abi.cpp
                  ./src/reference_model.cpp
                ];
              };
            }
            ''
              scheduler="$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
              grep -F 'route_latency_event_valid' "$scheduler" >/dev/null
              grep -F 'qshell_latency_statistics' "$scheduler" >/dev/null
              grep -F 'counter_backpressure_cycle <= telemetry_backpressure_cycle' \
                "$scheduler" >/dev/null
              grep -F 'counter_service_invalidation_delta <=' \
                "$scheduler" >/dev/null
              if grep -F 'task automatic record_queue_latency' "$scheduler" >/dev/null; then
                echo 'scheduler latency mutation regressed into the output path' >&2
                exit 1
              fi

              verilator --binary --timing --top-module tb -Wno-fatal \
                --Mdir obj_latency \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/tests/qshell_latency_statistics_tb.sv"
              ./obj_latency/Vtb

              verilator --binary --timing --top-module tb -Wno-fatal \
                --Mdir obj_scheduler \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$scheduler" \
                "$src/hw/tests/qshell_record_scheduler_tb.sv"
              ./obj_scheduler/Vtb

              verilator --cc --exe --build \
                --top-module qshell_record_scheduler_model_top \
                -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$scheduler" \
                "$src/hw/tests/qshell_record_scheduler_model_top.sv" \
                "$src/hw/tests/qshell_record_scheduler_model_test.cpp" \
                "$src/src/abi.cpp" "$src/src/reference_model.cpp"
              ./obj_model/Vqshell_record_scheduler_model_top
              touch "$out"
            '';

        recordSchedulerSynthesisCheck =
          pkgs.runCommand "qshell-record-scheduler-synthesis-check"
            {
              nativeBuildInputs = [
                doctor.xilinxShell
                tools.vivado
              ];
              COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
              COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
              COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.xilinxVersion;
              COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
              __impureHostDeps = [ (toString xilinxShareRoot) ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
                ];
              };
            }
            ''
              mkdir -p "$out" "$TMPDIR/home"
              export HOME="$TMPDIR/home"
              cat > synth.tcl <<'EOF'
              create_project -in_memory -part xcu280-fsvh2892-2L-e
              read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_latency_statistics.sv
              read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_record_scheduler.sv
              synth_design -top qshell_record_scheduler \
                -part xcu280-fsvh2892-2L-e -mode out_of_context
              create_clock -name aclk -period 4.000 [get_ports aclk]
              set_false_path -from [get_ports aresetn]
              set brams [get_cells -hier -filter {REF_NAME =~ RAMB*}]
              set flops [get_cells -hier -filter {REF_NAME =~ FD*}]
              set luts [get_cells -hier -filter {REF_NAME =~ LUT*}]
              puts "QSHELL_SCHEDULER_SYNTHESIS brams=[llength $brams] flops=[llength $flops] luts=[llength $luts]"
              if {[llength $brams] < 32 || [llength $brams] > 80} {
                error "scheduler block RAM count is outside the physical envelope"
              }
              if {[llength $flops] > 10000} {
                error "scheduler synthesized to too many flip-flops"
              }
              if {[llength $luts] > 20000} {
                error "scheduler synthesized to too many LUTs"
              }
              set setup_path [get_timing_paths -delay_type max -max_paths 1]
              set setup_wns [get_property SLACK $setup_path]
              puts "QSHELL_SCHEDULER_TIMING setup_wns_ns=$setup_wns target_period_ns=4.000"
              report_timing_summary -file $::env(out)/timing_summary.rpt
              report_timing -delay_type max -max_paths 100 \
                -file $::env(out)/setup_paths.rpt
              report_utilization -file $::env(out)/utilization.rpt
              write_checkpoint -force $::env(out)/scheduler_synthesized.dcp
              EOF
              vivado -mode batch -source synth.tcl 2>&1 | tee "$out/vivado.log"
              grep -E 'QSHELL_SCHEDULER_(SYNTHESIS|TIMING)' \
                "$out/vivado.log" > "$out/summary.txt"
            '';

        recordSchedulerPlacementCheck = pkgs.stdenvNoCC.mkDerivation {
          pname = "qshell-u280-record-scheduler-placement-analysis";
          version = "0.1.0";
          dontUnpack = true;
          dontConfigure = true;
          dontFixup = true;
          nativeBuildInputs = [
            doctor.xilinxShell
            tools.vivado
          ];
          COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
          COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
          COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.xilinxVersion;
          COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
          __impureHostDeps = [ (toString xilinxShareRoot) ];
          buildPhase = ''
            runHook preBuild
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME" module-placement
            vivado -mode batch \
              -source "${qshellModuleTimingDefinitions.record-scheduler.source}/timing/place_module.tcl" \
              -tclargs \
                ${recordSchedulerSynthesisCheck}/scheduler_synthesized.dcp \
                "$PWD/module-placement" 100 100
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            mkdir -p "$out" "$out/logs"
            cp -R module-placement/checkpoints module-placement/reports "$out/"
            if [ -f vivado.log ]; then
              install -m0644 vivado.log "$out/logs/vivado.log"
            fi
            if [ -f vivado.jou ]; then
              install -m0644 vivado.jou "$out/logs/vivado.jou"
            fi
            runHook postInstall
          '';
          meta = {
            description = "QShell U280 scheduler out-of-context placement analysis";
            platforms = [ "x86_64-linux" ];
          };
        };

        correctionSystemVerilogCheck =
          pkgs.runCommand "qshell-correction-validator-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/abi/hdl/qshell_record_first_beat.sv
                  ./hw/src/control/hdl/qshell_route_config.sv
                  ./hw/src/shell/hdl/qshell_correction_ownership.sv
                  ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                  ./hw/src/shell/hdl/qshell_correction_router.sv
                  ./hw/tests/qshell_correction_validator_tb.sv
                  ./hw/tests/qshell_correction_model_top.sv
                  ./hw/tests/qshell_correction_model_test.cpp
                  ./include/qshell/abi.hpp
                  ./include/qshell/qshell_abi_generated.hpp
                  ./include/qshell/reference_model.hpp
                  ./src/abi.cpp
                  ./src/reference_model.cpp
                ];
              };
            }
            ''
              correction_router="$src/hw/src/shell/hdl/qshell_correction_router.sv"
              grep -E '\(\*[[:space:]]*ram_style[[:space:]]*=[[:space:]]*"block"[[:space:]]*\*\)' \
                "$correction_router" >/dev/null
              grep -F 'module qshell_correction_record_memory' \
                "$correction_router" >/dev/null
              grep -F 'memory[write_address] <= write_data' "$correction_router" >/dev/null
              grep -F 'read_data <= memory[read_address]' "$correction_router" >/dev/null
              grep -F 'always_comb begin : record_memory_control' \
                "$correction_router" >/dev/null
              grep -F 'assign parser_data = captured_first_beat' \
                "$correction_router" >/dev/null
              grep -F 'state <= ST_CHECK_FIRST;' "$correction_router" >/dev/null
              grep -F 'state <= ST_REJECT;' "$correction_router" >/dev/null
              if grep -E 'logic[[:space:]]+\[[^]]+\][[:space:]]+beat_(data|keep|last)\[' \
                "$correction_router" >/dev/null; then
                echo 'correction records regressed to unpacked register-array storage' >&2
                exit 1
              fi

              verilator --binary --timing --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
                "$src/hw/tests/qshell_correction_validator_tb.sv"
              ./obj_dir/Vtb

              verilator --cc --exe --build --top-module qshell_correction_model_top \
                -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
                "$src/hw/tests/qshell_correction_model_top.sv" \
                "$src/hw/tests/qshell_correction_model_test.cpp" \
                "$src/src/abi.cpp" "$src/src/reference_model.cpp"
              ./obj_model/Vqshell_correction_model_top
              touch "$out"
            '';

        pauliFrameStoreSystemVerilogCheck =
          pkgs.runCommand "qshell-pauli-frame-store-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                  ./hw/tests/qshell_pauli_frame_store_tb.sv
                ];
              };
            }
            ''
              frame_store="$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv"
              grep -F 'pending_update_context_id <= update_context_id' \
                "$frame_store" >/dev/null
              grep -F 'update_phase == UPDATE_LOOKUP' "$frame_store" >/dev/null
              grep -F 'update_phase == UPDATE_CHECK_ENTRY' "$frame_store" >/dev/null
              grep -F 'update_phase == UPDATE_COMMIT_SELECT' "$frame_store" >/dev/null
              grep -F 'update_phase == UPDATE_COMMIT_WRITE' "$frame_store" >/dev/null
              grep -F 'mgmt_phase == MGMT_LOOKUP' "$frame_store" >/dev/null
              grep -F 'mgmt_phase == MGMT_EXECUTE' "$frame_store" >/dev/null
              grep -F 'mgmt_phase == MGMT_SCRUB' "$frame_store" >/dev/null
              grep -F "WORD_W'(frame_word) == mgmt_scrub_word" \
                "$frame_store" >/dev/null
              grep -F 'pending_mgmt_context_id <= mgmt_context_id' \
                "$frame_store" >/dev/null
              grep -F 'commit_entry_index <= commit_entry_index + 1' \
                "$frame_store" >/dev/null
              grep -F "WORD_W'(frame_word) == commit_command_word" \
                "$frame_store" >/dev/null
              grep -F 'selected_commit_x_mask = pending_update_x_masks' \
                "$frame_store" >/dev/null
              grep -F 'frame_x[frame_slot][frame_word] <= frame_x[frame_slot][frame_word] ^' \
                "$frame_store" >/dev/null
              if grep -E 'commit_word_[xz]_masks|checked_word_[xz]_masks' \
                "$frame_store" >/dev/null; then
                echo 'Pauli commit regressed to an expanded word-mask bank' >&2
                exit 1
              fi
              if grep -F 'frame_x[checked_update_slot]' "$frame_store" >/dev/null ||
                 grep -F 'frame_z[checked_update_slot]' "$frame_store" >/dev/null; then
                echo 'Pauli frame validation regressed into the frame write cone' >&2
                exit 1
              fi
              for reset_payload in \
                "pending_update_word_indices <= '0" \
                "pending_update_x_masks <= '0" \
                "pending_update_z_masks <= '0" \
                "frame_x[slot][word] <= '0" \
                "frame_z[slot][word] <= '0"; do
                if grep -F "$reset_payload" "$frame_store" >/dev/null; then
                  echo "Pauli payload regressed into reset/flush fanout: $reset_payload" >&2
                  exit 1
                fi
              done

              verilator --binary --timing --top-module tb -Wno-fatal \
                "$frame_store" \
                "$src/hw/tests/qshell_pauli_frame_store_tb.sv"
              ./obj_dir/Vtb
              touch "$out"
            '';

        pauliFrameCommitSystemVerilogCheck =
          pkgs.runCommand "qshell-pauli-frame-commit-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/control/hdl/qshell_frame_config.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                  ./hw/src/shell/hdl/qshell_residual_syndromes.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                  ./hw/tests/qshell_pauli_frame_commit_tb.sv
                ];
              };
            }
            ''
              frame_commit="$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv"
              grep -F "default: frame_length = 88;" \
                "$frame_commit" >/dev/null
              if grep -F '20 * count' "$frame_commit" >/dev/null; then
                echo 'Pauli payload length decode regressed to a DSP multiplier' >&2
                exit 1
              fi

              verilator --binary --timing --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_frame_config.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
                "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
                "$src/hw/tests/qshell_pauli_frame_commit_tb.sv"
              ./obj_dir/Vtb
              touch "$out"
            '';

        slotBoundaryTraceSystemVerilogCheck =
          pkgs.runCommand "qshell-slot-boundary-trace-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/shell/hdl/qshell_slot_boundary_trace.sv
                  ./hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
                  ./hw/tests/qshell_slot_boundary_trace_tb.sv
                  ./hw/tests/qshell_slot_boundary_trace_fifo_tb.sv
                ];
              };
            }
            ''
              verilator --binary --timing --top-module tb -Wno-fatal \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
                "$src/hw/tests/qshell_slot_boundary_trace_tb.sv"
              ./obj_dir/Vtb
              verilator --binary --timing --top-module tb -Wno-fatal --Mdir fifo_obj_dir \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
                "$src/hw/tests/qshell_slot_boundary_trace_fifo_tb.sv"
              ./fifo_obj_dir/Vtb
              touch "$out"
            '';

        serviceLifecycleSystemVerilogCheck =
          pkgs.runCommand "qshell-service-lifecycle-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/control/hdl/qshell_route_config.sv
                  ./hw/src/control/hdl/qshell_frame_config.sv
                  ./hw/src/control/hdl/qshell_control_target.sv
                  ./hw/tests/qshell_control_test_pkg.sv
                  ./hw/tests/qshell_service_lifecycle_tb.sv
                ];
              };
            }
            ''
              verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
                -I${coyoteRoot}/hw/hdl/pkg \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/tests/qshell_control_test_pkg.sv" \
                ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/control/hdl/qshell_frame_config.sv" \
                "$src/hw/src/control/hdl/qshell_control_target.sv" \
                "$src/hw/tests/qshell_service_lifecycle_tb.sv"
              ./obj_dir/Vtb
              touch "$out"
            '';

        mkResidentStreamCheck =
          {
            name,
            testbench,
            supportFiles ? [ ],
            regionCounts ? [ 2 ],
            testParameters ? "",
            extraRuns ? [ ],
          }:
          pkgs.runCommand name
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions (
                  [
                    ./hw/src/abi/hdl/qshell_abi_generated.svh
                    ./hw/src/abi/hdl/qshell_record_first_beat.sv
                    ./hw/src/control/hdl/qshell_route_config.sv
                    ./hw/src/control/hdl/qshell_frame_config.sv
                    ./hw/src/control/hdl/qshell_control_target.sv
                    ./hw/src/shell/hdl/qshell_correction_ownership.sv
                    ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                    ./hw/src/shell/hdl/qshell_latency_statistics.sv
                    ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                    ./hw/src/shell/hdl/qshell_record_scheduler.sv
                    ./hw/src/shell/hdl/qshell_correction_router.sv
                    ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                    ./hw/src/shell/hdl/qshell_residual_syndromes.sv
                    ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                    ./hw/src/shell/hdl/qshell_dynamic_service.sv
                    ./hw/src/shell/hdl/qshell_slot_link.sv
                    ./hw/src/shell/hdl/qshell_stream_skid_stage.sv
                    ./hw/src/shell/hdl/qshell_slot_boundary_trace.sv
                    ./hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
                    ./hw/src/app/service/hdl/qshell_loopback_service.sv
                    ./hw/tests/qshell_slot_test_pkg.sv
                    testbench
                  ]
                  ++ supportFiles
                );
              };
            }
            ''
              for regions in ${lib.concatMapStringsSep " " toString regionCounts}; do
                rm -rf obj_dir
                verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
                  -j "$NIX_BUILD_CORES" -DN_REGIONS=$regions ${testParameters} \
                  $(if [ "$regions" = 3 ]; then echo -DTEST_REGIONS_3; fi) \
                  $(if [ "$regions" = 5 ]; then echo -DTEST_REGIONS_5; fi) \
                  -I${coyoteRoot}/hw/hdl/pkg \
                  -I"$src/hw/src/abi/hdl" \
                  -I"$src/hw/tests" \
                  "$src/hw/tests/qshell_slot_test_pkg.sv" \
                  ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
                  "$src/hw/src/control/hdl/qshell_route_config.sv" \
                  "$src/hw/src/control/hdl/qshell_frame_config.sv" \
                  "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                  "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                  "$src/hw/src/control/hdl/qshell_control_target.sv" \
                  "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                  "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                  "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                  "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
                  "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
                  "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
                  "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
                  "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
                  "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
                  "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
                  "$src/hw/src/shell/hdl/qshell_slot_link.sv" \
                  "$src/hw/src/shell/hdl/qshell_stream_skid_stage.sv" \
                  "$src/hw/src/shell/hdl/qshell_dynamic_service.sv" \
                  "$src/hw/src/app/service/hdl/qshell_loopback_service.sv" \
                  "$src/hw/tests/${builtins.baseNameOf testbench}"
                ./obj_dir/Vtb
                ${lib.concatMapStringsSep "\n" (plusarg: "./obj_dir/Vtb ${plusarg}") extraRuns}
              done
              touch "$out"
            '';

        # QShell round trip over the Coyote Aurora peer transport, against a
        # behavioral model of two Aurora cores and a cable.
        peerPathCheck =
          pkgs.runCommand "qshell-peer-path-check"
            {
              nativeBuildInputs = [
                coyotePathVerilator
                pkgs.stdenv.cc
                pkgs.python3
                pkgs.gnumake
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl
                  ./hw/src/control/hdl
                  ./hw/src/shell/hdl
                  ./hw/src/app/service/hdl/qshell_loopback_service.sv
                  ./hw/tests/qshell_peer_test_pkg.sv
                  ./hw/tests/qshell_peer_path_tb.sv
                  ./hw/tests/run_qshell_peer_path_test.sh
                ];
              };
            }
            ''
              cp -r "$src" source
              chmod -R u+w source
              COYOTE_ROOT=${coyoteRoot} bash source/hw/tests/run_qshell_peer_path_test.sh | tee log
              grep -q '^PASS qshell_peer_path_tb' log
              touch "$out"
            '';

        streamSkidStageCheck =
          pkgs.runCommand "qshell-stream-skid-stage-check"
            {
              nativeBuildInputs = [
                pkgs.verilator
                pkgs.stdenv.cc
                pkgs.python3
              ];
            }
            ''
              for record_lock in 0 1; do
                verilator --binary --timing --top-module tb -Wno-fatal \
                  -j "$NIX_BUILD_CORES" -GRECORD_LOCK=$record_lock \
                  --Mdir obj_$record_lock \
                  ${./hw/src/shell/hdl/qshell_stream_skid_stage.sv} \
                  ${./hw/tests/qshell_stream_skid_stage_tb.sv}
                ./obj_$record_lock/Vtb
              done
              touch "$out"
            '';

        slotRoutingSystemVerilogCheck = mkResidentStreamCheck {
          name = "qshell-slot-routing-systemverilog-check";
          testbench = ./hw/tests/qshell_slot_routing_tb.sv;
          regionCounts = [
            2
            3
            5
          ];
          extraRuns = [
            "+STALE_TAIL_ONLY"
            "+RESET_TAIL_ONLY"
          ];
        };
        recordLatencySystemVerilogCheck = mkResidentStreamCheck {
          name = "qshell-record-latency-systemverilog-check";
          testbench = ./hw/tests/qshell_record_latency_tb.sv;
          supportFiles = [ ./hw/tests/qshell_record_latency_baseline.svh ];
          regionCounts = [
            2
            3
            5
          ];
        };
        recordLatencySharedSystemVerilogCheck = mkResidentStreamCheck {
          name = "qshell-record-latency-shared-systemverilog-check";
          testbench = ./hw/tests/qshell_record_latency_tb.sv;
          supportFiles = [ ./hw/tests/qshell_record_latency_baseline.svh ];
          regionCounts = [
            2
            3
            5
          ];
          testParameters = "-GSHARED_SCHEDULER=1";
        };

        packedCoyotePathCheck =
          pkgs.runCommand "qshell-packed-coyote-path-check"
            {
              COYOTE_ROOT = coyoteRoot;
              nativeBuildInputs = [
                pkgs.coreutils
                pkgs.diffutils
                pkgs.gnugrep
                pkgs.gnused
                pkgs.gnumake
                pkgs.stdenv.cc
                coyotePathVerilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [ ./hw/tests ];
              };
            }
            ''
              export COYOTE_ROOT=${coyoteRoot}
              bash "$src/hw/tests/run_qshell_packed_coyote_path_test.sh"
              touch "$out"
            '';

        # QShell with three regions behind Coyote's real per-application host
        # wrappers: credited wrappers stall, forwarding wrappers return every
        # correction of each packed batch.
        multislotCoyotePathCheck =
          pkgs.runCommand "qshell-multislot-coyote-path-check"
            {
              COYOTE_ROOT = coyoteRoot;
              nativeBuildInputs = [
                pkgs.coreutils
                pkgs.gnumake
                pkgs.python3
                pkgs.stdenv.cc
                coyotePathVerilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [ ./hw ];
              };
            }
            ''
              export COYOTE_ROOT=${coyoteRoot}
              bash "$src/hw/tests/run_qshell_multislot_coyote_path_test.sh"
              touch "$out"
            '';

        packedReturnParityCheck =
          pkgs.runCommand "qshell-packed-return-parity-check"
            {
              COYOTE_ROOT = coyoteRoot;
              nativeBuildInputs = [
                pkgs.coreutils
                pkgs.diffutils
                pkgs.gnugrep
                pkgs.gnused
                pkgs.gnumake
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [ ./hw ];
              };
            }
            ''
              export COYOTE_ROOT=${coyoteRoot}
              bash "$src/hw/tests/run_qshell_control_return_modes_test.sh"
              bash "$src/hw/tests/run_qshell_record_latency_parity_test.sh"
              touch "$out"
            '';

        controlSystemVerilogCheck =
          pkgs.runCommand "qshell-control-systemverilog-check"
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.stdenv.cc
                pkgs.verilator
              ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/abi/hdl/qshell_record_first_beat.sv
                  ./hw/src/control/hdl/qshell_route_config.sv
                  ./hw/src/control/hdl/qshell_frame_config.sv
                  ./hw/src/shell/hdl/qshell_correction_ownership.sv
                  ./hw/src/control/hdl/qshell_control_target.sv
                  ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
                  ./hw/src/shell/hdl/qshell_round_router.sv
                  ./hw/src/shell/hdl/qshell_correction_router.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                  ./hw/src/shell/hdl/qshell_residual_syndromes.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                  ./hw/src/shell/hdl/qshell_dynamic_service.sv
                  ./hw/src/shell/hdl/qshell_slot_link.sv
                  ./hw/src/shell/hdl/qshell_stream_skid_stage.sv
                  ./hw/src/shell/hdl/qshell_slot_boundary_trace.sv
                  ./hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
                  ./hw/tests/qshell_control_test_pkg.sv
                  ./hw/tests/qshell_control_target_tb.sv
                ];
              };
            }
            ''
              control_target="$src/hw/src/control/hdl/qshell_control_target.sv"
              event_counters="$src/hw/src/shell/hdl/qshell_event_counter_bank.sv"
              scheduler="$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
              dynamic_service="$src/hw/src/shell/hdl/qshell_dynamic_service.sv"
              dispatcher="$src/hw/src/shell/hdl/qshell_route_dispatcher.sv"
              correction="$src/hw/src/shell/hdl/qshell_correction_router.sv"
              first_beat="$src/hw/src/abi/hdl/qshell_record_first_beat.sv"
              grep -F '(* max_fanout = 128 *) logic datapath_snapshot_capture' \
                "$control_target" >/dev/null
              grep -F 'state <= STATE_DATAPATH_SNAPSHOT' \
                "$control_target" >/dev/null
              grep -F 'if (datapath_snapshot_capture)' "$control_target" >/dev/null
              if grep -F 'STATE_DATAPATH_SNAPSHOT && datapath_snapshot_capture' \
                "$control_target" >/dev/null; then
                echo 'snapshot capture regressed to a high-fanout combinational gate' >&2
                exit 1
              fi
              grep -F 'finish_datapath_snapshot();' "$control_target" >/dev/null
              grep -F 'module qshell_event_delta_memory' \
                "$event_counters" >/dev/null
              grep -F '(* ram_style = "block" *) logic [COUNTER_W-1:0] memory' \
                "$event_counters" >/dev/null
              grep -F 'snapshot_drain_count <= 2' \
                "$event_counters" >/dev/null
              grep -F 'snapshot_memory[snapshot_scan_index] <=' \
                "$event_counters" >/dev/null
              if grep -F 'for (genvar counter' "$event_counters" >/dev/null; then
                echo 'event counters regressed to one carry chain per code' >&2
                exit 1
              fi
              grep -F 'execution_command <= command_buffer' \
                "$control_target" >/dev/null
              grep -F 'state <= STATE_SERVICE_LOOKUP' "$control_target" >/dev/null
              grep -F 'state <= STATE_SERVICE_POLICY' "$control_target" >/dev/null
              grep -F 'state <= STATE_SERVICE_APPLY' "$control_target" >/dev/null
              service_apply="$(${pkgs.gawk}/bin/awk '
                /task automatic apply_service_update/ { capture = 1 }
                capture { print }
                capture && /endtask/ { exit }
              ' "$control_target")"
              if printf '%s\n' "$service_apply" | grep -F 'execution_command'; then
                echo 'service mutation regressed to the full command payload' >&2
                exit 1
              fi
              grep -F 'service_update_next_generation <=' \
                "$control_target" >/dev/null
              if printf '%s\n' "$service_apply" | \
                   grep -F 'service_generation[slot] +'; then
                echo 'service mutation regressed to apply-cycle generation arithmetic' >&2
                exit 1
              fi
              grep -F 'response_buffer[response_build_word*64 +: 64]' \
                "$control_target" >/dev/null
              grep -F 'module qshell_snapshot_bank' "$dynamic_service" >/dev/null
              grep -F 'telemetry_snapshot_capture_local' "$dynamic_service" >/dev/null
              if grep -E 'logic \[65:0\]\[63:0\].*rejection' \
                   "$dynamic_service" "$control_target"; then
                echo 'rejection telemetry regressed to a parallel 66x64 bus' >&2
                exit 1
              fi
              grep -F 'candidate_pending[service]' "$scheduler" >/dev/null
              grep -F '(* keep = "true", dont_touch = "true" *)' \
                "$scheduler" >/dev/null
              grep -F 'logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_route;' \
                "$scheduler" >/dev/null
              grep -F 'logic [SERVICE_SLOTS-1:0][31:0] output_generation;' \
                "$scheduler" >/dev/null
              grep -F 'output_generation[service] == local_service_generation[service]' \
                "$scheduler" >/dev/null
              grep -F 'logic [ROUTE_SLOTS-1:0][63:0] route_latency_event_value;' \
                "$scheduler" >/dev/null
              if grep -F "route_latency_event_value <= '0" "$scheduler"; then
                echo 'scheduler event payload regressed to a wide reset cone' >&2
                exit 1
              fi
              grep -F 'register_memory_write_command' "$scheduler" >/dev/null
              grep -F 'if (scheduler_tready[service]) begin' \
                "$scheduler" >/dev/null
              if grep -F '!memory_read_data[output_route[service]]' \
                   "$scheduler"; then
                echo 'scheduler BRAM output regressed into the next read command' >&2
                exit 1
              fi
              grep -F 'module qshell_scheduler_output_queue' "$scheduler" >/dev/null
              grep -F 'logic [DATA_W-1:0] data_slot0;' "$scheduler" >/dev/null
              grep -F "s_tready = 3'(count) + 3'(in_valid) <= 3'd2" "$scheduler" >/dev/null
              if grep -F 'count != 2 || drop' "$scheduler" >/dev/null; then
                echo 'scheduler invalidation logic feeds back into upstream ready' >&2
                exit 1
              fi
              grep -F 'logic [ROUTE_SLOTS-1:0][OCCUPANCY_W-1:0] occupancy;' \
                "$scheduler" >/dev/null
              grep -F 'buffered_record_complete[route]' "$scheduler" >/dev/null
              grep -F 'buffered_push_valid[service]' "$scheduler" >/dev/null
              if grep -F 'data_memory[2]' "$scheduler" >/dev/null ||
                 grep -F '(m_tvalid && m_tready))' "$scheduler" >/dev/null; then
                echo 'scheduler output regressed to LUTRAM or downstream-ready feedthrough' >&2
                exit 1
              fi
              grep -F 'output_queue_idle[service]' "$scheduler" >/dev/null
              grep -F '.m_tvalid(m_tvalid[service])' "$scheduler" >/dev/null
              grep -F 'state == ST_ACCEPT' "$correction" >/dev/null
              if grep -F 'keep + 1' "$first_beat" "$dispatcher" "$correction"; then
                echo 'record keep validation regressed to a wide increment' >&2
                exit 1
              fi
              if grep -F '$countones' "$dispatcher" "$correction"; then
                echo 'record byte decoding regressed to a wide keep popcount' >&2
                exit 1
              fi
              if grep -F 'function automatic int low_valid_bytes' \
                   "$dispatcher" "$correction"; then
                echo 'record byte decoding regressed to signed 32-bit arithmetic' >&2
                exit 1
              fi
              if grep -F 'for (int accept_route' "$dispatcher"; then
                echo 'ownership acceptance regressed to a full table decode' >&2
                exit 1
              fi
              grep -F 'route_commit_counter_event <= 1' "$dispatcher" >/dev/null
              grep -F 'if (route_commit_counter_event)' "$dispatcher" >/dev/null
              test "$(grep -Fc 'route_commits <= saturating_increment(route_commits)' \
                "$dispatcher")" -eq 1
              if grep -E "snapshot_(shell|ingress|correction|route|service|quiesce|threshold)[A-Za-z0-9_]* <= '0" \
                "$control_target" >/dev/null; then
                echo 'invalid snapshot payload regressed to wide reset fanout' >&2
                exit 1
              fi

              verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
                -I${coyoteRoot}/hw/hdl/pkg \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/tests/qshell_control_test_pkg.sv" \
                ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/control/hdl/qshell_frame_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/control/hdl/qshell_control_target.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
                "$src/hw/src/shell/hdl/qshell_round_router.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
                "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
                "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
                "$src/hw/src/shell/hdl/qshell_slot_link.sv" \
                "$src/hw/src/shell/hdl/qshell_stream_skid_stage.sv" \
                "$src/hw/src/shell/hdl/qshell_dynamic_service.sv" \
                "$src/hw/tests/qshell_control_target_tb.sv"
              ./obj_dir/Vtb
              touch "$out"
            '';

        contractFormattingCheck =
          pkgs.runCommand "qshell-contract-formatting-check"
            {
              nativeBuildInputs = [ pkgs.clang-tools ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./include/qshell/abi.hpp
                  ./include/qshell/admission_executor.hpp
                  ./include/qshell/reference_model.hpp
                  ./include/qshell/control.hpp
                  ./include/qshell/control_plane_driver.hpp
                  ./include/qshell/decoder_catalog.hpp
                  ./include/qshell/evaluation.hpp
                  ./include/qshell/host_os.hpp
                  ./include/qshell/registry.hpp
                  ./src/abi.cpp
                  ./src/admission_executor.cpp
                  ./src/control.cpp
                  ./src/control_plane_driver.cpp
                  ./src/decoder_catalog.cpp
                  ./src/evaluate.cpp
                  ./src/evaluation.cpp
                  ./src/evaluation_io.cpp
                  ./src/host_os.cpp
                  ./src/reference_model.cpp
                  ./src/registry.cpp
                  ./tests/abi_test.cpp
                  ./tests/admission_executor_test.cpp
                  ./tests/control_test.cpp
                  ./tests/control_plane_driver_test.cpp
                  ./tests/decoder_catalog_test.cpp
                  ./tests/evaluation_test.cpp
                  ./tests/host_os_test.cpp
                  ./tests/reference_model_test.cpp
                  ./tests/registry_test.cpp
                ];
              };
            }
            ''
              find "$src" -type f \( -name '*.cpp' -o -name '*.hpp' \) -print0 \
                | xargs -0 clang-format --dry-run --Werror
              touch "$out"
            '';

        coprocessorStaticSourceRenderCheck =
          pkgs.runCommand "qshell-v80-coprocessor-static-source-render"
            {
              COYOTE_ROOT = coyoteRoot;
              nativeBuildInputs = [
                pkgs.cmake
                pkgs.gnumake
                pkgs.stdenv.cc
                (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
                qshellFakeXilinxTools
              ];
            }
            ''
              set -euo pipefail
              static_source=${qshellV80CoprocessorStaticHwSource}
              test -f "$static_source/CMakeLists.txt"
              test -f "$static_source/static-fixture/vfpga_top.svh"
              test ! -e "$static_source/floorplans"
              test ! -e "$static_source/src"

              cmake -S "$static_source" -B "$TMPDIR/static" \
                -DCYT_DIR:PATH=${coyoteRoot} \
                -DFDEV_NAME:STRING=v80 \
                -DBUILD_APP:STRING=0 \
                -DBUILD_STATIC:STRING=1 \
                -DBUILD_SHELL:STRING=0 \
                -DEN_PR:STRING=0 \
                -DEN_SHELL_PBLOCK:STRING=1 \
                -DSCLK_F:STRING=333 \
                -DEN_V80_R5_PLATFORM:STRING=1 \
                -DEN_V80_R5_PROVIDER:STRING=1 \
                -DPCIE_GEN:STRING=5 \
                -DQSHELL_STATIC_ONLY_BUILD:BOOL=ON
              cmake --build "$TMPDIR/static" --target help \
                > "$TMPDIR/static-targets.txt"
              grep -F 'project' "$TMPDIR/static-targets.txt" >/dev/null
              grep -F 'synth' "$TMPDIR/static-targets.txt" >/dev/null
              grep -F 'QSHELL_STATIC_ONLY_BUILD:BOOL=ON' \
                "$TMPDIR/static/CMakeCache.txt" >/dev/null
              grep -F 'EN_SHELL_PBLOCK:STRING=1' \
                "$TMPDIR/static/CMakeCache.txt" >/dev/null
              grep -E '^set cfg\(en_shell_pblock\)[[:space:]]+1$' \
                "$TMPDIR/static/base.tcl" >/dev/null
              grep -F '$hw_dir/constraints/$cfg(fdev)/fplan' \
                "$TMPDIR/static/link.tcl" >/dev/null

              if cmake -S "$static_source" -B "$TMPDIR/invalid" \
                -DCYT_DIR:PATH=${coyoteRoot} \
                -DFDEV_NAME:STRING=v80 \
                -DBUILD_STATIC:STRING=0 \
                -DQSHELL_STATIC_ONLY_BUILD:BOOL=ON; then
                echo 'static-only source accepted BUILD_STATIC=0' >&2
                exit 1
              fi
              touch "$out"
            '';

        # Multi-region shells forward application host streams by default;
        # an explicit OFF must reach Coyote, and one region keeps the credits.
        hostForwardConfigurationCheck =
          let
            configure =
              name: shell: extraFlags:
              let
                flags = shell.coyoteTwoStage.shellCmakeFlags ++ extraFlags;
              in
              ''
                cmake -S ${qshellShellHwSource} -B "$TMPDIR/${name}" \
                  -DCYT_DIR:PATH=${coyoteRoot} \
                  ${lib.escapeShellArgs flags} >/dev/null
              '';
            expect = name: value: ''
              grep -E '^set cfg\(en_user_host_forward\)[[:space:]]+${value}$' \
                "$TMPDIR/${name}/base.tcl" >/dev/null || {
                echo "${name}: expected en_user_host_forward ${value}" >&2
                exit 1
              }
            '';
          in
          pkgs.runCommand "qshell-host-forward-configuration"
            {
              COYOTE_ROOT = coyoteRoot;
              nativeBuildInputs = [
                pkgs.cmake
                pkgs.gnumake
                pkgs.stdenv.cc
                (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
                qshellFakeXilinxTools
              ];
            }
            ''
              set -euo pipefail
              ${configure "regions" qshellV80RegionShell [ ]}
              ${expect "regions" "1"}
              ${configure "regions-off" qshellV80RegionShell [ "-DEN_USER_HOST_FORWARD:BOOL=OFF" ]}
              ${expect "regions-off" "0"}
              ${configure "single" qshellShells.v80 [ ]}
              ${expect "single" "0"}
              touch "$out"
            '';

        requiredImmutableShellStages = [
          "synthesisAnalysis"
          "synthesisGate"
          "timingOracle"
          "timingGate"
          "link"
          "opt"
          "place"
          "route"
          "validate"
          "validationGate"
          "finalize"
        ];
        hasRequiredImmutableShellStages =
          package:
          builtins.all (
            stage: builtins.hasAttr stage package.coyoteTwoStage.stages
          ) requiredImmutableShellStages;

        twoStagePackageApiCheck =
          assert toString coyoteRoot == toString coyoteNix.lib.defaultCoyote;
          assert coyoteNix.lib.defaultCoyoteRevision == coyoteRevision;
          assert qshellShells.u280.coyoteTwoStage.kind == "shell";
          assert qshellShells.u280.coyoteTwoStage.board == "u280";
          assert !qshellShells.u280.coyoteTwoStage.timingOracle.canonicalBuildDependency;
          assert !qshellShells.u280.coyoteTwoStage.timingOracle.policy.enforce;
          assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
          assert qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enable;
          assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enforce;
          assert hasRequiredImmutableShellStages qshellShells.u280;
          assert qshellShells.v80.coyoteTwoStage.kind == "shell";
          assert qshellShells.v80.coyoteTwoStage.board == "v80";
          assert
            qshellShells.v80.coyoteTwoStage.timingOracle.policy == {
              enforce = false;
              maxPaths = 100;
              passRqaAtLeast = 4;
              rejectRqaBelow = 3;
            };
          assert
            qshellShells.v80.coyoteTwoStage.synthesisAnalysis.policy == {
              enable = true;
              enforce = false;
              maxFanoutNets = 100;
              maximumLogicLevels = null;
              maxPaths = 100;
              passSetupWnsAtLeast = 0.5;
              rejectSetupWnsBelow = 0.0;
            };
          assert !qshellShells.v80.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
          assert !qshellShells.v80.coyoteTwoStage.timingOracle.canonicalBuildDependency;
          assert hasRequiredImmutableShellStages qshellShells.v80;
          assert qshellLoopbackApps.u280.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.u280.coyoteTwoStage.shellPackage == qshellShells.u280;
          assert qshellLoopbackApps.v80.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.v80.coyoteTwoStage.shellPackage == qshellShells.v80;
          assert
            qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.api
            == "coyote-nix.placement-portfolio/v1";
          assert qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.routeCandidates == [ ];
          assert toString qshellV80CoprocessorStaticBuild.src == toString qshellV80CoprocessorStaticHwSource;
          assert qshellV80CoprocessorStatic.coyoteV80StaticCheckpoints.pcieGeneration == 5;
          assert qshellV80CoprocessorShell.coyoteTwoStage.kind == "shell";
          assert qshellV80CoprocessorShell.coyoteTwoStage.board == "v80";
          assert
            qshellV80CoprocessorShellNonstrict.qshellPhysicalProfile == qshellV80CoprocessorNonstrictProfile;
          assert
            qshellV80CoprocessorShellNonstrict.coyoteTwoStage.hardwareSource
            == qshellV80CoprocessorShell.coyoteTwoStage.hardwareSource;
          assert
            qshellV80CoprocessorShellNonstrict.coyoteTwoStage.staticPath
            == qshellV80CoprocessorShell.coyoteTwoStage.staticPath;
          assert
            qshellV80CoprocessorShellNonstrict.coyoteTwoStage.shellCmakeFlags
            == qshellV80CoprocessorShell.coyoteTwoStage.shellCmakeFlags;
          assert hasRequiredImmutableShellStages qshellV80CoprocessorShellNonstrict;
          assert !qshellV80CoprocessorShell.coyoteTwoStage.timingOracle.canonicalBuildDependency;
          assert !qshellV80CoprocessorShell.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
          assert
            qshellV80CoprocessorShell.coyoteTwoStage.synthesisAnalysis.policy
            == qshellShells.v80.coyoteTwoStage.synthesisAnalysis.policy;
          assert hasRequiredImmutableShellStages qshellV80CoprocessorShell;
          assert qshellV80CoprocessorApp.coyoteTwoStage.kind == "app";
          assert qshellV80CoprocessorApp.coyoteTwoStage.shellPackage == qshellV80CoprocessorShell;
          assert qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.board == "u280";
          assert qshellSimulationPackages.qshell-v80-service-sim.qshellSimulation.board == "v80";
          assert
            qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.residentServiceControlAbi
            == "qshell-control";
          pkgs.runCommand "qshell-two-stage-package-api" { } ''
            test -f ${qshellSimulationPackages.qshell-u280-service-sim.qshellSimulation.combinedHwSource}/application/src/app/service/vfpga_top.svh
            test -f ${qshellSimulationPackages.qshell-v80-service-sim.qshellSimulation.combinedHwSource}/application/src/app/service/vfpga_top.svh
            grep -F 'set(UCLK_F 250 CACHE STRING "User clock frequency")' \
              ${coyoteRoot}/cmake/FindCoyoteHW.cmake >/dev/null
            grep -F 'period_calc("1000.0 / ''${UCLK_F}" UCLK_P)' \
              ${coyoteRoot}/cmake/FindCoyoteHW.cmake >/dev/null
            mkdir -p "$out"
            cat > "$out/contract" <<'EOF'
            qshell-u280-shell -> qshell-loopback-u280-app
            qshell-v80-shell -> qshell-loopback-v80-app
            qshell-v80-coprocessor-static -> qshell-v80-coprocessor-shell -> qshell-coprocessor-loopback-v80-app
            qshell-v80-r5-shell-nonstrict: report 4 ns timing and require route/DRC/partition acceptance
            mkQshellSimulationPackage(resident service, downstream application)
            EOF
          '';

        v80DfxResourceContractCheck =
          pkgs.runCommand "qshell-v80-dfx-resource-contract"
            {
              nativeBuildInputs = [ pkgs.python3 ];
              floorplan = ./hw/floorplans/qshell_v80.xdc;
              linkTemplate = "${coyoteRoot}/scripts/dyn/flow_dyn_link_versal.tcl.in";
            }
            ''
              python3 - <<'PY'
              import os
              import re
              from pathlib import Path

              expected_slice = "SLICE_X204Y192:SLICE_X323Y767"
              expected_bufg = "BUFGCE_DIV_X6Y0:BUFGCE_DIV_X6Y3"

              def check_resource_contract(text: str) -> None:
                  code = "\n".join(line.partition("#")[0] for line in text.splitlines())
                  if code.count(expected_slice) != 1:
                      raise ValueError(f"missing or duplicate V80 application extent: {expected_slice}")

                  bufg_ranges = re.findall(
                      r"BUFGCE_DIV_X\d+Y\d+:BUFGCE_DIV_X\d+Y\d+", code
                  )
                  if bufg_ranges != [expected_bufg]:
                      raise ValueError(
                          "V80 application pblock must reserve exactly "
                          f"{expected_bufg}, found {bufg_ranges}"
                      )

                  for property_name, expected_value in (
                      ("NOC_HIGH_ID_MIN", "6"),
                      ("NOC_HIGH_ID_MAX", "63"),
                  ):
                      assignments = re.findall(
                          rf"(?m)^\s*set_property\s+{property_name}\s+(\S+)\s+(\S+)\s*$",
                          code,
                      )
                      expected_assignment = [(expected_value, "$application_pblock")]
                      if assignments != expected_assignment:
                          raise ValueError(
                              f"{property_name} must be assigned exactly once as "
                              f"{expected_assignment[0]}, found {assignments}"
                          )

                  for forbidden in (
                      "SLICE_X176Y192:SLICE_X203Y383",
                      "SLICE_X204Y96:SLICE_X323Y191",
                      "SLICE_X324Y192:SLICE_X351Y383",
                  ):
                      if forbidden in code:
                          raise ValueError(
                              f"V80 application pblock captures occupied shell sites: {forbidden}"
                          )

              floorplan = Path(os.environ["floorplan"]).read_text()
              check_resource_contract(floorplan)

              mutations = {
                  "missing X6 reservation": floorplan.replace(expected_bufg, ""),
                  "wrong X6 reservation": floorplan.replace(
                      expected_bufg, "BUFGCE_DIV_X5Y0:BUFGCE_DIV_X6Y3"
                  ),
                  "missing VNOC minimum": floorplan.replace(
                      "set_property NOC_HIGH_ID_MIN 6 $application_pblock", ""
                  ),
                  "wrong VNOC minimum": floorplan.replace(
                      "set_property NOC_HIGH_ID_MIN 6 $application_pblock",
                      "set_property NOC_HIGH_ID_MIN 5 $application_pblock",
                  ),
                  "missing VNOC maximum": floorplan.replace(
                      "set_property NOC_HIGH_ID_MAX 63 $application_pblock", ""
                  ),
                  "wrong VNOC maximum": floorplan.replace(
                      "set_property NOC_HIGH_ID_MAX 63 $application_pblock",
                      "set_property NOC_HIGH_ID_MAX 62 $application_pblock",
                  ),
              }
              for label, mutation in mutations.items():
                  try:
                      check_resource_contract(mutation)
                  except ValueError:
                      pass
                  else:
                      raise SystemExit(f"resource contract accepted {label}")


              link_template = Path(os.environ["linkTemplate"]).read_text()
              floorplan_load = 'add_files -fileset [get_filesets constrs_1] "$cfg(fplan_path)"'
              processing_order = (
                  'set_property PROCESSING_ORDER LATE '
                  '[get_files [file tail $cfg(fplan_path)]]'
              )
              initial_link = "link_design -mode default -reconfig_partitions"
              positions = tuple(
                  link_template.find(text)
                  for text in (floorplan_load, processing_order, initial_link)
              )
              if any(position < 0 for position in positions) or positions != tuple(sorted(positions)):
                  raise SystemExit("V80 floorplan is not loaded before the initial parent link")
              PY
              touch "$out"
            '';

        moduleTimingTclContractCheck =
          pkgs.runCommand "qshell-module-timing-tcl-contract"
            {
              nativeBuildInputs = [
                pkgs.gnugrep
                pkgs.tcl
              ];
              script = ./hw/timing/analyze_module.tcl;
              placementScript = ./hw/timing/place_module.tcl;
              helpers = ./hw/timing/synthesis_analysis_helpers.tcl;
              helperTest = ./hw/timing/tests/synthesis_analysis_helpers_test.tcl;
            }
            ''
              tclsh <<'EOF'
              foreach path [list $::env(script) $::env(placementScript)] {
                  set fd [open $path r]
                  set contents [read $fd]
                  close $fd
                  if {![info complete $contents]} {
                      puts stderr "module timing Tcl is not syntactically complete: $path"
                      exit 1
                  }
              }
              foreach {valid expected} {true true false false} {
                  set rendered [expr {$valid ? "true" : "false"}]
                  if {$rendered ne $expected} {
                      puts stderr "module timing JSON boolean expression is invalid"
                      exit 1
                  }
              }
              EOF
              tclsh "$helperTest" "$helpers" \
                | grep -F 'QSHELL_MODULE_SYNTHESIS_HELPERS_PASS' >/dev/null
              grep -F 'set_property include_dirs' "$script" >/dev/null
              grep -F '[current_fileset]' "$script" >/dev/null
              grep -F 'read_verilog -sv' "$script" >/dev/null
              if grep -E 'read_verilog.*-include_dirs' "$script"; then
                echo 'read_verilog uses unsupported -include_dirs instead of the fileset property' >&2
                exit 1
              fi
              grep -F 'synth_design -mode out_of_context' "$script" >/dev/null
              grep -F 'report_timing_summary -return_string' "$script" >/dev/null
              grep -F 'report_utilization -hierarchical' "$script" >/dev/null
              grep -F 'report_high_fanout_nets' "$script" >/dev/null
              grep -F 'assessmentScope' "$script" >/dev/null
              grep -F 'module-out-of-context' "$script" >/dev/null
              grep -F 'open_checkpoint' "$placementScript" >/dev/null
              grep -F 'opt_design' "$placementScript" >/dev/null
              grep -F 'place_design' "$placementScript" >/dev/null
              grep -F 'module-out-of-context-placement' "$placementScript" >/dev/null
              if grep -E '^[[:space:]]*(route_design|write_bitstream|write_device_image)([[:space:]]|$)' \
                   "$placementScript"; then
                echo 'module placement flow contains a forbidden route/image command' >&2
                exit 1
              fi
              if grep -F '? \"true\" : \"false\"' "$script"; then
                echo 'module timing flow escapes quotes inside a braced Tcl expression' >&2
                exit 1
              fi
              if grep -E '^[[:space:]]*(link_design|opt_design|place_design|phys_opt_design|route_design|write_bitstream|write_device_image)([[:space:]]|$)' \
                "$script"; then
                echo 'module timing flow contains a forbidden implementation command' >&2
                exit 1
              fi
              touch "$out"
            '';

        moduleTimingWrapperCheck =
          pkgs.runCommand "qshell-module-timing-wrapper-check"
            {
              nativeBuildInputs = [ pkgs.verilator ];
              src = lib.fileset.toSource {
                root = ./.;
                fileset = lib.fileset.unions [
                  ./hw/src/abi/hdl/qshell_abi_generated.svh
                  ./hw/src/abi/hdl/qshell_record_first_beat.sv
                  ./hw/src/control/hdl/qshell_route_config.sv
                  ./hw/src/shell/hdl/qshell_correction_ownership.sv
                  ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_correction_router.sv
                  ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
                  ./hw/timing/qshell_correction_router_timing_top.sv
                  ./hw/timing/qshell_latency_statistics_timing_top.sv
                  ./hw/timing/qshell_route_dispatcher_timing_top.sv
                ];
              };
            }
            ''
              common=(
                -Wno-fatal
                --lint-only
                -I"$src/hw/src/abi/hdl"
              )
              verilator "''${common[@]}" \
                --top-module qshell_correction_router_timing_top \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
                "$src/hw/timing/qshell_correction_router_timing_top.sv"
              verilator "''${common[@]}" \
                --top-module qshell_latency_statistics_timing_top \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/timing/qshell_latency_statistics_timing_top.sv"
              verilator "''${common[@]}" \
                --top-module qshell_route_dispatcher_timing_top \
                "$src/hw/src/control/hdl/qshell_route_config.sv" \
                "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
                "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
                "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
                "$src/hw/timing/qshell_route_dispatcher_timing_top.sv"
              verilator "''${common[@]}" \
                --top-module qshell_record_scheduler \
                "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
                "$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
              touch "$out"
            '';

        moduleTimingPackageApiCheck =
          assert qshellModuleTimingPackages.correction-router.policy == qshellModuleSynthesisPolicy;
          assert qshellModuleTimingPackages.latency-statistics.top == "qshell_latency_statistics_timing_top";
          assert qshellModuleTimingPackages.route-dispatcher.top == "qshell_route_dispatcher_timing_top";
          assert qshellModuleTimingPackages.record-scheduler.top == "qshell_record_scheduler";
          assert
            qshellModuleTimingPackages.latency-statistics.raw.drvPath
            == qshellModuleTimingRetunedLatency.raw.drvPath;
          assert
            qshellModuleTimingPackages.latency-statistics.analysis.drvPath
            != qshellModuleTimingRetunedLatency.analysis.drvPath;
          assert
            qshellModuleTimingPackages.correction-router.raw.drvPath
            != qshellModuleTimingMutatedCorrection.raw.drvPath;
          pkgs.runCommand "qshell-module-timing-package-api" { } ''
            correction_source=${qshellModuleTimingPackages.correction-router.source}
            latency_source=${qshellModuleTimingPackages.latency-statistics.source}
            route_source=${qshellModuleTimingPackages.route-dispatcher.source}
            scheduler_source=${qshellModuleTimingPackages.record-scheduler.source}

            test -f "$correction_source/src/shell/hdl/qshell_correction_router.sv"
            test ! -e "$correction_source/src/shell/hdl/qshell_route_dispatcher.sv"
            test ! -e "$correction_source/src/shell/hdl/qshell_record_scheduler.sv"
            test -f "$latency_source/src/shell/hdl/qshell_latency_statistics.sv"
            test ! -e "$latency_source/src/shell/hdl/qshell_correction_router.sv"
            test ! -e "$latency_source/src/shell/hdl/qshell_route_dispatcher.sv"
            test ! -e "$latency_source/src/shell/hdl/qshell_record_scheduler.sv"
            test -f "$route_source/src/shell/hdl/qshell_route_dispatcher.sv"
            test ! -e "$route_source/src/shell/hdl/qshell_correction_router.sv"
            test ! -e "$route_source/src/shell/hdl/qshell_record_scheduler.sv"
            test -f "$scheduler_source/src/shell/hdl/qshell_latency_statistics.sv"
            test -f "$scheduler_source/src/shell/hdl/qshell_record_scheduler.sv"
            test ! -e "$scheduler_source/src/shell/hdl/qshell_correction_router.sv"
            test ! -e "$scheduler_source/src/shell/hdl/qshell_route_dispatcher.sv"
            mkdir -p "$out"
            cat > "$out/contract" <<'EOF'
            Focused source closures exclude unrelated resident modules.
            Representative correction-router mutation changes only its raw derivation.
            Policy changes preserve raw Vivado evidence and reclassify separately.
            EOF
          '';

        residentServiceControlSimulationCheck =
          pkgs.runCommand "qshell-u280-resident-service-control-simulation-check"
            {
              nativeBuildInputs = [
                tools.vivado
                doctor.xilinxShell
                pkgs.jq
                qshellXdbU280
              ];
              COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
              COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
              COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.simXilinxVersion;
              COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
              __impureHostDeps = [ (toString xilinxShareRoot) ];
            }
            ''
              set -euo pipefail
              mkdir -p "$out" "$TMPDIR/home" "$TMPDIR/xdb" "$TMPDIR/workspace"
              export HOME="$TMPDIR/home"
              export XDB_ROOT="$TMPDIR/xdb"
              export XDB_SIM_WORKSPACE="$TMPDIR/workspace"
              export XDB_SIM_SIMSET=sim_1
              export XDB_SIM_TOP=tb_user
              export XDB_SIM_MODE=behavioral
              export XDB_SIM_SESSION=qshell-resident-service-control-check

              cleanup() {
                qshell-xdb-u280 sim close --force >/dev/null 2>&1 || true
              }
              trap cleanup EXIT

              if ! qshell-xdb-u280 --debug sim launch \
                ${qshellSimulationPackages.qshell-u280-service-sim} \
                > "$out/launch.json"; then
                find "$XDB_SIM_WORKSPACE" "$XDB_ROOT" -type f \
                  \( -name '*.log' -o -name '*.jou' \) -print \
                  -exec tail -n 200 '{}' \;
                exit 1
              fi

              qshell-xdb-u280 sim run 100 ns > "$out/reset-run.json"
              qshell-xdb-u280 sim service-csr read 0x000 --timeout 10 \
                > "$out/magic.json"
              jq -e \
                '.space == "resident-service" and .addr == 0 and .value == 826495825' \
                "$out/magic.json" >/dev/null

              qshell-xdb-u280 sim service-csr write \
                0x100 0x123456789abcdef0 > "$out/write.json"
              qshell-xdb-u280 sim service-csr read 0x100 --timeout 10 \
                > "$out/readback.json"
              jq -e \
                '.space == "resident-service" and .addr == 256 and .value_hex == "0x123456789abcdef0"' \
                "$out/readback.json" >/dev/null

              cp ${qshellSimulationPackages.qshell-u280-service-sim}/qshell-simulation.json \
                "$out/qshell-simulation.json"
              jq -e \
                --arg coyoteRevision '${coyoteRevision}' \
                --arg xdbRevision '${xdbRevision}' \
                '
                  .kind == "qshell-custom-application-simulation"
                  and .board == "u280"
                  and .applicationSourceDirs == ["src/app/service"]
                  and .revisions.coyote == $coyoteRevision
                  and .revisions.xdb == $xdbRevision
                ' "$out/qshell-simulation.json" >/dev/null

              qshell-xdb-u280 sim coyote-status > "$out/coyote-status.json"
              jq -e '
                .supported_csr_spaces == ["application", "resident-service"]
                and .last_protocol_error == ""
              ' "$out/coyote-status.json" >/dev/null
              qshell-xdb-u280 sim provenance > "$out/provenance.json"
              qshell-xdb-u280 sim bundle --out "$out/bundle" >/dev/null
              test -s "$out/provenance.json"
              test -s "$out/bundle/manifest.json"

              cleanup
              trap - EXIT
            '';

        mkQuickTimecheck =
          {
            name,
            outputs,
            finalOutput,
          }:
          pkgs.writeShellApplication {
            inherit name;
            runtimeInputs = [ pkgs.nix ];
            meta.description = "Run the ${name} predictive synthesis preflight";
            text = ''
              flake_ref='path:${inputs.self.outPath}'
              root_dir="''${QSHELL_TIMECHECK_ROOT:-$PWD/.quick-timecheck/${name}}"
              mkdir -p "$root_dir"

              outputs=(
                ${lib.concatMapStringsSep "\n" (output: "'${output}'") outputs}
              )
              for output in "''${outputs[@]}"; do
                printf '\n==> %s\n' "$output"
                nix build -L --no-write-lock-file \
                  --out-link "$root_dir/$output" \
                  "$flake_ref#$output"
              done

              printf '\nPASS: ${name}\n'
              printf 'Evidence roots: %s\n' "$root_dir"
              printf 'Full build: nix build -L .#${finalOutput}\n'
            '';
          };

        quickTimecheckScripts = {
          u280 = mkQuickTimecheck {
            name = "quick-timecheck-u280";
            outputs = [
              "qshell-u280-shell-synthesis-analysis"
              "qshell-u280-shell-synthesis-check"
            ];
            finalOutput = "qshell-u280-shell";
          };
          v80 = mkQuickTimecheck {
            name = "quick-timecheck-v80";
            outputs = [
              "qshell-v80-correction-router-synthesis-analysis"
              "qshell-v80-correction-router-synthesis-check"
              "qshell-v80-latency-statistics-synthesis-analysis"
              "qshell-v80-latency-statistics-synthesis-check"
              "qshell-v80-route-dispatcher-synthesis-analysis"
              "qshell-v80-route-dispatcher-synthesis-check"
              "qshell-v80-record-scheduler-synthesis-analysis"
              "qshell-v80-record-scheduler-synthesis-check"
              "qshell-v80-shell-synthesis-analysis"
              "qshell-v80-shell-synthesis-check"
            ];
            finalOutput = "qshell-v80-shell";
          };
          v80-r5 = mkQuickTimecheck {
            name = "quick-timecheck-v80-r5";
            outputs = [
              "qshell-v80-correction-router-synthesis-analysis"
              "qshell-v80-correction-router-synthesis-check"
              "qshell-v80-latency-statistics-synthesis-analysis"
              "qshell-v80-latency-statistics-synthesis-check"
              "qshell-v80-route-dispatcher-synthesis-analysis"
              "qshell-v80-route-dispatcher-synthesis-check"
              "qshell-v80-record-scheduler-synthesis-analysis"
              "qshell-v80-record-scheduler-synthesis-check"
              "qshell-v80-r5-shell-synthesis-analysis"
              "qshell-v80-r5-shell-synthesis-check"
            ];
            finalOutput = "qshell-v80-r5-shell";
          };
        };

        quickTimecheckAppContractCheck = pkgs.runCommand "qshell-quick-timecheck-app-contract" { } ''
          set -euo pipefail
          u280=${quickTimecheckScripts.u280}/bin/quick-timecheck-u280
          v80=${quickTimecheckScripts.v80}/bin/quick-timecheck-v80
          v80_r5=${quickTimecheckScripts.v80-r5}/bin/quick-timecheck-v80-r5

          grep -F 'qshell-u280-shell-synthesis-check' "$u280" >/dev/null
          grep -F 'qshell-v80-correction-router-synthesis-check' "$v80" >/dev/null
          grep -F 'qshell-v80-shell-synthesis-check' "$v80" >/dev/null
          grep -F 'qshell-v80-r5-shell-synthesis-check' "$v80_r5" >/dev/null
          for script in "$u280" "$v80" "$v80_r5"; do
            if grep -E 'timing-oracle|timing-check|shell-dynamic' "$script" >/dev/null; then
              echo "quick timecheck must stop before linked implementation" >&2
              exit 1
            fi
          done
          touch "$out"
        '';
        windowedDecoding = import ./nix/windowed-decoding.nix {
          inherit pkgs lib coyoteRoot;
          inherit (inputs) uv2nix;
          pyproject-nix = inputs."pyproject-nix";
          pyproject-build-systems = inputs."pyproject-build-systems";
        };
        hardwareTest = import ./nix/hardware-test.nix {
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
        hardwareTestCheck = import ./nix/hardware-test-check.nix {
          inherit
            pkgs
            lib
            hardwareTest
            qshellHost
            ;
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
        # Every example and its images evaluate to derivations; nothing is built.
        examplesEvaluateCheck = pkgs.writeText "qshell-examples-evaluate" (
          lib.concatStringsSep "\n" (
            lib.mapAttrsToList (
              name: example:
              "${name} ${builtins.unsafeDiscardOutputDependency example.drvPath} "
              + lib.concatStringsSep " " (
                lib.mapAttrsToList (_: image: builtins.unsafeDiscardOutputDependency image.drvPath) example.images
              )
            ) examples
          )
        );
      in
      if pkgs.stdenv.isDarwin then
        let
          diagramOutputs = import ./nix/diagram-outputs.nix {
            inherit pkgs;
            sourceRoot = ./.;
          };
        in
        {
          packages = diagramOutputs.packages // {
            default = qshellEvaluation;
            qshell-evaluator = qshellEvaluation;
            qshell-evaluation-fixture-results = evaluationFixtureResults;
            qshell-paper-evaluation-results = paperEvaluationResults;
            qshell-evaluation-figures = evaluationFigures;
          };

          apps = diagramOutputs.apps // {
            qshell-evaluate = {
              type = "app";
              program = "${qshellEvaluation}/bin/qshell-evaluate";
              meta.description = "Run the QShell trace-driven evaluator";
            };
          };

          checks = diagramOutputs.checks // {
            portable-evaluator = qshellEvaluation;
            evaluation-fixture-results = evaluationFixtureResults;
            paper-evaluation-results = paperEvaluationResults;
            evaluation-figures = evaluationFigures;
            formatting = treefmtEval.config.build.check inputs.self;
          };

          formatter = treefmtEval.config.build.wrapper;
          lib = diagramOutputs.lib;
        }
      else
        {
          packages = {
            default = qshellHost;
            qshell-host = qshellHost;
            qshell-timing-verdict = hardwareTest.timingVerdict;
            qshell-windowed-decoding = windowedDecoding.experiment;
            qshell-windowed-decoding-sim = windowedDecoding.simulator;
            qshell-windowed-decoding-sim-single-region = windowedDecoding.simulatorSingleRegion;
            qshell-evaluator = qshellEvaluation;
            qshell-evaluation-fixture-results = evaluationFixtureResults;
            qshell-paper-evaluation-results = paperEvaluationResults;
            qshell-evaluation-figures = evaluationFigures;
            update-generated-abi = updateGeneratedAbi;
            format-contracts = formatContracts;
            architecture-diagram = architectureDiagram;
            update-architecture-diagram = updateArchitectureDiagram;
            vivado = tools.vivado;
            hw_server = tools.hw_server;
            vitis_hls = tools.vitis_hls;
            qshell-u280-correction-router-synthesis-analysis =
              qshellU280ModuleTimingPackages.correction-router.analysis;
            qshell-u280-correction-router-placement-analysis =
              qshellU280ModuleTimingPackages.correction-router.placement;
            qshell-v80-residual-forwarding-synthesis-analysis =
              (mkQshellModuleTimingPackage "residual-forwarding" qshellResidualForwardingAreaDefinitions.residual-forwarding)
              .analysis;
            qshell-v80-residual-forwarding-baseline-synthesis-analysis =
              (mkQshellModuleTimingPackage "residual-forwarding-baseline" qshellResidualForwardingAreaDefinitions.residual-forwarding-baseline)
              .analysis;
            qshell-u280-route-dispatcher-synthesis-analysis =
              qshellU280ModuleTimingPackages.route-dispatcher.analysis;
            qshell-u280-route-dispatcher-placement-analysis =
              qshellU280ModuleTimingPackages.route-dispatcher.placement;
            qshell-u280-record-scheduler-placement-analysis = recordSchedulerPlacementCheck;
            qshell-u280-shell-resident-synth = qshellShells.u280.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-u280-shell-synthesis-analysis = qshellShells.u280.coyoteTwoStage.stages.synthesisAnalysis;
            qshell-u280-shell-synthesis-check = qshellShells.u280.coyoteTwoStage.stages.synthesisGate;
            qshell-u280-shell-synth = qshellShells.u280.coyoteTwoStage.stages.synth;
            qshell-u280-shell-timing-oracle = qshellShells.u280.coyoteTwoStage.stages.timingOracle;
            qshell-u280-shell-timing-check = qshellShells.u280.coyoteTwoStage.stages.timingGate;
            qshell-u280-shell-dynamic = qshellShells.u280.coyoteTwoStage.stages.dynamic;
            qshell-u280-shell = qshellShells.u280;
            qshell-v80-shell-resident-synth = qshellShells.v80.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-v80-shell-synthesis-analysis = qshellShells.v80.coyoteTwoStage.stages.synthesisAnalysis;
            qshell-v80-shell-synthesis-check = qshellShells.v80.coyoteTwoStage.stages.synthesisGate;
            qshell-v80-correction-router-synthesis-analysis =
              qshellModuleTimingPackages.correction-router.analysis;
            qshell-v80-correction-router-synthesis-check = qshellModuleTimingPackages.correction-router.gate;
            qshell-v80-correction-router-placement-analysis =
              qshellModuleTimingPackages.correction-router.placement;
            qshell-v80-latency-statistics-synthesis-analysis =
              qshellModuleTimingPackages.latency-statistics.analysis;
            qshell-v80-latency-statistics-synthesis-check = qshellModuleTimingPackages.latency-statistics.gate;
            qshell-v80-latency-statistics-placement-analysis =
              qshellModuleTimingPackages.latency-statistics.placement;
            qshell-v80-route-dispatcher-synthesis-analysis =
              qshellModuleTimingPackages.route-dispatcher.analysis;
            qshell-v80-route-dispatcher-synthesis-check = qshellModuleTimingPackages.route-dispatcher.gate;
            qshell-v80-route-dispatcher-placement-analysis =
              qshellModuleTimingPackages.route-dispatcher.placement;
            qshell-v80-record-scheduler-synthesis-analysis =
              qshellModuleTimingPackages.record-scheduler.analysis;
            qshell-v80-record-scheduler-synthesis-check = qshellModuleTimingPackages.record-scheduler.gate;
            qshell-v80-record-scheduler-placement-analysis =
              qshellModuleTimingPackages.record-scheduler.placement;
            qshell-v80-shell-synth = qshellShells.v80.coyoteTwoStage.stages.synth;
            qshell-v80-shell-timing-oracle = qshellShells.v80.coyoteTwoStage.stages.timingOracle;
            qshell-v80-shell-timing-check = qshellShells.v80.coyoteTwoStage.stages.timingGate;
            qshell-v80-shell-dynamic = qshellShells.v80.coyoteTwoStage.stages.dynamic;
            qshell-v80-shell = qshellShells.v80;
            qshell-v80-peer-synth = qshellV80PeerPackages.qshell-v80-peer-v80-synth;
            qshell-v80-peer-route = qshellV80PeerPackages.qshell-v80-peer-v80-routed;
            qshell-v80-peer = qshellV80PeerPackages.qshell-v80-peer;
            qshell-v80-peer-partner-synth = qshellV80PeerPartnerPackages.qshell-v80-peer-partner-v80-synth;
            qshell-v80-peer-partner-route = qshellV80PeerPartnerPackages.qshell-v80-peer-partner-v80-routed;
            qshell-v80-peer-partner = qshellV80PeerPartnerPackages.qshell-v80-peer-partner;
            qshell-v80-regions-shell = qshellV80RegionShell;
            qshell-v80-packed-shell = qshellV80PackedShell;
            qshell-v80-residual-forwarding-shell = qshellV80ResidualForwardingShell;
            qshell-v80-regions-packed-shell = qshellV80RegionPackedShell;
            qshell-v80-regions-packed-a72-shell = qshellV80RegionPackedA72Shell;
            qshell-v80-regions-packed-trace-fifo-shell = qshellV80RegionPackedTraceFifoShell;
            qshell-v80-regions-shell-synth = qshellV80RegionShell.coyoteTwoStage.stages.synth;
            qshell-v80-regions-shell-timing-oracle = qshellV80RegionShell.coyoteTwoStage.stages.timingOracle;
            qshell-v80-regions-shell-timing-check = qshellV80RegionShell.coyoteTwoStage.stages.timingGate;
            qshell-v80-coprocessor-project-preflight = qshellV80CoprocessorProjectPreflight;
            qshell-v80-coprocessor-static-synth = qshellV80CoprocessorStaticSynthesis;
            qshell-v80-coprocessor-static-route =
              qshellV80CoprocessorStaticPackages.qshell-v80-coprocessor-static-v80-routed;
            qshell-v80-coprocessor-static-route-net-delay =
              qshellV80CoprocessorStaticNetDelayPackages.qshell-v80-coprocessor-static-net-delay-v80-routed;
            qshell-v80-coprocessor-static-route-spread =
              qshellV80CoprocessorStaticSpreadPackages.qshell-v80-coprocessor-static-spread-v80-routed;
            qshell-v80-coprocessor-static = qshellV80CoprocessorStatic;
            qshell-v80-coprocessor-shell = qshellV80CoprocessorShell;
            qshell-v80-coprocessor-residual-forwarding-shell = qshellV80CoprocessorResidualForwardingShell;
            qshell-v80-r5-project-preflight = qshellV80CoprocessorProjectPreflight;
            qshell-v80-r5-static = qshellV80CoprocessorStatic;
            qshell-v80-r5-shell-resident-synth =
              qshellV80CoprocessorShell.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-v80-r5-shell-synthesis-analysis =
              qshellV80CoprocessorShell.coyoteTwoStage.stages.synthesisAnalysis;
            qshell-v80-r5-shell-synthesis-check = qshellV80CoprocessorShell.coyoteTwoStage.stages.synthesisGate;
            qshell-v80-r5-shell-synth = qshellV80CoprocessorShell.coyoteTwoStage.stages.synth;
            qshell-v80-r5-shell-config-opt =
              qshellV80CoprocessorShell.coyoteTwoStage.physical.units.config_0.opt;
            qshell-v80-r5-shell-timing-oracle = qshellV80CoprocessorShell.coyoteTwoStage.stages.timingOracle;
            qshell-v80-r5-shell-timing-check = qshellV80CoprocessorShell.coyoteTwoStage.stages.timingGate;
            qshell-v80-r5-shell-dynamic = qshellV80CoprocessorShell.coyoteTwoStage.stages.dynamic;
            qshell-v80-r5-shell = qshellV80CoprocessorShell;
            qshell-v80-r5-shell-nonstrict = qshellV80CoprocessorShellNonstrict;
            qshell-coprocessor-loopback-v80-app = qshellV80CoprocessorApp;
            qshell-loopback-u280-app = qshellLoopbackApps.u280;
            qshell-loopback-v80-app = qshellLoopbackApps.v80;
            qshell-loopback-v80-place-balanced =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.balanced.place;
            qshell-loopback-v80-place-spread =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.spread.place;
            qshell-loopback-v80-place-net-delay =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates."net-delay".place;
            qshell-loopback-v80-diagnosis-balanced =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.balanced.diagnosis;
            qshell-loopback-v80-diagnosis-spread =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.spread.diagnosis;
            qshell-loopback-v80-diagnosis-net-delay =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates."net-delay".diagnosis;
            qshell-loopback-v80-placement-recommendation =
              qshellLoopbackApps.v80.coyoteTwoStage.stages.placementRecommendation;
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

            qshell-evaluate = {
              type = "app";
              program = "${qshellEvaluation}/bin/qshell-evaluate";
              meta.description = "Run the QShell trace-driven evaluator";
            };

            update-generated-abi = {
              type = "app";
              program = "${updateGeneratedAbi}/bin/update-generated-abi";
              meta.description = "Regenerate checked QShell ABI constants and fixtures";
            };

            format-contracts = {
              type = "app";
              program = "${formatContracts}/bin/format-contracts";
              meta.description = "Format QShell contract sources with pinned clang-format";
            };

            update-architecture-diagram = {
              type = "app";
              program = "${updateArchitectureDiagram}/bin/update-architecture-diagram";
              meta.description = "Regenerate the checked QShell architecture SVG";
            };

            program-cli = mkApp tools.program-cli "program-cli";
            deploy-hw = mkApp tools.deploy-hw "deploy-hw";
            unload-driver = mkApp tools.unload-driver "unload-driver";
            hot-reset = mkApp tools.hot-reset "hot-reset";
            insert-driver = mkApp tools.insert-driver "insert-driver";
            reconfigure-app = mkApp reconfigureApp "reconfigure-app";
            set-hugepages = mkApp tools.set-hugepages "set-hugepages";
            vivado = mkApp tools.vivado "vivado";
            hw_server = mkApp tools.hw_server "hw_server";
            vitis_hls = mkApp tools.vitis_hls "vitis_hls";
            quick-timecheck-u280 = mkApp quickTimecheckScripts.u280 "quick-timecheck-u280";
            quick-timecheck-v80 = mkApp quickTimecheckScripts.v80 "quick-timecheck-v80";
            quick-timecheck-v80-r5 = mkApp quickTimecheckScripts.v80-r5 "quick-timecheck-v80-r5";
            xdb = mkApp qshellXdbU280 "qshell-xdb-u280";
            xdb-u280 = mkApp qshellXdbU280 "qshell-xdb-u280";
            xdb-v80 = mkApp qshellXdbV80 "qshell-xdb-v80";
          };

          devShells = {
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
          };

          checks = {
            cpp-tests = qshellHost;
            portable-evaluator = qshellEvaluation;
            evaluation-fixture-results = evaluationFixtureResults;
            paper-evaluation-results = paperEvaluationResults;
            evaluation-figures = evaluationFigures;
            build-configuration = buildConfigurationCheck;
            abi-generated = abiGeneratedCheck;
            abi-systemverilog = abiSystemVerilogCheck;
            qshell-loopback-service = loopbackServiceSystemVerilogCheck;
            decoder-contracts = decoderContractCheck;
            contract-formatting = contractFormattingCheck;
            formatting = treefmtEval.config.build.check inputs.self;
            coyote-route-validation = coyoteSourceChecks.routeValidationContract;
            coyote-resident-control-render = coyoteSourceChecks.renderContract;
            coyote-resident-control-splitter = coyoteSourceChecks.splitterSimulation;
            coyote-resident-control-host-api = coyoteSourceChecks.hostApiCompile;
            coyote-qdma-wr-wrapper = qdmaWrWrapperSystemVerilogCheck;
            coyote-qdma-rd-wrapper = coyoteSourceChecks.qdmaReadWrapperSimulation;
            qshell-control-systemverilog = controlSystemVerilogCheck;
            qshell-correction-validator = correctionSystemVerilogCheck;
            qshell-route-dispatcher = routeDispatcherSystemVerilogCheck;
            qshell-record-scheduler = recordSchedulerSystemVerilogCheck;
            qshell-v80-dfx-resource-contract = v80DfxResourceContractCheck;
            qshell-module-timing-tcl = moduleTimingTclContractCheck;
            qshell-module-timing-wrappers = moduleTimingWrapperCheck;
            qshell-pauli-frame-store = pauliFrameStoreSystemVerilogCheck;
            qshell-pauli-frame-commit = pauliFrameCommitSystemVerilogCheck;
            qshell-service-lifecycle = serviceLifecycleSystemVerilogCheck;
            qshell-stream-skid-stage = streamSkidStageCheck;
            qshell-peer-path = peerPathCheck;
            # The pinned Coyote's peer transport behavior and wire contract.
            coyote-peer-transport =
              (coyoteNix.lib.mkCoyoteSourceChecks {
                pkgs = pkgs // {
                  verilator = coyotePathVerilator;
                };
                inherit coyoteRoot;
              }).peerTransportSimulation;
            qshell-slot-routing = slotRoutingSystemVerilogCheck;
            qshell-slot-boundary-trace = slotBoundaryTraceSystemVerilogCheck;
            qshell-record-latency = recordLatencySystemVerilogCheck;
            qshell-record-latency-shared = recordLatencySharedSystemVerilogCheck;
            qshell-packed-coyote-path = packedCoyotePathCheck;
            qshell-multislot-coyote-path = multislotCoyotePathCheck;
            qshell-packed-return-parity = packedReturnParityCheck;
            qshell-windowed-decoding = windowedDecoding.check;
            architecture-diagram = architectureDiagram;
            coyote-r5-provider-simulation = coyoteSourceChecks.r5ProviderSimulation;
            coyote-r5-provider-stack-lint = coyoteSourceChecks.r5ProviderStackLint;
            coyote-r5-storage-structure =
              pkgs.runCommand "coyote-r5-storage-structure"
                {
                  nativeBuildInputs = [ pkgs.python3 ];
                }
                ''
                  python3 ${coyoteRoot}/tests/coprocessor_ports/r5_packet_validity_structure_test.py
                  touch "$out"
                '';
            qshell-record-scheduler-synthesis = recordSchedulerSynthesisCheck;
            qshell-coprocessor-static-source-render = coprocessorStaticSourceRenderCheck;
            qshell-host-forward-configuration = hostForwardConfigurationCheck;
            qshell-quick-timecheck-app-contract = quickTimecheckAppContractCheck;
            qshell-module-timing-package-api = moduleTimingPackageApiCheck;
            qshell-resident-service-control-simulation = residentServiceControlSimulationCheck;
            two-stage-package-api = twoStagePackageApiCheck;
            hardware-test-tools = hardwareTestCheck;
            examples-evaluate = examplesEvaluateCheck;
          };

          legacyPackages = {
            inherit examples;
            hardwareTests = {
              # The V80 Aurora peer link between two hosts with QShell's
              # loopback decoder: a link soak, then the device round trip
              # T_peer for 64-byte and 4160-byte records (48-byte header), one
              # record in flight and loaded (four contexts, window two). The
              # partner holds each record on the FPGA and timestamps the start
              # of its send, so its host's DMA is not in T_peer; QShell's
              # store-and-forward receive is. Latency is reported, not gated.
              v80-peer = hardwareTest.mkHardwareTest {
                name = "v80-peer";
                board = "v80";
                images = {
                  qshell = {
                    example = examples.v80-aurora-peer;
                    image = "qshell";
                  };
                  partner = {
                    example = examples.v80-aurora-peer;
                    image = "partner";
                    role = "partner";
                    control = false;
                  };
                };
                applications = { };
                partials = [ ];
                steps =
                  let
                    pair = {
                      board = "qshell";
                      partner = "partner";
                    };
                    loopback = name: recordBytes: load: {
                      inherit name;
                      loopback = pair // load // { inherit recordBytes; };
                    };
                    idle = {
                      records = 50000;
                    };
                    loaded = {
                      records = 50000;
                      contexts = 4;
                      window = 2;
                    };
                  in
                  [
                    {
                      name = "link-soak";
                      link = pair // {
                        soakSeconds = 120;
                      };
                    }
                    (loopback "t-peer-64b" 64 idle)
                    (loopback "t-peer-4160b" 4160 idle)
                    (loopback "t-peer-64b-loaded" 64 loaded)
                    (loopback "t-peer-4160b-loaded" 4160 loaded)
                  ];
              };
            };
          };

          lib = {
            inherit (hardwareTest) mkExample mkHardwareTest;
            # Record classes, schemas and error codes of the QShell ABI.
            abi = builtins.fromJSON (builtins.readFile ./abi/qshell-abi.json);
            inherit
              generateDiagram
              mkQshellShellPackage
              mkQshellAppPackage
              mkQshellSimulationPackage
              mkQshellV80PeerPackages
              qshellAbiSource
              qshellContractSource
              qshellLoopbackAppHwSource
              qshellProviderShellHwSource
              qshellShellHwSource
              ;
            boards = qshellBoards;
            applicationContract = {
              serviceName = "qshell";
              serviceAbi = "2";
              recordAbi = 2;
              controlPayloadAbi = 2;
              coyoteExternalServiceInterface = 1;
              coyoteResidentControlInterface = 1;
              controlAbi = "qshell-control";
              hostStreams = 1;
              peerStreams = false;
              serviceMmio = true;
            };
            shellPackages = qshellShells // {
              v80-regions = qshellV80RegionShell;
              v80-packed = qshellV80PackedShell;
              v80-residual-forwarding = qshellV80ResidualForwardingShell;
              v80-regions-packed = qshellV80RegionPackedShell;
              v80-regions-packed-a72 = qshellV80RegionPackedA72Shell;
              v80-regions-packed-trace-fifo = qshellV80RegionPackedTraceFifoShell;
            };
            regionConfigurations.v80 = qshellV80RegionConfiguration;
            regionConfigurations.v80-a72 = qshellV80A72RegionConfiguration;
            a72.v80 = qshellV80A72;
          };

          formatter = treefmtEval.config.build.wrapper;
        }
    );

  nixConfig = {
    extra-sandbox-paths = [
      "/share/xilinx"
      "/bin/touch=/run/current-system/sw/bin/touch"
      "/bin/lscpu=/run/current-system/sw/bin/lscpu"
      "/usr/bin/lscpu=/run/current-system/sw/bin/lscpu"
    ];
  };
}
