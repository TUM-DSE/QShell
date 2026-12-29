# Python 3.12 environment resolved from python/uv.lock through uv2nix.
{
  pkgs,
  uv2nix,
  pyproject-nix,
  pyproject-build-systems,
}:
let
  interpreter = pkgs.python312;
  workspace = uv2nix.lib.workspace.loadWorkspace { workspaceRoot = ../python; };
  overlay = workspace.mkPyprojectOverlay { sourcePreference = "wheel"; };
  pythonSet =
    (pkgs.callPackage pyproject-nix.build.packages { python = interpreter; }).overrideScope
      (
        pkgs.lib.composeManyExtensions [
          pyproject-build-systems.overlays.default
          overlay
          (final: prev: {
            # Sinter ships only a source distribution.
            sinter = prev.sinter.overrideAttrs (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.setuptools ];
            });
            # Numba's wheel links against oneTBB.
            numba = prev.numba.overrideAttrs (old: {
              buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.tbb_2022 ];
            });
          })
        ]
      );
in
{
  inherit interpreter;
  env = pythonSet.mkVirtualEnv "qshell-lattice-surgery-env" workspace.deps.default;
}
