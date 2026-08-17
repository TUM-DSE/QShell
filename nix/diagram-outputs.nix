{
  pkgs,
  sourceRoot,
}:

let
  diagramTools = import ./generate-diagram.nix { inherit pkgs; };
  inherit (diagramTools) generateDiagram;

  architectureDiagram = generateDiagram (sourceRoot + "/docs/qshell-overview-standalone.tex");
  updateArchitectureDiagram = pkgs.writeShellApplication {
    name = "update-architecture-diagram";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
    ];
    text = ''
      repository_root="$(git rev-parse --show-toplevel)"
      install -m644 \
        ${architectureDiagram}/qshell-overview.svg \
        "$repository_root/docs/qshell-overview.svg"
    '';
  };
in
{
  packages = {
    architecture-diagram = architectureDiagram;
    update-architecture-diagram = updateArchitectureDiagram;
  };

  apps.update-architecture-diagram = {
    type = "app";
    program = "${updateArchitectureDiagram}/bin/update-architecture-diagram";
    meta.description = "Regenerate the checked QShell overview SVG";
  };

  checks.architecture-diagram = architectureDiagram;

  lib = { inherit generateDiagram; };
}
