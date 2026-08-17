{ pkgs }:

let
  inherit (builtins) baseNameOf;
  inherit (pkgs.lib) hasSuffix removeSuffix;

  tex = pkgs.texlive.combine {
    inherit (pkgs.texlive)
      scheme-basic
      latex-bin
      latexmk
      circledtext
      l3experimental
      pgf
      preview
      xcolor
      ;
  };
in
{
  generateDiagram =
    diagram:
    let
      diagramFile = baseNameOf (toString diagram);
      diagramStem = removeSuffix ".tex" diagramFile;
      outputStem = removeSuffix "-standalone" diagramStem;
      diagramDirectory = builtins.dirOf diagram;
      diagramSource = builtins.path {
        name = "diagram-source";
        path = diagramDirectory;
        filter =
          path: type:
          type == "directory" || hasSuffix ".sty" path || hasSuffix ".tex" path || hasSuffix ".tikz" path;
      };
    in
    pkgs.stdenvNoCC.mkDerivation {
      pname = "${outputStem}-diagram";
      version = "0.1.0";
      src = diagramSource;

      nativeBuildInputs = [
        tex
        pkgs.pdf2svg
      ];

      buildPhase = ''
        runHook preBuild
        export HOME="$TMPDIR"
        export SOURCE_DATE_EPOCH=1
        export TEXMFHOME="$TMPDIR/texmf-home"
        export TEXMFVAR="$TMPDIR/texmf-var"
        mkdir -p "$TEXMFHOME" "$TEXMFVAR"

        latexmk -interaction=nonstopmode -halt-on-error -pdf ${diagramFile}
        pdf2svg ${diagramStem}.pdf ${outputStem}.svg
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p "$out"
        install -m644 ${diagramStem}.pdf "$out/${outputStem}.pdf"
        install -m644 ${outputStem}.svg "$out/${outputStem}.svg"
        runHook postInstall
      '';
    };
}
