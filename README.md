# QShell

QShell is an FPGA shell and host control plane for quantum error-correction decoders. It packages decoder images as services with explicit interfaces and timing bounds.

Before execution, the host chooses a decoder and admits its syndrome-to-correction path against the round deadline. It then loads the image and installs a route capability. During each round, the resident FPGA sends syndrome records to the admitted service and validates the returning correction before updating the Pauli frame.

[Architecture overview](docs/architecture.md)

## Repository layout

- `abi/` — source record and control ABI
- `contracts/` — decoder contract schema and fixtures
- `include/`, `src/` — host library, admission logic, and control client
- `hw/src/` — resident QShell RTL and loopback application
- `hw/tests/`, `tests/` — RTL and host tests
- `docs/contracts/` — wire, control, and admission semantics

## Development

Development and validation run through the pinned Nix flake, which provides the commands below.

```sh
nix flake check -L --no-write-lock-file
nix build .#qshell-u280-service-sim
nix build .#qshell-v80-service-sim
```

## Reusable shell builds

The routed QShell shell is built once per board. Keep explicit roots for the
expensive synthesis and dynamic implementation stages as well as the final
image:

```sh
nix build -L .#qshell-v80-shell-synth -o result-v80-shell-synth
nix build -L .#qshell-v80-shell-dynamic -o result-v80-shell-dynamic
nix build -L .#qshell-v80-shell -o result-v80-shell
```

Equivalent `qshell-u280-shell-*` outputs are available for U280. Sign-off shell
builds reject bitstream-check DRC errors and negative setup or hold slack. A
same-board decoder application is then built separately against the exported
shell rather than rebuilding resident QShell.
