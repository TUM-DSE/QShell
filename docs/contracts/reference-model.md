# QShell QS0 state and reference model

`qshell::model::reference_model` is the deterministic scoreboard for later router, scheduler, and correction-return RTL. It models policy already admitted by software; it does not perform deadline admission or decode payloads.

## Service state

A service endpoint is usable only when it is registered, available, not quarantined, and has nonzero record, stream, record-beat, and service-interval bounds. A service is either exclusive with exactly one admitted stream or bounded-sharing with an explicit maximum stream count. Queue overflow rejects the candidate record without changing round or sequence state, which corresponds to ready/valid backpressure in hardware.

Each route capability owns a FIFO of complete records. A service schedules the heads of eligible route FIFOs with deterministic record round robin, preserves order within each route/context, and never interleaves beats from different records. The scheduler cursor advances only after choosing a complete record. A queued record retains the decoder endpoint stamped when it was admitted, so later route changes cannot reorder it onto a new endpoint.

For admitted streams `n`, records per stream `q`, maximum record beats `b`, conservative service interval `p`, and fixed scheduler latency `L`, `queue_delay_cycles` returns `(n*q - 1) * (max(b,p) + G) + L` with checked arithmetic. `L = 6` shell cycles for both shared and exclusive policies; `G = 3` non-payload turnaround cycles per preceding record. Thus a queued one-beat record has a four-cycle start interval, not one cycle. Directed RTL tests measure six cycles from complete-record acceptance to first external transfer and four cycles between queued single-beat transfers; long records retain beat II1. The host applies the bound to exclusive routes too: dedicated service does not imply zero buffering or zero latency, and its own queued records still count.

Each route has a local registered RAM command, bounded command/response credits and four-beat elastic prefetch storage. Service arbitration consumes prefetched payload rather than controlling RAM addresses. Generation/availability checks still authorize external publication; flush or retirement invalidates compact tokens, not inaccessible payload. `L` starts at final input-beat acceptance: incomplete input-record acquisition and upstream stalls are not hidden in this term. Downstream readiness/service progress must satisfy `p`; arbitrary stalls or unavailable services do not have a finite completion bound. The dispatcher rejects records exceeding installed `b`. Zero or overflowing bounds are rejected rather than silently weakening admission.

## Ownership and whole-path timing

Ownership lookup is not included in the scheduler constants above. The RTL directory retains complete capability/round/generation tags, performs registered route-local matching and banked record reads, and rejects ambiguous matches. Measured uncontended public query latency is three cycles for a miss and seven for a hit (28 ns at the unchanged 250 MHz resident clock), independent of the selected retained-record position. The directory's seven-cycle hit interval is not a bound on acquisition arbitration. A continuously offered eight-record ingress stream, randomized correction launch phases and bounded output stalls measured up to16 cycles from query-valid to response without management, and19 with one concurrent stage command (two-route/four-owner model fixture,64 phase/seed cases). Each query must respond before the offered traffic drains. These are measured component cases, not a universal composed admission bound. Queries win over new ingress at idle, capture, discard and output boundaries, including stalled input/output; intervening validation/commit states finish without external readiness. Thus continuous ingress cannot repeatedly leapfrog an outstanding query. Higher-priority management/retirement and arbitrary transport stalls require an explicit bounded interference/progress policy; continuous management is not assigned a fictitious finite bound. Queries and release scans acquire a stable record boundary and exclude ingress mutations and ownership read/modify/write while holding the memory port.

