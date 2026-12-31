# Trace-driven evaluation runs of the evaluator and their figures.
q:
let
  inherit (q)
    pkgs
    qshellEvaluation
    qshellRevision
    ;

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
            ${../tests/fixtures/evaluation/comparison.json} \
            > "$out/scenarios/$policy.json"
          qshell-evaluate "$out/scenarios/$policy.json" \
            "$out/results/$policy.json"
        done
        cp ${../tests/fixtures/evaluation/fallback.json} \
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
          source=${../tests/fixtures/evaluation}/paper-$workload.json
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
              ' ${../tests/fixtures/evaluation/paper-overload.json} > "$scenario"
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
              ' ${../tests/fixtures/evaluation/paper-overload.json} > "$scenario"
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
        cp ${../tools/evaluation/common.py} "$work/common.py"
        cp ${../tools/evaluation/plots.py} "$work/plots.py"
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
in
{
  inherit
    evaluationFixtureResults
    evaluationPlotPython
    evaluationFigureFonts
    paperEvaluationResults
    evaluationFigures
    ;
}
