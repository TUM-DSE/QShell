# Slot pipeline and latency accounting

This architecture keeps the 250 MHz / 4 ns dynamic and 333 MHz / 3.003 ns static
clock configuration and the floorplan unchanged. Simulation verifies cycles and
protocol behavior, **not timing closure**. No clock exceptions are added.

Design rule: adding slots may cost a constant number of cycles, never timing.
Arbitration or selection on a latency path is either a registered grant over a
parallel request vector or a balanced tree whose logic depth is about
log2(N). Serial one-slot-per-cycle scans remain only in background bookkeeping
(fallback endpoint discovery), never on a per-record path.

## Registered links

Each physical slot has two-entry, non-fall-through request and return FF banks
(`qshell_stream_skid_stage`). Upstream ready is a local registered-occupancy
credit, never downstream ready. A count-one replacement sustains one
beat/cycle; recovery from full has a refill bubble. Request buffers retain route
and legacy-origin tags. Return buffers retain physical endpoint, generation and
legacy origin.

Each slot's decouple input is registered once next to the slot before it gates
the request cut or the validator. Generation and endpoint authority are compared
against local registered copies inside the stage. Both changes therefore take
effect one cycle after publication. This is equivalent to publishing them one
cycle later: Coyote's AXIS decoupler still masks the physical handshake
combinationally while decoupled, and management generation changes are
multi-cycle commands. Reset and scheduler flush act in the same cycle.

The return path is:

```
physical slot -> local return cut -> registered round-robin grant over the
              parallel slot request vector (balanced preferred/wrap trees)
              -> shared two-entry payload/metadata cut -> correction validator
              -> complete-record ownership acceptance -> frame commit -> host
```

The shared cut separates the wide slot mux from the validator-ready feedback
path. A producer stays locked until its complete record is consumed and the
validator becomes idle; the round-robin cursor then moves past it, so one
producer cannot hold the validator ahead of its siblings.

## Packet authority on the return path

Authority belongs to the physical packet, not to the cycle in which a beat
arrives. Each slot captures generation and endpoint with a packet's first raw
beat. Continuation beats inherit those values, never the live ones. Raw framing
(`return_packet_open`) is closed only by TLAST or by `aresetn`, the common
producer reset. Neither decouple nor a generation change closes it.

Consequences:

* A delayed tail from a previous image always names the old generation. The
  validator compares the first-beat authority with the live generation and
  rejects it, whatever the payload looks like (`+STALE_TAIL_ONLY` directed test).
* Return cuts do not flush on generation change (`STALE_FLUSH = 0`). Buffered
  prefixes are delivered and rejected as complete records, so the validator
  never waits for a tail that was destroyed in a cut.
* If a slot is reconfigured while one of its return packets is open, the new
  image's first record is treated as that packet's tail and rejected, fail
  closed. Normal retirement already requires every raw packet to be closed
  before a slot is retired.
* A route with an open in-flight return record cannot be retired until the
  record completes. REMOVE waits for retirement rather than discarding it.

## Safety and accounting

* Reset/epoch invalidation flushes every acknowledged buffered prefix, the
  shared parser and pending commit authority. Per-slot raw drain bits retain
  only genuinely unacknowledged packet suffixes. An acknowledged terminal
  destroyed by the flush does not leave the validator waiting for another
  terminal. Repeated resets preserve unresolved suffixes, which are dropped
  locally and never become legacy or trusted records. Legacy drain obligations
  participate in the INSTALL fence; all raw drains participate in retirement.
* Decouple hides buffered requests one cycle after it is asserted. The
  validator rejects a record whose producer was decoupled or whose generation
  changed before ownership acceptance.
* The validator captures physical producer identity and generation with the
  first beat. Metadata is never reconstructed from mutable slot bindings later.
* Quiesce blocks new work without erasing same-epoch buffered requests. REMOVE
  disables admission but does not erase held traffic or retained correction
  ownership. Retirement includes local request reservations, local returns,
  the shared return cut, the validator and frame idle.
* A request terminal handed into a boundary cut stays in queue occupancy until
  physical delivery. Counts use a balanced narrow tree ending at a register,
  not an N-deep 32-bit adder. An immediate reservation conservatively reports
  full admission occupancy during an in-flight count update.
* INSTALL alone requires the legacy buffers to be empty. The legacy fence is
  registered before the dispatcher's configuration grant.

## Cycle budgets

Added idle latency relative to the base architecture, for N slots. "Tree" is
combinational depth inside one cycle, not cycles.

| Path | Added cycles | Notes |
|---|---:|---|
| Dispatcher endpoint lookup and service check | 3 − k, where the base serial scan cost k ∈ [1, N] | registered parallel compare, lowest-index tree (log2 N), registered eligibility check of the selected slot |
| Route version increment | 0 in steady state | own register stage; commits wait at most 1 cycle after a commit |
| Scheduler head eligibility | +1 | per route, registered before round-robin |
| Request slot cut | +1 | |
| Return slot cut | +1 | |
| Return grant | +1 | registered RR grant, trees of depth log2 N |
| Shared return cut | +1 | |

Request direction: 5 − k cycles, i.e. a fixed 5 cycles for lookup, check,
scheduler eligibility and slot cut, replacing the base 1..N-cycle scan.
Return direction: +3 cycles, independent of N. The previous serial return scan
cost N+3 (minimum 4).

The standalone scheduler test measures:

| Policy | Input terminal to first output handshake | Single-beat output interval |
|---|---:|---:|
| Exclusive | 1 | 2 |
| Shared | 6 | 4 |

Including the local request cut, admission uses startup L=2/7 and per-record
gap g=1/3 for exclusive/shared respectively:

```
T_queue_cycles = (streams * records_per_stream - 1)
               * max(max_record_beats + g, service_interval_cycles) + L
```

Both own backlog in exclusive mode and the gap on every queued record are
charged. Arithmetic, including record-beats-plus-gap, is checked for overflow.
Operator dispatch/return profiles remain separate; do not charge these
scheduler and request-cut cycles again there. There is no generic fixed bound
under unbounded external backpressure. Toy evaluation/paper input profiles are
not hardware calibration and are unchanged; derived evaluations can change
because admission is stricter.

## Measured opaque-loopback profile

`qshell-record-latency` and `qshell-record-latency-shared` sweep all payload
lengths 0..731 and 128 randomized-backpressure records for each slot count.
No-stall request-start-to-ownership-acceptance telemetry, in shell cycles:

| Slots | Exclusive | Shared |
|---|---:|---:|
| 2 | 17..22 | 27..39 |
| 3 | 17..22 | 27..39 |
| 5 | 17..22 | 27..39 |

The ranges are identical across slot counts. The test enforces a constant
pipeline allowance (not one that grows with N) against the recorded baseline,
and a constant bound on return credit-recovery stalls. These are measured
ranges, not worst-case admission proofs for arbitrary traffic. Telemetry is not
raw elapsed latency: one-beat request-start is the following validation cycle,
while multi-beat request-start is ingress EOR acceptance.

Physical setup/hold closure requires separate unchanged-clock OPT and routed
review; this document does not claim it.
