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

The policy vocabulary reserves `static`, `generic`, `qshell`,
`qshell-timeshare`, and `qshell-fallback`. The initial engine executes only
`qshell` and `qshell-timeshare`; it rejects the baseline policies rather than
mislabeling QShell admission as a baseline. The compact format also rejects
`qshell-fallback` because it does not yet describe an independent fallback
artifact and trigger trace. Baseline mechanics, fallback triggers,
heterogeneous traces, seeded workload generation, and paper result bundles are
subsequent evaluation slices.

The simulator uses integer nanoseconds and orders simultaneous events by stable
insertion sequence. Scenario parsing rejects unknown fields and invalid or
unordered arrivals. Paper plots must eventually consume generated result
bundles rather than constants embedded in plotting scripts.
