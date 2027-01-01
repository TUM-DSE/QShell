# Control MMIO

The control ABI `qshell-control` uses Coyote's 4 KiB resident-service control page. Every register is a 64-bit little-endian AXI4-Lite word. Commands and responses carry the control header and bodies of [`abi/qshell-abi.json`](../../abi/qshell-abi.json) (see [record ABI](record-abi.md#control-records)).

## Registers

| Offset | Access | Contents |
|---:|:---:|---|
| `0x000` | RO | magic `QSC1` (`0x0000000031435351`) |
| `0x008` | RO | bits 15:0 control ABI version (`1`), 31:16 command bytes (`64`), 47:32 response bytes (`64`), 55:48 `1`, 61:56 `1`, bit 62 shell identity, bit 63 packed host return |
| `0x010` | RO | bits 1:0 mailbox state (0 idle, 1 busy, 2 done), 2 response valid, 3 quiesced, 4 faulted, 5 route table not empty, 6 a service is bound, 63:32 reset generation |
| `0x018` | WO, reads 0 | doorbell: bit 63 set, bits 15:0 command length (16–64), other bits zero |
| `0x020` | WO, reads 0 | acknowledge: bit 63 set, bits 31:0 request ID, other bits zero |
| `0x028` | RO | bits 15:0 result code, 31:16 response length, 63:32 request ID |
| `0x030` | RO | bits 31:0 first enabled route capability, 63:32 its active version |
| `0x038` | RO | latest snapshot generation |
| `0x040–0x058` | RO | 256-bit shell identity, least significant word first |
| `0x100–0x13f` | RW while idle | command staging, eight words |
| `0x180–0x1bf` | RO | response, eight words |

- A read returns the whole containing word, also for byte addresses.
- Doorbell and acknowledge writes need all eight byte strobes.
- Unmapped addresses and writes in the wrong state return AXI `SLVERR`.
- Bit 63 of `0x008` is set only in images built with packed host return. Host replay tools check it and refuse a transport that does not match.
- Bit 62 of `0x008` is set in images with the shell identity words. The build sets the identity (`QSHELL_SHELL_IDENTITY`, see [build outputs](build.md)); it is zero when the build defines none. qshelld compares it with its catalog.

## Transaction

1. Check magic, ABI version and the 64-byte bank sizes.
2. Wait until the mailbox is idle.
3. Write the eight staging words, then the doorbell. The Coyote driver sends these as one batch.
4. QShell checks the header and the body. It applies the whole command or nothing.
5. The mailbox is done. The response stays stable. Staging writes and new doorbells are refused.
6. Check the echoed request ID, length, header and result.
7. Write the acknowledgement with the same request ID. The mailbox returns to idle. A wrong ID fails and keeps the response.

Staging without a doorbell never changes state.

## Result codes

| Value | Name | Meaning |
|---:|---|---|
| 0 | `success` | |
| 2 | `malformed` | bad header or framing |
| 3 | `unsupported` | unknown opcode, or a feature this image lacks |
| 4 | `invalid_body` | bad field values |
| 5 | `not_found` | no such object |
| 6 | `conflict` | the object is busy or the key is stale |

Transport failures are Coyote or kernel errors.

## Operations

Sizes are body bytes after the 16-byte control header. "echo" means the response repeats the request. "empty" means no body. Fields are 4 bytes unless a size is given. Reserved bytes are zero.

