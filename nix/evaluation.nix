# Trace-driven evaluation runs of the evaluator (tools/evaluation) and their
# figures.
q:
let
  inherit (q)
    pkgs
    qshellEvaluation
    qshellRevision
    ;

  fixtures = ../tests/fixtures/evaluation;
  tools = ../tools/evaluation;
  mkEvaluationRun =
    name: script:
    pkgs.runCommand name {
      nativeBuildInputs = [
        pkgs.jq
        qshellEvaluation
      ];
    } "bash ${script} $out ${fixtures} ${qshellRevision}";

  evaluationFixtureResults = mkEvaluationRun "qshell-evaluation-fixture-results" (
    tools + "/run_fixtures.sh"
  );

  # Dynamic low/nominal/overload workloads under every policy, and the routed
  # context and with/without-fallback sweeps.
  evaluationResults = mkEvaluationRun "qshell-evaluation-results" (tools + "/run_workloads.sh");

  evaluationFigures =
    pkgs.runCommand "qshell-evaluation-figures"
      {
        nativeBuildInputs = [
          (pkgs.python3.withPackages (ps: [
            ps.matplotlib
            ps.seaborn
          ]))
        ];
        FONTCONFIG_FILE = pkgs.makeFontsConf { fontDirectories = [ pkgs.libertine ]; };
        LIBERTINE_FONT_DIR = "${pkgs.libertine}/share/fonts/opentype/public";
        QSHELL_EVALUATION_RESULTS = evaluationResults;
      }
      ''
        export SOURCE_DATE_EPOCH=0 HOME=$TMPDIR MPLCONFIGDIR=$TMPDIR/matplotlib
        export QSHELL_EVALUATION_OUTPUT=$out/figures
        mkdir -p $MPLCONFIGDIR $QSHELL_EVALUATION_OUTPUT
        python ${tools}/plots.py
      '';
in
{
  inherit
    evaluationFixtureResults
    evaluationResults
    evaluationFigures
    ;
}
