# QShell resident control mailbox

QShell control ABI `qshell-control` occupies Coyote's generic 4 KiB resident-service control page. All registers are little-endian 64-bit AXI4-Lite words. This page transports the validated control header and current bodies in `abi/qshell-abi.json`; it is not a second set of untyped route registers.

## Register map

| Offset | Access | Meaning |
|---:|:---:|---|
| `0x000` | RO | identity `QSC1` (`0x0000000031435351`) |
| `0x008` | RO | ABI version, command bytes, response bytes, and object-slot dimensions |
| `0x010` | RO | mailbox state, response-valid, quiesce/fault/object-valid bits, reset generation |
| `0x018` | WO | submit doorbell: bit 63 plus command byte length in bits 15:0 |
| `0x020` | WO | response acknowledgement: bit 63 plus request ID in bits 31:0 |
| `0x028` | RO | result code, response byte length, echoed request ID |
| `0x030` | RO | committed route capability/version summary |
| `0x038` | RO | latest coherent snapshot generation |
| `0x100–0x13f` | RW while idle | eight-word command staging bank |
| `0x180–0x1bf` | RO | stable eight-word response bank |

Unmapped or state-invalid accesses return AXI `SLVERR`. The page does not alias through the rest of Coyote's shell BAR.

## Transaction protocol

1. Privileged software validates identity, ABI version, and 64-byte bank sizes.
2. It confirms that the mailbox is idle.
3. One kernel-serialized Coyote batch writes all eight staging words and the doorbell last.
4. QShell enters `EXECUTE`, validates the full control header and exact opcode body, and either atomically commits a complete shadow object or leaves live state unchanged.
5. QShell enters `DONE`. Result metadata and all response words remain stable; staging and another doorbell are rejected.
6. Software validates the echoed request ID, response length/header/opcode/version, and typed result.
7. A matching acknowledgement releases the response and returns the mailbox to idle. A mismatched acknowledgement fails and preserves the response.

Interrupted staging without a doorbell cannot change live state. The kernel's bounded batch serialization plus QShell's `DONE` ownership prevents privileged processes from interleaving command images or overwriting unread responses.

## Result codes

| Value | Meaning |
|---:|---|
| `0` | success |
| `2` | malformed header/framing |
| `3` | unsupported opcode |
| `4` | invalid typed body |
| `5` | object not found |
| `6` | conflicting live object |

Transport failures remain Coyote/kernel errors; service-specific failures use the result field above.

## Resident state boundary

The mailbox drives the resident dispatcher's authoritative route table; it does not keep a separate route shadow. Install, stage, read, remove, and reset operations complete only after the dispatcher returns a transactional response. Route operations serialize at a record-safe boundary, so a command may remain busy while an accepted record is being captured or delivered. The external register map, command layouts, result codes, and acknowledgement protocol remain unchanged.

The resident RTL has four logical route entries and a bounded service directory sized to the shell's application-region count. The currently packaged U280/V80 shells retain their proven one-region topology; the structural lifecycle and routing checks instantiate two region-backed slots. Every installed or staged decoder endpoint must resolve to one healthy, coupled, non-quarantined directory entry. Multiple capabilities and contexts may target an endpoint only under its installed scheduler policy. A staged owner becomes active, and its route version increments, only after the dispatcher accepts the route's end-of-round record. Each route can retain at most 16 closed-round owners, so `output_window_rounds` must be at most 15; larger installs fail with `invalid_body`. Readback reports committed route state, including the next expected round; the summary register reports the first enabled capability and active version.

`install_route_fallback` (`opcode 47`) stores an independently pre-admitted endpoint and captures its current nonzero service generation; it never changes the active endpoint. `remove_route_fallback` (`opcode 48`), `trigger_route_fallback` (`opcode 49`), and `cancel_route_change` (`opcode 50`) use a four-byte capability key. Explicit fallback trigger is idempotent while the same fallback-derived change is pending, conflicts with a different pending change, commits immediately when no round is open, and otherwise waits for accepted EOR. A fallback-derived commit consumes the one-shot candidate. Missing, unavailable, quarantined, generation-stale, capacity-invalid, or version-exhausted fallback state fails closed.

`read_route_binding` (`opcode 51`) returns a 48-byte complete transition view: capability; active endpoint, route version, and service generation; pending validity, endpoint, service generation, and reason; fallback validity, endpoint, and service generation; and the last committed endpoint, resulting route version, and reason. Planned `stage_route`, explicit fallback, latency threshold, active-service unavailable, active-service quarantined, and active-service generation change use generated reason values and one atomic commit operation. Route removal and epoch reset clear pending, fallback, and commit-provenance state. The host validates canonical zero fields for absent pending, fallback, and commit objects.

Unconfigured pass-through is available only before the first successful route install in an epoch. Once enforcement is active, removing the last enabled route does not reopen pass-through: ingress remains fail-closed while retained correction ownership remains usable. Only epoch reset returns both streams to the unconfigured path.

