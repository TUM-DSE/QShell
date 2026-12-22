# Docker image taugoust/qshell-artifact, loadable with `docker load < result`.
{
  pkgs,
  commands,
  fontsConf,
  self,
  heliosRev,
}:
let
  tag = self.shortRev or "dirty";
  environment = pkgs.buildEnv {
    name = "qshell-artifact-environment";
    paths = commands ++ [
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
    pathsToLink = [ "/bin" ];
  };
in
pkgs.dockerTools.buildLayeredImage {
  name = "taugoust/qshell-artifact";
  inherit tag;
  contents = [
    environment
    pkgs.dockerTools.fakeNss
    pkgs.dockerTools.usrBinEnv
  ];
  extraCommands = ''
    mkdir -p artifacts tmp
    chmod 1777 tmp artifacts
  '';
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
}
