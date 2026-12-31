# QShell Coyote build and simulation

QShell is a resident Coyote dynamic service with an independently
reconfigurable application. The loopback application is the default seed and
simulation fixture; decoders replace it without changing the resident service.

## Sources and packages

- `hw/src/shell`: resident service, registered with Coyote.
- `hw/src/abi`: record ABI shared with independently compiled applications.
- `hw/src/app/service`: loopback vFPGA. The shell build uses it as config 0;
  the app packages build it again with `BUILD_APP=1`.
- `hw/floorplans`: one application RP for U280 and V80.

The service implements Coyote external-service ABI 1:

```systemverilog
AXI4S.s s_axis_host_in  [N_REGIONS];
AXI4S.m m_axis_host_in  [N_REGIONS];
AXI4S.s s_axis_host_out [N_REGIONS];
AXI4S.m m_axis_host_out [N_REGIONS];
```

| Board | Shell | Loopback app | Simulation runtime |
| --- | --- | --- | --- |
| U280 | `qshell-u280-shell` | `qshell-loopback-u280-app` | `qshell-u280-service-sim` |
| V80 | `qshell-v80-shell` | `qshell-loopback-v80-app` | `qshell-v80-service-sim` |

Build any of them with `nix build .#<name>`. Shell and app builds are routed
builds and take hours; the app is built against its exact shell export.

A decoder repository builds its app with `lib.${system}.mkQshellAppPackage`
(the shell is picked by `board`) and its simulation runtime with
`lib.${system}.mkQshellSimulationPackage`. The simulation runtime
(`SIM_EXTERNAL_DYNAMIC_SERVICE=1`) needs no synthesis output.
`applicationSourceDirs` lists the app's Coyote source directories (default
`[ "src" ]`); `qshell-simulation.json` in the runtime records the QShell,
Coyote and XDB revisions, board, sources and caller provenance.

## Loopback simulation

One command per board runs the loopback app behind the resident service in
XSim and prints `PASS` or `FAIL`. It checks the service magic `QSC1`, a service
CSR write and readback, that one record returns as the loopback's correction,
and one completion; `--out DIR` keeps the outputs. Both are also flake checks.

```sh
nix run .#sim-loopback-u280
nix run .#sim-loopback-v80
```

For interactive debugging, see the [xdb README](https://github.com/taugoust/xdb#readme);
in `nix develop .#ultrascale`, start with `qshell-xdb-u280 sim launch <qshell-u280-service-sim output>`.

## Build stages

A shell build is a chain of derivations. Each stage below is a separate flake
output, so it can be built and rooted (`-o result-<stage>`) on its own and
reused by the next one. Names are given for `qshell-v80-shell`; the U280
shell has the same `qshell-u280-shell-*` outputs and the R5 shell the same
`qshell-v80-r5-shell-*` outputs.

| Stage | Output | What it does |
| --- | --- | --- |
| Resident synthesis | `-resident-synth` | Synthesizes resident QShell once. |
| Synthesis analysis | `-synthesis-analysis` | Timing, utilization and fanout reports of the synthesized shell, classified `PASS`/`MARGINAL`/`FAIL` in `metadata/synthesis-analysis.json`. |
| Synthesis check | `-synthesis-check` | Fails only on `FAIL`. |
| Shell synthesis | `-synth` | Synthesizes the seed application against the resident checkpoint. |
| Timing oracle | `-timing-oracle` | Links config 0, runs Vivado QoR assessment and, if needed, a fast placement; reports predicted timing in `metadata/timing-oracle.json`. Does not route. |
| Timing check | `-timing-check` | Fails only on `FAIL`; `MARGINAL` passes for a manual judgment. |
| Dynamic implementation | `-dynamic` | Places and routes the dynamic layer. |
| Shell | (none) | Final image and export for applications. |

The analysis, oracle and check outputs are diagnostics: the full shell build
does not depend on them, and the full implementation starts again from
synthesis rather than from the oracle's placement. Their timing is a
prediction; only the routed reports of the final image count. The U280 oracle
assesses the linked shell before nested-DFX subdivision and is not calibrated
to the same thresholds.

The R5 shell also has `qshell-v80-r5-static`. Its source closure contains only
the static design, so QShell RTL, application, ABI and floorplan edits do not
rebuild it.

### Fast timing checks

Before a full build, the quick timing checks synthesize the focused V80
modules and then the complete shell, stopping at the first failure:

```sh
nix run -L .#quick-timecheck-u280
nix run -L .#quick-timecheck-v80
nix run -L .#quick-timecheck-v80-r5
```

Outputs stay under `.quick-timecheck/<app>/` (`QSHELL_TIMECHECK_ROOT` sets
another root). The U280 check runs only the complete-shell gate. None of them
links, places, routes or produces an image.

The focused modules can also be synthesized one at a time, out of context on
the V80 part at 333 MHz:

```sh
nix build -L .#qshell-v80-latency-statistics-synthesis-analysis
nix build -L .#qshell-v80-latency-statistics-synthesis-check
```

Replace `latency-statistics` with `correction-router`, `route-dispatcher` or
`record-scheduler` for the other modules. This timing is a prediction and says
nothing about DFX boundaries, placement or congestion.
