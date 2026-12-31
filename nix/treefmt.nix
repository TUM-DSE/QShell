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
