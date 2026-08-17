# Architecture

The paper organizes QShell around a host management path and a resident per-round decoder path. The figure follows a decoder request through admission, service loading, FPGA execution, and correction return.

![QShell architecture](architecture.svg)

## Component status

`architecture-status.tikz` assigns a style to every component. Change only the corresponding entry when a component moves between states.

```tex
loader status/.style={status wip},
```

The available styles are `status done`, `status wip`, `status todo`, and `status neutral`. Regenerate the SVG from the repository root after changing the status map or drawing.

```sh
nix run .#update-architecture-diagram
```

`architecture.tikz` contains the drawing, while `architecture-standalone.tex` provides the compilation entry point used by the flake.