A successful `set_service_state` binds a previously unseen endpoint to the first unbound physical slot or updates the existing binding. Bindings remain stable until epoch reset; a new endpoint fails with `conflict` when the directory is full. The existing `available` and `quarantined` fields remain desired management state and reserved bits remain zero. Internally, each slot moves through empty, loading, resetting, healthy, quiescing, or faulty state. Physical Coyote decoupling overrides requested availability and increments the slot's independent service generation before traffic can resume. Generation exhaustion leaves the slot faulty until epoch reset rather than wrapping authority to zero.

`configure_service_scheduler` (`opcode 18`) installs a 24-byte policy keyed by endpoint: exclusive or bounded mode, maximum admitted streams, maximum records per stream, maximum record beats, and conservative service interval in shell cycles. `read_service_scheduler` (`opcode 19`) takes a four-byte endpoint key and returns that policy. All limits are nonzero; exclusive mode requires exactly one stream. Route installation enforces the admitted-stream and records-per-stream limits, and first-beat validation rejects records above the installed beat bound. The shared scheduler exports a conservative fixed latency of two shell cycles for admission calculations; exclusive bypass exports zero scheduler cycles. A newly bound endpoint reads back the fail-closed exclusive defaults `(1,1,1,1)` until explicitly configured. Policy updates require the endpoint's desired state to be unavailable and conservatively require an empty route table. A changed or first explicit policy advances the independent service generation; an identical unavailable policy is idempotent. Generation exhaustion and invalid/reserved fields fail without changing policy. Epoch reset clears explicit policy state.

`read_service_binding` (`opcode 58`) takes a four-byte endpoint key and returns one authoritative 16-byte live identity: endpoint, independent service generation, physical slot, lifecycle, desired available/quarantined flags, scheduler-configured state, and synchronized Coyote decouple state. All booleans and the reserved byte are canonical. This operation bootstraps the generation required by route installation and keyed telemetry; management must not infer generation from prior commands because scheduler, lifecycle, decouple, and reset transitions can advance or invalidate it.

`snapshot_datapath` (`opcode 35`) atomically captures the versioned 48-byte global telemetry bank and every keyed route bank: snapshot generation, control-reset generation, saturating shell cycles, ingress accepted/rejected, correction accepted/rejected, route identity, queue occupancy, and queue events. Snapshot generation is independent of route/service/reset generations and fails closed at exhaustion. The response remains stable while live traffic advances, and epoch reset clears the live/frozen banks and restarts snapshot generation.

`read_datapath_route` (`opcode 36`) accepts an 8-byte snapshot-generation/physical-route-slot key. It rejects zero or stale generations with `conflict` and out-of-range physical slots with `not_found`. Its 48-byte frozen response carries the generation, snapshotted capability ID, current and high-water record occupancy, and unsigned 64-bit saturating enqueue, dequeue, queue-overflow-attempt, and input-backpressure-cycle totals. Dequeue includes stale queued records discarded after service-generation invalidation, preserving the occupancy identity; exclusive bypass records enqueue and dequeue without consuming occupancy. Backpressure counts shell cycles for which a valid scheduler input record beat cannot advance and is attributed to its route slot.

`read_datapath_service` (`opcode 37`) and `read_datapath_service_health` (`opcode 38`) accept the same 16-byte key: snapshot generation, physical service slot, endpoint ID, and service generation. Zero/stale snapshots or endpoint/generation mismatches return `conflict`; out-of-range physical slots return `not_found`. Both 48-byte responses repeat the complete frozen identity and lifecycle state. The traffic bank carries saturating accepted-request-record, delivered-output-beat, output-backpressure-cycle, and service-generation-invalidation totals. Multiple stale route heads discarded in one shell cycle are all counted; an invalidated exclusive bypass counts once. The health bank carries saturating lifecycle-change, generation-change, healthy-entry, and fault-entry totals. A transition and a concurrent snapshot resolve to one coherent before-or-after state, never a new lifecycle with an old transition count.

`read_datapath_route_latency` (`opcode 39`) uses a 16-byte key containing snapshot generation, physical route slot, snapshotted capability ID, and one metric selector: `dispatch` (1), `queue` (2), or `return_path` (3). `read_datapath_service_latency` (`opcode 40`) reuses the complete 16-byte service key. Their 48-byte responses repeat the frozen identity and carry unsigned 64-bit saturating sample count, minimum, maximum, and total shell cycles; all four fields are zero when no sample exists. A saturated timebase does not create ambiguous wrapped samples.

Latency boundaries are explicit. Dispatch starts when the final canonical ingress beat is accepted and ends when the first stamped dispatcher output beat is presented, excluding downstream backpressure. Queue latency starts when the scheduler accepts a complete record and ends at the first service-input handshake; an exclusive bypass contributes a zero-cycle queue sample. Return latency starts when the final correction input beat is accepted and ends when the first applied-update beat is presented after resident frame commit, excluding controller backpressure. Service round-trip starts at accepted syndrome EOR on shell ingress and ends when the matching correction EOR is accepted by validation. It is an attributable aggregate over dispatch, queueing, decoder execution, and return validation, not a pure decoder-latency measurement.