| Opcode | Name | Request | Response | Purpose |
|---:|---|---|---|---|
| | **Routes and fallback** | | | |
| 1 | `install_route` | 44: `install_route` | 44: echo | Install a route |
| 2 | `stage_route` | 8: capability, decoder endpoint | 8: echo | Move a route to another decoder at the next round boundary |
| 3 | `remove_route` | 4: capability | 4: echo | Stop new ingress on a route |
| 4 | `read_route` | 4: capability | 44: `install_route` | Read the route; `initial_round_id` holds the next expected round |
| 47 | `install_route_fallback` | 8: capability, decoder endpoint | 8: echo | Store a fallback decoder |
| 48 | `remove_route_fallback` | 4: capability | 4: echo | Drop the fallback |
| 49 | `trigger_route_fallback` | 4: capability | 4: echo | Switch to the fallback |
| 50 | `cancel_route_change` | 4: capability | 4: echo | Drop a pending route change |
| 51 | `read_route_binding` | 4: capability | 48: `route_binding` | Read active, pending, fallback and last-commit state |
| 59 | `fence_route` | 4: capability | 4: echo | Scrub a removed route so its slot can be reused |
| | **Services and scheduler** | | | |
| 16 | `set_service_state` | 8: `set_service_state` | 8: echo | Bind an endpoint to a slot and set its desired state |
| 17 | `read_service_state` | 4: endpoint | 8: `set_service_state` | Read the desired state |
| 18 | `configure_service_scheduler` | 24: `service_scheduler_policy` | 24: echo | Set the scheduler policy |
| 19 | `read_service_scheduler` | 4: endpoint | 24: `service_scheduler_policy` | Read the policy |
| 58 | `read_service_binding` | 4: endpoint | 16: `service_binding` | Read slot, generation and lifecycle |
| | **Status** | | | |
| 32 | `snapshot_counters` | empty | 32: `counter_snapshot` | Mailbox command counters |
| 33 | `get_control_status` | empty | 16: `control_status` | Global status |
| 34 | `set_quiesce` | 8: `quiesced` (1), 7 reserved | 8: echo | Stop or resume route admission |
| 255 | `reset_epoch` | empty | 4: reset generation | Clear all resident state |
| | **Telemetry** | | | |
| 35 | `snapshot_datapath` | empty | 48: `datapath_snapshot` | Freeze all counters; start a new snapshot generation |
| 36 | `read_datapath_route` | 8: snapshot generation, route slot | 48: `datapath_route_snapshot` | Route queue counters |
| 37 | `read_datapath_service` | 16: snapshot generation, service slot, endpoint, service generation | 48: `datapath_service_snapshot` | Service traffic counters |
| 38 | `read_datapath_service_health` | 16: same key as 37 | 48: `datapath_service_health_snapshot` | Service lifecycle counters |
| 39 | `read_datapath_route_latency` | 16: snapshot generation, route slot, capability, metric (1), 3 reserved | 48: `datapath_route_latency_snapshot` | Route latency |
| 40 | `read_datapath_service_latency` | 16: same key as 37 | 48: `datapath_service_latency_snapshot` | Service round-trip latency |
| 45 | `read_datapath_rejection_reason` | 8: snapshot generation, path (1), 1 reserved, error code (2) | 16: `datapath_rejection_reason` | Rejections for one error code |
| 46 | `read_datapath_control_events` | 4: snapshot generation | 48: `datapath_control_event_snapshot` | Control event counters |
| 52 | `read_datapath_route_change_reason` | 8: snapshot generation, reason (1), 3 reserved | 16: `datapath_route_change_reason` | Route commits for one reason |
| | **Health thresholds** | | | |
| 41 | `configure_route_health_threshold` | 16: `route_health_threshold` | 16: echo | Set a route's round-trip limit |
| 42 | `read_route_health_threshold` | 4: capability | 16: `route_health_threshold` | Read the limit |
| 43 | `read_route_health_event` | 12: snapshot generation, route slot, capability | 48: `route_health_event` | Read the first crossing |
| 44 | `clear_route_health_event` | 4: capability | 4: echo | Clear the live crossing |
| | **Frame contexts** | | | |
| 53 | `initialize_frame_context` | 8: context, qubit count (2), flags (2) | 16: `frame_context` | Bind a context to a frame slot |
| 54 | `read_frame_context` | 4: context | 16: `frame_context` | Read the binding |
| 55 | `read_frame_word` | 12: context, frame generation, word index (2), 2 reserved | 32: `frame_word` | Read one 64-qubit X/Z word |
| 56 | `clear_frame_context` | 8: context, frame generation | 8: echo | Zero the frame, keep the binding |
| 57 | `release_frame_context` | 8: context, frame generation | 8: echo | Free the frame slot |
| | **Slot trace** | | | |
| 60 | `clear_slot_trace` | empty | empty | Clear the trace |
| 61 | `arm_slot_trace` | empty | empty | Start recording |
| 62 | `freeze_slot_trace` | empty | empty | Stop recording |
| 63 | `read_slot_trace_status` | empty | 24: `slot_trace_status` | Epoch, capacity, count, flags |
| 64 | `read_slot_trace_record` | 12: expected epoch, index, part | 48: `slot_trace_record` (part 0), 4: record sequence (part 1) | Read one record |

