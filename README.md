# QShell

QShell is an FPGA shell and host control plane for quantum error-correction decoders. It packages decoder images as services with explicit interfaces and timing bounds.

Before execution, the host chooses a decoder and admits its syndrome-to-correction path against the round deadline. It then loads the image and installs a route capability. During each round, the resident FPGA sends syndrome records to the admitted service and validates the returning correction before updating the Pauli frame.

[Multi-slot V80 how-to](docs/getting-started.md) · [Decoder service (qshelld)](docs/decoder-service.md)

## Repository layout

- `abi/` — source record and control ABI
- `contracts/` — decoder contract schema and fixtures
- `include/`, `src/` — host library, admission logic, and control client
- `hw/src/` — resident QShell RTL and loopback application
- `hw/tests/`, `tests/` — RTL and host tests
- `hw/timing/` — predictive focused-module synthesis wrappers and analysis flow
- `docs/reference/` — wire, control, and admission semantics

## Checks

```sh
nix flake check
```

Runs the host and RTL tests, simulations and small synthesis checks. It needs no board.

`nix run .#sim-loopback-u280` (or `-v80`) sends one record through the resident service and the loopback app in XSim and prints PASS or FAIL.

## Building

Build a shell with one command:

| Shell | Command |
| --- | --- |
| U280 | `nix build .#qshell-u280-shell` |
| V80 | `nix build .#qshell-v80-shell` |
| V80 with the R5 co-processor | `nix build .#qshell-v80-r5-shell` |
| V80 with several slots | `nix build .#qshell-v80-regions-packed-shell` ([how-to](docs/getting-started.md)) |

Each build runs synthesis, place and route and takes hours. Decoder repositories then build their application against one of these shells; they do not rebuild QShell.

The timing summary is in `result/reports/config_0/shell_timing_summary_c0.rpt`, the outcome in `result/metadata/validation.json`. Timing misses are warnings: the build still produces an image and records the miss. Routing and DRC errors fail the build. For a pass/fail verdict on the 333 MHz static clock:

```sh
nix run .#qshell-timing-verdict -- ./result
```

The intermediate stages (fast timing checks, synthesis analysis, timing oracle) are described in [docs/reference/build.md](docs/reference/build.md#build-stages).

## Examples and hardware tests

Examples are tested configurations. Each one builds all its images and fails if an image misses timing on the 333 MHz static clock:

```sh
nix build .#examples.v80-aurora-peer
```

`result/timing.json` holds the timing of every image. A hardware test runs an example's images on a board and compares the results with RTL simulation; see [docs/reference/hardware-tests.md](docs/reference/hardware-tests.md). The decoder repositories define further examples and their hardware tests.