`configure_route_health_threshold` (`opcode 41`) installs a 16-byte capability-keyed policy containing an enable bit and maximum service round-trip shell cycles; disabled policy has a canonical zero limit and enabled policy requires a nonzero limit. Configuration is rejected while the route has an open syndrome round or an outstanding correction ownership entry, so an in-flight round cannot be evaluated against a newly installed policy. `read_route_health_threshold` (`opcode 42`) takes the four-byte capability key. `read_route_health_event` (`opcode 43`) takes snapshot generation, physical route slot, and capability; its 48-byte frozen response reports sticky-event validity, route version, service generation, route slot, observed cycles, installed threshold, and shell event cycle. `clear_route_health_event` (`opcode 44`) clears live first-event provenance but cannot change an already frozen snapshot.

A health event latches only when an accepted syndrome-EOR-to-correction-EOR sample is strictly greater than the installed maximum and the sample's route version and service generation still equal the active owner. Equal samples, delayed corrections from retired owners, and stale service generations do not trigger. The first crossing remains sticky and later crossings cannot overwrite its provenance. A changed policy clears provenance recorded under the old limit, while an identical write is idempotent. Route removal disables its policy; route-slot reuse and epoch reset clear policy and event state. The sticky per-route level directly triggers an installed, still-generation-current fallback without software participation. If a round is open, the dispatcher arms pending state and commits with accepted EOR; if the route is already idle, it commits at that boundary. Active-service unavailable, quarantined, and generation-change levels use the same qualification and commit operation with distinct generated reasons. Automatic triggers never overwrite an existing pending change, and cancellation consumes the current level edge until it deasserts. Service lifecycle faults remain separate health inputs rather than artificial latency samples.

`read_datapath_rejection_reason` (`opcode 45`) uses an 8-byte snapshot-generation/path/error-code key. Path 1 is ingress and path 2 is correction validation. Its 16-byte response repeats the complete key and returns the frozen saturating count. Every rejected record increments exactly one generated error-code bucket, so summing all code buckets for a path reproduces its aggregate rejected total. `stale_correction` is the current late/expired ownership-window outcome; the router does not invent a more specific expiration cause after ownership has been reclaimed.

`read_datapath_control_events` (`opcode 46`) takes a four-byte snapshot-generation key and returns a 48-byte frozen bank containing reset generation plus saturating route-install, round-boundary route-commit, route-removal, effective quiesce-change, and qualifying threshold-crossing totals. Repeating an identical quiesce value is not a change. Reset history is represented by the existing monotonic control reset generation because epoch reset intentionally clears all live and frozen telemetry.

`read_datapath_route_change_reason` (`opcode 52`) uses an 8-byte snapshot-generation/reason key and returns a 16-byte response repeating that key plus the frozen saturating successful-commit count. Reason `none` is not queryable. Summing planned, explicit-fallback, latency, unavailable, quarantined, and generation-change buckets reproduces the aggregate route-commit total; failed qualification and cancelled pending state do not count as commits.

`initialize_frame_context` (`opcode 53`) binds a nonzero context ID and 1–256 qubits to one of four resident frame slots and returns the independent nonzero frame generation. `read_frame_context` (`opcode 54`) accepts a four-byte context key and returns the 16-byte context/qubit/physical-slot/generation identity. `read_frame_word` (`opcode 55`) accepts a 12-byte context/generation/word key and returns the complete identity plus 64-bit X and Z values in a 32-byte response. `clear_frame_context` (`opcode 56`) and `release_frame_context` (`opcode 57`) accept and echo an eight-byte context/generation key. Clear scrubs words while preserving identity; release is legal only after route and retained-correction authority is drained, scrubs before reuse, and advances the physical-slot generation on its next binding. All requests and responses require canonical zero reserved bytes.

Schema `pauli_frame_xor` payloads contain a nonzero frame generation and one to four strictly increasing 20-byte `(word_index, x_mask, z_mask)` entries after an eight-byte prefix. The trusted frame boundary accepts only complete, validated correction records for a bound context/generation, rejects zero masks and out-of-range final-word bits without mutation, atomically XORs all entries, and then presents the unchanged canonical record as the applied update. Existing opaque decoder-native schemas cannot mutate resident frame state.

All counters use the resident shell clock; `qshell-control` is the package-visible counter ABI/timebase identifier for these banks. Shared timing and occupancy telemetry is privileged and may expose a timing side channel.

Quiesce disables route admission. A service-generation change makes existing routes to that endpoint stale. After the slot is healthy, management recovers the same capability by removing and reinstalling it with the desired initial round and route version; a disabled route slot is reusable only when the same endpoint has advanced to a different service generation, which makes clearing its old-generation correction ownership safe. Ordinary removal without a generation change continues to retain delayed correction authority and cannot be silently overwritten.

Reset waits for complete-record return validation to become idle, clears the route table, retained correction ownership, endpoint bindings, and lifecycle state, releases quiesce, and increments the software-visible control generation. Route versions, per-slot service generations, and the control reset generation remain distinct. Correction validation additionally compares the physical producing slot's bound endpoint and current generation. It captures the retained-ownership lookup before semantic validation, adding one measured return-path shell cycle while breaking the ownership-table lookup from the acceptance and telemetry feedback paths; this does not alter the control ABI.