## Rules

### Routes

- Each decoder endpoint of a route must name a healthy, coupled service that is not quarantined.
- Several routes may share an endpoint only as its scheduler policy allows.
- Route commands wait for a record boundary. A command can stay busy while a record is in flight.
- A staged decoder becomes active, and the route version goes up, only when the round's EOR record is accepted.
- `output_window_rounds` above 15 fails with `invalid_body`.
- Before the first route install of an epoch, records pass through unchecked. After that, ingress stays closed when no route exists. Only `reset_epoch` reopens pass-through.

### Fallback

- `install_route_fallback` stores an endpoint and its current service generation. It does not change the active endpoint.
- `trigger_route_fallback` commits at once when no round is open, otherwise at the next accepted EOR. Repeating it while the same change is pending succeeds. It returns `conflict` while another change is pending.
- A fallback is used once. Install it again for another switch.
- A missing, unavailable, quarantined or stale fallback fails.
- The shell also switches by itself when the active service becomes unavailable, becomes quarantined or changes generation, or when the route's health threshold is crossed. Automatic switches never replace a pending change.
- `cancel_route_change` drops the pending change. An automatic trigger then waits until its condition clears and occurs again.
- Route removal and epoch reset clear pending, fallback and last-commit state. Absent entries read as all zero in `route_binding`.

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

### Removing a route

1. `remove_route` stops new ingress.
2. `fence_route` returns `conflict` while the route still has queued, in-flight or unvalidated records, or open correction owners.
3. A successful fence scrubs the route and its owners. Its slot can then be reused.
4. `release_frame_context` succeeds only after every route of that context is fenced.

A service generation change makes the lost owners stale, so a later fence can succeed. To recover a route after a generation change, remove it and install it again. A removed route slot can be reused only when the endpoint now has a new service generation.

### Services

- `set_service_state` binds a new endpoint to the first free slot or updates an existing binding. It fails with `conflict` when all slots are bound. Bindings last until epoch reset.
- `available` and `quarantined` are the desired state. `lifecycle` is 0 empty, 1 loading, 2 resetting, 3 healthy, 4 quiescing, 5 faulty.
- Each slot has its own service generation. It goes up when Coyote decouples the slot and when the scheduler policy is first set or changed. It never wraps: on overflow the slot stays faulty until epoch reset.
- Read the generation with `read_service_binding`. Do not predict it.
- A generation change makes routes to that endpoint stale.

### Scheduler policy

- `mode` is 0 exclusive or 1 bounded. All limits must be nonzero. Exclusive mode needs `max_streams` = 1.
- A new endpoint reads back exclusive mode with limits (1, 1, 1, 1).
- The endpoint must be unavailable and the route table empty. Otherwise the command fails.
- Writing the same policy again changes nothing.
- Route install enforces `max_streams` and `max_records_per_stream`. A record longer than `max_record_beats` is rejected at its first beat.

### Telemetry

- `snapshot_datapath` freezes all counters at once. Opcodes 36–40, 43, 45, 46 and 52 read frozen values.
- A zero or old snapshot generation returns `conflict`. An out-of-range slot returns `not_found`. A service key with the wrong endpoint or generation returns `conflict`.
- The snapshot generation is its own counter. It fails rather than wrap.
- Counters are 64-bit, saturate, and count shell clock cycles.
- Route dequeue counts include stale records dropped after a generation change. Exclusive-mode bypass records count as enqueued and dequeued but never occupy the queue.
- Route backpressure counts cycles in which a route's scheduler input beat cannot move. Service invalidations count every stale queued record dropped.
- Setting the same quiesce value again is not a quiesce change.
- Rejection paths are 1 ingress and 2 correction. Each rejected record counts in exactly one error-code bucket.
- Route-change buckets 1–6 sum to `route_commits`. Failed and cancelled changes do not count.
- Epoch reset clears all counters.
- Timing telemetry is privileged. It can leak timing between users.

Latency metrics report sample count, minimum, maximum and total cycles:

