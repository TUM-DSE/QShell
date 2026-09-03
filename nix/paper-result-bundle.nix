{ pkgs, sourceRoot }:

let
  python = pkgs.python3.withPackages (packages: [ packages.jsonschema ]);
  program = pkgs.writeShellApplication {
    name = "qshell-paper-result-bundle";
    runtimeInputs = [ python ];
    text = ''
      export QSHELL_EVALUATION_SCHEMA_DIR=${sourceRoot}/contracts
      exec ${python}/bin/python3 \
        ${sourceRoot}/tools/evaluation/aggregate_paper_results.py "$@"
    '';
    meta = {
      description = "Build immutable QShell paper-result bundles";
      mainProgram = "qshell-paper-result-bundle";
      platforms = pkgs.lib.platforms.unix;
    };
  };
  fixture =
    pkgs.runCommand "qshell-paper-result-bundle-fixture"
      {
        nativeBuildInputs = [ python ];
      }
      ''
        ${python}/bin/python3 \
          ${sourceRoot}/tests/paper_result_bundle_test.py \
          --program ${program}/bin/qshell-paper-result-bundle \
          --fixture ${sourceRoot}/tests/fixtures/paper-result-bundle \
          --schema-dir ${sourceRoot}/contracts \
          --output "$out"
        (cd "$out"; ${pkgs.coreutils}/bin/sha256sum --check SHA256SUMS >/dev/null)
      '';
  format2Fixture =
    pkgs.runCommand "qshell-paper-result-bundle-format-2-fixture"
      {
        nativeBuildInputs = [ python ];
      }
      ''
        ${python}/bin/python3 \
          ${sourceRoot}/tests/paper_result_bundle_stream_test.py \
          --program ${program}/bin/qshell-paper-result-bundle \
          --schema-dir ${sourceRoot}/contracts \
          --output "$out"
        (cd "$out"; ${pkgs.coreutils}/bin/sha256sum --check SHA256SUMS >/dev/null)
      '';
  format2MemoryCheck =
    pkgs.runCommand "qshell-paper-result-bundle-format-2-memory-check"
      {
        nativeBuildInputs = [ python ];
      }
      ''
        ${python}/bin/python3 \
          ${sourceRoot}/tests/paper_result_bundle_stream_test.py \
          --program ${program}/bin/qshell-paper-result-bundle \
          --schema-dir ${sourceRoot}/contracts \
          --memory-benchmark
        touch "$out"
      '';
in
{
  inherit
    fixture
    format2Fixture
    format2MemoryCheck
    program
    ;
}
