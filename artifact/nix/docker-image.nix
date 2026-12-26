# Docker image taugoust/qshell-artifact, built with nix2container.
#
# nix2container writes an image descriptor, not a docker-load archive, so the
# layers are never packed into a tarball in the Nix store:
#   nix run .#load-docker-artifact   copies the image into the local Docker daemon
#   nix run .#push-docker-artifact   copies it to docker.io/taugoust/qshell-artifact
{
  pkgs,
  nix2container,
  commands,
  runtime,
  fontsConf,
  self,
  heliosRev,
}:
let
  tag = self.shortRev or "dirty";
  tools = [
    pkgs.bashInteractive
    pkgs.coreutils
    pkgs.findutils
    pkgs.gnugrep
    pkgs.gnused
    pkgs.gnutar
    pkgs.gzip
    pkgs.jq
    pkgs.less
  ];
  environment = pkgs.buildEnv {
    name = "qshell-artifact-environment";
    paths = commands ++ tools;
    pathsToLink = [ "/bin" ];
  };
  directories = pkgs.runCommand "qshell-artifact-directories" { } ''
    mkdir -p "$out/artifacts" "$out/tmp"
  '';
  # The runtime closures (Python, Verilator models, fonts) change rarely, so they
  # get their own layer. The command wrappers record the commit and stay on top.
  dependencies = nix2container.buildLayer { deps = runtime ++ tools; };
  image = nix2container.buildImage {
    name = "taugoust/qshell-artifact";
    inherit tag;
    layers = [ dependencies ];
    copyToRoot = [
      environment
      directories
      pkgs.dockerTools.fakeNss
      pkgs.dockerTools.usrBinEnv
    ];
    perms = [
      {
        path = directories;
        regex = "^${directories}/(tmp|artifacts)$";
        mode = "1777";
      }
    ];
    config = {
      Cmd = [ "/bin/bash" ];
      WorkingDir = "/artifacts";
      Volumes."/artifacts" = { };
      Env = [
        "HOME=/tmp"
        "TMPDIR=/tmp"
        "PATH=/bin"
        "FONTCONFIG_FILE=${fontsConf}"
        "MPLCONFIGDIR=/tmp/matplotlib"
        "NUMBA_CACHE_DIR=/tmp/numba"
        "PYTHONUNBUFFERED=1"
      ];
      Labels = {
        "org.opencontainers.image.title" = "QShell artifact evaluation";
        "org.opencontainers.image.source" = "https://github.com/TUM-DSE/QShell/tree/artifact-evaluation";
        "org.opencontainers.image.revision" = self.rev or "dirty";
        "org.opencontainers.image.licenses" = "BSD-3-Clause";
        "io.qshell.helios-revision" = heliosRev;
      };
    };
  };
in
{
  inherit image tag;
  load = pkgs.writeShellScriptBin "load-docker-artifact" ''
    exec ${image.copyToDockerDaemon}/bin/copy-to-docker-daemon "$@"
  '';
  push = pkgs.writeShellScriptBin "push-docker-artifact" ''
    exec ${image.copyToRegistry}/bin/copy-to-registry "$@"
  '';
}
