# Evaluation simulation

`qshell-evaluate` is a discrete-event simulator for workload studies. It uses the real admission planner and the [reference model](reference-model.md). It does not simulate RTL timing and does not replace measurements. Platform and decoder numbers come from a scenario file.

A scenario has one decoder service and a regular trace of rounds from many contexts. The simulator models admission, placement or sharing, transit, bounded queues, decoder service time, correction return, backlog and deadlines. Its JSON output has admission outcomes, latency samples, mean and p99 latency, deadline misses and the backlog over time. Times are integer nanoseconds and results are deterministic.

```sh
nix run .#qshell-evaluate -- tests/fixtures/evaluation/basic.json result.json
```

| Policy | Behavior |
|---|---|
| `static` | one fixed decoder on the whole device takes every context, without admission |
| `generic` | one exclusive decoder per free slot, first fit |
| `qshell` | QShell admission and datapath model |
| `qshell-timeshare` | as `qshell`, sharing services between contexts |
| `qshell-fallback` | as `qshell`, with a reserved spare decoder |

`static` and `generic` leave out QShell's dispatch and return cost. A fallback scenario switches to the spare at a fixed round or when the active service would miss the deadline, always at a round boundary.

## Paper results

```sh
nix build .#qshell-paper-evaluation-results
nix build .#qshell-evaluation-figures
```

The first runs low, nominal and overload workloads through all five policies and writes scenarios, raw results, `plot-data/` and `results.json`. The second draws four PDFs under `figures/`.

Each workload has 64 contexts of 32 rounds with a 1 µs deadline. Requests are 6.4, 3.2 or 1.6 µs apart, about 0.5×, 1× and 2× what ten V80 slots can carry. The decoder is a synthetic d9 union-find service with 160 ns latency and service interval. Peer (16 ns), dispatch (8 ns) and return (6 ns) costs are model inputs, not measurements.

`nix build .#qshell-evaluation-fixture-results` runs a small regression workload; it is also a flake check. These outputs also build on `aarch64-darwin`.
