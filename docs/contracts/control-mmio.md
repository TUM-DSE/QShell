# QShell resident control mailbox

QShell control ABI `qshell-control` occupies Coyote's generic 4 KiB resident-service control page. All registers are little-endian 64-bit AXI4-Lite words. The packed host-replay
capability is a compile-time image feature: bit 7 of the top byte of `REG_VERSION`
is clear for the default legacy image and set for the explicitly built packed
return image. This capability bit is not an object-slot dimension; the low seven
bits and all other version fields retain their existing values. Host replay tooling must read this bit and reject a transport
mode that does not match the image. This is read-only capability metadata, not a
control opcode or runtime mode. The packed mode is exclusively for host replay,
not the peer-stream path. This page transports the validated control header and current bodies in `abi/qshell-abi.json`; it is not a second set of untyped route registers.

## Register map

| Offset | Access | Meaning |
|---:|:---:|---|
| `0x000` | RO | identity `QSC1` (`0x0000000031435351`) |
| `0x008` | RO | ABI version, command bytes, response bytes, object-slot dimensions; bit 7 of the top byte advertises packed host-replay return, bit 6 the shell identity words |
| `0x010` | RO | mailbox state, response-valid, quiesce/fault/object-valid bits, reset generation |
| `0x018` | W / read zero | submit doorbell: bit 63 plus command byte length in bits 15:0 |
| `0x020` | W / read zero | response acknowledgement: bit 63 plus request ID in bits 31:0 |
| `0x028` | RO | result code, response byte length, echoed request ID |
| `0x030` | RO | committed route capability/version summary |
| `0x038` | RO | latest coherent snapshot generation |
| `0x040–0x058` | RO | 256-bit shell identity, least significant word first; set at build time (`QSHELL_SHELL_IDENTITY`), zero when the build defines none |
| `0x100–0x13f` | RW while idle | eight-word command staging bank |
| `0x180–0x1bf` | RO | stable eight-word response bank |

Reads select the containing 64-bit word, including byte-offset addresses. Reads of the doorbell and acknowledgement words return zero without submitting a command or releasing a response. Writes retain their alignment and strobe requirements. Unmapped or state-invalid accesses return AXI `SLVERR`. The page does not alias through the rest of Coyote's shell BAR.

Diagnostic binding reads can complete during an incomplete ingress record without exposing its prefix to the scheduler. Mutating commands retain the idle and complete-record fences; reads still serialize with configuration and correction-ownership operations.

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

The resident shell keeps five kinds of state: up to four routes, a service directory with one slot per application region, a scheduler policy for each service, up to four Pauli-frame contexts, and telemetry counters. Mailbox commands act on the dispatcher's own tables, not on a copy, and complete only after the dispatcher answers. Route changes take effect only at a round boundary. Anything stale, such as an old service generation, an old snapshot or a quarantined service, fails closed instead of being used. Epoch reset clears all of it.

### Operations

