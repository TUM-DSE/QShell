# Host programs: the C++ tests (run by the packages' check phase), the
# evaluator's fixture and workload runs, the evaluation figures and the
# windowed-decoding testbench.
q:
let
  inherit (q)
    evaluationFigures
    evaluationFixtureResults
    evaluationResults
    qshellEvaluation
    pkgs
    qshellHost
    windowedDecoding
    ;
in
{
  cpp-tests = qshellHost;
  portable-evaluator = qshellEvaluation;
  evaluation-fixture-results = evaluationFixtureResults;
  evaluation-results = evaluationResults;
  evaluation-figures = evaluationFigures;
  qshell-windowed-decoding =
    let
      sim = package: "${package}/bin/qshell-windowed-decoding-sim";
    in
    pkgs.runCommand "qshell-windowed-decoding-check"
      {
        nativeBuildInputs = [
          windowedDecoding.python
          pkgs.jq
        ];
      }
      ''
        bash ${./windowed-decoding.sh} ${sim windowedDecoding.simulator} \
          ${sim windowedDecoding.simulatorWithoutForwarding} \
          ${../../tools/windowed-decoding/windowed_decoding.py} $out
      '';
}
