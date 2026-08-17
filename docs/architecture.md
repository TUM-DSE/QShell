# Architecture

![QShell system overview](qshell-overview.svg)

`qshell-overview.tikz` is an unchanged copy of the QShell overview figure from the paper. Its shared TikZ styles and helper macros are in `qshell-figures.tex`.

Regenerate the SVG from the repository root after editing the figure.

```sh
nix run .#update-architecture-diagram
```
