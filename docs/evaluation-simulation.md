# Trace-driven evaluation simulation

`qshell-evaluate` is a deterministic discrete-event simulator for workload-level
QShell evaluation. It reuses the host admission planner and executable datapath
reference model; it does not simulate RTL timing or replace FPGA measurements.
Measured platform and decoder values enter through a versioned scenario file.

Scenario format 1 supports both the original homogeneous, regular synthetic
workload and an explicit event workload referenced by a trace manifest. The
engine models request admission, service placement or sharing, peer and shell
transit, bounded record queues, decoder service time, trusted correction return,
backlog, and deadline accounting. Results are stable JSON containing admission
outcomes, latency samples, mean and p99 latency, deadline misses, maximum
backlog, and (for explicit traces) stable event/sample/patch associations.

Run the checked fixture with the Nix-packaged executable:

```sh
nix build .#qshell-host
result/bin/qshell-evaluate tests/fixtures/evaluation/basic.json result.json
```

## Stim memory traces

`qshell-stim-trace` is a Nix-packaged generator and validator using Stim from
the flake's locked Nixpkgs (currently Stim 1.15.0). The checked smoke corpus is
available directly as `qshell-stim-evaluation-trace`:

```sh
nix build .#qshell-stim-evaluation-trace
jq . result/manifest.json
jq . result/evaluator-result.json
```

To generate another small corpus, use the versioned configuration and manifest
schema:

```sh
nix run .#qshell-stim-trace -- generate \
  --config tests/fixtures/evaluation/stim-memory-config.json \
  --output trace
nix run .#qshell-stim-trace -- validate \
  --manifest trace/manifest.json \
  --schema contracts/evaluation-trace-manifest.schema.json \
  --expected-stim-version 1.15.0
nix run .#qshell-evaluate -- trace/scenario.json trace/result.json
```

Manifest format 1 freezes this first public boundary:

- the circuit is `surface_code:rotated_memory_z`, with d3 or d9 and
  `rounds = distance`;
- all four Stim circuit-level noise probabilities are exactly `0.001`;
- one sampled Stim shot is one complete distance-round decoder window;
- one memory patch maps one-to-one to a persistent QShell context and logical
  qubit;
- each event carries an absolute arrival and an absolute deadline exactly
  1000 ns later, and completion at or after that deadline is late;
- detector and observable samples are shot-major, bit-packed bytes with detector
  or observable index 0 in the least-significant bit; unused high bits are zero.

The manifest records the exact Stim version, canonical configuration hash,
circuit and detector-error-model text, detector coordinates, dimensions,
per-shard seeds, every artifact size/SHA-256, and every event slice SHA-256. The
packaged smoke corpus also carries `SHA256SUMS` for its manifest, scenario,
schema, evaluator result, and artifacts. The
validator checks the JSON schema, regenerates the declared circuit and DEM,
replays each pinned-seed sample, checks bit padding and all hashes, and requires
that every shot is associated with exactly one event. The small checked fixture
uses four shots from each of the first two replay seeds
`0x515348454c4c0000` and `0x515348454c4c0001`; it is a regression corpus, not
the publication-scale corpus.

Manifest format 2 is additive; format-1 generation and validation remain
supported. It removes corpus-sized JSON arrays. Event rows use the fixed
little-endian record `(round_id: u32, arrival_ns: u64)` in one binary artifact;
deadlines remain exactly `arrival_ns + 1000`. Each shard binds exactly one
patch and occupies one contiguous event-row range. Sample and event IDs are
then derived from `(shard_id, shot_index)`, and detector, observable, event, and
prediction byte offsets are multiplication rules frozen in the manifests.
Consequently identity and coverage validation needs only current-row and
shard metadata, not a corpus-wide ID set.

