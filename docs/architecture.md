# Architecture

![QShell system overview](qshell-overview.svg)

The figure keeps the geometry and paths of the paper's QShell overview. Individual component boxes carry implementation status, while containers such as QShell OS and QShell FPGA shell keep the paper styling.

Dark green marks components exercised on physical hardware. Light green marks completed components with device-free validation. Yellow marks work in progress, and red marks components whose implementation has not started.

Status assignments are collected in `qshell-overview-status.tex`. Regenerate the SVG from the repository root after changing them.

```sh
nix run .#update-architecture-diagram
```