Sizes are body bytes after the 16-byte control header. "echo" means the response repeats the request body. "empty" means no body. Field layouts are listed under [Layouts](#layouts).

| Opcode | Name | Request | Response | Purpose |
|---:|---|---|---|---|
| | **Routes and fallback** | | | |
| 1 | `install_route` | 44: `install_route` | 44: echo | Install a route |
| 2 | `stage_route` | 8: capability, decoder endpoint | 8: echo | Move a route to another decoder at the next round boundary |
| 3 | `remove_route` | 4: capability | 4: echo | Stop new ingress on a route |
| 4 | `read_route` | 4: capability | 44: `install_route` | Read the committed route. `initial_round_id` holds the next expected round |
| 47 | `install_route_fallback` | 8: capability, decoder endpoint | 8: echo | Store a fallback decoder |
| 48 | `remove_route_fallback` | 4: capability | 4: echo | Drop the fallback |
| 49 | `trigger_route_fallback` | 4: capability | 4: echo | Switch to the fallback |
| 50 | `cancel_route_change` | 4: capability | 4: echo | Drop a pending route change |
| 51 | `read_route_binding` | 4: capability | 48: `route_binding` | Read active, pending, fallback and last-commit state |
| | **Services and scheduler** | | | |
| 16 | `set_service_state` | 8: `set_service_state` | 8: echo | Bind an endpoint to a slot and set its desired state |
| 17 | `read_service_state` | 4: endpoint | 8: `set_service_state` | Read desired state |
| 18 | `configure_service_scheduler` | 24: `service_scheduler_policy` | 24: echo | Install a scheduler policy |
| 19 | `read_service_scheduler` | 4: endpoint | 24: `service_scheduler_policy` | Read the policy |
| 58 | `read_service_binding` | 4: endpoint | 16: `service_binding` | Read slot, generation and lifecycle |
| | **Status and quiesce** | | | |
| 32 | `snapshot_counters` | empty | 32: `counter_snapshot` | Mailbox command counters |
| 33 | `get_control_status` | empty | 16: `control_status` | Global status |
| 34 | `set_quiesce` | 8: `quiesced` (1 byte), 7 reserved | 8: echo | Stop or resume route admission |
| | **Telemetry and latency** | | | |
| 35 | `snapshot_datapath` | empty | 48: `datapath_snapshot` | Freeze all telemetry banks and start a new snapshot generation |
| 36 | `read_datapath_route` | 8: snapshot generation, route slot | 48: `datapath_route_snapshot` | Route queue counters |
| 37 | `read_datapath_service` | 16: snapshot generation, service slot, endpoint, service generation | 48: `datapath_service_snapshot` | Service traffic counters |
| 38 | `read_datapath_service_health` | 16: same key as 37 | 48: `datapath_service_health_snapshot` | Service lifecycle counters |
| 39 | `read_datapath_route_latency` | 16: snapshot generation, route slot, capability, metric (1 byte), 3 reserved | 48: `datapath_route_latency_snapshot` | Route latency statistics |
| 40 | `read_datapath_service_latency` | 16: same key as 37 | 48: `datapath_service_latency_snapshot` | Service round-trip statistics |
| 45 | `read_datapath_rejection_reason` | 8: snapshot generation, path (1 byte), 1 reserved, error code (2 bytes) | 16: `datapath_rejection_reason` | Rejections for one error code |
| 46 | `read_datapath_control_events` | 4: snapshot generation | 48: `datapath_control_event_snapshot` | Control event counters |
| 52 | `read_datapath_route_change_reason` | 8: snapshot generation, reason (1 byte), 3 reserved | 16: `datapath_route_change_reason` | Route commits for one reason |
| | **Health thresholds** | | | |
| 41 | `configure_route_health_threshold` | 16: `route_health_threshold` | 16: echo | Set the round-trip limit of a route |
| 42 | `read_route_health_threshold` | 4: capability | 16: `route_health_threshold` | Read the limit |
| 43 | `read_route_health_event` | 12: snapshot generation, route slot, capability | 48: `route_health_event` | Read the first limit crossing |
| 44 | `clear_route_health_event` | 4: capability | 4: echo | Clear the live crossing |
| | **Frame contexts** | | | |
| 53 | `initialize_frame_context` | 8: context, qubit count (2 bytes), flags (2 bytes) | 16: `frame_context` | Bind a context to a frame slot |
| 54 | `read_frame_context` | 4: context | 16: `frame_context` | Read the binding |
| 55 | `read_frame_word` | 12: context, frame generation, word index (2 bytes), 2 reserved | 32: `frame_word` | Read one 64-qubit X/Z word |
| 56 | `clear_frame_context` | 8: context, frame generation | 8: echo | Zero the frame, keep the binding |
| 57 | `release_frame_context` | 8: context, frame generation | 8: echo | Free the frame slot |
| | **Slot trace** | | | |
| 60 | `clear_slot_trace` | empty | empty | Clear the trace buffer |
| 61 | `arm_slot_trace` | empty | empty | Start recording |
| 62 | `freeze_slot_trace` | empty | empty | Stop recording |
| 63 | `read_slot_trace_status` | empty | 24: `slot_trace_status` | Epoch, capacity, count, flags |
| 64 | `read_slot_trace_record` | 12: expected epoch, index, part | 48: `slot_trace_record` (part 0) or 4: record sequence (part 1) | Read one trace record |
| | **Fence and reset** | | | |
| 59 | `fence_route` | 4: capability | 4: echo | Scrub a removed route so its slot can be reused |
| 255 | `reset_epoch` | empty | 4: reset generation | Clear all resident state |

All other fields are 4-byte little-endian values unless a size is given. Reserved bytes must be zero in requests and are zero in responses.

### Routes

- The shell has four route entries. Each decoder endpoint of an installed or staged route must name one healthy, coupled, non-quarantined service slot.
- Several capabilities and contexts may share an endpoint only as its scheduler policy allows.
- Route commands wait for a record boundary. A command can stay busy while an accepted record is being captured or delivered.
- A staged decoder becomes active, and the route version increases, only when the dispatcher accepts the round's end-of-round (EOR) record.
- Each route keeps at most 16 closed-round owners. `output_window_rounds` must be at most 15. Larger values fail with `invalid_body`.
- Register `0x030` reports the first enabled capability and its active version.
- Before the first successful route install in an epoch, records use the unconfigured pass-through path. After that, removing the last route does not reopen pass-through. Ingress stays closed and retained correction ownership stays usable. Only epoch reset reopens pass-through.

### Fallback and route changes

- `install_route_fallback` stores a separately admitted endpoint and records its current nonzero service generation. It never changes the active endpoint.
- `trigger_route_fallback` commits at once when no round is open. Otherwise it waits for the next accepted EOR. Repeating it while the same fallback change is pending succeeds. It returns `conflict` while a different change is pending.
- A fallback commit uses up the fallback. Install it again for another switch.
- A missing, unavailable, quarantined, generation-stale, capacity-invalid or version-exhausted fallback fails closed.
- The shell also switches to the fallback by itself when the active service becomes unavailable, becomes quarantined or changes generation, or when the route's health threshold is crossed. The fallback must still be generation-current. Automatic switches never replace a pending change.
- `cancel_route_change` drops the pending change. An automatic trigger then stays off until its condition clears and occurs again.
- Route removal and epoch reset clear pending, fallback and last-commit state.
- In `route_binding`, absent pending, fallback and commit entries have all their fields zero.

Route change reasons (`pending_reason`, `last_commit_reason`, opcode 52):

| Value | Reason |
|---:|---|
| 0 | `none` (not queryable) |
| 1 | `planned_rebind` (`stage_route`) |
| 2 | `explicit_fallback` |
| 3 | `latency_threshold` |
| 4 | `service_unavailable` |
| 5 | `service_quarantined` |
| 6 | `service_generation_changed` |

### Fence and release order

1. `remove_route` stops new ingress on the route.
2. `fence_route` returns `conflict` without changes while the route still has scheduler capture, queued records, bypass, output, live correction ownership, correction validation or frame-commit activity.
3. A successful fence scrubs the route and all its retained owners. The route slot can then be reused.
4. `release_frame_context` succeeds only after every route and retained owner of that context has been fenced.

A service generation change makes lost correction owners stale, so a later fence can still succeed.

After a service generation change, recover a route by removing it and installing it again with the wanted initial round and route version. A removed route slot can be reused only when the same endpoint now has a different service generation. Plain removal without a generation change keeps delayed correction authority, and the slot cannot be overwritten.

### Services and generations

- `set_service_state` binds a new endpoint to the first free slot, or updates an existing binding. Bindings last until epoch reset. A new endpoint fails with `conflict` when all slots are bound.
- `available` and `quarantined` are the desired state. A slot's `lifecycle` is 0 empty, 1 loading, 2 resetting, 3 healthy, 4 quiescing or 5 faulty.
- Each slot has its own service generation. It advances when:
  - Coyote decouples the slot (before traffic can resume), or
  - a scheduler policy is set for the first time or changed.
- If the generation would overflow, the slot stays faulty until epoch reset. The generation never wraps.
- Read the generation with `read_service_binding` before installing routes or reading keyed telemetry. Do not infer it from earlier commands.
- `quiesced` stops route admission. A service generation change makes existing routes to that endpoint stale.

Scheduler policy rules:

- `mode` is 0 exclusive or 1 bounded. All limits must be nonzero. Exclusive mode needs `max_streams` = 1.
- A newly bound endpoint reads back exclusive mode with limits `(1, 1, 1, 1)` until configured.
- The endpoint's desired state must be unavailable and the route table must be empty. Otherwise the command fails.
- Writing the same policy again does nothing. Invalid or reserved fields, and generation overflow, leave the policy unchanged.
- Route install enforces `max_streams` and `max_records_per_stream`. Records longer than `max_record_beats` are rejected at their first beat.
- Host admission charges the scheduler 9 shell cycles of startup plus 3 cycles per record in bounded mode, and 4 cycles plus 1 per record in exclusive mode (`include/qshell/reference_model.hpp`).
- Epoch reset clears all policies.

### Telemetry

- `snapshot_datapath` freezes the global bank and every route and service bank at once. Reads with opcodes 36–40, 43, 45, 46 and 52 return frozen values, so they stay consistent while traffic continues.
- A zero or old snapshot generation returns `conflict`. An out-of-range physical slot returns `not_found`. A service key whose endpoint or service generation does not match returns `conflict`.
- The snapshot generation is separate from route, service and reset generations. It fails closed when it would overflow.
- All counters are 64-bit, saturate instead of wrapping, and count shell clock cycles. `qshell-control` names this counter timebase.
- Route dequeue counts also include stale records dropped after a generation change. Exclusive bypass records count as enqueued and dequeued but never occupy the queue.
- Route backpressure counts cycles in which a valid scheduler input beat of that route cannot advance.
- Service invalidations count every stale queued record dropped in a cycle. An invalidated exclusive bypass counts once.
- A lifecycle change and a concurrent snapshot give a coherent before or after state.
- Rejection paths are 1 ingress and 2 correction validation. Each rejected record counts in exactly one error-code bucket, so the buckets of a path sum to its rejected total. `stale_correction` covers late corrections whose ownership window has already closed.
- Route-change buckets (reasons 1–6) sum to `route_commits`. Failed and cancelled changes are not counted.
- Setting the same quiesce value again is not a quiesce change.
- Epoch reset clears all live and frozen telemetry. The control reset generation records that it happened.
- Timing and occupancy telemetry is privileged. It can leak timing information between users.

### Latency measurement

Latency statistics report sample count, minimum, maximum and total shell cycles. All four are zero when there is no sample. A saturated clock does not produce wrapped samples.

| Metric | Starts | Ends |
|---|---|---|
| `dispatch` (1) | Final ingress beat accepted | First dispatcher output beat presented (downstream backpressure excluded) |
| `queue` (2) | Scheduler accepts the complete record | First beat handed to the service. Exclusive bypass gives a 0-cycle sample |
| `return_path` (3) | Final correction input beat accepted | First applied-update beat presented after frame commit (controller backpressure excluded) |
| Service round trip (opcode 40) | Syndrome EOR accepted at shell ingress | Matching correction EOR accepted by validation |

The service round trip covers dispatch, queueing, decoding and return validation. It is not a pure decoder latency.

### Health thresholds

- `route_health_threshold`: `enabled` = 0 needs `maximum_round_trip_cycles` = 0. `enabled` = 1 needs a nonzero limit.
- Configuration returns `conflict` while the route has an open syndrome round or an outstanding correction owner.
- An event latches when a service round-trip sample is strictly greater than the limit and its route version and service generation still match the active owner. Equal samples, late corrections from retired owners and stale generations do not count.
- The first crossing is kept. Later crossings do not overwrite it.
- Changing the limit clears the event. Writing the same limit does nothing.
- `clear_route_health_event` clears the live event. It does not change a frozen snapshot.
- Route removal disables the threshold. Route-slot reuse and epoch reset clear both threshold and event.
- A latched event triggers the route's fallback (see above). Service faults are separate health inputs and do not create latency samples.

### Frame contexts

- `initialize_frame_context` binds a nonzero context with 1–256 qubits to one of four frame slots and returns a nonzero frame generation.
- `flags` bit 0 enables residual-syndrome forwarding for the context (see [windowed decoding](../windowed-decoding.md)). Other bits must be zero. A shell built without forwarding rejects bit 0 with `invalid_body`.
- `clear_frame_context` zeroes the frame and keeps the binding. `release_frame_context` frees the slot after fencing (see above). Both also discard the context's pending residual syndromes and release any window held for them.
- After release, the slot is scrubbed and its frame generation advances at the next binding.

Frame update payload (schema `pauli_frame_xor`):

| Part | Bytes | Fields |
|---|---:|---|
| Prefix | 8 | `frame_generation` (nonzero), `entry_count` (0–4), `residual_count` (0–4) |
| Entries | 20 each | `word_index`, `x_mask`, `z_mask` |
| Residual entries | 12 each | `word_index`, `mask` |

- Entry and residual word indexes must be strictly increasing.
- Each entry needs a nonzero `x_mask` or `z_mask` and must not set bits past the last qubit. Each residual `mask` must be nonzero.
- An update with no entries commits the window without changing the frame.
- Residual entries are allowed only on the EOR correction of the window a forwarding context is waiting for.
- The frame store accepts only complete, validated corrections for a bound context and generation. It XORs all entries at once and then passes the record on unchanged as the applied update. Any failure rejects the record without changing the frame.
- Opaque decoder schemas cannot change frame state.
- The store takes at most `2*C + 3*E` shell cycles from accepted update to response for `C` context slots and `E` entries, which is 20 cycles at four slots and four entries. Waiting for the request and response backpressure are excluded. Admission timing for a frame path must add this, plus correction validation and record adapter time.

### Slot trace

- `read_slot_trace_status` flags: bit 0 enabled, bit 1 frozen, bit 2 overflow, bit 3 invalid.
- `read_slot_trace_record` needs a frozen trace without overflow or invalid, the current epoch, `index` < `count` and `part` 0 or 1. Otherwise it returns `invalid_body`.

### Epoch reset

`reset_epoch` cancels everything immediately. It does not wait for return validation, dispatch or downstream readiness.

- It stops stalled dispatcher and frame output and clears routes, retained correction owners, endpoint bindings, lifecycle state, scheduler policies, frame contexts and telemetry. It releases quiesce and increments the control reset generation.
- Route versions, service generations and the control reset generation are separate counters.
- Correction validation also checks the producing slot's bound endpoint and current service generation.

Packet-tail fence (host and decoder producers must do this):

- If a stream packet's first beat was accepted before reset, QShell drops its remaining beats through `tlast` before it reopens pass-through.
- So before sending new traffic, finish every started packet by sending its remaining beats up to `tlast`. QShell discards them.
- Reinitialize any external DMA or descriptor state. The reset response does not cancel descriptors or clear this fence.
- If a producer sends a new complete record instead of the old tail, QShell drops that record as the tail. Only traffic after its `tlast` reaches pass-through. The record ABI has no epoch tag that could tell the two apart.

### Layouts

Fields in byte order, reserved fields omitted. Offsets and sizes are in `abi/qshell-abi.json`.

| Layout | Bytes | Fields |
|---|---:|---|
| `install_route` | 44 | `capability_id`, `context_id`, `source_endpoint_id`, `decoder_endpoint_id`, `correction_endpoint_id`, `syndrome_schema_id`, `correction_schema_id`, `initial_round_id`, `initial_route_version`, `output_window_rounds`, `queue_limit_records` |
| `set_service_state` | 8 | `endpoint_id`, `available`, `quarantined` |
| `service_scheduler_policy` | 24 | `endpoint_id`, `mode`, `max_streams`, `max_records_per_stream`, `max_record_beats`, `service_interval_cycles` |
| `service_binding` | 16 | `endpoint_id`, `service_generation`, `physical_slot`, `lifecycle`, `available`, `quarantined`, `scheduler_configured`, `decoupled` |
| `control_status` | 16 | `reset_generation`, `route_valid`, `service_state_valid`, `quiesced`, `faulted`, `snapshot_generation` |
| `counter_snapshot` | 32 | `snapshot_generation`, `reset_generation`, `accepted_commands`, `rejected_commands`, `readback_commands` |
| `datapath_snapshot` | 48 | `snapshot_generation`, `reset_generation`, `shell_cycles`, `ingress_accepted`, `ingress_rejected`, `corrections_accepted`, `corrections_rejected` |
| `datapath_route_snapshot` | 48 | `snapshot_generation`, `route_capability_id`, `current_occupancy`, `high_water_occupancy`, `enqueued_records`, `dequeued_records`, `overflow_attempts`, `backpressure_cycles` |
| `datapath_service_snapshot` | 48 | `snapshot_generation`, `service_slot`, `lifecycle`, `endpoint_id`, `service_generation`, `request_records`, `output_beats`, `backpressure_cycles`, `invalidated_records` |
| `datapath_service_health_snapshot` | 48 | `snapshot_generation`, `service_slot`, `lifecycle`, `endpoint_id`, `service_generation`, `lifecycle_changes`, `generation_changes`, `healthy_entries`, `fault_entries` |
| `datapath_route_latency_snapshot` | 48 | `snapshot_generation`, `route_slot`, `metric`, `route_capability_id`, `samples`, `minimum_cycles`, `maximum_cycles`, `total_cycles` |
| `datapath_service_latency_snapshot` | 48 | `snapshot_generation`, `service_slot`, `lifecycle`, `endpoint_id`, `service_generation`, `samples`, `minimum_cycles`, `maximum_cycles`, `total_cycles` |
| `route_health_threshold` | 16 | `capability_id`, `enabled`, `maximum_round_trip_cycles` |
| `route_health_event` | 48 | `snapshot_generation`, `route_capability_id`, `event_valid`, `route_version`, `service_generation`, `route_slot`, `observed_round_trip_cycles`, `threshold_cycles`, `event_cycle` |
| `datapath_rejection_reason` | 16 | `snapshot_generation`, `path`, `error_code`, `count` |
| `datapath_control_event_snapshot` | 48 | `snapshot_generation`, `reset_generation`, `route_installs`, `route_commits`, `route_removals`, `quiesce_changes`, `threshold_crossings` |
| `route_binding` | 48 | `capability_id`, `active_endpoint_id`, `active_route_version`, `active_service_generation`, `pending_valid`, `pending_reason`, `pending_endpoint_id`, `pending_service_generation`, `fallback_valid`, `last_commit_reason`, `fallback_endpoint_id`, `fallback_service_generation`, `last_commit_route_version`, `last_commit_endpoint_id` |
| `datapath_route_change_reason` | 16 | `snapshot_generation`, `reason`, `commits` |
| `frame_context` | 16 | `context_id`, `qubit_count`, `physical_slot`, `frame_generation` |
| `frame_word` | 32 | `context_id`, `frame_generation`, `physical_slot`, `word_index`, `x_value`, `z_value` |
| `slot_trace_status` | 24 | `epoch`, `capacity`, `count`, `flags` |
| `slot_trace_record` | 48 | `slot`, `endpoint_id`, `context_id`, `round_id`, `schema_id`, `capability_id`, `route_version`, `owner_generation`, `start_cycle`, `end_cycle` |
