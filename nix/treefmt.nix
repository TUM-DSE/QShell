# `nix fmt` and checks.formatting.
{ pkgs, ... }:
{
  projectRootFile = "flake.nix";
  programs.clang-format.enable = true;
  programs.nixfmt = {
    enable = true;
    package = pkgs.nixfmt-rfc-style;
  };
  programs.ruff-format.enable = true;
  programs.shfmt.enable = true;
  # Nix lines stay within 100 characters (nixfmt does not break every line).
  settings.formatter.nix-line-length = {
    command = pkgs.writeShellScriptBin "nix-line-length" ''
      exec ${pkgs.gawk}/bin/awk \
        'length > 100 { print FILENAME ":" FNR ": longer than 100"; bad = 1 } END { exit bad }' "$@"
    '';
    includes = [ "*.nix" ];
    priority = 1;
  };
  settings.global.excludes = [
    "app"
    "docs/context/**"
    "include/qshell/qshell_abi_generated.hpp"
    "tests/generated/**"
    "v80-app"
    "v80-shell"
    "vitis_hls.log"
  ];
}
