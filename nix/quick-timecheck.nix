# Quick predictive synthesis preflights (no linked implementation).
q:
let
  inherit (q)
    inputs
    lib
    pkgs
    ;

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
      runtimeEnv = {
        QSHELL_FLAKE = "path:${inputs.self.outPath}";
        QSHELL_TIMECHECK_NAME = name;
        QSHELL_TIMECHECK_OUTPUTS = lib.concatStringsSep " " outputs;
        QSHELL_TIMECHECK_FINAL = finalOutput;
      };
      text = builtins.readFile ./scripts/quick-timecheck.sh;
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
in
{
  inherit
    mkQuickTimecheck
    quickTimecheckScripts
    ;
}
