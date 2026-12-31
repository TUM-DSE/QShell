# Heterogeneous host replay

`qshell mixed-replay` issues one syndrome record per manifest stream per round.
Each stream specifies a service endpoint, expected physical region, route
identity, schemas, input payload file, known correction file, and response bound.
The TSV manifest has exactly eleven tab-separated fields, in this order:

```text
endpoint  region  source_endpoint  correction_endpoint  capability  context  syndrome_schema  correction_schema  payload_hex_file  expected_correction_hex_file  response_bound_bytes
```

Fields are unsigned decimal numbers except the two file paths. Data files have
one hex-encoded payload per nonblank line; `#` lines are ignored. Paths are
resolved relative to the manifest. Input and known-answer files must have the
same number of records for every stream. A service endpoint maps to one physical
region but can have multiple contexts/routes; setup sets the scheduler stream
limit from that endpoint's manifest count. `response_bound_bytes` includes the
48-byte QShell record header.

Example invocation:

```sh
qshell mixed-replay --manifest streams.tsv --output replay.jsonl \
  --setup --packed-return
```

Build the resident shell with `-DQSHELL_PACKED_HOST_RETURN=ON` to opt in.
The Nix constructor exposes `packedHostReturn = true` (V80 only), with explicit
strict one- and three-region outputs:

```sh
nix build .#qshell-v80-packed-shell
nix build .#qshell-v80-regions-packed-shell
```

Both legacy shell outputs keep packing disabled. The one-region packed output
is the transport-equivalent baseline for the mixed layout; timing closure and
native PR preservation must be checked for each actual artifact before use.
`--packed-return` is mandatory and must match the compile-time image capability
advertised by bit 7 of the top byte of QShell's existing read-only `REG_VERSION`
word. Commands check this before route setup or data traffic. Existing
`replay --packed-return` retains the same endpoint/route groups, JSON telemetry
fields, and exact `--response-bytes` contract while receiving the group's
corrections as one packed host stream. `mixed-replay --packed-return` uses the
manifest's heterogeneous endpoints, schemas, payload sizes, and KAT files.
Unpacked `replay` and `raw-roundtrip` reject a packed image; packed replay rejects
a legacy image. The default QShell build leaves the capability clear and
preserves legacy wire behavior.

