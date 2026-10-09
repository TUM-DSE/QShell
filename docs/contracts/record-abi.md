# QShell record ABI

The machine-readable authority is [`abi/qshell-abi.json`](../../abi/qshell-abi.json). Generated C++ and SystemVerilog constants are checked by `nix flake check`; this document defines behavior that is not expressible as field offsets.

Only this envelope is supported. The mandatory numeric wire marker remains `2` so malformed or incompatible records fail closed, but QShell exposes no parallel versioned source API or compatibility decoder.

## Envelope

All integers and byte lanes are little-endian. The stream width is 64 bytes. The first beat contains the 48-byte header below and the first 0–16 payload bytes. Continuation beats contain only payload from lane zero.

| Bytes | Field | Rule |
|---:|---|---|
| 0–3 | magic | ASCII `QSH2` |
| 4 | ABI version | `2` |
| 5 | record class | syndrome `1`, correction `2`, control `3`, error `4` |
| 6–7 | flags | class-qualified; reserved bits zero |
| 8–9 | header bytes | `48` |
| 10–11 | reserved | zero |
| 12–15 | payload bytes | exact unsigned payload length |
| 16–19 | context ID | OS-assigned semantic context; zero is valid |
| 20–23 | round ID | modulo-2^32 round tag; zero is valid |
| 24–27 | schema ID | nonzero catalog schema |
| 28–31 | source endpoint ID | transport or decoder endpoint |
| 32–35 | destination endpoint ID | zero at syndrome ingress; shell-stamped/validated internally |
| 36–39 | route-capability ID | immutable nonzero table handle |
| 40–43 | route version | zero at external syndrome ingress; nonzero after dispatch |
| 44–47 | record sequence | starts at zero per class and round |

`END_OF_ROUND` (`0x0001`) is legal only for syndrome and correction records. `CONTROL_RESPONSE` (`0x0002`) is legal only for control records. Error records have zero flags.

## Schema ownership

Decoder integrations may define their own nonzero 32-bit schema identifiers and
payload formats. Those identifiers need not appear in the generated QShell ABI
constants: the catalog advertises them, routes bind them, and the data path checks
identity without interpreting decoder payloads. Integration-specific encoders,
constants and format tests belong with the integration. Core-owned formats such
as control, errors and Pauli-frame updates remain QShell contracts. Generic
fixtures exercise opaque, synthetic schema identifiers rather than a decoder's
native request format.

Regenerate the checked ABI files without building the host application:

```sh
nix develop .#abi --command bash tools/update_generated_abi.sh
```

## Beat framing

`tkeep` is always a contiguous low-lane mask:

1. Header-only records use 48 low lanes and assert `tlast`.
2. Payloads up to 16 bytes finish in the first beat with exactly `48 + payload_bytes` low lanes valid.
3. If payload remains, the first beat is full and does not assert `tlast`.
4. Every non-final continuation beat is full.
5. The final continuation beat has exactly the remaining low lanes valid and asserts `tlast`.
6. No zero-byte continuation exists. A parser that sees sparse keep, early/late last, missing/extra bytes, an unknown field, or a configured-size violation rejects the record and discards through the next `tlast`.

Examples generated from [`abi/golden-fixtures.json`](../../abi/golden-fixtures.json) cover a zero payload, a synthetic decoder request, a complete 64-byte `MBQ1` command, a one-byte final continuation, and an exact full continuation.

## Ordering, replay, and wrap

For each installed capability, syndrome `round_id` must equal the exact expected round. `record_sequence` must equal the exact expected sequence for that round. The sequence increments for every accepted record and resets after an accepted end-of-round record. The round increments modulo 2^32. Exact equality—not ordinary less-than comparison—rejects duplicates and replay. Installed retention and queue bounds must remain below 2^31.

The first accepted syndrome record captures one decoder endpoint and route version as the round owner. Pending routes commit only after the old owner accepts the end-of-round record. The dispatcher stamps the active endpoint and version on the forwarded record. Version zero is never an installed generation; version `0xffffffff` cannot be promoted and requires a new capability.

Corrections preserve the capability/version/context/round identity stamped on input. The return path validates decoder source, correction destination, correction schema, and sequence against retained ownership. The final correction sets `END_OF_ROUND`; a later correction for that ownership entry is a duplicate. Entries older than the admitted output window are stale.

Reset starts a new provenance epoch and clears routes, ownership, queues, and replay state. Capability IDs cannot be reused within an epoch.

## Control and errors

Control records travel on a logically separate management channel. Their payload begins with:

| Bytes | Field |
|---:|---|
| 0–1 | opcode |
| 2–3 | control flags (`RESPONSE=1`) |
| 4–7 | request ID |
| 8–9 | command body version |
| 10–11 | body bytes |
| 12–15 | reserved zero |

The mandatory command-body marker is currently `1`; only the layouts machine-described in the current ABI source are supported:

| Opcode | Body |
|---|---|
| install route | capability, context, source, decoder, correction endpoint, syndrome schema, correction schema, initial round, initial nonzero version, output-window rounds, and route queue-limit records (eleven u32 fields) |
| stage route | capability and new decoder endpoint (two u32 fields) |
| remove route | capability (u32) |
| fence route | capability (u32); succeeds only after all retained authority drains or becomes stale |
| read route | capability (u32); response returns the complete install-route body |
| set service state | endpoint (u32), available (u8 boolean), quarantined (u8 boolean), reserved zero (u16) |
| read service state | endpoint (u32); response returns the complete service-state body |
| snapshot counters | empty request; response returns snapshot/reset generations and accepted, rejected, and readback counters |
| get control status | empty request; response returns reset generation, validity/quiesce/fault state, and snapshot generation |
| set quiesce | boolean byte followed by seven reserved-zero bytes |
| reset epoch | empty request; response returns the new reset generation |

A command is atomic: malformed/unsupported commands do not partially change model or hardware state. Queue limits must be nonzero; retention windows may be zero, and both bounds remain below 2^31. Changing a body layout updates the single current ABI and its mandatory body marker; no compatibility alias or parallel decoder is retained.

Error-record payloads are exactly 24 bytes: error code (u16), termination scope (u8), offending class (u8), detail (u32), observed (u64), and expected (u64). Scope is one of drop-record, abort-round, disable-route, or quarantine-service. Errors fail closed and cannot redirect payload to another endpoint. Golden fixtures include both an install-route control request and a sequence-error envelope, so all four record classes are checked in C++ and SystemVerilog.
