# Distributed service structure (250 MHz on the V80 three-slot layout)

Clocks (4 ns QShell, 3.003 ns static), slot layout and floorplan ranges are
unchanged. This note extends `slot-pipelining.md`.

## Why

Routed probes of the slot-pipelining design (`distributed-slots` v01, 2026-12-18)
show that QShell's failing 250 MHz paths are not slot-crossing paths. They are
7–11 logic-level cones between the shared blocks, with 80–90 % of the delay in
routing:

| family (worst slack, v01) | cone |
|---|---|
| control splitter write → `command_buffer` (−2.46) | AXI-Lite address/strobe decode straight into a 512-bit buffer |
| dispatcher `route_active_version` → scheduler enqueue, latency, occupancy (−2.42) | dispatcher output valid/route is combinational from route tables into scheduler enables |
| `service_lookup_match_slot`, `execution_command` → `response_staging` (−2.37) | response assembly muxes every service and route table |
| dispatcher `config_found_index`/`config_matched_service_index` → per-route tables (−2.2) | indexed write into every route table entry |
| `route_active_version` → route health, removals, round-trip maxima (−2.19) | event compare and update in the same cycle |
| dispatcher `enforcement_active` → validator event registers (−2.09) | cross-block event decode |
| one reset copy, fanout 6767 (−2.08) | all `qshell_control_copy` instances merged into one register |
| scheduler `output_route` → dispatcher route tables (−1.97) | feedback event decode |
| control `service_generation` → scheduler output-queue head (−1.93) | central generation compare at every slot's queue |

## Structure

Every block boundary carries a narrow registered token, and every per-slot
decision uses per-slot copies of the state it needs.

```
host ─ ingress cut ─ dispatcher ─ dispatch token ─ scheduler (central arbiter)
                                                     │ grant per slot
             per slot s: output queue[s] ─ request cut ─ link ─ slot edge ─ slot
             per slot s: slot ─ edge ─ link ─ return rx ─ return cut ─┐
                                    correction validator ◄─ return token ┘
control target ─ registered config tokens ─► dispatcher / scheduler / per-slot copies
```

* **Per-slot dispatch.** Each slot owns its output queue, request cut and a
  registered copy of its service state (available, generation, endpoint). The
  head-of-queue generation check reads only that local copy.
* **Central arbiter.** The scheduler keeps the per-service registered grant over
  a parallel request vector (depth about log2(routes)), unchanged in cycles.
* **Dispatch token.** The dispatcher's output (record beat, route, service slot,
  generation) is registered before the scheduler. The scheduler never sees
  dispatcher route tables combinationally.
* **Per-slot return.** Each slot's return RX and return cut stay next to the
  slot; the return cut already carries endpoint, generation and route
  registered into the validator. (A further return token is reserved for later,
  +1 cycle.)
* **Control as tokens.** Control-plane updates reach blocks as registered
  (one-hot target, value) tokens: AXI-Lite command-word writes, route-table
  writes, telemetry/health events and responses. Each is one registered cycle
  on the control path, never on the record path.
* **Reset and flush.** One source register; each block and slot gets its own
  copy, kept apart from the others in synthesis (each copy in its own preserved
  hierarchy). Wide payload banks take no reset or flush.

## Added cycles (N = number of slots, S = relay stages)

Relative to the e567e35 baseline (slot link already S+1 request, S+2 return):

| path | added cycles | depends on N |
|---|---|---|
| request (host → slot): host ingress cut + dispatch token | +2 | no |
| request: scheduler output-queue input stage (route memory and application boundary are separate hops; third queue entry keeps one beat per cycle; single-beat records from one service are spaced 3 cycles instead of 2) | +1 | no |
| dispatcher: ownership count pipeline (`CONFIG_OWNERSHIP_DRAIN`) | +2 per configuration command | no |
| return (slot → host): host egress cut | +1 | no |
| control: command-word write token, service-lookup select state | +1 each | no |
| control: command decode state, response body stage | +1 each | no |
| control: response row selection (`STATE_RESPONSE_ROWS`), counters from registered events | +1 | no |
| dispatcher: configuration match vectors (`CONFIG_MATCH`) before the lookup search | +1 per configuration command | no |
| Pauli frame management: selected-slot registers (`MGMT_SELECT`) | +1 per management command | no |
| telemetry: latency statistics register clear and events once | +1 | no |
| slot edge: generation/endpoint relay register (edge observes authority changes one cycle after the shared cut; request tx ignores acknowledgements for RELAY_STAGES + 1 cycles) | 0 record cycles; +1 cycle of authority observation at the edge | no |
| control: AXI-Lite write commits from the held beat | +1 per write | no |
| control: route request announced before acceptance (fence registers) | +1 per request | no |
| authority copies (directory, quiesce, slot-0 usability) to consumers | +1 publication delay, no record cycle | no |
| correction acceptance grant (dispatcher → validator, registered) | 0 steady state, +1 after a dispatcher transition | no |
| correction ownership update (validator → dispatcher token) | +1, off the record path | no |
| telemetry: round-trip health event stage | +1 | no |
| telemetry: split 64-bit latency subtraction (route return +2, service round trip and health event +1) | +1/+2 | no |

Request total over the pre-pipelining design: (S+1) + 3; return: (S+2) + 1.
With S = 1 (the shipped relay depth): 5 request, 4 return; with S = 2: 6 and
5. Both are at most 6 for S ≤ 2 and constant in N. The ownership-interface and telemetry changes add no cycles
to the request path; on the return path the registered acceptance grant
adds no cycle while the dispatcher is idle and at most one cycle when the
dispatcher left a busy state (record, configuration, lookup) in the cycle
before acceptance. The constants live in `qshell_slot_link_pkg`
(`host_ingress_added_cycles`, `host_egress_added_cycles`,
`dispatch_token_added_cycles`, `output_queue_added_cycles`). The correction validator's registered
first-beat decode and delayed tail framing check add no return cycle: the
decode stage is hidden behind the header lookup (at least four cycles), and
the last beat's framing result is ready in the first `ST_ACCEPT` cycle.

