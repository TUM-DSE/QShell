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
in
{
  inherit
    mkQuickTimecheck
    quickTimecheckScripts
    ;
}
