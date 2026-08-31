# Trace-driven evaluation simulation

`qshell-evaluate` is a deterministic discrete-event simulator for workload-level
QShell evaluation. It reuses the host admission planner and executable datapath
reference model; it does not simulate RTL timing or replace FPGA measurements.
Measured platform and decoder values enter through a versioned scenario file.

The initial scenario format describes one homogeneous decoder service and a
regular multi-context round trace. The engine models request admission, service
placement or sharing, peer and shell transit, bounded record queues, decoder
service time, trusted correction return, backlog, and deadline accounting.
Results are stable JSON containing admission outcomes, latency samples, mean and
p99 latency, deadline misses, and maximum backlog.

Run the checked fixture with the Nix-packaged executable:

```sh
nix build .#qshell-host
result/bin/qshell-evaluate tests/fixtures/evaluation/basic.json result.json
```

`qshell-evaluation-fixture-results` runs one compact regression workload through
Static, Generic, QShell, and QShell+Timeshare, runs the fallback fixture
separately, and installs normalized scenarios, per-policy raw results, and a
source-revision-bound `results.json` bundle. It is also a normal flake check:

```sh
nix build .#qshell-evaluation-fixture-results
```

The policy vocabulary reserves `static`, `generic`, `qshell`,
`qshell-timeshare`, and `qshell-fallback`. `static` fixes the explicitly
configured first decoder and slot to one whole device and sends all contexts
through that decoder without QShell timing admission. `generic` places one exclusive decoder instance per
compatible slot using deterministic first fit and rejects requests after slots
are exhausted. Both baselines use the same event and decoder timing engine but
exclude QShell dispatch and return overhead. `qshell` and `qshell-timeshare`
use the authoritative admission planner and datapath model. A
`qshell-fallback` scenario supplies an independent `fallback_service` contract
and one workload-level `fallback_trigger_round`; the compact generator applies
that boundary to every generated context. The engine pre-admits the fallback
and activates it through the reference model after the preceding end-of-round
has been accepted, independent of overlapping peer transit. Programmatic traces
may select a different single boundary per context. A compact workload may also
declare one `primary_failure_round`; rounds at and after that boundary fail when
the route still targets its original primary, while a route switched to its
pre-admitted fallback remains serviceable. This deterministic fault injection
measures policy behavior and is not a decoder reliability model. General
heterogeneous traces, health-derived triggers, and stochastic workload
generation are outside the narrow paper-evaluation slice.

The simulator uses integer nanoseconds and orders simultaneous events by stable
insertion sequence. Scenario parsing rejects unknown fields and invalid or
unordered arrivals. Result JSON distinguishes completed deadline misses from
the offered-work deadline-miss total, which also counts rejected or unserved
rounds, and includes a timestamped waiting-record backlog series.

## Paper evaluation bundle

`qshell-paper-evaluation-results` is the deliberately narrow RQ4--RQ6 result
producer. It replays identical low, nominal, and overload scenarios through
all five policies, retains every generated scenario and raw result, and emits
`plot-data/{dynamic,backlog,routing}.json` plus a combined `results.json`:

```sh
nix build .#qshell-paper-evaluation-results
```

Each workload contains 64 contexts of 32 one-microsecond rounds. Only request
spacing changes: 6.4 us for low load, 3.2 us for nominal load, and 1.6 us for
overload. Since a route is released after its final correction, these produce
approximately 0.5x, 1x, and 2x peak active-context demand relative to the fixed
ten-slot V80 capacity. The scenarios are deterministic synthetic traces, not
application traces or decoder-noise simulation. Each round has a 1 us deadline.
The representative service is
explicitly identified as Helios d9, matching the distance that can use the
scenario's ten-slot V80 cap. Pending direct measurements, it uses a modeled
160 ns decoder latency, near the public Helios d9 phenomenological-noise mean
at `p=0.001`,
and a conservative non-pipelined 160 ns service interval. The 16 ns peer,
8 ns dispatch, and 6 ns return components also remain modeled inputs until the
FPGA evaluation replaces them. Static uses an explicit 2,048-record
whole-device input buffer; the other policies retain the service contract's
four-record queue. The independently named modeled fallback uses a fixed 60 ns
decoder latency and 10 ns service interval and activates at the round-16
boundary. It is a policy mechanism input, not a measured Helios or
MicroBlossom service. These are checked experiment assumptions, not values
fitted to the prior paper plots or hardware measurements.

The package also produces fixed-capacity routed-context and paired
with/without-fallback sweeps. Every routing point retains the ten-slot V80 cap.
The paired sweep injects a primary failure at round 4; the protected policy
switches each admitted route to its pre-admitted fallback at that boundary.
The routing figure reports admitted-context fraction and offered-work deadline
satisfaction, so rejected or failed rounds cannot disappear behind a
completed-only latency percentile. Completed-work p99 remains available in the
raw JSON but is not presented as an offered-load outcome. Nix checks enforce
round conservation, nonempty backlog and latency fields, identical per-policy
workload input, the complete 15-cell dynamic matrix, five overload backlog
series, the complete routing matrix, fixed routing capacity, and improved
fault-period satisfaction with fallback.

`qshell-evaluation-figures` uses the QShell-owned copy of the paper plotting
style in `tools/evaluation/` to render four PDFs directly from the immutable
bundle:

```sh
nix build .#qshell-evaluation-figures
```

The output contains dynamic latency, deadline-miss, overload-backlog, and
routing/fallback figures under `figures/`. This plotting path is self-contained
in QShell and neither reads nor modifies the separate paper repository.

## macOS

The evaluator has a portable build mode that excludes Coyote, drivers, RTL, and
all Xilinx tooling. On Apple Silicon with Nix installed, the same commands run
the experiments and render the figures natively:

```sh
nix build .#qshell-paper-evaluation-results
nix build .#qshell-evaluation-figures
```

`nix run .#qshell-evaluate -- scenario.json result.json` runs an individual
scenario. These evaluation outputs are exposed on `aarch64-darwin`; the rest of
QShell remains Linux-only.
