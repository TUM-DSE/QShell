{
  description = "QShell host control plane and resident Coyote dynamic service";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    coyote = {
      url = "github:taugoust/Coyote/90d3a63aaa81605437ebe20da84bc882a16b2cf6";
      flake = false;
    };
    coyote-nix = {
      url = "github:TUM-DSE/coyote-nix/e4f91aa259213c8f1d58242a97a404744084ea9f";
      inputs.coyote.follows = "coyote";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    xdb = {
      url = "github:taugoust/xdb/resident-service-simulation-control";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    doctor-cluster-xilinx.url = "git+ssh://git@github.com/TUM-DSE/doctor-cluster-xilinx.git?rev=ce34aac85ebed773484dc62d5fe1531ac45150d2";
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
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        lib = nixpkgs.lib;
        pkgs = nixpkgs.legacyPackages.${system};
        isX86_64 = pkgs.stdenv.hostPlatform.isx86_64;

        coyoteRoot = coyote;
        inputRevision =
          input:
          if input ? rev then
            input.rev
          else if input ? dirtyRev then
            input.dirtyRev
          else
            "dirty";
        qshellRevision = inputRevision inputs.self;
        coyoteRevision = inputRevision inputs.coyote;
        xdbRevision = inputRevision inputs.xdb;

        doctor = doctorClusterXilinx.lib.mkXilinxContext { inherit pkgs system; };
        xilinxShareRoot = doctor.xilinxShareRoot;
        tools = coyoteNix.lib.mkTools {
          inherit pkgs coyoteRoot xilinxShareRoot;
          platforms = linuxSystems;
        };
        coyoteSourceChecks = coyoteNix.lib.mkCoyoteSourceChecks {
          inherit pkgs coyoteRoot;
        };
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
              jq -e '.fallback_activations == 1' \
                "$out/results/qshell-fallback.json" >/dev/null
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
                  .fallback_service.service_name == "helios-d9-spare" and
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
                ([.results[] | select(.experiment == "with-fallback") |
                  .fallback_activations] | all(. > 0)) and
                ([.results[] | select(.experiment == "with-fallback") |
                  (.rounds.deadline_misses -
                   (.requests.rejected *
                    (.rounds.offered / .requests.total)))] | all(. == 0)) and
                ([.results[] | select(.experiment == "without-fallback") |
                  (.rounds.deadline_misses -
                   (.requests.rejected *
                    (.rounds.offered / .requests.total)))] | all(. > 0))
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
            fpgaArchitecture = "ultrascale_plus";
            fpgaPart = "xcu280-fsvh2892-2L-e";
          };
          v80 = {
            inherit (doctor.boards.v80) xilinxVersion simXilinxVersion;
            fpgaArchitecture = "versal";
            fpgaPart = "xcv80-lsva4737-2MHP-e-S";
          };
        };

        mkQshellShellPackage =
          {
            board,
            implementation ? { },
            physicalProfile ? null,
          }:
          let
            shell = coyoteNix.lib.mkCoyoteShellPackage {
              inherit
                pkgs
                tools
                coyoteRoot
                xilinxShareRoot
                board
                implementation
                ;
              inherit (qshellBoards.${board}) xilinxVersion;
              xilinxShell = doctor.xilinxShell;
              hwSource = qshellShellHwSource;
              pname = "qshell-${board}-shell";
              requiresVitisHls = false;
              version = "0.1.0";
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
                service = "qshell";
                serviceAbi = "2";
                seedApplication = "qshell-loopback";
                slotTopology = {
                  gatewayRegion = 0;
                  endpointBinding = "privileged-dynamic";
                  descriptors = [
                    {
                      region = 0;
                      targetBoard = board;
                      slotClass = "proven-single-region-${board}";
                      resourceEnvelope = "existing-routed-floorplan";
                      streamAbi = "1";
                      controlAbi = "qshell-control";
                    }
                  ];
                };
              }
              // lib.optionalAttrs (physicalProfile != null) {
                physical = physicalProfile;
              };
            };
          in
          if physicalProfile == null then
            shell
          else
            shell.overrideAttrs (old: {
              passthru = (old.passthru or { }) // {
                qshellPhysicalProfile = physicalProfile;
              };
            });

        qshellShells = {
          u280 = mkQshellShellPackage { board = "u280"; };
          v80 = mkQshellShellPackage { board = "v80"; };
        };

        qshellNonStrictPhysicalProfile = {
          id = "non-strict-4ns";
          enforceTiming = false;
          targetUserClockFrequencyMHz = 250;
          targetUserClockPeriodNs = 4.0;
        };

        qshellNonStrictShells = {
          u280 = mkQshellShellPackage {
            board = "u280";
            implementation.enforceTiming = false;
            physicalProfile = qshellNonStrictPhysicalProfile;
          };
          v80 = mkQshellShellPackage {
            board = "v80";
            implementation.enforceTiming = false;
            physicalProfile = qshellNonStrictPhysicalProfile;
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
              ./hw/src/shell/hdl/qshell_record_scheduler.sv
            ];
            manifest = [
              "src/shell/hdl/qshell_record_scheduler.sv"
            ];
          };
        };

        mkQshellModuleTimingPackage =
          board: moduleName: definition:
          let
            inherit (definition) top source manifest;
            boardProfile = qshellBoards.${board};
            targetClockPeriodNs = 3.003;
            targetClockPeriodText = "3.003";
            synthesisDirective = "default";
            policy = definition.policy or qshellModuleSynthesisPolicy;
            rawManifest = pkgs.writeText "qshell-${board}-${moduleName}-sources.txt" (
              lib.concatStringsSep "\n" manifest + "\n"
            );
            maximumLogicLevelsArg =
              if policy.maximumLogicLevels == null then "null" else toString policy.maximumLogicLevels;
            raw = pkgs.stdenvNoCC.mkDerivation {
              pname = "qshell-${board}-${moduleName}-synthesis-analysis-raw";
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
              COYOTE_NIX_XILINX_VERSION = boardProfile.xilinxVersion;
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
                    '${boardProfile.fpgaPart}' \
                    '${targetClockPeriodText}' \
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
                jq --arg architecture '${boardProfile.fpgaArchitecture}' \
                  '.architecture = $architecture' \
                  "$out/reports/summary.json" \
                  > "$TMPDIR/summary.json"
                install -m0644 "$TMPDIR/summary.json" \
                  "$out/reports/summary.json"
                jq --arg source '${toString source}' \
                   --arg module '${moduleName}' \
                   --arg board '${board}' \
                   --arg directive '${synthesisDirective}' \
                  '. + {provenance: {hardwareSource: $source, module: $module,
                                     board: $board, synthesisDirective: $directive}}' \
                  "$out/reports/summary.json" \
                  > "$out/metadata/raw-analysis.json"
                runHook postInstall
              '';
              passthru.qshellModuleSynthesisAnalysis = {
                schemaVersion = 1;
                scope = "module-out-of-context";
                inherit
                  board
                  moduleName
                  top
                  source
                  policy
                  synthesisDirective
                  targetClockPeriodNs
                  ;
                inherit (boardProfile) fpgaArchitecture fpgaPart xilinxVersion;
                rawMetadata = "metadata/raw-analysis.json";
              };
              meta = {
                description = "QShell ${board} ${moduleName} out-of-context synthesis analysis";
                platforms = [ "x86_64-linux" ];
              };
            };
            packageMetadata = pkgs.writeText "qshell-${moduleName}-synthesis-package.json" (
              builtins.toJSON {
                schemaVersion = 1;
                api = "qshell.module-synthesis-analysis/v1";
                kind = "qshell-module-synthesis-assessment-package";
                predictiveOnly = true;
                inherit
                  board
                  moduleName
                  top
                  policy
                  synthesisDirective
                  targetClockPeriodNs
                  ;
                inherit (boardProfile) fpgaArchitecture fpgaPart;
                provenance.hardwareSource = toString source;
              }
            );
            analysis =
              pkgs.runCommand "qshell-${board}-${moduleName}-synthesis-analysis"
                {
                  nativeBuildInputs = [
                    pkgs.bash
                    pkgs.jq
                  ];
                  passthru.qshellModuleSynthesisAnalysis = {
                    schemaVersion = 1;
                    api = "qshell.module-synthesis-analysis/v1";
                    inherit
                      board
                      moduleName
                      top
                      source
                      policy
                      raw
                      synthesisDirective
                      targetClockPeriodNs
                      ;
                    inherit (boardProfile) fpgaArchitecture fpgaPart xilinxVersion;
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
                  jq -e \
                    --arg board '${board}' \
                    --arg architecture '${boardProfile.fpgaArchitecture}' \
                    --arg part '${boardProfile.fpgaPart}' \
                    --arg xilinx_version '${boardProfile.xilinxVersion}' \
                    --arg directive '${synthesisDirective}' \
                    --argjson target_period '${builtins.toJSON targetClockPeriodNs}' \
                    '.provenance.board == $board and
                     .architecture == $architecture and
                     .part == $part and
                     .vivadoVersion == $xilinx_version and
                     .targetClockPeriodNs == $target_period and
                     .provenance.synthesisDirective == $directive' \
                    ${raw}/metadata/raw-analysis.json >/dev/null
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
              pkgs.runCommand "qshell-${board}-${moduleName}-synthesis-analysis-gate"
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
          in
          {
            inherit
              board
              raw
              analysis
              gate
              source
              policy
              synthesisDirective
              targetClockPeriodNs
              top
              ;
            inherit (boardProfile) fpgaArchitecture fpgaPart xilinxVersion;
            module = moduleName;
          };

        qshellModuleTimingPackages = lib.mapAttrs (mkQshellModuleTimingPackage "v80") qshellModuleTimingDefinitions;
        qshellRecordSchedulerTimingPackages = {
          v80 = qshellModuleTimingPackages.record-scheduler;
          u280 = mkQshellModuleTimingPackage "u280" "record-scheduler" (
            qshellModuleTimingDefinitions.record-scheduler
          );
        };
        qshellModuleTimingRetunedLatency = mkQshellModuleTimingPackage "v80" "latency-statistics" (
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
        qshellModuleTimingMutatedCorrection = mkQshellModuleTimingPackage "v80" "correction-router" (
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
            requiresVitisHls ? false,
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
              shellPackage
              requiresVitisHls
              ;
            xilinxShell = doctor.xilinxShell;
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
                  "helios-d3-phenom.json",
                  "microblossom-d3-host.json",
              }
              values = []
              for fixture in fixtures:
                  value = json.loads(fixture.read_text())
                  validator.validate(value)
                  values.append(value)

              generic = copy.deepcopy(values[0])
              generic["service"]["family"] = "future-decoder-family"
              validator.validate(generic)

              invalid_values = []
              unknown = copy.deepcopy(values[0])
              unknown["unknown"] = True
              invalid_values.append(unknown)
              wrong_class = copy.deepcopy(values[0])
              wrong_class["correction_interface"]["record_classes"] = ["syndrome"]
              invalid_values.append(wrong_class)
              unbounded_exclusive = copy.deepcopy(values[0])
              unbounded_exclusive["queue_model"]["max_streams"] = 2
              invalid_values.append(unbounded_exclusive)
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
              touch "$out"
            '';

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
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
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
              python3 - "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" <<'PY'
              import pathlib
              import re
              import sys

              source = pathlib.Path(sys.argv[1]).read_text()
              writes = [
                  (route.strip(), slot.strip())
                  for route, slot in re.findall(
                      r"queue_enqueue_cycle\s*\[([^\]]+)\]\s*\[([^\]]+)\]\s*<=",
                      source,
                  )
              ]
              if writes != [("route", "slot")]:
                  raise SystemExit(
                      "enqueue timestamps must have one generated fixed-index writer; "
                      f"found {writes}"
                  )

              storage = re.search(
                  r"begin : route_payload_storage(?P<body>.*?)"
                  r"\n    end\n\n    for \(genvar route = 0; route < ROUTE_SLOTS; route\+\+\) "
                  r"begin : route_enqueue_timestamp",
                  source,
                  re.DOTALL,
              )
              if storage is None:
                  raise SystemExit("route-local payload storage block is missing")
              storage_body = storage.group("body")
              if "memory_read_address" in source or not re.search(
                  r"memory_read_data\s*\[route\]\s*<=\s*memory\s*\[read_address\]",
                  storage_body,
              ):
                  raise SystemExit(
                      "scheduler BRAM reads must use a route-local address register"
                  )
              read_address_assignments = re.findall(
                  r"\bread_address\s*(<=|=(?!=))", storage_body
              )
              if not read_address_assignments or any(
                  assignment != "<=" for assignment in read_address_assignments
              ):
                  raise SystemExit(
                      "scheduler BRAM read address must have only sequential writers"
                  )
              memory_controls = re.search(
                  r"always_comb begin : memory_controls(?P<body>.*?)"
                  r"\n    end\n\n    always_comb begin : enqueue_commits",
                  source,
                  re.DOTALL,
              )
              if memory_controls is None:
                  raise SystemExit("scheduler memory-control block is missing")
              memory_control_body = memory_controls.group("body")
              service_reads = memory_control_body.split(
                  "for (int service = 0; service < SERVICE_SLOTS; service++) begin",
                  1,
              )
              if len(service_reads) != 2 or "queue_address(" in service_reads[1]:
                  raise SystemExit(
                      "scheduler arbitration must not calculate a BRAM read address"
                  )
              if any(
                  signal in memory_control_body
                  for signal in (
                      "queue_head",
                      "candidate_valid",
                      "candidate_route",
                      "round_robin_cursor",
                  )
              ):
                  raise SystemExit(
                      "scheduler queue-head arbitration must not drive BRAM read enable"
                  )
              if (
                  "memory_read_enable = initial_prefetch_pending;"
                  not in memory_control_body
                  or "memory_read_continuation = '0;" not in memory_control_body
              ):
                  raise SystemExit(
                      "scheduler initial BRAM prefetch must cross a registered route-local boundary"
                  )
              continuation_reads = service_reads[1]
              if (
                  "output_route[service]" in continuation_reads
                  or "output_route_read_owner[service][route]" not in continuation_reads
                  or "memory_read_data[route][RECORD_BEAT_W-1]"
                  not in continuation_reads
                  or "memory_read_continuation[route] =" not in continuation_reads
              ):
                  raise SystemExit(
                      "scheduler continuation prefetch must use registered "
                      "route-local ownership and TLAST"
                  )
              protected_boundaries = (
                  (
                      r'logic\s+\[SERVICE_SLOTS-1:0\]\[ROUTE_SLOTS-1:0\]\s+'
                      r'output_route_read_owner\s*;',
                      "route-read ownership",
                  ),
                  (
                      r'logic\s+\[ROUTE_SLOTS-1:0\]\s+'
                      r'initial_prefetch_pending\s*;',
                      "initial-prefetch request",
                  ),
              )
              for declaration, description in protected_boundaries:
                  if not re.search(
                      r'\(\*\s*keep\s*=\s*"true"\s*,\s*'
                      r'dont_touch\s*=\s*"true"\s*\*\)\s*' + declaration,
                      source,
                  ):
                      raise SystemExit(
                          f"scheduler {description} boundary is not protected"
                      )

              scheduler_state = re.search(
                  r"always_ff @\(posedge aclk\) begin : scheduler_state(?P<body>.*?)"
                  r"\n    end\n\n    initial begin",
                  source,
                  re.DOTALL,
              )
              if scheduler_state is None:
                  raise SystemExit("scheduler sequential state block is missing")
              state_body = scheduler_state.group("body")
              state_lines = state_body.splitlines()
              high_water_writes = [
                  index
                  for index, line in enumerate(state_lines)
                  if "route_high_water_occupancy[route] <=" in line
              ]
              if len(high_water_writes) != 1:
                  raise SystemExit(
                      "scheduler high-water telemetry must have one route-local update"
                  )
              high_water_start = high_water_writes[0]
              while (
                  high_water_start >= 0
                  and "if (" not in state_lines[high_water_start]
              ):
                  high_water_start -= 1
              high_water_end = high_water_writes[0]
              while (
                  high_water_end < len(state_lines)
                  and ";" not in state_lines[high_water_end]
              ):
                  high_water_end += 1
              high_water_update = "\n".join(
                  state_lines[high_water_start : high_water_end + 1]
              )
              if (
                  high_water_start < 0
                  or high_water_end == len(state_lines)
                  or "occupancy_next" in high_water_update
                  or high_water_update.count("32'(occupancy[route])") != 2
              ):
                  raise SystemExit(
                      "scheduler high-water telemetry must compare and update only "
                      "from registered occupancy"
                  )

              head_metadata = (
                  ("head_service", r"SERVICE_INDEX_W-1:0"),
                  ("head_generation", r"31:0"),
                  ("head_enqueue_cycle", r"63:0"),
              )
              for signal, width in head_metadata:
                  if not re.search(
                      rf"logic\s+\[ROUTE_SLOTS-1:0\]\[{width}\]\s+{signal}\s*;",
                      source,
                  ):
                      raise SystemExit(
                          f"scheduler route-local {signal} register bank is missing"
                      )
              if not re.search(
                  r"function automatic logic \[QUEUE_INDEX_W-1:0\] "
                  r"next_queue_index\(.*?"
                  r"if \(queue_index == LAST_QUEUE\).*?"
                  r"next_queue_index = '0;.*?"
                  r"next_queue_index = queue_index \+ 1'b1;.*?endfunction",
                  source,
                  re.DOTALL,
              ):
                  raise SystemExit(
                      "scheduler head metadata must share explicit non-power-of-two wrap"
                  )
              for metadata_array in (
                  "queue_service",
                  "queue_generation",
                  "queue_enqueue_cycle",
              ):
                  if re.search(
                      rf"{metadata_array}\s*\[[^\]]+\]\s*"
                      r"\[\s*queue_head",
                      source,
                  ):
                      raise SystemExit(
                          "scheduler live head consumers must use registered route-local "
                          f"metadata instead of {metadata_array}[...][queue_head]"
                      )
              if not re.search(
                  r"candidate_enqueue_cycle\[service\]\s*=\s*"
                  r"\s*head_enqueue_cycle\[route\]\s*;",
                  source,
              ) or not re.search(
                  r"output_enqueue_cycle\[service\]\s*<=\s*"
                  r"\s*candidate_enqueue_cycle\[service\]\s*;",
                  state_body,
              ):
                  raise SystemExit(
                      "scheduler output timestamp must retain selected route-local metadata"
                  )
              if not re.search(
                  r"occupancy\[route\]\s*==\s*QUEUE_COUNT_W'\(1\)\s*&&\s*"
                  r"enqueue_record\[route\]",
                  state_body,
              ):
                  raise SystemExit(
                      "scheduler head metadata lacks simultaneous one-record replacement"
                  )
              if not re.search(
                  r"queue_head\[route\]\s*<=\s*"
                  r"next_queue_index\(queue_head\[route\]\)\s*;",
                  state_body,
              ):
                  raise SystemExit(
                      "scheduler queue head does not share the metadata wrap helper"
                  )
              telemetry_events = set(
                  re.findall(
                      r"^\s*logic\b[^;\n]*\b(telemetry_[a-z0-9_]+)\s*;",
                      source,
                      re.MULTILINE,
                  )
              )
              counter_boundaries = re.findall(
                  r"\b(counter_[a-z0-9_]+)\s*<=\s*"
                  r"(telemetry_[a-z0-9_]+)\s*;",
                  state_body,
              )
              if (
                  not telemetry_events
                  or len(counter_boundaries) != len(telemetry_events)
                  or {event for _, event in counter_boundaries} != telemetry_events
                  or len({registered for registered, _ in counter_boundaries})
                  != len(counter_boundaries)
              ):
                  raise SystemExit(
                      "every scheduler telemetry event must have one distinct "
                      "sequential counter boundary"
                  )
              for live_event in telemetry_events:
                  if len(re.findall(rf"\b{live_event}\b", state_body)) != 1:
                      raise SystemExit(
                          f"{live_event} bypasses its sequential counter boundary"
                      )
              if (
                  "output_route_read_owner <= '0;" not in state_body
                  or state_body.count(
                      "output_route_read_owner[service] <= '0;"
                  ) != 2
                  or not re.search(
                      r"output_route_read_owner\[service\]\s*<=\s*"
                      r"\s*candidate_route_owner\[service\]\s*;",
                      state_body,
                  )
              ):
                  raise SystemExit(
                      "scheduler route-read owner lifecycle is incomplete"
                  )
              occupancy_events = re.search(
                  r"always_comb begin : occupancy_events(?P<body>.*?)"
                  r"\n    end\n\n    always_ff @\(posedge aclk\) begin : scheduler_state",
                  source,
                  re.DOTALL,
              )
              if occupancy_events is None:
                  raise SystemExit("scheduler occupancy-event block is missing")
              retirement_body = occupancy_events.group("body")
              if (
                  "dequeue_record[output_route[service]]" in retirement_body
                  or "m_tlast[service]" in retirement_body
                  or "output_route[service]" in retirement_body
              ):
                  raise SystemExit(
                      "scheduler final retirement must not decode the binary output route"
                  )
              for route_local_term in (
                  "output_route_read_owner[service][route]",
                  "output_authorized[service]",
                  "memory_read_data[route][RECORD_BEAT_W-1]",
                  "dequeue_record[route] = 1'b1;",
              ):
                  if route_local_term not in retirement_body:
                      raise SystemExit(
                          "scheduler final retirement is missing route-local term "
                          f"{route_local_term}"
                      )
              PY

              verilator --binary --timing --top-module tb -Wno-fatal \
                "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
                "$src/hw/tests/qshell_record_scheduler_tb.sv"
              ./obj_dir/Vtb

              verilator --cc --exe --build \
                --top-module qshell_record_scheduler_model_top \
                -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
                "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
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
                fileset = ./hw/src/shell/hdl/qshell_record_scheduler.sv;
              };
            }
            ''
              mkdir -p "$out" "$TMPDIR/home"
              export HOME="$TMPDIR/home"
              cat > synth.tcl <<'EOF'
              read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_record_scheduler.sv
              synth_design -top qshell_record_scheduler \
                -part xcu280-fsvh2892-2L-e -mode out_of_context
              set brams [get_cells -hier -filter {REF_NAME =~ RAMB*}]
              set flops [get_cells -hier -filter {REF_NAME =~ FD*}]
              set luts [get_cells -hier -filter {REF_NAME =~ LUT*}]
              set read_enable_pins [get_pins -quiet -of_objects $brams -filter {
                DIRECTION == IN && (REF_PIN_NAME =~ ENB* || REF_PIN_NAME =~ ENBWREN*)
              }]
              set read_enable_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $read_enable_pins]
              set binary_route_startpoints [filter $read_enable_startpoints {
                NAME =~ *output_route_reg*
              }]
              set one_hot_owner_startpoints [filter $read_enable_startpoints {
                NAME =~ *output_route_read_owner_reg*
              }]
              set initial_prefetch_startpoints [filter $read_enable_startpoints {
                NAME =~ *initial_prefetch_pending_reg*
              }]
              set queue_head_startpoints [filter $read_enable_startpoints {
                NAME =~ *queue_head_reg*
              }]
              set arbitration_startpoints [filter $read_enable_startpoints {
                NAME =~ *round_robin_cursor_reg* ||
                NAME =~ *occupancy_reg* ||
                NAME =~ *queue_service_reg* ||
                NAME =~ *queue_generation_reg*
              }]
              set output_enqueue_cycle_pins [get_pins -quiet -hier -filter {
                DIRECTION == IN && REF_PIN_NAME == D &&
                NAME =~ *output_enqueue_cycle_reg*
              }]
              set output_enqueue_cycle_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $output_enqueue_cycle_pins]
              set output_enqueue_queue_head_startpoints \
                [filter $output_enqueue_cycle_startpoints {
                  NAME =~ *queue_head_reg*
                }]
              set output_enqueue_local_head_startpoints \
                [filter $output_enqueue_cycle_startpoints {
                  NAME =~ *head_enqueue_cycle_reg*
                }]
              set route_retirement_state_pins [get_pins -quiet -hier -filter {
                DIRECTION == IN &&
                ((REF_PIN_NAME == CE &&
                  (NAME =~ *head_service_reg* ||
                   NAME =~ *head_generation_reg* ||
                   NAME =~ *head_enqueue_cycle_reg* ||
                   NAME =~ *queue_head_reg* ||
                   NAME =~ *record_base_address_reg* ||
                   NAME =~ *read_address_reg*)) ||
                 (REF_PIN_NAME == D &&
                  (NAME =~ *initial_prefetch_pending_reg* ||
                   NAME =~ *occupancy_reg*)))
              }]
              set route_retirement_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $route_retirement_state_pins]
              set route_retirement_binary_starts \
                [filter $route_retirement_startpoints {
                  NAME =~ *output_route_reg*
                }]
              set route_retirement_owner_starts \
                [filter $route_retirement_startpoints {
                  NAME =~ *output_route_read_owner_reg*
                }]
              set payload_address_pins [get_pins -quiet -of_objects $brams -filter {
                DIRECTION == IN && REF_PIN_NAME =~ ADDR*
              }]
              set payload_address_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $payload_address_pins]
              set payload_address_occupancy_starts \
                [filter $payload_address_startpoints {
                  NAME =~ *occupancy_reg*
                }]
              set payload_address_binary_route_starts \
                [filter $payload_address_startpoints {
                  NAME =~ *output_route_reg* || NAME =~ *capture_route_reg*
                }]
              set output_valid_ports [get_ports -quiet -filter {
                NAME =~ m_tvalid*
              }]
              set output_valid_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $output_valid_ports]
              set output_valid_selected_generation_starts \
                [filter $output_valid_startpoints {
                  NAME =~ *output_generation_reg*
                }]
              set output_valid_wide_or_live_head_starts \
                [filter $output_valid_startpoints {
                  NAME =~ *output_route_reg* ||
                  NAME =~ *head_generation_reg* ||
                  NAME =~ *memory_reg_bram*
                }]
              set latency_counter_pins [get_pins -quiet -hier -filter {
                DIRECTION == IN && REF_PIN_NAME == CE &&
                (NAME =~ *route_queue_latency_samples_reg* ||
                 NAME =~ *route_queue_latency_minimum_reg* ||
                 NAME =~ *route_queue_latency_maximum_reg* ||
                 NAME =~ *route_queue_latency_total_reg*)
              }]
              set latency_counter_startpoints [all_fanin -quiet -flat \
                -startpoints_only -to $latency_counter_pins]
              set latency_counter_event_starts [filter $latency_counter_startpoints {
                NAME =~ *counter_zero_latency_sample_reg* ||
                NAME =~ *counter_output_latency_owner_reg*
              }]
              set latency_counter_live_control_starts [filter $latency_counter_startpoints {
                NAME =~ *output_route_reg* || NAME =~ *head_generation_reg* ||
                NAME =~ *memory_reg_bram*
              }]
              puts "QSHELL_SCHEDULER_SYNTHESIS brams=[llength $brams] flops=[llength $flops] luts=[llength $luts]"
              puts "QSHELL_SCHEDULER_READ_CONTROL pins=[llength $read_enable_pins] binary_route_starts=[llength $binary_route_startpoints] one_hot_owner_starts=[llength $one_hot_owner_startpoints] initial_prefetch_starts=[llength $initial_prefetch_startpoints] queue_head_starts=[llength $queue_head_startpoints] arbitration_starts=[llength $arbitration_startpoints]"
              puts "QSHELL_SCHEDULER_HEAD_METADATA output_enqueue_pins=[llength $output_enqueue_cycle_pins] queue_head_starts=[llength $output_enqueue_queue_head_startpoints] local_timestamp_starts=[llength $output_enqueue_local_head_startpoints]"
              puts "QSHELL_SCHEDULER_RETIREMENT_CONTROL pins=[llength $route_retirement_state_pins] binary_route_starts=[llength $route_retirement_binary_starts] one_hot_owner_starts=[llength $route_retirement_owner_starts]"
              puts "QSHELL_SCHEDULER_PAYLOAD_ADDRESS pins=[llength $payload_address_pins] occupancy_starts=[llength $payload_address_occupancy_starts] binary_route_starts=[llength $payload_address_binary_route_starts]"
              puts "QSHELL_SCHEDULER_OUTPUT_AUTHORIZATION ports=[llength $output_valid_ports] selected_generation_starts=[llength $output_valid_selected_generation_starts] wide_or_live_head_starts=[llength $output_valid_wide_or_live_head_starts]"
              puts "QSHELL_SCHEDULER_LATENCY_EVENTS pins=[llength $latency_counter_pins] registered_event_starts=[llength $latency_counter_event_starts] live_control_starts=[llength $latency_counter_live_control_starts]"
              if {[llength $read_enable_pins] == 0} {
                error "scheduler synthesized without observable BRAM read enables"
              }
              if {[llength $binary_route_startpoints] != 0} {
                error "binary scheduler output route still drives BRAM read enable"
              }
              if {[llength $one_hot_owner_startpoints] == 0} {
                error "registered one-hot scheduler owner does not drive BRAM read enable"
              }
              if {[llength $initial_prefetch_startpoints] == 0} {
                error "registered route-local initial prefetch does not drive BRAM read enable"
              }
              if {[llength $queue_head_startpoints] != 0} {
                error "scheduler queue head still drives BRAM read enable"
              }
              if {[llength $arbitration_startpoints] != 0} {
                error "scheduler variable arbitration still drives BRAM read enable"
              }
              if {[llength $output_enqueue_cycle_pins] == 0} {
                error "scheduler output enqueue timestamp registers are missing"
              }
              if {[llength $output_enqueue_queue_head_startpoints] != 0} {
                error "scheduler queue head still drives output enqueue timestamp"
              }
              if {[llength $output_enqueue_local_head_startpoints] == 0} {
                error "scheduler route-local head timestamp does not drive output capture"
              }
              if {[llength $route_retirement_state_pins] == 0} {
                error "scheduler route-local retirement state is missing"
              }
              if {[llength $route_retirement_binary_starts] != 0} {
                error "scheduler binary output route still drives route-local retirement state"
              }
              if {[llength $route_retirement_owner_starts] == 0} {
                error "scheduler registered one-hot owner does not drive route-local retirement state"
              }
              if {[llength $payload_address_pins] == 0} {
                error "scheduler payload BRAM address pins are missing"
              }
              if {[llength $payload_address_occupancy_starts] != 0 ||
                  [llength $payload_address_binary_route_starts] != 0} {
                error "scheduler occupancy or binary route still drives payload BRAM addresses"
              }
              if {[llength $output_valid_ports] == 0 ||
                  [llength $output_valid_selected_generation_starts] == 0} {
                error "scheduler selected generation does not authorize service output"
              }
              if {[llength $output_valid_wide_or_live_head_starts] != 0} {
                error "scheduler payload or live head metadata still drives output authorization"
              }
              if {[llength $latency_counter_pins] == 0 ||
                  [llength $latency_counter_event_starts] == 0} {
                error "scheduler latency banks lack a registered route-local event boundary"
              }
              if {[llength $latency_counter_live_control_starts] != 0} {
                error "scheduler live output control still drives latency counter enables"
              }
              if {[llength $brams] < 32 || [llength $brams] > 80} {
                error "scheduler block RAM count is outside the physical envelope"
              }
              if {[llength $flops] > 10000} {
                error "scheduler synthesized to too many flip-flops"
              }
              if {[llength $luts] > 20000} {
                error "scheduler synthesized to too many LUTs"
              }
              report_utilization -file $::env(out)/utilization.rpt
              write_checkpoint -force $::env(out)/scheduler_synthesized.dcp
              EOF
              vivado -mode batch -source synth.tcl 2>&1 | tee "$out/vivado.log"
              grep -F 'QSHELL_SCHEDULER_SYNTHESIS' "$out/vivado.log" > "$out/summary.txt"
            '';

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
              verilator --binary --timing --top-module tb -Wno-fatal \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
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
                  ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                  ./hw/tests/qshell_pauli_frame_commit_tb.sv
                ];
              };
            }
            ''
              verilator --binary --timing --top-module tb -Wno-fatal \
                -I"$src/hw/src/abi/hdl" \
                "$src/hw/src/control/hdl/qshell_frame_config.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
                "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
                "$src/hw/tests/qshell_pauli_frame_commit_tb.sv"
              ./obj_dir/Vtb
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

        slotRoutingSystemVerilogCheck =
          pkgs.runCommand "qshell-slot-routing-systemverilog-check"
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
                  ./hw/src/control/hdl/qshell_control_target.sv
                  ./hw/src/shell/hdl/qshell_correction_ownership.sv
                  ./hw/src/shell/hdl/qshell_event_counter_bank.sv
                  ./hw/src/shell/hdl/qshell_latency_statistics.sv
                  ./hw/src/shell/hdl/qshell_route_dispatcher.sv
                  ./hw/src/shell/hdl/qshell_record_scheduler.sv
                  ./hw/src/shell/hdl/qshell_correction_router.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_store.sv
                  ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                  ./hw/src/shell/hdl/qshell_dynamic_service.sv
                  ./hw/tests/qshell_slot_test_pkg.sv
                  ./hw/tests/qshell_slot_routing_tb.sv
                ];
              };
            }
            ''
              verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
                -I${coyoteRoot}/hw/hdl/pkg \
                -I"$src/hw/src/abi/hdl" \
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
                "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
                "$src/hw/src/shell/hdl/qshell_dynamic_service.sv" \
                "$src/hw/tests/qshell_slot_routing_tb.sv"
              ./obj_dir/Vtb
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
                  ./hw/src/shell/hdl/qshell_pauli_frame_commit.sv
                  ./hw/src/shell/hdl/qshell_dynamic_service.sv
                  ./hw/tests/qshell_control_test_pkg.sv
                  ./hw/tests/qshell_control_target_tb.sv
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
                "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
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

        twoStagePackageApiCheck =
          assert qshellShells.u280.coyoteTwoStage.kind == "shell";
          assert lib.all
            (
              board:
              let
                canonical = qshellShells.${board};
                nonStrict = qshellNonStrictShells.${board};
              in
              nonStrict.qshellPhysicalProfile == qshellNonStrictPhysicalProfile
              && nonStrict.coyoteTwoStage.kind == canonical.coyoteTwoStage.kind
              && nonStrict.coyoteTwoStage.board == canonical.coyoteTwoStage.board
              && nonStrict.coyoteTwoStage.fpgaArchitecture == canonical.coyoteTwoStage.fpgaArchitecture
              && nonStrict.coyoteTwoStage.fpgaPart == canonical.coyoteTwoStage.fpgaPart
              && nonStrict.coyoteTwoStage.hardwareSource == canonical.coyoteTwoStage.hardwareSource
              && nonStrict.coyoteTwoStage.coyoteSource == canonical.coyoteTwoStage.coyoteSource
              && nonStrict.coyoteTwoStage.staticPath == canonical.coyoteTwoStage.staticPath
              && nonStrict.coyoteTwoStage.enPr == canonical.coyoteTwoStage.enPr
              && nonStrict.coyoteTwoStage.enShellPblock == canonical.coyoteTwoStage.enShellPblock
              && nonStrict.coyoteTwoStage.shellCmakeFlags == canonical.coyoteTwoStage.shellCmakeFlags
              &&
                nonStrict.coyoteTwoStage.shellSynthesisCmakeFlags
                == canonical.coyoteTwoStage.shellSynthesisCmakeFlags
              && nonStrict.coyoteTwoStage.physical.context == canonical.coyoteTwoStage.physical.context
              && nonStrict.coyoteTwoStage.physical.strictSignoff.required
              && !(nonStrict.coyoteTwoStage.physical ? placementPortfolio)
              &&
                nonStrict.coyoteTwoStage.stages.residentShellSynthesis.drvPath
                == canonical.coyoteTwoStage.stages.residentShellSynthesis.drvPath
              && nonStrict.coyoteTwoStage.physical.units.config_0.route != null
              && nonStrict.coyoteTwoStage.physical.units.config_0.validate != null
              && nonStrict.coyoteTwoStage.physical.units.config_0.gate != null
              && nonStrict.coyoteTwoStage.physical.units.config_0.finalize != null
              && (
                board != "u280"
                || (
                  nonStrict.coyoteTwoStage.physical.units.shell.route != null
                  && nonStrict.coyoteTwoStage.physical.units.shell.validate != null
                  && nonStrict.coyoteTwoStage.physical.units.shell.gate != null
                )
              )
              && nonStrict.drvPath != canonical.drvPath
            )
            [
              "u280"
              "v80"
            ];
          assert
            qshellNonStrictPhysicalProfile == {
              id = "non-strict-4ns";
              enforceTiming = false;
              targetUserClockFrequencyMHz = 250;
              targetUserClockPeriodNs = 4.0;
            };
          assert qshellShells.u280.coyoteTwoStage.board == "u280";
          assert !qshellShells.u280.coyoteTwoStage.timingOracle.canonicalBuildDependency;
          assert !qshellShells.u280.coyoteTwoStage.timingOracle.policy.enforce;
          assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.canonicalBuildDependency;
          assert qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enable;
          assert !qshellShells.u280.coyoteTwoStage.synthesisAnalysis.policy.enforce;
          assert qshellShells.u280.coyoteTwoStage.stages ? synthesisAnalysis;
          assert qshellShells.u280.coyoteTwoStage.stages ? synthesisGate;
          assert qshellShells.u280.coyoteTwoStage.stages ? timingOracle;
          assert qshellShells.u280.coyoteTwoStage.stages ? timingGate;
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
          assert qshellShells.v80.coyoteTwoStage.stages ? synthesisAnalysis;
          assert qshellShells.v80.coyoteTwoStage.stages ? synthesisGate;
          assert qshellShells.v80.coyoteTwoStage.stages ? timingOracle;
          assert qshellShells.v80.coyoteTwoStage.stages ? timingGate;
          assert qshellLoopbackApps.u280.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.u280.coyoteTwoStage.shellPackage == qshellShells.u280;
          assert qshellLoopbackApps.v80.coyoteTwoStage.kind == "app";
          assert qshellLoopbackApps.v80.coyoteTwoStage.shellPackage == qshellShells.v80;
          assert
            qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.api
            == "coyote-nix.placement-portfolio/v1";
          assert qshellLoopbackApps.v80.coyoteTwoStage.physical.placementPortfolio.routeCandidates == [ ];
          assert
            builtins.attrNames qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates == [
              "balanced"
              "net-delay"
              "spread"
            ];
          assert qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.balanced.route == null;
          assert qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates.spread.route == null;
          assert qshellLoopbackApps.v80.coyoteTwoStage.stages.placementCandidates."net-delay".route == null;
          assert qshellLoopbackApps.v80.coyoteTwoStage.stages.placementRecommendation != null;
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
            qshell-u280-shell-nonstrict: 4 ns timing evidence; mandatory route, DRC, and static gates
            qshell-v80-shell-nonstrict: 4 ns timing evidence; mandatory route, DRC, and static gates
            mkQshellSimulationPackage(resident service, downstream application)
            EOF
          '';

        moduleTimingTclContractCheck =
          pkgs.runCommand "qshell-module-timing-tcl-contract"
            {
              nativeBuildInputs = [
                pkgs.gnugrep
                pkgs.tcl
              ];
              script = ./hw/timing/analyze_module.tcl;
              helpers = ./hw/timing/synthesis_analysis_helpers.tcl;
              helperTest = ./hw/timing/tests/synthesis_analysis_helpers_test.tcl;
            }
            ''
              tclsh <<'EOF'
              set fd [open $::env(script) r]
              set contents [read $fd]
              close $fd
              if {![info complete $contents]} {
                  puts stderr "module timing Tcl is not syntactically complete"
                  exit 1
              }
              set project_index [string first {create_project -in_memory -part $part} $contents]
              set include_index [string first {set_property include_dirs [list "$source_root/src/abi/hdl"] [current_fileset]} $contents]
              set read_index [string first {read_verilog -sv $source_paths} $contents]
              if {$project_index < 0 || $include_index <= $project_index || $read_index <= $include_index} {
                  puts stderr "module timing source loader must configure the current fileset before reading sources"
                  exit 1
              }
              if {[regexp {read_verilog[^\n]*-include_dirs} $contents]} {
                  puts stderr "module timing source loader uses unsupported read_verilog -include_dirs"
                  exit 1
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
              grep -F 'synth_design -mode out_of_context' "$script" >/dev/null
              grep -F 'report_timing_summary -return_string' "$script" >/dev/null
              grep -F 'report_utilization -hierarchical' "$script" >/dev/null
              grep -F 'report_high_fanout_nets' "$script" >/dev/null
              grep -F 'assessmentScope' "$script" >/dev/null
              grep -F 'module-out-of-context' "$script" >/dev/null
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
                "$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
              touch "$out"
            '';

        moduleTimingPackageApiCheck =
          assert qshellModuleTimingPackages.correction-router.policy == qshellModuleSynthesisPolicy;
          assert qshellModuleTimingPackages.latency-statistics.top == "qshell_latency_statistics_timing_top";
          assert qshellModuleTimingPackages.route-dispatcher.top == "qshell_route_dispatcher_timing_top";
          assert qshellModuleTimingPackages.record-scheduler.top == "qshell_record_scheduler";
          assert qshellRecordSchedulerTimingPackages.v80.board == "v80";
          assert qshellRecordSchedulerTimingPackages.v80.fpgaArchitecture == "versal";
          assert qshellRecordSchedulerTimingPackages.v80.fpgaPart == "xcv80-lsva4737-2MHP-e-S";
          assert qshellRecordSchedulerTimingPackages.v80.xilinxVersion == "2025.1";
          assert qshellRecordSchedulerTimingPackages.u280.board == "u280";
          assert qshellRecordSchedulerTimingPackages.u280.fpgaArchitecture == "ultrascale_plus";
          assert qshellRecordSchedulerTimingPackages.u280.fpgaPart == "xcu280-fsvh2892-2L-e";
          assert qshellRecordSchedulerTimingPackages.u280.xilinxVersion == "2023.2";
          assert qshellRecordSchedulerTimingPackages.v80.targetClockPeriodNs == 3.003;
          assert qshellRecordSchedulerTimingPackages.u280.targetClockPeriodNs == 3.003;
          assert
            qshellRecordSchedulerTimingPackages.v80.source == qshellRecordSchedulerTimingPackages.u280.source;
          assert
            qshellRecordSchedulerTimingPackages.v80.raw.drvPath
            != qshellRecordSchedulerTimingPackages.u280.raw.drvPath;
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
          }
          // lib.optionalAttrs isX86_64 {
            qshell-u280-shell-resident-synth = qshellShells.u280.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-u280-shell-nonstrict-resident-synth =
              qshellNonStrictShells.u280.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-u280-shell-nonstrict = qshellNonStrictShells.u280;
            qshell-u280-shell-link-nonstrict = qshellNonStrictShells.u280.coyoteTwoStage.physical.units.shell.link;
            qshell-u280-shell-synthesis-analysis = qshellShells.u280.coyoteTwoStage.stages.synthesisAnalysis;
            qshell-u280-shell-synthesis-check = qshellShells.u280.coyoteTwoStage.stages.synthesisGate;
            qshell-u280-shell-synth = qshellShells.u280.coyoteTwoStage.stages.synth;
            qshell-u280-shell-timing-oracle = qshellShells.u280.coyoteTwoStage.stages.timingOracle;
            qshell-u280-shell-timing-check = qshellShells.u280.coyoteTwoStage.stages.timingGate;
            qshell-u280-shell-dynamic = qshellShells.u280.coyoteTwoStage.stages.dynamic;
            qshell-u280-shell = qshellShells.u280;
            qshell-v80-shell-resident-synth = qshellShells.v80.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-v80-shell-nonstrict-resident-synth =
              qshellNonStrictShells.v80.coyoteTwoStage.stages.residentShellSynthesis;
            qshell-v80-shell-nonstrict = qshellNonStrictShells.v80;
            qshell-v80-shell-synthesis-analysis = qshellShells.v80.coyoteTwoStage.stages.synthesisAnalysis;
            qshell-v80-shell-synthesis-check = qshellShells.v80.coyoteTwoStage.stages.synthesisGate;
            qshell-v80-correction-router-synthesis-analysis =
              qshellModuleTimingPackages.correction-router.analysis;
            qshell-v80-correction-router-synthesis-check = qshellModuleTimingPackages.correction-router.gate;
            qshell-v80-latency-statistics-synthesis-analysis =
              qshellModuleTimingPackages.latency-statistics.analysis;
            qshell-v80-latency-statistics-synthesis-check = qshellModuleTimingPackages.latency-statistics.gate;
            qshell-v80-route-dispatcher-synthesis-analysis =
              qshellModuleTimingPackages.route-dispatcher.analysis;
            qshell-v80-route-dispatcher-synthesis-check = qshellModuleTimingPackages.route-dispatcher.gate;
            qshell-u280-record-scheduler-synthesis-analysis = qshellRecordSchedulerTimingPackages.u280.analysis;
            qshell-u280-record-scheduler-synthesis-check = qshellRecordSchedulerTimingPackages.u280.gate;
            qshell-v80-record-scheduler-synthesis-analysis = qshellRecordSchedulerTimingPackages.v80.analysis;
            qshell-v80-record-scheduler-synthesis-check = qshellRecordSchedulerTimingPackages.v80.gate;
            qshell-v80-shell-synth = qshellShells.v80.coyoteTwoStage.stages.synth;
            qshell-v80-shell-timing-oracle = qshellShells.v80.coyoteTwoStage.stages.timingOracle;
            qshell-v80-shell-timing-check = qshellShells.v80.coyoteTwoStage.stages.timingGate;
            qshell-v80-shell-dynamic = qshellShells.v80.coyoteTwoStage.stages.dynamic;
            qshell-v80-shell = qshellShells.v80;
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
          }
          // lib.optionalAttrs isX86_64 {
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
            abi-generated = abiGeneratedCheck;
            abi-systemverilog = abiSystemVerilogCheck;
            qshell-loopback-service = loopbackServiceSystemVerilogCheck;
            decoder-contracts = decoderContractCheck;
            contract-formatting = contractFormattingCheck;
            formatting = treefmtEval.config.build.check inputs.self;
            coyote-resident-control-render = coyoteSourceChecks.renderContract;
            coyote-resident-control-splitter = coyoteSourceChecks.splitterSimulation;
            coyote-resident-control-host-api = coyoteSourceChecks.hostApiCompile;
            qshell-control-systemverilog = controlSystemVerilogCheck;
            qshell-correction-validator = correctionSystemVerilogCheck;
            qshell-route-dispatcher = routeDispatcherSystemVerilogCheck;
            qshell-record-scheduler = recordSchedulerSystemVerilogCheck;
            qshell-module-timing-tcl = moduleTimingTclContractCheck;
            qshell-module-timing-wrappers = moduleTimingWrapperCheck;
            qshell-pauli-frame-store = pauliFrameStoreSystemVerilogCheck;
            qshell-pauli-frame-commit = pauliFrameCommitSystemVerilogCheck;
            qshell-service-lifecycle = serviceLifecycleSystemVerilogCheck;
            qshell-slot-routing = slotRoutingSystemVerilogCheck;
            architecture-diagram = architectureDiagram;
          }
          // lib.optionalAttrs isX86_64 {
            qshell-record-scheduler-synthesis = recordSchedulerSynthesisCheck;
            qshell-module-timing-package-api = moduleTimingPackageApiCheck;
            qshell-resident-service-control-simulation = residentServiceControlSimulationCheck;
            two-stage-package-api = twoStagePackageApiCheck;
          };

          lib = {
            inherit
              generateDiagram
              mkQshellAppPackage
              mkQshellSimulationPackage
              qshellAbiSource
              qshellContractSource
              qshellLoopbackAppHwSource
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
            shellPackages = qshellShells;
            nonStrictShellPackages = qshellNonStrictShells;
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
