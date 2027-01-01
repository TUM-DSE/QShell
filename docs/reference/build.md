# Build outputs

QShell is a resident Coyote dynamic service (`hw/src/shell`, `hw/src/control`) with a separately loaded application (`hw/src/app/service` is the loopback app).

## Shells

All shell builds run synthesis, place and route and take hours.

| Output | Shell |
|---|---|
| `qshell-u280-shell` | U280, one slot |
| `qshell-v80-shell` | V80, one slot |
| `qshell-v80-packed-shell` | V80, one slot, packed host return |
| `qshell-v80-regions-shell` | V80, three slots |
| `qshell-v80-regions-packed-shell` | V80, three slots, packed host return |
| `qshell-v80-regions-packed-a72-shell` | as above, on a static layer with the A72 |
| `qshell-v80-residual-forwarding-shell` | V80, one slot, residual-syndrome forwarding |
| `qshell-v80-r5-shell` | V80 with the R5 co-processor |

Each shell is built with `lib.<system>.mkQshellShellPackage`. Its options:

| Option | Default | Meaning |
|---|---|---|
| `board` | | `u280` or `v80` |
| `regionConfiguration` | one slot | slot layout, e.g. `lib.<system>.regionConfigurations.v80` |
| `packedHostReturn` | `false` | packed host return (V80 only) |
| `residualForwarding` | `false` | residual-syndrome forwarding |
| `a72` | `false` | static layer with the A72 (V80 slot layouts only) |
| `staticPath` | Coyote's V80 checkpoint | another static checkpoint; not with `a72` |
| `slotTraceFifo` | `false` | slot trace; experimental, does not meet timing |
| `strict` | `false` | Coyote-Nix strict validation |
| `enforceTiming` | `false` | fail the build on a timing miss instead of warning |

A shell build writes:

| Path | Contents |
|---|---|
| `bitstreams/cyt_top.pdi` (V80), `bitstreams/cyt_top.bit` (U280) | full image |
| `reports/config_0/shell_timing_summary_c0.rpt` | timing summary |
| `metadata/validation.json` | build outcome |
| `export.cmake`, `checkpoints/` | export for application builds |

`nix run .#qshell-timing-verdict -- ./result` gives a pass or fail verdict on the 333 MHz static clock.

Every shell reports an identity in its control registers (`0x040–0x058`, see [control MMIO](control-mmio.md)) and in `metadata/shell.json` (`shellIdentity`). It is the sha256 of the shell derivation built without identity and provenance, so it changes with every build input but not with the QShell revision string. `lib.<system>.mkIdentifiedShellPackage mkShell args` builds a shell with its identity from any shell function with coyote-nix's `mkCoyoteShellPackage` arguments; `lib.<system>.shellIdentity` computes it. `lib.<system>.mkDecoderCatalog` lists the per-slot images of a shell for qshelld ([decoder service](../decoder-service.md)).

## Applications

| Output | Application |
|---|---|
| `qshell-loopback-u280-app` | loopback app for `qshell-u280-shell` |
| `qshell-loopback-v80-app` | loopback app for `qshell-v80-shell` |
| `qshell-coprocessor-loopback-v80-app` | loopback app for `qshell-v80-r5-shell` |

A decoder repository builds its app with `lib.<system>.mkQshellAppPackage { pname; hwSource; board; shellPackage; ... }`. The app is built against the exact shell export. It does not rebuild QShell. Per-slot images are in `bitstreams/config_0/vfpga_c0_<slot>.pdi` (`.bin` on the U280). An image only fits the shell and the slot it was built for.

Single-region apps forward their host streams (Coyote's `EN_USER_HOST_FORWARD`; QShell does the flow control). `hostForward = false` keeps Coyote's per-vFPGA credits.

## Simulation

| Output | Contents |
|---|---|
| `sim-loopback-u280`, `sim-loopback-v80` (apps) | one record through QShell and the loopback app in XSim; prints `PASS` or `FAIL`; `--out DIR` keeps the outputs; also flake checks |
| `qshell-u280-service-sim`, `qshell-v80-service-sim` | packaged Coyote behavioral simulation of QShell with the loopback app, for `xdb sim` |
| `qshell-xdb-u280`, `qshell-xdb-v80` | `xdb` for those simulations, also in `nix develop .#ultrascale` and `.#versal`; see the [xdb README](https://github.com/taugoust/xdb#readme) |
| `qshell-windowed-decoding` | windowed-decoding experiment through the QShell RTL in Verilator |

`lib.<system>.mkQshellSimulationPackage { pname; hwSource; board; applicationSourceDirs ? [ "src" ]; ... }` builds the same simulation for a decoder's own application source. It does not need a shell or app build. Each simulation package holds `qshell-simulation.json` with the Coyote and xdb revisions, the board, the application source directories and the caller's provenance.

## Build stages

A shell build is a chain of outputs. Each can be built on its own (names for `qshell-v80-shell`; the U280 and R5 shells have the same `-*` outputs):

| Stage | Output | Does |
|---|---|---|
| Resident synthesis | `-resident-synth` | synthesizes QShell once |
| Synthesis analysis | `-synthesis-analysis` | timing, utilization and fanout of the synthesized shell, rated `PASS`, `MARGINAL` or `FAIL` in `metadata/synthesis-analysis.json` |
| Synthesis check | `-synthesis-check` | fails only on `FAIL` |
| Shell synthesis | `-synth` | synthesizes the seed app against the resident checkpoint |
| Timing oracle | `-timing-oracle` | links config 0 and predicts timing, without routing; `metadata/timing-oracle.json` |
| Timing check | `-timing-check` | fails only on `FAIL` |
| Dynamic implementation | `-dynamic` | places and routes the dynamic layer |
| Shell | (none) | final image and export |

The analysis, oracle and check outputs are predictions. The shell build does not depend on them. Only the routed reports of the final image count.

`qshell-v80-r5-static` holds only the static design of the R5 shell. QShell, app, ABI and floorplan changes do not rebuild it.

## Fast timing checks

These synthesize the focused V80 modules, then the whole shell, and stop at the first failure. They do not place, route or make an image.

```sh
nix run -L .#quick-timecheck-v80
nix run -L .#quick-timecheck-v80-r5
nix run -L .#quick-timecheck-u280
```

Results go to `.quick-timecheck/<app>/` (set `QSHELL_TIMECHECK_ROOT` to change it). The U280 check only runs the whole-shell step.

One module at a time, out of context on the V80 part at 333 MHz:

```sh
nix build -L .#qshell-v80-route-dispatcher-synthesis-check
```

The modules are `route-dispatcher`, `record-scheduler`, `correction-router` and `latency-statistics`.

## Examples and hardware tests

`lib.<system>.mkExample { name; images; extras ? {}; }` fixes a set of images and fails if one misses the 333 MHz static clock. It writes `timing.json`. `lib.<system>.mkHardwareTest` runs an example on a board; see [hardware tests](hardware-tests.md). QShell defines the example `v80-aurora-peer`. The decoder repositories define more.
