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
  sdistOverlay = workspace.mkPyprojectOverlay { sourcePreference = "sdist"; };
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
            # The matplotlib wheel bundles FreeType 2.6.1, which shifts text and
            # legends against the submitted figures; build it on the system FreeType.
            matplotlib = (sdistOverlay final prev).matplotlib.overrideAttrs (old: {
              nativeBuildInputs =
                (old.nativeBuildInputs or [ ])
                ++ final.resolveBuildSystem {
                  meson-python = [ ];
                  pybind11 = [ ];
                  setuptools-scm = [ ];
                  numpy = [ ];
                }
                ++ [
                  pkgs.pkg-config
                  pkgs.ninja
                  pkgs.meson
                ];
              buildInputs = (old.buildInputs or [ ]) ++ [
                pkgs.freetype
                pkgs.qhull
              ];
              postPatch = (old.postPatch or "") + ''
                patchShebangs tools
              '';
              uvBuildFlags = [
                "--config-setting=setup-args=-Dsystem-freetype=true"
                "--config-setting=setup-args=-Dsystem-qhull=true"
                "--config-setting=setup-args=-Db_lto=false"
              ];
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
  env = pythonSet.mkVirtualEnv "qshell-artifact-env" workspace.deps.default;
}