Admission: the dispatch token sits in front of the scheduler. The service's
occupancy and route-idle reservations are set at the dispatcher handshake and
released only when the token cut holds no beat of that route, so admission
and retirement never see a record in flight as absent.

## Implemented so far (2026-12-19)

* host ingress cut; dispatch token cut (`qshell_token_cut`) with
  reservation hand-off;
* scheduler-local registered copies of service generation/availability,
  feeding the per-slot output queues;
* control target: command-word write token, `STATE_SERVICE_SELECT` with
  registered `selected_*` slot state;
* dispatcher: narrow signed config indices, registered health-event stage;
* reset/flush copies kept in their own hierarchy (`keep_hierarchy`), because
  synthesis merged all `qshell_control_copy` registers into one (fanout 6767);
* control target: `STATE_DECODE` registers header, body and snapshot-request
  checks; `finish_response` registers the header and a one-hot body source,
  and `STATE_RESPONSE_STAGE` assembles `response_staging` from registers
  (responder data is captured every cycle). Service state is written from
  registered per-slot apply strobes and an epoch-reset strobe, with exact
  registered generation-exhausted and init-pending flags;
* correction-ownership interface: `accept_ready` is a dispatcher register,
  computed from the previous cycle's idle conditions minus any transition
  that could end them, and the acceptance handshake reaches the dispatcher as
  a registered token (route, owner, end of round) applied one cycle later;
* validator latency events: two-stage split subtraction, payloads without
  enable or reset, valid bits from the handshake;
* control target: one kept reset copy per register group (AXI-Lite, command,
  service state) made from the first reset stage; resets applied last, so
  payload registers (requests, snapshot banks, response buffer) have no
  reset. The validator applies reset and flush last and only to control
  state.

* correction validator (ctl02): `ST_DECODE_FIRST` registers the first-beat
  checker results; each tail beat's framing is checked one cycle after
  acceptance from registered keep/last, a registered final keep mask, a
  final-beat flag and the remaining payload (no popcount: a contiguous
  keep's byte count is its first-zero position). A framing error found in
  the first `ST_ACCEPT` cycle is rejected there, before the header decision,
  as it was in `ST_CAPTURE`;
* host egress cut (`qshell_token_cut`) on host stream 0: Coyote's register
  slice sees registered valid/data/keep/last, never the frame/passthrough
  selection (`enforcement_active`, `service_state_valid`);
* control authority copies (`qshell_authority_copy`, kept hierarchy, one per
  consuming block): slot-0 usability for ingress steering, return capture
  and egress selection; the dispatcher's service directory and quiesce
  state. Route-config fences are registers in the config pipeline: a
  request is announced one cycle before acceptance, so the fences rise before
  the dispatcher sees it, as before;
* control target: AXI-Lite writes commit from the held beat with the address
  class and static data checks decoded at accept; snapshot banks load on
  registered per-bank strobes (`snapshot_bank_capture`) that equal
  `STATE_SNAPSHOT_FINISH`.

Logic levels (ctl01 routed probe → structure after ctl02, by inspection):

| family | ctl01 | now |
|---|---|---|
| merge cut `read_ptr` → validator framing code / remaining payload | 8 | 1 into registered keep/last; check from registers ≈ 5 |
| validator `captured_first_beat` → `correction_input_complete_cycle` | 8 | checker → registers ≈ 5; `ST_CHECK_FIRST` decision 2 |
| `service_state_valid` / `enforcement_active` → Coyote host_axis | 6 / 2 | 1 (egress cut registers); selection ends at the cut ≈ 3 |
| `service_state_valid` → request cut data, ingress cut `read_ptr` | 4–5 | from a local copy, 2–3 |
| control `state` → dispatcher capture, return RX `read_ptr` | 5 | fence registers, 2–3 |
| control `service_state_valid`/`service_endpoint_id` → dispatcher fallback decision | 7 / 10 | source is a local copy; the dispatcher's own compare logic is unchanged (owned by the distributed worker) |
| splitter → control `state` / response registers | 6–10 | decode into held flags 2–3; commit ≈ 4 |
| control `state` → snapshot banks | 2, high fanout | 1 from a replicated strobe register |

Acceptance grant safety: the grant is registered only if the dispatcher's
ingress state is idle, no ingress beat, configuration grant or request, or
ownership query happens in that cycle, and the lookup, configuration
response and error each idle next cycle. While the validator offers a
record, ingress and configuration grants are blocked, so the conditions hold
when the grant is used (checked by a simulation assertion). The ownership
memory write and open-owner update land one cycle after the handshake; the
next ownership-memory access (a new query, a release or configuration
lookup, or a round retention) is at least two cycles after the handshake.

Safety properties are unchanged: generation and endpoint checks use registered
copies that update one cycle after publication (as with the existing decouple
register); the dispatcher's directory and the slot-0 usability copies follow
the same rule, so every consumer sees a publication at the same depth, which
is equivalent to the control target publishing one cycle later (its own
responses leave several cycles after the state change). The dispatcher's
`service_available` copy therefore follows a decouple change after two
cycles; a record dispatched in that window is dropped at the slot's request
cut, which invalidates on its own one-cycle decouple copy; stale-tail rejection, reset lost-tail handling, quiesce and epoch
draining act at the same boundaries as before.