The host admission inputs `fleet.shell.dispatch_cycles` and `fleet.shell.return_cycles` must describe the selected composed artifact's **complete** dispatcher and validation/frame/return path. Seven lookup cycles alone are not a valid `return_cycles` value. Route-change publication adds one local command cycle at a binding-change boundary; steady-state payload capture separates sampling from handshake publication without adding a cycle. Scheduler startup, queue turnaround and beat throughput remain the independently measured values above. End-to-end measurements and physical qualification of each composed artifact are still required; these component measurements do not establish the strict sub-microsecond deadline or a peer-inclusive bound. Management must remain outside the admitted round-time path or have an explicitly included bounded interference policy. Frame-context release instead uses registered full-context route-liveness matches and a registered reduction, without consuming the ownership RAM port or blocking unrelated ingress, queries or correction acceptance. Paired64-case traffic/phase/seed tests measure identical query latency with and without a held unrelated release; release valid-to-response is at most two cycles in those traffic-only cases and17 with concurrent stage-command arbitration. The latter is not a universal bound on arbitrary management traffic. A disabled route remains live with its immutable context until FENCE has checked drained queues, retired correction authority and invalidated all retained owners atomically. Positive release therefore requires the target lifetime already fenced. Route configuration/reuse stays excluded until the release response completes, even when enforcement is inactive; reset cancels the response. This is a bounded release predicate, not permission to hide the remaining route-configuration scans or repeated higher-priority management interference in a seven-cycle query bound.

## Route state

A route installation is atomic and binds:

- immutable capability, context, producer, and correction endpoint IDs;
- active decoder endpoint and nonzero generation;
- syndrome and correction schemas;
- exact initial round ID;
- admitted correction output-window rounds; and
- a nonzero per-route record queue limit bounded by the service queue.

Legal transitions are:

```text
absent --install--> active
active --stage(endpoint)--> active+pending(planned)
active --install-fallback(endpoint,generation)--> active+fallback
active+fallback --trigger while idle--> active(fallback, version+1)
active+fallback --trigger while round open--> active+pending(fallback)
active+pending --accepted syndrome EOR--> active(new endpoint, version+1)
active+pending --cancel--> active
active --remove while no round is open--> disabled
any --reset epoch--> absent
```

Installing a duplicate/zero capability, targeting an unavailable service, removing an open round, or staging/triggering at version `0xffffffff` fails without changing state. Fallback installation reserves the candidate endpoint's admitted stream capacity but never activates it. Explicit, latency, unavailable, quarantined, and generation-change triggers all use the same pending/commit operation. A trigger while no round is open commits at that already-safe boundary; a trigger during a round waits for its accepted EOR. A stale or unhealthy fallback fails closed, repeated identical triggers are idempotent, and fallback-derived commits consume the one-shot candidate.

## Syndrome transition

An accepted syndrome must match class, capability, enabled state, route-version zero, producer, zero destination, context, schema, exact round, and exact sequence. The active service must be usable and have queue space. The first accepted record captures ownership. Every forwarded record is stamped with that decoder destination and active version.

Only an accepted record carrying `END_OF_ROUND` closes an open round. It retains ownership for correction validation, advances round modulo 2^32, resets sequence, and then commits a pending endpoint/version/generation with its reason. Thus staging or triggering before or during a round cannot split ownership. Queued records and delayed corrections retain their pre-commit endpoint/version identity.

## Correction transition

A correction is accepted only against a retained `(capability, round, version)` ownership entry. Context, producing decoder, destination, correction schema, and exact correction sequence must match. `END_OF_ROUND` closes correction output; subsequent records are duplicates. Entries displaced beyond `output_window_rounds + 1` are stale. No correction mutates another route or any Pauli-frame state in QS0.

## Counters and reset

The model counts accepted/rejected syndrome and correction records, route commits, and queue overflows. `reset_epoch()` clears services, routes, ownership, per-route queues, scheduler cursors, counters, and identifier-reuse state. Later RTL counters may add detail but must preserve these scoreboard-visible outcomes.

## Decoder contract

[`contracts/decoder-contract.schema.json`](../../contracts/decoder-contract.schema.json) fixes catalog fields for QEC compatibility, placement/provenance, resources, auxiliary resources, stream schemas, context and queue models, timing/output window, and lifecycle behavior. Fixture contracts are integration examples, not measured production admission certificates; final artifacts must replace conservative fixture timing/resource values with validated packaged metadata.
