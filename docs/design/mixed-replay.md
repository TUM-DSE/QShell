# Mixed replay

`qshell mixed-replay` drives decoders in several slots at once and checks every correction byte for byte. Each round it sends one syndrome record per manifest stream, then waits for all corrections.

```sh
qshell mixed-replay --manifest streams.tsv --output replay.jsonl --setup --packed-return
```

## Manifest

A TSV file with exactly eleven tab-separated fields per stream:

| # | Field | # | Field |
|---:|---|---:|---|
| 1 | `endpoint` | 7 | `syndrome_schema` |
| 2 | `region` (expected slot) | 8 | `correction_schema` |
| 3 | `source_endpoint` | 9 | `payload_hex_file` |
| 4 | `correction_endpoint` | 10 | `expected_correction_hex_file` |
| 5 | `capability` | 11 | `response_bound_bytes` |
| 6 | `context` | | |

- Numbers are unsigned decimal. Paths are relative to the manifest.
- Data files hold one hex payload per line. Blank and `#` lines are skipped. A stream's two files have the same number of lines.
- `response_bound_bytes` includes the 48-byte header.
- An endpoint maps to one slot and may serve several streams.

## Setup

- `--setup` resets the epoch and binds services in slot order. Each service's stream limit is its number of streams. Since each new endpoint gets the first free slot, the manifest needs a stream for every slot from 0 up. Setup then checks that each endpoint got its slot.
- `--mode` picks the scheduler: `bounded` (default), `exclusive`, or `auto` (exclusive for a service with one stream). A later run without `--setup` reads the mode back.
- `--setup-only` configures services and routes and exits, for example before a live swap.
- Without `--setup`, the tool checks bindings, route owners, versions and service generations first.

## Packed host return

Coyote's host write path waits for the number of beats it was asked for and does not end a write at `tlast`. Corrections from different slots differ in length and arrive in any order. So the host posts one write per round to vFPGA 0, of `sum(round_up_64(48 + payload_bytes))` bytes over the round's expected corrections. A packed image zeroes the unused bytes of each correction's last beat and marks the beat full. Beat counts and `tlast` stay the same, and no cycles are added.

`--packed-return` is required and must match the image (bit 63 of control register `0x008`). Build such images with `packedHostReturn = true`, for example `qshell-v80-regions-packed-shell`. Plain `replay` and `raw-roundtrip` refuse a packed image.

The host walks the buffer record by record and matches each correction to its stream by its full identity (class, context, round, schema, source, destination, capability, version, sequence). It checks header, framing, bound, padding and payload. Snapshots before and after must show one accepted syndrome and one accepted correction per stream, and no new rejections. A missing beat leaves the write short, so the round times out.

## Slot trace

`--slot-trace` records when each slot got its request and returned its correction, in shell cycles. It needs an image built with `slotTraceFifo = true`. The output gives per-record intervals, the overlap of each pair of slots, and per-slot p50, p99 and maximum. It shows work in flight in several slots at once, not what happens inside a decoder.
