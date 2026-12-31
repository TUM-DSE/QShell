# Record ABI

The source of truth is [`abi/qshell-abi.json`](../../abi/qshell-abi.json). The C++ and SystemVerilog constants are generated from it. `nix flake check` checks that they are current. To regenerate them:

```sh
nix run .#update-generated-abi
```

All integers are little-endian. A stream beat is 64 bytes.

## Header

Every record starts with a 48-byte header.

| Bytes | Field | Rule |
|---:|---|---|
| 0–3 | `magic` | ASCII `QSH2` |
| 4 | `abi_version` | `2` |
| 5 | `record_class` | see below |
| 6–7 | `flags` | see below; other bits zero |
| 8–9 | `header_bytes` | `48` |
| 10–11 | reserved | zero |
| 12–15 | `payload_bytes` | exact payload length |
| 16–19 | `context_id` | zero is valid |
| 20–23 | `round_id` | counts modulo 2^32; zero is valid |
| 24–27 | `schema_id` | nonzero |
| 28–31 | `source_endpoint_id` | sender |
| 32–35 | `destination_endpoint_id` | zero at syndrome ingress; the shell fills it in |
| 36–39 | `route_capability_id` | nonzero route handle |
| 40–43 | `route_version` | zero at syndrome ingress; nonzero after dispatch |
| 44–47 | `record_sequence` | starts at zero per class and round |

Record classes: 1 syndrome, 2 correction, 3 control, 4 error.

Flags:

| Bit value | Flag | Allowed on |
|---:|---|---|
| `0x0001` | `END_OF_ROUND` (EOR) | syndrome and correction |
| `0x0002` | `CONTROL_RESPONSE` | control |

Error records have zero flags.

## Schemas

| ID | Schema | Owner |
|---:|---|---|
| `0x00000001` | `opaque_loopback` | QShell loopback app |
| `0x00030001` | `pauli_frame_xor` | QShell frame store, see [control](control-mmio.md#frame-contexts) |
| `0xffff0001` | `control` | QShell |
| `0xffff0002` | `error` | QShell |

Decoders pick their own nonzero schema IDs and payload formats. QShell does not read decoder payloads. It only checks that a record's schema matches its route. Decoder encoders and their tests belong in the decoder repository.

## Beat framing

`tkeep` is always a contiguous mask of the low bytes.

1. The first beat holds the header and up to 16 payload bytes.
2. A header-only record has 48 valid bytes and `tlast`.
3. A payload of up to 16 bytes ends in the first beat, with `48 + payload_bytes` valid bytes.
4. Otherwise the first beat is full and has no `tlast`. Continuation beats carry payload from byte 0.
5. Every continuation beat but the last is full. The last has exactly the remaining bytes and `tlast`.
6. There are no empty continuation beats.

A parser that sees a sparse `tkeep`, an early or late `tlast`, a wrong length, an unknown field or a size limit violation rejects the record and drops beats up to the next `tlast`.

[`abi/golden-fixtures.json`](../../abi/golden-fixtures.json) holds reference records: an empty syndrome, a short opaque record, a two-beat record, a one-byte last beat, a full last beat, an install-route control record and a sequence error. Both the C++ and the SystemVerilog tests use them.

## Order and replay

- For each route, a syndrome's `round_id` must equal the expected round and its `record_sequence` the expected sequence. The test is equality, so duplicates and replays fail.
- The sequence counts up for each accepted record. An accepted EOR record resets it and advances the round.
- The first accepted syndrome of a round fixes the decoder endpoint and route version that own the round. The dispatcher writes both into every record it forwards.
- A staged route change takes effect only after the owner accepts the EOR record.
- Route version 0 is never installed. Version `0xffffffff` cannot be advanced; install a new route instead.
- A correction keeps the capability, version, context and round of its syndrome. The return path checks the decoder source, destination, schema and sequence against the round owner.
- The last correction of a round carries EOR. A later correction for that round is a duplicate. Rounds older than the route's output window are stale.
- Reset starts a new epoch. It clears routes, owners, queues and replay state. A capability ID cannot be reused within an epoch.

## Control records

Control records use a separate management channel. Their payload starts with a 16-byte header:

| Bytes | Field |
|---:|---|
| 0–1 | `opcode` |
| 2–3 | `flags` (`RESPONSE` = 1) |
| 4–7 | `request_id` |
| 8–9 | `body_version` (`1`) |
| 10–11 | `body_bytes` |
| 12–15 | reserved, zero |

Opcodes and bodies are listed in [control MMIO](control-mmio.md#operations). A command either applies in full or not at all.

## Error records

The payload is 24 bytes:

| Bytes | Field |
|---:|---|
| 0–1 | `code` |
| 2 | `scope`: 1 drop record, 2 abort round, 3 disable route, 4 quarantine service |
| 3 | `offending_class` |
| 4–7 | `detail` |
| 8–15 | `observed` |
| 16–23 | `expected` |

Errors never send a payload to another endpoint.

Error codes:

| Code | Name | Code | Name |
|---:|---|---:|---|
| 1 | `malformed_record` | 23 | `queue_overflow` |
| 2 | `unsupported_abi` | 24 | `route_disabled` |
| 3 | `unknown_record_class` | 32 | `stale_correction` |
| 4 | `invalid_flags` | 33 | `correction_producer_mismatch` |
| 5 | `invalid_length` | 34 | `correction_destination_mismatch` |
| 6 | `invalid_keep` | 35 | `correction_version_mismatch` |
| 7 | `unexpected_last` | 36 | `correction_schema_mismatch` |
| 16 | `unknown_capability` | 37 | `correction_duplicate` |
| 17 | `source_mismatch` | 48 | `control_malformed` |
| 18 | `context_mismatch` | 49 | `unsupported_control` |
| 19 | `schema_mismatch` | 50 | `invalid_transition` |
| 20 | `round_replay` | 51 | `version_exhausted` |
| 21 | `sequence_mismatch` | 64 | `service_unavailable` |
| 22 | `ingress_route_version_nonzero` | 65 | `service_quarantined` |
