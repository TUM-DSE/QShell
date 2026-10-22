# Architecture

Route-fence management has variable MMIO response latency: a successful fence adds one registered commit cycle after the eligibility decision. This does not change data-plane throughput or queue admission outside the configuration reservation.

![QShell system overview](qshell-overview.svg)

The figure keeps the geometry and paths of the paper's QShell overview. Individual component boxes carry implementation status, while containers such as QShell OS and QShell FPGA shell keep the paper styling.

Green marks completed components, orange marks work in progress, and red marks components whose implementation has not started.

Status assignments are collected in `qshell-overview-status.tex`. Regenerate the SVG from the repository root after changing them.

```sh
nix run .#update-architecture-diagram
```
