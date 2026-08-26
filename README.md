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
- `hw/timing/` — predictive focused-module synthesis wrappers and analysis flow
- `docs/contracts/` — wire, control, and admission semantics

## Development

Development and validation run through the pinned Nix flake, which provides the commands below.

```sh
nix flake check -L --no-write-lock-file
nix build .#qshell-u280-service-sim
nix build .#qshell-v80-service-sim
```

## Fast timing iteration

Use focused V80 out-of-context synthesis before synthesizing the complete
resident shell. Each `*-synthesis-analysis` output retains its synthesized DCP,
setup/hold and critical-path reports, hierarchical utilization, high-fanout
report, raw JSON, and a policy-classified `metadata/synthesis-analysis.json`.
The corresponding `*-synthesis-check` rejects only `FAIL`:

```sh
nix build -L .#qshell-v80-latency-statistics-synthesis-analysis \
  -o result-v80-latency-statistics-analysis
jq . result-v80-latency-statistics-analysis/metadata/synthesis-analysis.json
nix build -L .#qshell-v80-latency-statistics-synthesis-check
```

Replace `latency-statistics` with `correction-router`, `route-dispatcher`, or
`record-scheduler` for the other focused modules. These targets use the real
V80 part and a representative 333 MHz clock, but they do not link the static
checkpoint, optimize the linked design, place, route, run DRC, or generate an
image. Their timing is therefore predictive and cannot assess DFX boundaries,
integration fanout, placement, or congestion.

The next ladder level synthesizes and analyzes the complete resident shell. Root the expensive resident-shell checkpoint independently so later diagnostic work can reuse it:

```sh
nix build -L .#qshell-v80-shell-resident-synth \
  -o result-v80-shell-resident-synth
nix build -L .#qshell-v80-shell-synthesis-analysis \
  -o result-v80-shell-synthesis-analysis
jq . result-v80-shell-synthesis-analysis/metadata/synthesis-analysis.json
nix build -L .#qshell-v80-shell-synthesis-check
```

Equivalent complete-shell outputs are available for U280 by replacing `v80` with `u280`. Policy classification is separate from raw Vivado evidence, and full shell synthesis reuses the resident-shell DCP before synthesizing the seed application. Analysis and oracle checks are manual diagnostics; neither is a dependency of a requested full U280 or V80 build.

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

Physical implementation stages are independently rootable. U280/Vivado 2023.2 intentionally combines optimization and placement because that tool crashes when serializing this nested-DFX design immediately after `opt_design`:

```sh
nix build -L .#qshell-u280-shell-outer-place -o result-u280-outer-place
nix build -L .#qshell-u280-shell-outer-route -o result-u280-outer-route
nix build -L .#qshell-u280-shell-outer-validation -o result-u280-outer-validation
nix build -L .#qshell-u280-shell-config-place -o result-u280-config-place
nix build -L .#qshell-u280-shell-config-route -o result-u280-config-route
nix build -L .#qshell-u280-shell-config-validation -o result-u280-config-validation
```

The explicit `*-validation-check` aliases apply acceptance policy after raw validation evidence is rootable. V80 exposes equivalent `qshell-v80-shell-config-{opt,place,route,validation}` stages because its supported flow retains the post-opt boundary.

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
