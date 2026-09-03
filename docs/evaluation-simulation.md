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
`qshell-fallback` scenario supplies an independent, schema-compatible
`fallback_service` contract. It may declare either one workload-level
`fallback_trigger_round` or `fallback_on_predicted_miss`. The explicit trigger
applies the same round boundary to every generated context. Predicted-miss mode
uses the active service's live busy state and queued-record count to estimate
completion before accepting each round; it switches to the pre-admitted spare
when that completion reaches the deadline.
Both paths activate fallback through the reference model at a legal round
boundary. Programmatic traces may still select one explicit boundary per
context. Compact regression workloads may also declare one
`primary_failure_round`, but the paper experiments do not use deterministic
service failure. General heterogeneous traces, stochastic workload generation,
and a decoder-reliability model remain outside this evaluation slice.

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
The representative service is explicitly identified as Helios d9, matching the
distance that can use the scenario's ten-slot V80 cap. Pending direct
measurements, it uses a modeled 160 ns decoder latency, near the public Helios
d9 phenomenological-noise mean at `p=0.001`, and a conservative non-pipelined
160 ns service interval. The 16 ns peer, 8 ns dispatch, and 6 ns return
components also remain modeled inputs until FPGA evaluation replaces them.
Static uses an explicit 2,048-record whole-device input buffer; the other
policies retain the service contract's four-record queue. Fallback is an
independently reserved `helios-d9-spare` with the same surface-code identity,
d9 problem size, union-find/bounded classes, schemas, 160 ns latency, and 160 ns
service interval. No faster decoder is assumed. These are checked experiment
assumptions, not values fitted to prior plots or hardware measurements.

The package also produces fixed-capacity routed-context and paired
with/without-fallback sweeps. Every routing point retains the ten-slot V80 cap.
The routing workload uses one-record route queues and synchronous 800 ns round
spacing, which can overcommit a Helios shared by six admitted contexts even
though each round retains its 1 us deadline. Predicted-miss fallback moves an
affected route to its pre-admitted spare; the unprotected policy leaves it on
the congested primary. The routing figure's left panel reports admitted-context
fraction over all requested contexts, exposing spare-reservation cost. Its
right panel reports deadline satisfaction among admitted work, isolating
runtime protection without hiding admission because admission is shown
separately. Completed-work p99 remains available only in raw JSON. Nix checks
enforce round conservation, identical decoder contracts, nonempty backlog and
latency fields, the complete dynamic and routing matrices, fixed routing
capacity, actual predicted fallback activations, zero admitted-work misses with
fallback, and admitted-work misses without it.

`qshell-evaluation-figures` uses the QShell-owned copy of the paper plotting
style in `tools/evaluation/` to render four PDFs directly from the immutable
bundle:

```sh
nix build .#qshell-evaluation-figures
```

The output contains dynamic latency, deadline-miss, overload-backlog, and
routing/fallback figures under `figures/`. This plotting path is self-contained
in QShell and neither reads nor modifies the separate paper repository.

## Frozen Stim shard runner

`qshell-evaluation-shard-runner` materializes and executes the frozen d3/d9
sampling contract independently of the synthetic workload simulator above. A
publication plan selects one of these base schedules:

| Campaign | Shards | Shots per shard | Total shots | First seed |
| --- | ---: | ---: | ---: | --- |
| replay | 10 | 100,000 | 1,000,000 | `0x515348454c4c0000` |
| LER | 10 | 2,500,000 | 25,000,000 | `0x515348454c4c1000` |

Seeds increase by one within each schedule. The versioned contract in
`contracts/evaluation-shard-schedules.json` also reserves replay extension
seeds `0x515348454c4c0100`--`0x515348454c4c01ff` and LER extension seeds
`0x515348454c4c1100`--`0x515348454c4c11ff`. Extensions are absent by default
and must be predeclared with `--extension-shards` when the immutable plan is
created. Base, extension, and smoke namespaces are pairwise disjoint. The
runner rejects the schedule unless its exact SHA-256 is
`0e8dd18251e78f51690207ce146589da93786731e7b396f1dcf65b7545a20155`.

Creating a plan performs no sampling or decoding:

```sh
nix run .#qshell-evaluation-shard-runner -- plan \
  --campaign replay --distance 3 --output replay-d3.json
nix run .#qshell-evaluation-shard-runner -- plan \
  --campaign ler --distance 9 --output ler-d9.json
```

`--smoke` selects two four-shot shards from a separate campaign-specific seed
range. A smoke plan is marked `mode: smoke`, cannot request extension shards,
and is not publication evidence.

### Provider and resume boundary

A run requires three executable providers: `stim`, `reference`, and
`decoder-results`. Each provider implements
`qshell-evaluation-provider/v1`, creates an output directory containing a
`manifest.json`, and accepts these arguments:

```text
--stage STAGE --request REQUEST.json --output OUTPUT
[--stim-manifest STIM/manifest.json]
[--reference-manifest REFERENCE/manifest.json]
```

The Stim provider receives the exact seed, shot count, circuit, distance,
noise, and deadline contract in the shard request. The reference provider also
receives the completed Stim manifest. The decoder-result provider receives both
the Stim and reference manifests. This boundary is intended to orchestrate the
versioned Stim trace, reference-prediction, and decoder-outcome producers; the
runner does not reinterpret decoder-native mappings.

```sh
nix run .#qshell-evaluation-shard-runner -- run \
  --plan replay-d3.json --workspace replay-d3-run \
  --stim-provider ./stim-provider \
  --reference-provider ./reference-provider \
  --decoder-results-provider ./decoder-results-provider
```

Provider executables are bound by exact byte hash. After each successful stage,
the runner atomically updates `shards/<shard-id>/manifest.json` with every
regular output file's size and SHA-256, a canonical tree hash, upstream input
hashes, and the current stage boundary. Repeating the same command verifies and
skips completed stages. It rejects changed plans, providers, requests, prior
stage files, symbolic links, or hash-invalid manifests. `--max-shards` and
repeatable `--shard` selections support bounded runs; `status
--require-complete` verifies the complete workspace.

The runner neither requests, accepts, derives, nor emits hardware completion
timing. Every plan and run manifest records this explicitly. Complete-correction
timing must come from a separate measured timing contract and be joined later;
functional decoder results are never converted into invented FPGA latency.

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
