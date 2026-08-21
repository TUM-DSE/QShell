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

## V80 R5 deployment shell

Build and retain the CPU-enabled QShell shell once:

```sh
nix build -L .#qshell-v80-r5-shell -o result-v80-r5-shell
```

Decoder repositories then route their own `*-app` output against this exact locked shell. They do not synthesize or route QShell again. Explicit `qshell-v80-r5-static`, `qshell-v80-r5-shell-synth`, and `qshell-v80-r5-shell-dynamic` outputs are available when each expensive stage needs its own persistent Nix GC root.
