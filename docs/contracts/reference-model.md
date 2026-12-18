# QShell QS0 state and reference model

`qshell::model::reference_model` is the deterministic scoreboard for later router, scheduler, and correction-return RTL. It models policy already admitted by software; it does not perform deadline admission or decode payloads.

## Service state

A service endpoint is usable only when it is registered, available, not quarantined, and has nonzero record, stream, record-beat, and service-interval bounds. A service is either exclusive with exactly one admitted stream or bounded-sharing with an explicit maximum stream count. Queue overflow rejects the candidate record without changing round or sequence state, which corresponds to ready/valid backpressure in hardware.

Each route capability owns a FIFO of complete records. A service schedules the heads of eligible route FIFOs with deterministic record round robin, preserves order within each route/context, and never interleaves beats from different records. The scheduler cursor advances only after choosing a complete record. A queued record retains the decoder endpoint stamped when it was admitted, so later route changes cannot reorder it onto a new endpoint.

For admitted streams `n`, records per stream `q`, maximum record beats `b`, conservative service interval `p`, fixed startup `L`, and per-record issue gap `g`, `queue_delay_cycles` returns `(n*q - 1) * max(b+g,p) + L` with checked arithmetic. The optional gap defaults to zero for callers modelling other schedulers; QShell host admission explicitly supplies it. Current shared-path constants are `L = 9`, `g = 3`; exclusive-path constants are `L = 4`, `g = 1`. These include the local registered request cut and the slot request link (one relay stage plus the edge buffer, two cycles). Dedicated admission includes its own backlog, not a zero-cycle queue exemption. The scheduler-core test measures startup 6/1 cycles and single-beat record intervals 4/2 cycles for shared/exclusive policies; the local cut contributes another startup cycle and the slot request link two more. Multi-beat records can sustain one beat per cycle, while full registered-credit recovery may insert a bounded bubble. The per-record gap is charged on every record ahead, rather than incorrectly adding only a larger startup constant. The dispatcher enforces the installed record-beat bound. Invalid or overflowing bounds, including `b+g` overflow, are rejected.

Dispatch and return timing remain separately supplied by the operator's `shell_state` profile. They must be calibrated for the deployed slot count, framing/schema, and return acquisition scan, excluding the scheduler/request cut already charged above. Evaluation fixtures are illustrative input profiles, not hardware calibration. See [slot pipeline accounting](../slot-pipelining.md) for the actual RTL boundaries and measured profile scope.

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