Every format-2 per-shot artifact records exact rows, bytes per row, total bytes,
whole-file SHA-256, and canonical 4,096-row chunks with row/byte offsets, sizes,
and SHA-256. Stim sampling, deterministic replay, PyMatching decoding, and
prediction replay all use that same fixed 4,096-shot batch. Files are hashed
and compared incrementally; only bounded circuit, DEM, coordinate, and compact
configuration artifacts may be loaded as metadata. The compact generation
configuration likewise has one regular arrival schedule per shard/patch rather
than one object per shot.

The checked d3/d9 bundles and the explicit 100,000-shot peak-memory gate are:

```sh
nix build .#qshell-stim-reference-format-2-d3
nix build .#qshell-stim-reference-format-2-d9
nix build .#checks.x86_64-linux.stim-trace-reference-format-2-d3
nix build .#checks.x86_64-linux.stim-trace-reference-format-2-d9
nix build .#checks.x86_64-linux.stim-trace-reference-format-2-memory
```

The memory gate covers trace generation/replay and reference
generation/replay, rejects any format-2 `Path.read_bytes` use, and enforces a
192 MiB process peak for 100,000 shots. Format-2 artifacts are the scalable
producer/reference boundary; the current C++ explicit-scenario evaluator keeps
its format-1 smoke input until its separate streamed consumer is integrated.

An explicit scenario uses only `{"trace_manifest": "manifest.json"}` in its
`workload`. The path is relative to the scenario. The evaluator keeps detector
and observable payloads opaque, but emits the `trace_id` plus raw event rows
carrying `event_id`, `sample_id`, `patch_id`, context, QShell window/round ID,
arrival, deadline, completion, latency, terminal status, and deadline result.
Here `round_id` sequences complete decoder windows; it does not split a Stim
shot into its physical measurement rounds.

### Reference decoding and logical-failure joins

`qshell-stim-evaluation` supplies the separate correctness boundary. Its
PyMatching 2.3.1 package is built from a pinned source archive and the exact
Stim revision embedded by that release. Reference manifests record both source
identities, the regenerated matching detector-error model, packed observable
predictions, dimensions, and per-shard associations. Format 1 retains
per-event slice hashes; format 2 replaces its prediction array with the
fixed-record streams and bounded integrity chunks described above. The checked,
self-contained smoke bundles are:

```sh
nix build .#qshell-stim-reference-d3
nix build .#qshell-stim-reference-d9
nix build .#checks.x86_64-linux.stim-reference-ler-d3
nix build .#checks.x86_64-linux.stim-reference-ler-d9
```

The original five strict format-1 schemas continue to define inline
reference-prediction, decoder-mapping, decoder-outcome,
complete-correction-timing, and logical-metric artifacts. Additive format-2
schemas retain the artifact-backed reference manifest and place decoder
outcomes and complete-correction timings in canonical NDJSON streams with exact
row/file sizes, whole-file SHA-256, and bounded 1 MiB chunk hashes. Decoder
owners provide mapping and outcome artifacts; QShell neither invents a
Helios/MicroBlossom mapping nor interprets native correction payloads. A mapping
binds exact circuit, detector-error-model, detector-coordinate, dimension, and
packing hashes and carries opaque, checksummed detector-input and
correction-output maps. Outcomes bind that mapping and express native
corrections in Stim observable order.

Every join requires an exact one-to-one match on the stable tuple
`(event_id, sample_id, patch_id, context_id, round_id)` and is independent of
producer row order. Format-2 joins use bounded batches and disk-backed identity
indexes rather than corpus-wide Python maps; output rows always follow the
trace's manifest-shard/shot order. Timing starts when the final syndrome for the
complete Stim window is available and ends only when the complete correction
is usable. A completion at `arrival_ns + 1000` or later is late; a first beat
does not count as completion.

The metric report keeps intrinsic decoder LER (decoded outcomes only) separate
from reference PyMatching LER and from operational failures. Operational
failure is the per-event set union of intrinsic logical error, lateness,
rejection, and drop. It reports all intersections and the 16 exclusive flag
combinations, so overlapping causes are never added as percentages. Every rate
retains integer failures/trials and carries the sole publication interval: a
deterministic, 80-decimal-digit, two-sided 95% Wilson score interval with
`z=1.959963984540054`. No alternate publication interval is emitted. The d3/d9
check fixtures use a clearly labeled contract-test mapping to exercise joins
and accounting only; they are not evidence for either hardware decoder.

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

