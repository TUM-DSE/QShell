# The hardware-test layer and the decoder catalog against fixtures, and every
# example evaluating.
q:
let
  inherit (q)
    decoderCatalog
    examples
    hardwareTest
    lib
    pkgs
    qshellHost
    ;

  drvPath = package: builtins.unsafeDiscardOutputDependency package.drvPath;
in
{
  hardware-test-tools = import ./hardware-test-tools.nix {
    inherit
      pkgs
      lib
      hardwareTest
      qshellHost
      ;
  };

  # The decoder catalog and its contract on fixture images.
  decoder-catalog = import ./decoder-catalog.nix {
    inherit
      pkgs
      lib
      decoderCatalog
      qshellHost
      ;
  };

  # Every example and its images evaluate to derivations; nothing is built.
  examples-evaluate = pkgs.writeText "qshell-examples-evaluate" (
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: example:
        lib.concatStringsSep " " (
          [
            name
            (drvPath example)
          ]
          ++ map drvPath (lib.attrValues example.images)
        )
      ) examples
    )
  );
}
