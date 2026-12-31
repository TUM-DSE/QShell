# Examples and the hardware-test layer.
q:
let
  inherit (q)
    examples
    hardwareTest
    lib
    pkgs
    qshellHost
    ;

  hardwareTestCheck = import ./hardware-test-tools.nix {
    inherit
      pkgs
      lib
      hardwareTest
      qshellHost
      ;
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
{
  inherit
    examplesEvaluateCheck
    hardwareTestCheck
    ;
}