## Immutable decoder-result bundles

`qshell-paper-result-bundle` joins one versioned Stim trace with its reference
observable predictions, decoder outcomes, and complete-correction timings. It
also requires separate version-marked build and runtime provenance documents.
Format-1 inputs retain their original inline compatibility path. Format-2
inputs use the streamed Stim trace and reference manifests plus streamed
decoder-outcome and complete-correction-timing manifests. Their content
identities, fixed-record or NDJSON chunk layouts, whole-file hashes, and exact
one-to-one joins on `(event_id, sample_id, patch_id, context_id, round_id)` are
all rechecked. The schemas are inputs to the aggregator and are copied
byte-for-byte into the result; the aggregator does not rewrite their
definitions.

```sh
nix run .#qshell-paper-result-bundle -- build \
  --trace-manifest trace/manifest.json \
  --reference-predictions reference/manifest.json \
  --decoder-outcomes decoder-outcomes.json \
  --correction-timings correction-timings.json \
  --build-provenance build-provenance.json \
  --runtime-provenance runtime-provenance.json \
  --output result-bundle
nix run .#qshell-paper-result-bundle -- validate --bundle result-bundle
```

The output contains `raw.json`, `raw.csv`, `aggregate.json`, `aggregate.csv`,
exact copies of the consumed manifests, schemas, declared payloads and
provenance documents, a content-identified `manifest.json`, and a sorted
`SHA256SUMS` covering every file except the checksum inventory itself. In a
format-2 bundle, `raw.json` is a compact manifest for canonical NDJSON under
`raw/` rather than a corpus-sized event array. The join uses a default
4,096-row memory batch; `--chunk-rows` can lower that bound for validation
without changing output bytes. Builds refuse to overwrite a nonempty directory
and serialize no timestamps or host paths, so identical evidence produces
identical bytes.

Intrinsic LER uses only events with a decoded observable prediction. Reference
LER and operational late/rejected/dropped rates retain their explicit integer
numerators and denominators. Every binomial metric carries the same authoritative,
deterministic 80-decimal-digit two-sided 95% Wilson score interval as the Stim logical-metric
report, using the recorded `z=1.959963984540054`. Bundle validation recomputes
that interval from the retained integer counts and rejects alternate interval
surfaces. Operational failure is computed event by event as the set union of
intrinsic logical error, lateness, rejection, and drop. The bundle
retains intersections and all sixteen exclusive cause combinations; it never
adds cause probabilities. Completion exactly at the absolute 1000 ns deadline
is late.

The tiny four-event fixtures deliberately overlap one logical failure with one
late completion, so the set-union count differs from the sum of cause counts.
They check format-1 compatibility, deterministic format-2 bytes across join
batch boundaries, stable trace ordering, exact Wilson endpoints, provenance
retention, complete checksums, and rejection of corrupt chunks, duplicate or
mismatched identities, and inconsistent timing. A separate 100,000-row check
enforces the bounded join-memory ceiling:

```sh
nix build .#checks.x86_64-linux.paper-result-bundle
nix build .#checks.x86_64-linux.paper-result-bundle-format-2
nix build .#checks.x86_64-linux.paper-result-bundle-format-2-memory
```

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

Seeds increase by one within each schedule. The LER base is fixed at exactly
25,000,000 shots; it is not adaptively shortened or expanded in place. The
versioned contract in `contracts/evaluation-shard-schedules.json` also reserves
replay extension seeds `0x515348454c4c0100`--`0x515348454c4c01ff` and LER
extension seeds `0x515348454c4c1100`--`0x515348454c4c11ff`. Extensions are
absent by default and must be predeclared with `--extension-shards` when the
immutable plan is created. Additional LER publication shots may come only from
its existing 2,500,000-shot extension shards in that reserved range. Base,
extension, and smoke namespaces are pairwise disjoint. The runner rejects the
schedule unless its exact SHA-256 is
`0e8dd18251e78f51690207ce146589da93786731e7b396f1dcf65b7545a20155`.

