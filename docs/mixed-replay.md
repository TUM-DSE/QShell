# Heterogeneous host replay

`qshell mixed-replay` sends one syndrome record per manifest stream per round
and checks every correction against a known answer:

```sh
qshell mixed-replay --manifest streams.tsv --output replay.jsonl \
  --setup --packed-return
```

## Manifest

A TSV file with exactly these eleven fields per stream:

```text
endpoint  region  source_endpoint  correction_endpoint  capability  context  syndrome_schema  correction_schema  payload_hex_file  expected_correction_hex_file  response_bound_bytes
```

- All fields except the two files are unsigned decimal numbers.
- Data files hold one hex payload per nonblank line; `#` lines are ignored.
  Paths are relative to the manifest. Input and known-answer files have the
  same number of records in every stream.
- An endpoint maps to one physical region and may carry several
  contexts/routes; setup sets its scheduler stream limit to its number of
  manifest streams.
- `response_bound_bytes` includes the 48-byte record header.

## Options

- `--packed-return` is mandatory and must match the image: bit 7 of the top
  byte of the read-only `REG_VERSION` word advertises packed return. It is
  checked before route setup or traffic. Unpacked `replay` and `raw-roundtrip`
  reject a packed image; packed replay rejects a legacy one.
- `--setup` resets the epoch and binds services in ascending region order.
  The manifest must contain a stream for every region from 0 to the highest
  one; each slot is verified after allocation. The control API allocates a
  new endpoint to the first unbound slot and has no requested-slot field, so
  `region` is checked, not requested. Without `--setup`, sparse regions are
  allowed after the binding, route owner, route version and service
  generation checks.
- `--mode` sets the scheduler mode of every service at setup: `bounded`
  (default), `exclusive` (one stream per service) or `auto` (exclusive for a
  service with one stream). `qshell replay` without `--setup` reads the mode
  back from the service.
- `--setup-only` (with `--setup`) configures owners, schedulers and routes
  and returns before any DMA, for example to prepare a live swap. It still
  needs `--packed-return`.
- `--slot-trace` enables the passive per-slot boundary trace (off by
  default; the default JSON lines are unchanged). See below.

`--device` selects the FPGA; it is not a region. The gateway vFPGA is always 0.
`replay --packed-return` keeps its endpoint/route groups, telemetry fields and
exact `--response-bytes`, but receives each group's corrections as one packed
stream.

## Packed shells

Packed return is a compile-time option, off by default
(`-DQSHELL_PACKED_HOST_RETURN=ON`, Nix `packedHostReturn = true`, V80 only):

```sh
nix build .#qshell-v80-packed-shell
nix build .#qshell-v80-regions-packed-shell
```

The one-region packed shell is the transport baseline for the mixed layout.
Check timing and PR compatibility of each artifact before use.

## Slot trace

With `--slot-trace`, every batch is cleared, epoch-checked, armed and verified
before TX; after DMA completion and the known-answer checks it is frozen and
read as one snapshot of the expected epoch. Invalid, overflowed, partial,
extra or mismatched evidence fails the run. Capacity is checked before each
round. Trace identity uses the manifest's input syndrome schema and the
record sequence; intervals are reported in manifest order.

The observer registers accepted request/correction beats per slot and carries
the original handshake cycle, so it never stalls the datapath. Freezing with
queued observer work fails; clear discards it.

The output has the capture epoch, frozen count/capacity/flags and raw
common-clock start/end/duration cycles. Pairwise overlap covers distinct
physical slots only, as a fraction of each interval and of the shorter one
(zero for zero-length or touching intervals). Per-slot p50/p99 interpolate
linearly at `p*(n-1)`; max is exact. Values are cycles; no frequency is
assumed. The evidence shows physical-slot work in flight at the same time,
not engine-internal overlap. Compare solo and concurrent runs yourself.

## Packed host-return path

The host posts all input descriptors of a round in manifest order, then waits.
Corrections return on gateway destination 0. Each correction stays one intact
QShell record (same header, payload, beat count and TLAST); only the unused
bytes of its final beat are zeroed and that beat's TKEEP made full. The
adapter is combinational and adds no beats or cycles.

Coyote's host-write credits wait for the requested number of beats
(`req_credits_wr` and `axis_mux_user_wr` do not end a descriptor on TLAST),
and the QDMA C2H wrapper takes TLAST from the descriptor beat count and uses
the TKEEP-derived `mty` only on the final beat. So the host posts one
destination-0 write per round of length
`sum(round_up_64(48 + expected_payload_bytes))`. Coyote splits it into
`PMTU_HOST` (4096-byte) chunks, also inside a record; the host FIFO holds at
least one chunk. The U280 simulation image uses eight outstanding requests
and a 512-beat host FIFO.

In a single-region image these credits sit in the gateway application
wrapper; multi-region images forward host streams in every wrapper (see
[`multi-slot.md`](multi-slot.md)).

The host parses each beat-aligned header, advances by the record's rounded
beat length and matches responses by class, context, round, schema, source,
destination, capability, version and sequence, in any order. The RX buffer is
poisoned before DMA; header, framing, bound, zero-pad and known-answer checks
reject truncated, malformed, missing, duplicate, unexpected and wrong
responses. Datapath snapshots must show exactly one ingress and one accepted
correction per stream and no new rejections. A missing beat leaves Coyote's
credit short and times out before parsing. Coyote reports completed
descriptors, not byte counts, so correctness rests on the validator emitting
only complete records and on the beat-preserving padding.

## Tests

- `run_qshell_control_return_modes_test.sh` simulates the QShell return path
  with packing off and on and compares per-record input-to-return cycles.
- `qshell-packed-coyote-path` runs the pinned Coyote `local_credits_host_wr`
  (queues, parser, credits, destination and stream mux) and `qdma_wr_wrapper`,
  modeling only vendor FIFO, register-slice and ECC IP: reordered d3/d13-sized
  records, PMTU splits, QDMA `mty`, completions, output stalls, producer
  backpressure and early-TLAST credit stall, with identical beat counts and
  cycle spans in both modes. It uses a separate pinned Verilator, because the
  main one cannot elaborate Coyote's interface-sized queue parameter.
- `qshell-packed-return-parity` also runs the QShell formatter over payload
  sizes 0 to 731.

These are component simulations; simultaneous decoder execution needs
hardware evidence.