`--setup` resets the epoch and binds services in ascending physical-region
order. `--mode` selects the scheduler mode set up for every service:
`bounded` (the default), `exclusive` (one manifest stream per service), or
`auto` (exclusive for a service with one stream). A later `qshell replay`
without `--setup` reads the mode back from the service and reports it. The manifest must include a real service stream for every region from
zero through the highest requested region; setup verifies each reported slot.
`--setup-only` requires `--setup`, performs that same owner/scheduler/route
configuration, and returns before constructing the DMA transport or sending
traffic. It is useful for preparing a live swap; the explicit `--packed-return`
opt-in is still required. The current public control API allocates each new
endpoint to the first unbound physical slot and has no requested-slot field.
Thus the manifest's `region` is verified after allocation, not honored as an
allocation request: setup-only does not fix that limitation. Supply all regions
from zero through the highest requested region in ascending order, and setup
fails if allocation does not match the manifest; an explicit sparse-slot
request requires an ABI/RTL/driver change and is not supported.
Without `--setup`, sparse regions are allowed only after active binding, route
owner, route version, and service generation checks. Optional `--slot-trace`
enables bounded passive boundary tracing (capacity is checked before each
round's data traffic); the default remains off and preserves the legacy JSON
lines. Each batch is cleared, epoch-checked, armed, and verified before TX;
after packed DMA completion and known-answer validation it is frozen and read
as one coherent expected-epoch snapshot. Invalid, overflowed, partial, extra,
or identity-mismatched evidence rejects the run. Trace identity uses the
manifest's INPUT syndrome schema (not the correction schema) and record
sequence. Intervals are output in manifest order, regardless of record
completion order.

Trace output includes the capture epoch and validated frozen count/capacity/
flags, plus raw common-clock start/end/duration cycles. The passive observer
registers accepted request/correction beats per slot before parsing; it carries
the acceptance-cycle counter and ownership identity through that pipeline, so
reported cycles remain the original handshake cycles and the datapath is never
stalled. Freeze with queued observer work fails closed; clear discards queued
work as part of starting a new epoch. Pairwise overlap output
includes only distinct physical slots (multiple contexts sharing one slot are
not reported as physical-slot concurrency). Each pair reports overlap divided
by each interval and by the shorter interval; these fractions are zero for
zero-duration intervals. Touching windows have zero overlap. Per
slot p50/p99 use linear interpolation at `p*(n-1)` between sorted observations;
max is exact. Values are cycles only; no clock frequency or nanoseconds are
inferred. The evidence describes simultaneously in-flight physical-slot work,
not internal engine-stage overlap or proof of engine execution. Compare solo
and concurrent runs externally.

Manifest order is retained
for TX issue: all per-record input DMA descriptors are posted in that order
before the host waits for the batch. The Coyote gateway vFPGA remains 0;
`--device` selects the FPGA device and is not a physical region.

## Packed host-return path

The packed mode is a QShell host-replay adapter, not a peer-stream feature. The
static opt-in image keeps the existing return stream on gateway destination 0.
Every validated correction remains one intact QShell AXI record with the same
header, payload, beat count, and TLAST. Only unused bytes in each record's
already-existing final beat are zeroed, and that beat's TKEEP is made full. The
adapter is combinational and adds no beats or pipeline cycles; legacy images
retain the existing TKEEP/data behavior.

In a single-region image the host-write credit logic below sits in the
gateway application wrapper; multi-region images forward host streams in every
application wrapper instead (see [`multi-slot.md`](multi-slot.md)).
Coyote's host-write credit logic waits for the requested number of beats;
`req_credits_wr` and `axis_mux_user_wr` do not terminate descriptors on TLAST.
The QDMA C2H wrapper also creates TLAST from descriptor beat count and uses
TKEEP-derived `mty` only on the descriptor-final beat. Therefore the host posts
one destination-0 aggregate write descriptor per round, with length
`sum(round_up_64(48 + expected_payload_bytes))`. Its parser splits this into PMTU_HOST chunks, including inside a record. In the
pinned Coyote tree `PMTU_HOST` is 4096 bytes; `common_infrastructure.tcl` rounds
host FIFO size up to `nn >= PMTU` and configures its depth as
`n_outs * (nn / 64)` beats. Thus each parsed chunk (64 beats at the current
default) fits even a one-outstanding FIFO. The current QShell U280 simulation
image uses eight outstanding requests and a 512-beat host FIFO. The behavioral
path test models that depth. The host parses each
beat-aligned QShell header, advances by the record's rounded-up beat length,
and then matches responses by exact class/context/round/schema/source/
destination/capability/version/sequence identity, independent of output order.

Known-answer files provide exact per-round output lengths and payloads. The
aggregate RX buffer is poisoned before DMA; exact header, framing, bound, zero
pad, and known-answer checks reject truncated, malformed, missing, duplicate,
unexpected, and wrong responses. Before/after datapath snapshots also require
exactly one ingress and accepted correction per manifest stream, with no
increase in rejection counters. A missing whole beat leaves Coyote's aggregate
credit short and times out before parsing. Header length alone is not treated as
evidence of received bytes.

Coyote's host API exposes completed descriptor counts, not actual byte counts.
The packed path relies on the QShell correction validator to emit only complete
records and on the static adapter's beat-preserving padding contract; it does
not infer physical producer identity from Coyote `dest`.
`run_qshell_control_return_modes_test.sh` simulates the actual QShell return
path with capability off/on and compares per-record input-to-return cycles.
`run_qshell_packed_coyote_path_test.sh` instantiates the pinned Coyote
`local_credits_host_wr`, including its real queues, parser, credits, destination
mux and stream mux, followed by `qdma_wr_wrapper`. Only generated vendor FIFO,
register-slice and ECC IP are modeled. It checks reordered d3/d13-sized records,
PMTU splits, QDMA `mty`, completions, bounded output stalls, producer backpressure,
stalled-output stability and early-TLAST credit stall. Both modes must retain
identical beat counts and handshake-cycle spans. The public Nix checks are
`qshell-packed-coyote-path` and `qshell-packed-return-parity`; the latter also
exercises the actual QShell formatter across native payload sizes 0 through731.
The Coyote check uses a separately pinned, check-only Verilator: the main
compiler cannot elaborate Coyote's interface-sized queue parameter. Other
packages keep the main toolchain. These component-level simulations do not establish simultaneous
decoder execution; that requires separate hardware instrumentation/common-clock
evidence.