Creating a plan performs no sampling or decoding. The byte-frozen schedule and
seed plans remain format 1 so their published identities do not change; the
provider, request, shard-checkpoint, and run manifests use format 2.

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
`qshell-evaluation-provider/v2`, creates an output directory containing a
format-2 `manifest.json`, and accepts these arguments:

```text
--stage STAGE --request REQUEST.json --output OUTPUT
[--stim-manifest STIM/manifest.json]
[--reference-manifest REFERENCE/manifest.json]
```

The Stim provider receives the exact seed, shot count, circuit, distance,
noise, and deadline contract in the format-2 shard request. The reference
provider also receives the completed Stim provider manifest. The decoder-result
provider receives both the Stim and reference provider manifests. Every
provider manifest inventories exactly one shot-indexed JSONL stream plus any
opaque artifacts using whole-file and bounded 1 MiB chunk hashes. It carries
only row counts and artifact descriptors: event, prediction, and outcome arrays
must not be embedded in any request, provider, checkpoint, or run manifest.
This narrow boundary orchestrates versioned Stim trace, reference-prediction,
and decoder-outcome producers without reinterpreting decoder-native mappings.

```sh
nix run .#qshell-evaluation-shard-runner -- run \
  --plan replay-d3.json --workspace replay-d3-run \
  --through reference \
  --stim-provider ./stim-provider \
  --reference-provider ./reference-provider \
  --decoder-results-provider ./decoder-results-provider \
  --jobs 4
```

`--through` accepts `stim`, `reference`, or `decoder` and defaults to
`decoder`, preserving the complete three-stage behavior. All three provider
executables remain required and are bound by exact byte hash before a workspace
is created, even when the selected boundary does not execute a later provider.
The selected boundary is not part of the run identity. A later invocation with
the same plan, workspace, and provider bytes can therefore advance the same
`run_id` from `--through reference` to `--through decoder`; provider drift is
rejected before execution.

`--jobs` (also accepted as `--max-concurrency`) is stored in the immutable run
identity and is hard-limited to 32. Independent shards run concurrently, while
the selected providers for one shard remain dependency ordered. Resuming a run
with a different limit is rejected. `--dry-run` atomically materializes and
validates the format-2 workspace and selected constant-size requests without
invoking a provider; it is not evaluation evidence. For example, adding
`--max-shards 1 --dry-run` to the command above exercises one exact 100,000-shot
replay request without creating any per-shot rows.

A provider writes only to a stage-local partial directory. The runner verifies
its format-2 identity, request/upstream bindings, complete file inventory,
JSONL row count and syntax, whole-file hashes, and every bounded chunk before
atomically promoting that directory and checkpointing
`shards/<shard-id>/manifest.json`. Repeating the same command verifies and skips
stages already complete through the selected boundary; an interrupted partial
stream is discarded and regenerated without touching prior checkpoints. A
reference-bound run leaves each shard at `reference-complete`, keeps the
`decoder-results` descriptor `null`, and creates no decoder-result directory.
It does not synthesize a placeholder outcome. The status command distinguishes
the requested stage boundary from final run completion:

```sh
nix run .#qshell-evaluation-shard-runner -- status \
  --workspace replay-d3-run --through reference
```

Its JSON reports `stage_complete` for the selected boundary, `run_complete` for
all three stages, and per-stage progress in `stage_completion`.
`--require-complete` continues to require final decoder-result completion. The
runner rejects changed plans, providers, concurrency limits, requests, provider
manifests, prior stage files, symbolic links, extra files, or hash-invalid
streams. `--max-shards` and repeatable `--shard` selections support bounded
runs.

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
