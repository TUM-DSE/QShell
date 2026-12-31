# The generated ABI files match abi/, and the decoder contract schema accepts
# its fixtures and rejects invalid contracts.
q:
let
  inherit (q)
    pkgs
    qshellContractSource
    ;
in
{
  abi-generated =
    pkgs.runCommand "qshell-abi-generated-check"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.diffutils
          pkgs.git
          pkgs.python3
        ];
        QSHELL_ROOT = qshellContractSource;
      }
      ''
        bash ${qshellContractSource}/tools/update_generated_abi.sh --check
        touch $out
      '';

  decoder-contracts =
    pkgs.runCommand "qshell-decoder-contract-check"
      { nativeBuildInputs = [ pkgs.python3Packages.jsonschema ]; }
      ''
        python3 ${./decoder-contracts.py} ${qshellContractSource}
        touch $out
      '';
}