| Metric | Starts | Ends |
|---|---|---|
| 1 `dispatch` | last ingress beat accepted | first dispatcher output beat |
| 2 `queue` | scheduler accepts the whole record | first beat handed to the service (exclusive bypass: 0) |
| 3 `return_path` | last correction beat accepted | first applied-update beat after frame commit |
| service round trip (opcode 40) | syndrome EOR accepted at ingress | matching correction EOR accepted |

The round trip includes dispatch, queueing, decoding and return checks. It is not the decoder latency alone.

### Health thresholds

- `enabled` = 0 needs `maximum_round_trip_cycles` = 0. `enabled` = 1 needs a nonzero limit.
- Configuring returns `conflict` while the route has an open round or an open correction owner.
- An event latches when a round trip is strictly above the limit and its route version and service generation still match. Only the first crossing is kept.
- Changing the limit clears the event. Writing the same limit changes nothing. `clear_route_health_event` does not change a frozen snapshot.
- Route removal turns the threshold off. Reusing the route slot and epoch reset clear threshold and event.
- A crossing triggers the route's fallback.

### Frame contexts

- `initialize_frame_context` binds a nonzero context with 1–256 qubits to a free frame slot. It returns a nonzero frame generation.
- `flags` bit 0 turns on residual-syndrome forwarding (see [windowed decoding](../design/windowed-decoding.md)). Other bits must be zero. A shell built without forwarding rejects bit 0 with `invalid_body`.
- `clear_frame_context` zeroes the frame. `release_frame_context` frees and scrubs the slot; the next binding gets a new frame generation. Both drop pending residual syndromes and release a held window.

Frame update payload (schema `pauli_frame_xor`):

| Part | Bytes | Fields |
|---|---:|---|
| Prefix | 8 | `frame_generation` (4, nonzero), `entry_count` (2, 0–4), `residual_count` (2, 0–4) |
| Entry | 20 each | `word_index` (4), `x_mask` (8), `z_mask` (8) |
| Residual entry | 12 each | `word_index` (4), `mask` (8) |

- Word indexes must strictly increase.
- Each entry needs a nonzero `x_mask` or `z_mask` and no bits past the last qubit. Each residual `mask` must be nonzero.
- An update with no entries changes nothing but still completes the round.
- Residual entries are allowed only on the EOR correction of a forwarding context.
- The frame store XORs all entries at once, then passes the record on unchanged. Any check failure rejects the record and leaves the frame unchanged.
- Other schemas cannot change the frame.

### Slot trace

- Images without the trace return `unsupported` for opcodes 60–62 and report capacity 0.
- Status flags: bit 0 enabled, 1 frozen, 2 overflow, 3 invalid.
- `read_slot_trace_record` needs a frozen trace without overflow or invalid, the current epoch, `index` below `count` and `part` 0 or 1. Otherwise it returns `invalid_body`.

### Epoch reset

`reset_epoch` takes effect at once. It clears routes, owners, bindings, lifecycle state, policies, frame contexts and telemetry, releases quiesce and increments the reset generation.

Producers must finish any packet they started before the reset. QShell drops the rest of a started packet up to `tlast` before it reopens pass-through. So:

- Send the remaining beats of every started packet. QShell discards them.
- Reset any DMA descriptor state. The reset response does not do it.
- If a producer sends a new record instead of the old tail, QShell drops that record as the tail. The record ABI has no epoch tag that could tell them apart.

## Layouts

Fields in byte order. Fields are 4 bytes unless a size is given.

