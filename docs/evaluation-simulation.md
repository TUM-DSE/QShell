# Trace-driven evaluation simulation

`qshell-evaluate` is a deterministic discrete-event simulator for workload-level
evaluation. It reuses the host admission planner and the datapath reference
model; it does not simulate RTL timing or replace FPGA measurements. Measured
platform and decoder values come from a versioned scenario file.

```sh
nix run .#qshell-evaluate -- tests/fixtures/evaluation/basic.json result.json
```

A scenario describes one homogeneous decoder service and a regular
multi-context round trace. The simulator models admission, placement or
sharing, peer and shell transit, bounded record queues, decoder service time,
correction return, backlog and deadlines. Time is in integer nanoseconds;
simultaneous events keep insertion order. Unknown fields and invalid or
unordered arrivals are rejected. The result JSON has admission outcomes,
latency samples, mean and p99 latency, deadline misses (completed misses
separately from the total over offered work, which counts rejected and
unserved rounds), maximum backlog and a timestamped backlog series.

## Policies

- `static`: the configured first decoder and slot own the whole device; all
  contexts go through it, without QShell timing admission.
- `generic`: one exclusive decoder per compatible slot, first fit; requests
  are rejected once slots run out.
- `qshell` and `qshell-timeshare`: the admission planner and datapath model.
- `qshell-fallback`: adds an independent, schema-compatible
  `fallback_service`. Either one `fallback_trigger_round` for every context,
  or `fallback_on_predicted_miss`, which estimates each round's completion
  from the active service's busy state and queue and switches to the
  pre-admitted spare when it would reach the deadline. Fallback activates
  through the reference model at a round boundary.

Both baselines use the same event and decoder timing but leave out QShell
dispatch and return overhead. Compact regression workloads may also declare one
`primary_failure_round`; the paper experiments do not. Heterogeneous traces,
stochastic workloads and a decoder-reliability model are not covered.

## Results

| Output | Contents |
| --- | --- |
| `qshell-evaluation-fixture-results` | One regression workload through static, generic, qshell and qshell-timeshare, plus the fallback fixture; scenarios, raw results and `results.json`. Also a flake check. |
| `qshell-paper-evaluation-results` | RQ4–RQ6: low, nominal and overload through all five policies, routing and fallback sweeps; scenarios, raw results, `plot-data/{dynamic,backlog,routing}.json`, `results.json`. |
| `qshell-evaluation-figures` | Dynamic latency, deadline-miss, overload-backlog and routing/fallback PDFs under `figures/`, from the paper bundle. |

Build each with `nix build .#<output>`. The plotting style is a QShell copy in
`tools/evaluation/`; the paper repository is not read or changed.

## Paper workloads

All values are synthetic model inputs, not measurements of a deployed decoder
or hardware, and are not fitted to earlier plots.

- 64 contexts of 32 one-microsecond rounds, 1 µs deadline per round. Request
  spacing is 6.4 µs (low), 3.2 µs (nominal) and 1.6 µs (overload): about
  0.5×, 1× and 2× the peak active-context demand of the fixed ten-slot V80.
- Decoder: synthetic surface-code d9 union-find service, 160 ns latency and a
  non-pipelined 160 ns service interval. Peer 16 ns, dispatch 8 ns, return
  6 ns.
- Static has a 2,048-record whole-device input buffer; the others keep the
  contract's four-record queue.
- Fallback: an independently reserved d9 spare with the same code, problem
  size, decoder and quality classes, latency and interval.
- Routing sweep: ten-slot cap, one-record route queues, synchronous 800 ns
  rounds, which can overcommit a service shared by six contexts. Predicted-miss
  fallback moves an affected route to its spare; the unprotected policy keeps
  it on the primary. The left panel shows admitted contexts over all requested
  ones (the cost of reserving spares), the right one deadline satisfaction of
  admitted work. Completed-work p99 is only in the raw JSON.

The checks enforce round conservation, identical decoder contracts, nonempty
backlog and latency fields, complete dynamic and routing matrices, the fixed
routing capacity, actual predicted fallback activations, zero admitted-work
misses with fallback and admitted-work misses without it.

## macOS

The evaluator also builds without Coyote, drivers, RTL and Xilinx tools. On
`aarch64-darwin` the three outputs above and `nix run .#qshell-evaluate` work
natively; the rest of QShell is Linux-only.
