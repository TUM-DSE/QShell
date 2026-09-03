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
      url = "github:taugoust/Coyote/develop";
      flake = false;
    };
    coyote-nix = {
      url = "github:TUM-DSE/coyote-nix/master";
      inputs.coyote.follows = "coyote";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    xdb = {
      url = "github:taugoust/xdb/resident-service-simulation-control";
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
        paperResultBundle = import ./nix/paper-result-bundle.nix {
          inherit pkgs;
          sourceRoot = ./.;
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

        pymatchingVersion = "2.3.1";
        pymatchingSourceSha256 = "dac1afab0a190a003a3689a18c3afc5c99a5beaa6a099d79e3d4c8b24c1fa7c5";
        pymatchingStimRevision = "1320ad7eac7de34d2e9c70daa44fbc6d84174450";
        pymatchingStimSource = pkgs.fetchFromGitHub {
          owner = "quantumlib";
          repo = "Stim";
          rev = pymatchingStimRevision;
          hash = "sha256-9scEDOdrd41kDjv80RVqagdVUz9bYylD2XcGE1bmN0E=";
        };
        pymatching = pkgs.python3Packages.buildPythonPackage rec {
          pname = "pymatching";
          version = pymatchingVersion;
          pyproject = true;

          src = pkgs.fetchurl {
            url = "https://files.pythonhosted.org/packages/c5/92/60f1419500b49afb0925b0536538c352ef71b4bf182c28b0e3861141fc81/pymatching-2.3.1.tar.gz";
            hash = "sha256-2sGvqwoZCgA6NomhjDr8XJmlvqpqCZ1549TIskwfp8U=";
          };

          build-system = with pkgs.python3Packages; [
            setuptools
            cmake
            ninja
          ];
          dependencies = with pkgs.python3Packages; [
            scipy
            numpy
            networkx
            matplotlib
          ];
          dontUseCmakeConfigure = true;

          postPatch = ''
            sed -i \
              -e '/include(FetchContent)/,/FetchContent_MakeAvailable(stim)/c add_subdirectory(${pymatchingStimSource} stim EXCLUDE_FROM_ALL)' \
              -e '/enable_testing()/d' \
              -e '/add_executable(pymatching_tests/,/target_link_libraries(pymatching_tests/d' \
              -e '/include(GoogleTest)/,/gtest_discover_tests/d' \
              CMakeLists.txt
          '';

          pythonImportsCheck = [ "pymatching" ];

          passthru = {
            sourceSha256 = pymatchingSourceSha256;
            embeddedStimRevision = pymatchingStimRevision;
          };

          meta = {
            description = "Minimum-weight perfect matching decoder for quantum error correction";
            homepage = "https://github.com/oscarhiggott/PyMatching";
            license = lib.licenses.asl20;
            platforms = lib.platforms.unix;
          };
        };
        stimPython = pkgs.python3.withPackages (ps: [
          ps.jsonschema
          ps.stim
        ]);
        stimEvaluationPython = pkgs.python3.withPackages (ps: [
          ps.jsonschema
          ps.numpy
          ps.stim
          pymatching
        ]);
        stimVersion = pkgs.python3Packages.stim.version;
        stimTraceSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./contracts/evaluation-trace-manifest.schema.json
            ./contracts/evaluation-trace-manifest-2.schema.json
            ./tests/evaluation_stim_trace_test.py
            ./tests/fixtures/evaluation/stim-memory-config.json
            ./tests/fixtures/evaluation/stim-memory-stream-config.json
            ./tools/evaluation/artifact_stream.py
            ./tools/evaluation/generate_stim_trace.py
          ];
        };
        stimTraceTools = pkgs.stdenvNoCC.mkDerivation {
          pname = "qshell-stim-trace-tools";
          version = "0.1.0";
          src = stimTraceSource;

          nativeBuildInputs = [ pkgs.makeWrapper ];
          nativeCheckInputs = [ stimPython ];
          dontBuild = true;
          doCheck = true;

          checkPhase = ''
            runHook preCheck
            python3 -m py_compile \
              tools/evaluation/artifact_stream.py \
              tools/evaluation/generate_stim_trace.py
            runHook postCheck
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec/qshell" "$out/share/qshell"
            install -m644 tools/evaluation/artifact_stream.py \
              "$out/libexec/qshell/artifact_stream.py"
            install -m644 tools/evaluation/generate_stim_trace.py \
              "$out/libexec/qshell/generate_stim_trace.py"
            install -m644 contracts/evaluation-trace-manifest.schema.json \
              "$out/share/qshell/evaluation-trace-manifest.schema.json"
            install -m644 contracts/evaluation-trace-manifest-2.schema.json \
              "$out/share/qshell/evaluation-trace-manifest-2.schema.json"
            makeWrapper ${stimPython}/bin/python3 "$out/bin/qshell-stim-trace" \
              --add-flags "$out/libexec/qshell/generate_stim_trace.py"
            runHook postInstall
          '';

          meta = {
            description = "Pinned Stim trace generator and validator for QShell evaluation";
            mainProgram = "qshell-stim-trace";
            platforms = lib.platforms.unix;
          };
        };

        stimContractSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./contracts/evaluation-correction-timings.schema.json
            ./contracts/evaluation-correction-timings-2.schema.json
            ./contracts/evaluation-decoder-mapping.schema.json
            ./contracts/evaluation-decoder-outcomes.schema.json
            ./contracts/evaluation-decoder-outcomes-2.schema.json
            ./contracts/evaluation-logical-metrics.schema.json
            ./contracts/evaluation-reference-predictions.schema.json
            ./contracts/evaluation-reference-predictions-2.schema.json
            ./contracts/evaluation-trace-manifest.schema.json
            ./contracts/evaluation-trace-manifest-2.schema.json
            ./tests/evaluation_stim_contract_test.py
            ./tests/evaluation_stim_stream_test.py
            ./tests/fixtures/evaluation/stim-memory-stream-config.json
            ./tools/evaluation/artifact_stream.py
            ./tools/evaluation/evaluate_stim_contract.py
            ./tools/evaluation/generate_stim_trace.py
            ./tools/evaluation/publication_statistics.py
          ];
        };
        stimContractTools = pkgs.stdenvNoCC.mkDerivation {
          pname = "qshell-stim-evaluation-tools";
          version = "0.1.0";
          src = stimContractSource;

          nativeBuildInputs = [ pkgs.makeWrapper ];
          nativeCheckInputs = [ stimEvaluationPython ];
          dontBuild = true;
          doCheck = true;

          checkPhase = ''
            runHook preCheck
            export MPLCONFIGDIR="$TMPDIR/matplotlib"
            mkdir -p "$MPLCONFIGDIR"
            python3 -m py_compile \
              tools/evaluation/artifact_stream.py \
              tools/evaluation/evaluate_stim_contract.py \
              tools/evaluation/generate_stim_trace.py \
              tools/evaluation/publication_statistics.py \
              tests/evaluation_stim_contract_test.py \
              tests/evaluation_stim_stream_test.py
            python3 - <<'PY'
            import pymatching

            assert pymatching.__version__ == "${pymatchingVersion}"
            PY
            runHook postCheck
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec/qshell" "$out/share/qshell/schemas"
            install -m644 tools/evaluation/artifact_stream.py \
              "$out/libexec/qshell/artifact_stream.py"
            install -m644 tools/evaluation/evaluate_stim_contract.py \
              "$out/libexec/qshell/evaluate_stim_contract.py"
            install -m644 tools/evaluation/generate_stim_trace.py \
              "$out/libexec/qshell/generate_stim_trace.py"
            install -m644 tools/evaluation/publication_statistics.py \
              "$out/libexec/qshell/publication_statistics.py"
            install -m644 contracts/evaluation-*.schema.json \
              "$out/share/qshell/schemas/"
            makeWrapper ${stimEvaluationPython}/bin/python3 \
              "$out/bin/qshell-stim-evaluation" \
              --add-flags "$out/libexec/qshell/evaluate_stim_contract.py"
            runHook postInstall
          '';

          meta = {
            description = "Reference decoding and logical-failure tools for QShell Stim traces";
            mainProgram = "qshell-stim-evaluation";
            platforms = lib.platforms.unix;
          };
        };

        evaluationShardRunnerSource = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./contracts/evaluation-provider-manifest-2.schema.json
            ./contracts/evaluation-run-manifest-2.schema.json
            ./contracts/evaluation-run-manifest.schema.json
            ./contracts/evaluation-run-plan.schema.json
            ./contracts/evaluation-shard-manifest-2.schema.json
            ./contracts/evaluation-shard-manifest.schema.json
            ./contracts/evaluation-shard-request-2.schema.json
            ./contracts/evaluation-shard-request.schema.json
            ./contracts/evaluation-shard-schedules.json
            ./contracts/evaluation-shard-schedules.schema.json
            ./tests/evaluation_shard_runner_test.py
            ./tests/fixtures/evaluation/shard-provider.py
            ./tools/evaluation/run_shards.py
          ];
        };
        evaluationShardRunner = pkgs.stdenvNoCC.mkDerivation {
          pname = "qshell-evaluation-shard-runner";
          version = "0.2.0";
          src = evaluationShardRunnerSource;

          nativeBuildInputs = [ pkgs.makeWrapper ];
          nativeCheckInputs = [ pkgs.python3 ];
          dontBuild = true;
          doCheck = true;

          checkPhase = ''
            runHook preCheck
            python3 -m py_compile \
              tools/evaluation/run_shards.py \
              tests/evaluation_shard_runner_test.py \
              tests/fixtures/evaluation/shard-provider.py
            runHook postCheck
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec/qshell" \
              "$out/share/qshell/evaluation"
            install -m755 tools/evaluation/run_shards.py \
              "$out/libexec/qshell/run_shards.py"
            install -m644 contracts/evaluation-*.schema.json \
              contracts/evaluation-shard-schedules.json \
              "$out/share/qshell/evaluation/"
            makeWrapper ${pkgs.python3}/bin/python3 \
              "$out/bin/qshell-evaluation-shard-runner" \
              --add-flags "$out/libexec/qshell/run_shards.py" \
              --set QSHELL_EVALUATION_SCHEDULE \
                "$out/share/qshell/evaluation/evaluation-shard-schedules.json"
            runHook postInstall
          '';

          meta = {
            description = "Resumable runner for frozen QShell evaluation shards";
            mainProgram = "qshell-evaluation-shard-runner";
            platforms = lib.platforms.unix;
          };
        };
        evaluationShardCheckPython = pkgs.python3.withPackages (ps: [
          ps.jsonschema
        ]);
        evaluationShardPlans =
          pkgs.runCommand "qshell-frozen-evaluation-shard-plans"
            {
              nativeBuildInputs = [
                evaluationShardCheckPython
                evaluationShardRunner
                pkgs.coreutils
              ];
              src = evaluationShardRunnerSource;
            }
            ''
              set -euo pipefail
              python3 "$src/tests/evaluation_shard_runner_test.py" \
                --runner ${evaluationShardRunner}/bin/qshell-evaluation-shard-runner \
                --source "$src" \
                --mode plans \
                --output "$out"
              (cd "$out" && sha256sum --check SHA256SUMS >/dev/null)
            '';
        evaluationShardRunnerSmokeCheck =
          pkgs.runCommand "qshell-evaluation-shard-runner-smoke-check"
            {
              nativeBuildInputs = [
                evaluationShardCheckPython
                evaluationShardRunner
              ];
              src = evaluationShardRunnerSource;
            }
            ''
              set -euo pipefail
              python3 "$src/tests/evaluation_shard_runner_test.py" \
                --runner ${evaluationShardRunner}/bin/qshell-evaluation-shard-runner \
                --source "$src" \
                --mode smoke
              touch "$out"
            '';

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

        stimD9Config =
          pkgs.runCommand "qshell-stim-memory-d9-small-config.json" { nativeBuildInputs = [ pkgs.jq ]; }
            ''
              jq '
                .experiment.distance = 9 |
                .experiment.rounds = 9 |
                .evaluation.name = "stim-rotated-memory-z-d9-small" |
                .evaluation.service.service_name = "stim-opaque-d9" |
                .evaluation.service.problem_size = 9
              ' ${./tests/fixtures/evaluation/stim-memory-config.json} > "$out"
            '';
        stimD9StreamConfig =
          pkgs.runCommand "qshell-stim-memory-d9-stream-small-config.json"
            { nativeBuildInputs = [ pkgs.jq ]; }
            ''
              jq '
                .experiment.distance = 9 |
                .experiment.rounds = 9 |
                .evaluation.name = "stim-rotated-memory-z-d9-stream-small" |
                .evaluation.service.service_name = "stim-opaque-d9" |
                .evaluation.service.problem_size = 9
              ' ${./tests/fixtures/evaluation/stim-memory-stream-config.json} > "$out"
            '';
        mkStimEvaluationTrace =
          {
            distance,
            config,
          }:
          pkgs.runCommand
            (
              if distance == 3 then
                "qshell-stim-evaluation-trace-small"
              else
                "qshell-stim-evaluation-trace-d${toString distance}-small"
            )
            {
              nativeBuildInputs = [
                pkgs.jq
                qshellEvaluation
                stimTraceTools
              ];
            }
            ''
              set -euo pipefail
              qshell-stim-trace generate \
                --config ${config} \
                --output "$out"
              mkdir -p "$out/schema"
              cp ${./contracts/evaluation-trace-manifest.schema.json} \
                "$out/schema/evaluation-trace-manifest.schema.json"
              qshell-stim-trace validate \
                --manifest "$out/manifest.json" \
                --schema "$out/schema/evaluation-trace-manifest.schema.json" \
                --expected-stim-version ${lib.escapeShellArg stimVersion}
              qshell-evaluate "$out/scenario.json" "$out/evaluator-result.json"

              jq -e \
                --arg stim_version ${lib.escapeShellArg stimVersion} \
                --argjson distance ${toString distance} '
                .schema == "qshell-stim-trace-manifest" and
                .format == 1 and
                .generator.stim_version == $stim_version and
                .experiment.circuit_family == "surface_code:rotated_memory_z" and
                .experiment.distance == $distance and
                .experiment.rounds == .experiment.distance and
                ([.experiment.noise[]] | all(. == 0.001)) and
                .workload_contract.deadline_ns == 1000 and
                .workload_contract.deadline_boundary ==
                  "completion-at-or-after-deadline-is-late" and
                .workload_contract.patch_context_mapping ==
                  "one-memory-patch-per-context-and-logical-qubit" and
                .sampling.total_shots == 8 and
                (.events | length) == .sampling.total_shots and
                ([.events[] | .deadline_ns - .arrival_ns] | all(. == 1000)) and
                ([.artifacts[].sha256] | all(test("^[0-9a-f]{64}$")))
              ' "$out/manifest.json" >/dev/null
              jq -s -e '
                .[0].trace_id == .[1].trace_id and
                (.[0].patches | length) == .[1].requests.total and
                .[1].rounds.offered == .[0].sampling.total_shots and
                .[1].rounds.offered ==
                  (.[1].rounds.completed + .[1].rounds.rejected) and
                .[1].rounds.deadline_misses == 0 and
                ([.[0].events[] |
                  [.event_id, .sample_id, .patch_id, .context_id, .round_id,
                   .arrival_ns, .deadline_ns]]) ==
                ([.[1].events[] |
                  [.event_id, .sample_id, .patch_id, .context_id, .round_id,
                   .arrival_ns, .deadline_ns]]) and
                ([.[1].events[].status] | all(. == "completed"))
              ' "$out/manifest.json" "$out/evaluator-result.json" >/dev/null
              (
                cd "$out"
                sha256sum manifest.json scenario.json evaluator-result.json \
                  schema/evaluation-trace-manifest.schema.json artifacts/* \
                  > SHA256SUMS
                sha256sum --check SHA256SUMS >/dev/null
              )
            '';
        stimEvaluationTraces = {
          d3 = mkStimEvaluationTrace {
            distance = 3;
            config = ./tests/fixtures/evaluation/stim-memory-config.json;
          };
          d9 = mkStimEvaluationTrace {
            distance = 9;
            config = stimD9Config;
          };
        };
        stimEvaluationTrace = stimEvaluationTraces.d3;

        stimEvaluationTraceCheck =
          pkgs.runCommand "qshell-stim-evaluation-trace-check"
            {
              nativeBuildInputs = [
                pkgs.jq
                stimPython
                stimTraceTools
              ];
              src = stimTraceSource;
            }
            ''
              set -euo pipefail
              python3 "$src/tests/evaluation_stim_trace_test.py"
              qshell-stim-trace validate \
                --manifest ${stimEvaluationTrace}/manifest.json \
                --schema ${stimEvaluationTrace}/schema/evaluation-trace-manifest.schema.json \
                --expected-stim-version ${lib.escapeShellArg stimVersion}
              jq -e '
                .trace_id != null and
                (.events | length) == .rounds.offered and
                ([.events[] | select(.status == "pending")] | length) == 0
              ' ${stimEvaluationTrace}/evaluator-result.json >/dev/null
              touch "$out"
            '';

        mkStimReferenceBundle =
          {
            distance,
            trace,
          }:
          pkgs.runCommand "qshell-stim-reference-evaluation-d${toString distance}-small"
            {
              nativeBuildInputs = [
                pkgs.jq
                stimContractTools
              ];
            }
            ''
              set -euo pipefail
              export MPLCONFIGDIR="$TMPDIR/matplotlib"
              mkdir -p "$MPLCONFIGDIR"
              mkdir -p "$out/trace" "$out/reference" "$out/schema"
              cp -R ${trace}/. "$out/trace/"
              install -m644 \
                ${./contracts/evaluation-correction-timings.schema.json} \
                "$out/schema/evaluation-correction-timings.schema.json"
              install -m644 \
                ${./contracts/evaluation-decoder-mapping.schema.json} \
                "$out/schema/evaluation-decoder-mapping.schema.json"
              install -m644 \
                ${./contracts/evaluation-decoder-outcomes.schema.json} \
                "$out/schema/evaluation-decoder-outcomes.schema.json"
              install -m644 \
                ${./contracts/evaluation-logical-metrics.schema.json} \
                "$out/schema/evaluation-logical-metrics.schema.json"
              install -m644 \
                ${./contracts/evaluation-reference-predictions.schema.json} \
                "$out/schema/evaluation-reference-predictions.schema.json"
              install -m644 \
                ${./contracts/evaluation-trace-manifest.schema.json} \
                "$out/schema/evaluation-trace-manifest.schema.json"
              qshell-stim-evaluation reference \
                --trace-manifest "$out/trace/manifest.json" \
                --trace-schema "$out/schema/evaluation-trace-manifest.schema.json" \
                --reference-schema "$out/schema/evaluation-reference-predictions.schema.json" \
                --output "$out/reference"
              qshell-stim-evaluation validate-reference \
                --trace-manifest "$out/trace/manifest.json" \
                --trace-schema "$out/schema/evaluation-trace-manifest.schema.json" \
                --reference-manifest "$out/reference/manifest.json" \
                --reference-schema "$out/schema/evaluation-reference-predictions.schema.json"
              jq -e \
                --argjson distance ${toString distance} \
                --arg pymatching_version ${lib.escapeShellArg pymatchingVersion} \
                --arg source_sha256 ${lib.escapeShellArg pymatchingSourceSha256} \
                --arg stim_revision ${lib.escapeShellArg pymatchingStimRevision} '
                .format == 1 and
                .decoder.name == "pymatching" and
                .decoder.version == $pymatching_version and
                .decoder.source_sha256 == $source_sha256 and
                .decoder.embedded_stim_revision == $stim_revision and
                .dimensions.detectors > 0 and
                .dimensions.observables > 0 and
                (.predictions | length) == .sampling.total_shots
              ' "$out/reference/manifest.json" >/dev/null
              jq -e --argjson distance ${toString distance} \
                '.experiment.distance == $distance' \
                "$out/trace/manifest.json" >/dev/null
              (
                cd "$out"
                find reference schema trace -type f -print0 \
                  | sort -z \
                  | xargs -0 sha256sum > SHA256SUMS
                sha256sum --check SHA256SUMS >/dev/null
              )
            '';
        stimReferenceBundles = {
          d3 = mkStimReferenceBundle {
            distance = 3;
            trace = stimEvaluationTraces.d3;
          };
          d9 = mkStimReferenceBundle {
            distance = 9;
            trace = stimEvaluationTraces.d9;
          };
        };

        mkStimReferenceContractCheck =
          {
            distance,
            bundle,
          }:
          pkgs.runCommand "qshell-stim-reference-ler-d${toString distance}-check"
            {
              nativeBuildInputs = [ stimEvaluationPython ];
              src = stimContractSource;
            }
            ''
              set -euo pipefail
              export MPLCONFIGDIR="$TMPDIR/matplotlib"
              mkdir -p "$MPLCONFIGDIR"
              export PYTHONPATH="$src/tools/evaluation"
              python3 "$src/tests/evaluation_stim_contract_test.py" \
                --distance ${toString distance} \
                --bundle ${bundle}
              touch "$out"
            '';
        stimReferenceContractChecks = {
          d3 = mkStimReferenceContractCheck {
            distance = 3;
            bundle = stimReferenceBundles.d3;
          };
          d9 = mkStimReferenceContractCheck {
            distance = 9;
            bundle = stimReferenceBundles.d9;
          };
        };

        mkStimEvaluationTraceFormat2 =
          {
            distance,
            config,
          }:
          pkgs.runCommand "qshell-stim-evaluation-trace-format-2-d${toString distance}-small"
            {
              nativeBuildInputs = [
                pkgs.jq
                stimTraceTools
              ];
            }
            ''
              set -euo pipefail
              qshell-stim-trace generate --config ${config} --output "$out"
              mkdir -p "$out/schema"
              install -m644 \
                ${./contracts/evaluation-trace-manifest-2.schema.json} \
                "$out/schema/evaluation-trace-manifest-2.schema.json"
              qshell-stim-trace validate \
                --manifest "$out/manifest.json" \
                --schema "$out/schema/evaluation-trace-manifest-2.schema.json" \
                --expected-stim-version ${lib.escapeShellArg stimVersion}
              jq -e --argjson distance ${toString distance} '
                .format == 2 and
                .experiment.distance == $distance and
                .generator.batch_shots == 4096 and
                .sampling.total_shots == 8 and
                (has("events") | not) and
                ([.artifacts[] | select(has("rows")) |
                  .bytes == (.rows * .row_bytes) and
                  .chunk_rows == 4096 and
                  (.chunks | length) > 0 and
                  ([.chunks[].sha256] | all(test("^[0-9a-f]{64}$")))] |
                 all) and
                ([.artifacts[].sha256] | all(test("^[0-9a-f]{64}$")))
              ' "$out/manifest.json" >/dev/null
              (
                cd "$out"
                find artifacts schema -type f -print0 \
                  | sort -z \
                  | xargs -0 sha256sum > SHA256SUMS
                sha256sum manifest.json >> SHA256SUMS
                sha256sum --check SHA256SUMS >/dev/null
              )
            '';
        stimEvaluationTraceFormat2s = {
          d3 = mkStimEvaluationTraceFormat2 {
            distance = 3;
            config = ./tests/fixtures/evaluation/stim-memory-stream-config.json;
          };
          d9 = mkStimEvaluationTraceFormat2 {
            distance = 9;
            config = stimD9StreamConfig;
          };
        };

        mkStimReferenceBundleFormat2 =
          {
            distance,
            trace,
          }:
          pkgs.runCommand "qshell-stim-reference-format-2-d${toString distance}-small"
            {
              nativeBuildInputs = [
                pkgs.jq
                stimContractTools
              ];
            }
            ''
              set -euo pipefail
              export MPLCONFIGDIR="$TMPDIR/matplotlib"
              mkdir -p "$MPLCONFIGDIR" "$out/trace" "$out/reference" "$out/schema"
              cp -R ${trace}/. "$out/trace/"
              install -m644 \
                ${./contracts/evaluation-trace-manifest-2.schema.json} \
                "$out/schema/evaluation-trace-manifest-2.schema.json"
              install -m644 \
                ${./contracts/evaluation-reference-predictions-2.schema.json} \
                "$out/schema/evaluation-reference-predictions-2.schema.json"
              qshell-stim-evaluation reference \
                --trace-manifest "$out/trace/manifest.json" \
                --trace-schema "$out/schema/evaluation-trace-manifest-2.schema.json" \
                --reference-schema "$out/schema/evaluation-reference-predictions-2.schema.json" \
                --output "$out/reference"
              qshell-stim-evaluation validate-reference \
                --trace-manifest "$out/trace/manifest.json" \
                --trace-schema "$out/schema/evaluation-trace-manifest-2.schema.json" \
                --reference-manifest "$out/reference/manifest.json" \
                --reference-schema "$out/schema/evaluation-reference-predictions-2.schema.json"
              jq -e \
                --argjson distance ${toString distance} \
                --arg pymatching_version ${lib.escapeShellArg pymatchingVersion} '
                .format == 2 and
                .decoder.version == $pymatching_version and
                .decoder.batch_shots == 4096 and
                .sampling.total_shots == 8 and
                (has("predictions") | not) and
                ([.artifacts[] | select(has("rows"))] | length) == 2 and
                ([.artifacts[] | select(has("rows")) |
                  .bytes == (.rows * .row_bytes) and
                  .chunk_rows == 4096 and
                  (.chunks | length) > 0] | all)
              ' "$out/reference/manifest.json" >/dev/null
              jq -e --argjson distance ${toString distance} \
                '.experiment.distance == $distance' \
                "$out/trace/manifest.json" >/dev/null
              (
                cd "$out"
                find reference schema trace -type f -print0 \
                  | sort -z \
                  | xargs -0 sha256sum > SHA256SUMS
                sha256sum --check SHA256SUMS >/dev/null
              )
            '';
        stimReferenceBundlesFormat2 = {
          d3 = mkStimReferenceBundleFormat2 {
            distance = 3;
            trace = stimEvaluationTraceFormat2s.d3;
          };
          d9 = mkStimReferenceBundleFormat2 {
            distance = 9;
            trace = stimEvaluationTraceFormat2s.d9;
          };
        };

        mkStimStreamContractCheck =
          {
            distance,
            config,
            bundle,
          }:
          pkgs.runCommand "qshell-stim-format-2-d${toString distance}-check"
            {
              nativeBuildInputs = [ stimEvaluationPython ];
              src = stimContractSource;
            }
            ''
              set -euo pipefail
              export MPLCONFIGDIR="$TMPDIR/matplotlib"
              mkdir -p "$MPLCONFIGDIR"
              export PYTHONPATH="$src/tools/evaluation"
              python3 "$src/tests/evaluation_stim_stream_test.py" \
                --distance ${toString distance} \
                --bundle ${bundle} \
                --config ${config} \
                --trace-schema "$src/contracts/evaluation-trace-manifest-2.schema.json" \
                --reference-schema "$src/contracts/evaluation-reference-predictions-2.schema.json"
              touch "$out"
            '';
        stimStreamContractChecks = {
          d3 = mkStimStreamContractCheck {
            distance = 3;
            config = ./tests/fixtures/evaluation/stim-memory-stream-config.json;
            bundle = stimReferenceBundlesFormat2.d3;
          };
          d9 = mkStimStreamContractCheck {
            distance = 9;
            config = stimD9StreamConfig;
            bundle = stimReferenceBundlesFormat2.d9;
          };
        };
        stimStreamMemoryCheck =
          pkgs.runCommand "qshell-stim-format-2-100000-shot-memory-check"
            {
              nativeBuildInputs = [ stimEvaluationPython ];
              src = stimContractSource;
            }
            ''
              set -euo pipefail
              export MPLCONFIGDIR="$TMPDIR/matplotlib"
              mkdir -p "$MPLCONFIGDIR"
              export PYTHONPATH="$src/tools/evaluation"
              python3 "$src/tests/evaluation_stim_stream_test.py" \
                --memory-benchmark \
                --config "$src/tests/fixtures/evaluation/stim-memory-stream-config.json" \
                --trace-schema "$src/contracts/evaluation-trace-manifest-2.schema.json" \
                --reference-schema "$src/contracts/evaluation-reference-predictions-2.schema.json"
              touch "$out"
            '';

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
            };
          };

        qshellShells = {
          u280 = mkQshellShellPackage "u280";
          v80 = mkQshellShellPackage "v80";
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
          moduleName: definition:
          let
            inherit (definition) top source manifest;
            policy = definition.policy or qshellModuleSynthesisPolicy;
            rawManifest = pkgs.writeText "qshell-${moduleName}-sources.txt" (
              lib.concatStringsSep "\n" manifest + "\n"
            );
            maximumLogicLevelsArg =
              if policy.maximumLogicLevels == null then "null" else toString policy.maximumLogicLevels;
            raw = pkgs.stdenvNoCC.mkDerivation {
              pname = "qshell-v80-${moduleName}-synthesis-analysis-raw";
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
              COYOTE_NIX_XILINX_VERSION = qshellBoards.v80.xilinxVersion;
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
                    'xcv80-lsva4737-2MHP-e-S' \
                    '3.003' \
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
                board = "v80";
                inherit
                  moduleName
                  top
                  source
                  policy
                  ;
                rawMetadata = "metadata/raw-analysis.json";
              };
              meta = {
                description = "QShell V80 ${moduleName} out-of-context synthesis analysis";
                platforms = [ "x86_64-linux" ];
              };
            };
            packageMetadata = pkgs.writeText "qshell-${moduleName}-synthesis-package.json" (
              builtins.toJSON {
                schemaVersion = 1;
                api = "qshell.module-synthesis-analysis/v1";
                kind = "qshell-module-synthesis-assessment-package";
                predictiveOnly = true;
                board = "v80";
                fpgaArchitecture = "versal";
                fpgaPart = "xcv80-lsva4737-2MHP-e-S";
                targetClockPeriodNs = 3.003;
                inherit moduleName top policy;
                provenance.hardwareSource = toString source;
              }
            );
            analysis =
              pkgs.runCommand "qshell-v80-${moduleName}-synthesis-analysis"
                {
                  nativeBuildInputs = [
                    pkgs.bash
                    pkgs.jq
                  ];
                  passthru.qshellModuleSynthesisAnalysis = {
                    schemaVersion = 1;
                    api = "qshell.module-synthesis-analysis/v1";
                    board = "v80";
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
              pkgs.runCommand "qshell-v80-${moduleName}-synthesis-analysis-gate"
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
              raw
              analysis
              gate
              source
              policy
              top
              ;
            module = moduleName;
          };

        qshellModuleTimingPackages = lib.mapAttrs mkQshellModuleTimingPackage qshellModuleTimingDefinitions;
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
              stimPython
              stimTraceTools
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
            mkdir -p "$out"
            cat > "$out/contract" <<'EOF'
            qshell-u280-shell -> qshell-loopback-u280-app
            qshell-v80-shell -> qshell-loopback-v80-app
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
            qshell-evaluation-shard-runner = evaluationShardRunner;
            qshell-evaluation-shard-plans = evaluationShardPlans;
            pymatching = pymatching;
            qshell-stim-trace-tools = stimTraceTools;
            qshell-stim-evaluation-tools = stimContractTools;
            qshell-stim-evaluation-trace = stimEvaluationTrace;
            qshell-stim-evaluation-trace-d3 = stimEvaluationTraces.d3;
            qshell-stim-evaluation-trace-d9 = stimEvaluationTraces.d9;
            qshell-stim-reference-d3 = stimReferenceBundles.d3;
            qshell-stim-reference-d9 = stimReferenceBundles.d9;
            qshell-stim-evaluation-trace-format-2-d3 = stimEvaluationTraceFormat2s.d3;
            qshell-stim-evaluation-trace-format-2-d9 = stimEvaluationTraceFormat2s.d9;
            qshell-stim-reference-format-2-d3 = stimReferenceBundlesFormat2.d3;
            qshell-stim-reference-format-2-d9 = stimReferenceBundlesFormat2.d9;
            qshell-evaluation-fixture-results = evaluationFixtureResults;
            qshell-paper-evaluation-results = paperEvaluationResults;
            qshell-evaluation-figures = evaluationFigures;
            qshell-paper-result-bundle = paperResultBundle.program;
            qshell-paper-result-bundle-fixture = paperResultBundle.fixture;
            qshell-paper-result-bundle-format-2-fixture = paperResultBundle.format2Fixture;
          };

          apps = diagramOutputs.apps // {
            qshell-evaluate = {
              type = "app";
              program = "${qshellEvaluation}/bin/qshell-evaluate";
              meta.description = "Run the QShell trace-driven evaluator";
            };

            qshell-evaluation-shard-runner = {
              type = "app";
              program = "${evaluationShardRunner}/bin/qshell-evaluation-shard-runner";
              meta.description = "Plan and resume frozen QShell evaluation shards";
            };

            qshell-stim-trace = {
              type = "app";
              program = "${stimTraceTools}/bin/qshell-stim-trace";
              meta.description = "Generate or validate a QShell Stim trace corpus";
            };

            qshell-stim-evaluation = {
              type = "app";
              program = "${stimContractTools}/bin/qshell-stim-evaluation";
              meta.description = "Decode references and assess QShell Stim outcomes";
            };

            qshell-paper-result-bundle = {
              type = "app";
              program = "${paperResultBundle.program}/bin/qshell-paper-result-bundle";
              meta.description = "Build an immutable paper-result bundle";
            };
          };

          checks = diagramOutputs.checks // {
            portable-evaluator = qshellEvaluation;
            evaluation-shard-plans = evaluationShardPlans;
            evaluation-shard-runner-smoke = evaluationShardRunnerSmokeCheck;
            stim-evaluation-trace = stimEvaluationTraceCheck;
            stim-reference-ler-d3 = stimReferenceContractChecks.d3;
            stim-reference-ler-d9 = stimReferenceContractChecks.d9;
            stim-trace-reference-format-2-d3 = stimStreamContractChecks.d3;
            stim-trace-reference-format-2-d9 = stimStreamContractChecks.d9;
            stim-trace-reference-format-2-memory = stimStreamMemoryCheck;
            evaluation-fixture-results = evaluationFixtureResults;
            paper-evaluation-results = paperEvaluationResults;
            evaluation-figures = evaluationFigures;
            paper-result-bundle = paperResultBundle.fixture;
            paper-result-bundle-format-2 = paperResultBundle.format2Fixture;
            paper-result-bundle-format-2-memory = paperResultBundle.format2MemoryCheck;
            formatting = treefmtEval.config.build.check inputs.self;
          };

          devShells.default = pkgs.mkShell {
            packages = [
              qshellEvaluation
              stimPython
              stimEvaluationPython
              stimTraceTools
              stimContractTools
              treefmtEval.config.build.wrapper
            ];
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
            qshell-evaluation-shard-runner = evaluationShardRunner;
            qshell-evaluation-shard-plans = evaluationShardPlans;
            pymatching = pymatching;
            qshell-stim-trace-tools = stimTraceTools;
            qshell-stim-evaluation-tools = stimContractTools;
            qshell-stim-evaluation-trace = stimEvaluationTrace;
            qshell-stim-evaluation-trace-d3 = stimEvaluationTraces.d3;
            qshell-stim-evaluation-trace-d9 = stimEvaluationTraces.d9;
            qshell-stim-reference-d3 = stimReferenceBundles.d3;
            qshell-stim-reference-d9 = stimReferenceBundles.d9;
            qshell-stim-evaluation-trace-format-2-d3 = stimEvaluationTraceFormat2s.d3;
            qshell-stim-evaluation-trace-format-2-d9 = stimEvaluationTraceFormat2s.d9;
            qshell-stim-reference-format-2-d3 = stimReferenceBundlesFormat2.d3;
            qshell-stim-reference-format-2-d9 = stimReferenceBundlesFormat2.d9;
            qshell-evaluation-fixture-results = evaluationFixtureResults;
            qshell-paper-evaluation-results = paperEvaluationResults;
            qshell-evaluation-figures = evaluationFigures;
            qshell-paper-result-bundle = paperResultBundle.program;
            qshell-paper-result-bundle-fixture = paperResultBundle.fixture;
            qshell-paper-result-bundle-format-2-fixture = paperResultBundle.format2Fixture;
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
            qshell-v80-latency-statistics-synthesis-analysis =
              qshellModuleTimingPackages.latency-statistics.analysis;
            qshell-v80-latency-statistics-synthesis-check = qshellModuleTimingPackages.latency-statistics.gate;
            qshell-v80-route-dispatcher-synthesis-analysis =
              qshellModuleTimingPackages.route-dispatcher.analysis;
            qshell-v80-route-dispatcher-synthesis-check = qshellModuleTimingPackages.route-dispatcher.gate;
            qshell-v80-record-scheduler-synthesis-analysis =
              qshellModuleTimingPackages.record-scheduler.analysis;
            qshell-v80-record-scheduler-synthesis-check = qshellModuleTimingPackages.record-scheduler.gate;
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

            qshell-stim-trace = {
              type = "app";
              program = "${stimTraceTools}/bin/qshell-stim-trace";
              meta.description = "Generate or validate a QShell Stim trace corpus";
            };

            qshell-stim-evaluation = {
              type = "app";
              program = "${stimContractTools}/bin/qshell-stim-evaluation";
              meta.description = "Decode references and assess QShell Stim outcomes";
            };

            qshell-paper-result-bundle = {
              type = "app";
              program = "${paperResultBundle.program}/bin/qshell-paper-result-bundle";
              meta.description = "Build an immutable paper-result bundle";
            };

            qshell-evaluation-shard-runner = {
              type = "app";
              program = "${evaluationShardRunner}/bin/qshell-evaluation-shard-runner";
              meta.description = "Plan and resume frozen QShell evaluation shards";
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
                paperResultBundle.program
                evaluationShardRunner
                treefmtEval.config.build.wrapper
                pkgs.cmake
                pkgs.ninja
                pkgs.pkg-config
                pkgs.stdenv.cc
                pkgs.clang-tools
                stimPython
                stimEvaluationPython
                stimTraceTools
                stimContractTools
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
            evaluation-shard-plans = evaluationShardPlans;
            evaluation-shard-runner-smoke = evaluationShardRunnerSmokeCheck;
            stim-evaluation-trace = stimEvaluationTraceCheck;
            stim-reference-ler-d3 = stimReferenceContractChecks.d3;
            stim-reference-ler-d9 = stimReferenceContractChecks.d9;
            stim-trace-reference-format-2-d3 = stimStreamContractChecks.d3;
            stim-trace-reference-format-2-d9 = stimStreamContractChecks.d9;
            stim-trace-reference-format-2-memory = stimStreamMemoryCheck;
            evaluation-fixture-results = evaluationFixtureResults;
            paper-evaluation-results = paperEvaluationResults;
            evaluation-figures = evaluationFigures;
            paper-result-bundle = paperResultBundle.fixture;
            paper-result-bundle-format-2 = paperResultBundle.format2Fixture;
            paper-result-bundle-format-2-memory = paperResultBundle.format2MemoryCheck;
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
          };

          formatter = treefmtEval.config.build.wrapper;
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