| Layout | Bytes | Fields |
|---|---:|---|
| `install_route` | 44 | `capability_id`, `context_id`, `source_endpoint_id`, `decoder_endpoint_id`, `correction_endpoint_id`, `syndrome_schema_id`, `correction_schema_id`, `initial_round_id`, `initial_route_version`, `output_window_rounds`, `queue_limit_records` |
| `set_service_state` | 8 | `endpoint_id`, `available` (1), `quarantined` (1), reserved (2) |
| `service_scheduler_policy` | 24 | `endpoint_id`, `mode` (1), reserved (3), `max_streams`, `max_records_per_stream`, `max_record_beats`, `service_interval_cycles` |
| `service_binding` | 16 | `endpoint_id`, `service_generation`, `physical_slot` (2), `lifecycle` (1), `available` (1), `quarantined` (1), `scheduler_configured` (1), `decoupled` (1), reserved (1) |
| `control_status` | 16 | `reset_generation`, `route_valid` (1), `service_state_valid` (1), `quiesced` (1), `faulted` (1), `snapshot_generation`, reserved (4) |
| `counter_snapshot` | 32 | `snapshot_generation`, `reset_generation`, `accepted_commands` (8), `rejected_commands` (8), `readback_commands` (8) |
| `datapath_snapshot` | 48 | `snapshot_generation`, `reset_generation`, `shell_cycles` (8), `ingress_accepted` (8), `ingress_rejected` (8), `corrections_accepted` (8), `corrections_rejected` (8) |
| `datapath_route_snapshot` | 48 | `snapshot_generation`, `route_capability_id`, `current_occupancy`, `high_water_occupancy`, `enqueued_records` (8), `dequeued_records` (8), `overflow_attempts` (8), `backpressure_cycles` (8) |
| `datapath_service_snapshot` | 48 | `snapshot_generation`, `service_slot` (2), `lifecycle` (1), reserved (1), `endpoint_id`, `service_generation`, `request_records` (8), `output_beats` (8), `backpressure_cycles` (8), `invalidated_records` (8) |
| `datapath_service_health_snapshot` | 48 | `snapshot_generation`, `service_slot` (2), `lifecycle` (1), reserved (1), `endpoint_id`, `service_generation`, `lifecycle_changes` (8), `generation_changes` (8), `healthy_entries` (8), `fault_entries` (8) |
| `datapath_route_latency_snapshot` | 48 | `snapshot_generation`, `route_slot` (2), `metric` (1), reserved (1), `route_capability_id`, reserved (4), `samples` (8), `minimum_cycles` (8), `maximum_cycles` (8), `total_cycles` (8) |
| `datapath_service_latency_snapshot` | 48 | `snapshot_generation`, `service_slot` (2), `lifecycle` (1), reserved (1), `endpoint_id`, `service_generation`, `samples` (8), `minimum_cycles` (8), `maximum_cycles` (8), `total_cycles` (8) |
| `route_health_threshold` | 16 | `capability_id`, `enabled` (1), reserved (3), `maximum_round_trip_cycles` (8) |
| `route_health_event` | 48 | `snapshot_generation`, `route_capability_id`, `event_valid` (1), reserved (3), `route_version`, `service_generation`, `route_slot` (2), reserved (2), `observed_round_trip_cycles` (8), `threshold_cycles` (8), `event_cycle` (8) |
| `datapath_rejection_reason` | 16 | `snapshot_generation`, `path` (1), reserved (1), `error_code` (2), `count` (8) |
| `datapath_control_event_snapshot` | 48 | `snapshot_generation`, `reset_generation`, `route_installs` (8), `route_commits` (8), `route_removals` (8), `quiesce_changes` (8), `threshold_crossings` (8) |
| `route_binding` | 48 | `capability_id`, `active_endpoint_id`, `active_route_version`, `active_service_generation`, `pending_valid` (1), `pending_reason` (1), reserved (2), `pending_endpoint_id`, `pending_service_generation`, `fallback_valid` (1), `last_commit_reason` (1), reserved (2), `fallback_endpoint_id`, `fallback_service_generation`, `last_commit_route_version`, `last_commit_endpoint_id` |
| `datapath_route_change_reason` | 16 | `snapshot_generation`, `reason` (1), reserved (3), `commits` (8) |
| `frame_context` | 16 | `context_id`, `qubit_count` (2), `physical_slot` (2), `frame_generation`, reserved (4) |
| `frame_word` | 32 | `context_id`, `frame_generation`, `physical_slot` (2), `word_index` (2), `x_value` (8), `z_value` (8), reserved (4) |
| `slot_trace_status` | 24 | `epoch`, `capacity`, `count`, `flags`, reserved (8) |
| `slot_trace_record` | 48 | `slot`, `endpoint_id`, `context_id`, `round_id`, `schema_id`, `capability_id`, `route_version`, `owner_generation`, `start_cycle` (8), `end_cycle` (8) |
