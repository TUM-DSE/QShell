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
nix build -L .#qshell-v80-shell-timing-oracle -o result-v80-shell-timing-oracle
jq . result-v80-shell-timing-oracle/metadata/timing-oracle.json
nix build -L .#qshell-v80-shell-timing-check -o result-v80-shell-timing-check
nix build -L .#qshell-v80-shell-dynamic -o result-v80-shell-dynamic
nix build -L .#qshell-v80-shell -o result-v80-shell
```

The timing oracle links the real V80 configuration 0, runs post-opt Vivado QoR
Assessment, and conditionally performs `RuntimeOptimized` placement. It retains
predictive RQA, estimated timing, critical-path, report, CSV, and provenance
evidence without routing. The separate timing-check derivation rejects `FAIL`
while allowing a retained `MARGINAL` result to proceed for explicit judgment.
Full implementation starts again from synthesis and does not reuse the cheap
placement checkpoint.

Equivalent `qshell-u280-shell-*` outputs are available for U280, although its
oracle assesses the linked shell before nested-DFX subdivision and requires
separate threshold calibration. Sign-off shell builds still reject
bitstream-check DRC errors and negative setup or hold slack. A same-board
decoder application is then built separately against the exported shell rather
than rebuilding resident QShell.

## V80 R5 deployment shell

Build and retain the CPU-enabled QShell shell once, screening the linked design
before full implementation:

```sh
nix build -L .#qshell-v80-r5-static -o result-v80-r5-static
nix build -L .#qshell-v80-r5-shell-synth -o result-v80-r5-shell-synth
nix build -L .#qshell-v80-r5-shell-timing-oracle -o result-v80-r5-shell-timing-oracle
jq . result-v80-r5-shell-timing-oracle/metadata/timing-oracle.json
nix build -L .#qshell-v80-r5-shell-timing-check -o result-v80-r5-shell-timing-check
nix build -L .#qshell-v80-r5-shell-dynamic -o result-v80-r5-shell-dynamic
nix build -L .#qshell-v80-r5-shell -o result-v80-r5-shell
```

Decoder repositories then route their own `*-app` output against this exact
locked shell. They do not synthesize or route QShell again.
