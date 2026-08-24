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

`qshell-evaluation-fixture-results` runs one common workload through Static,
Generic, QShell, and QShell+TimeShare, runs the fallback fixture separately,
and installs normalized scenarios, per-policy raw results, and a provenance-bound
`results.json` bundle. It is also a normal flake check:

```sh
nix build .#qshell-evaluation-fixture-results
```

The policy vocabulary reserves `static`, `generic`, `qshell`,
`qshell-timeshare`, and `qshell-fallback`. `static` fixes the explicitly
configured first decoder and slot to one whole device and sends all contexts
through that decoder without
QShell timing admission. `generic` places one exclusive decoder instance per
compatible slot using deterministic first fit and rejects requests after slots
are exhausted. Both baselines use the same event and decoder timing engine but
exclude QShell dispatch and return overhead. `qshell` and `qshell-timeshare`
use the authoritative admission planner and datapath model. A
`qshell-fallback` scenario supplies an independent `fallback_service` contract
and one workload-level `fallback_trigger_round`; the compact generator applies
that boundary to every generated context. The engine pre-admits the fallback
and activates it through the reference model after the preceding end-of-round
has been accepted, independent of overlapping peer transit. Programmatic traces
may select a different single boundary per context. Heterogeneous traces,
health-derived triggers, seeded
workload generation, and paper result bundles are subsequent slices.

The simulator uses integer nanoseconds and orders simultaneous events by stable
insertion sequence. Scenario parsing rejects unknown fields and invalid or
unordered arrivals. Paper plots must eventually consume generated result
bundles rather than constants embedded in plotting scripts.
