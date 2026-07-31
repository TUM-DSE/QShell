# QShell resident control mailbox v1

QShell control ABI `qshell-control-v1` occupies Coyote's generic 4 KiB resident-service control page. All registers are little-endian 64-bit AXI4-Lite words. This page is a transport for the versioned control header and bodies in `abi/qshell-abi-v2.json`; it is not a second set of untyped route registers.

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

## QS1 state boundary

QS1 implements one complete route object and one service-state object, typed readback/removal, coherent counter snapshots, status, quiesce, and software reset generation. A live route slot rejects another install until removal or reset. The service-state slot permits updates to its current endpoint key but rejects silent replacement by a different key. Reset clears live/staged QShell control state and increments the software-visible generation. The resident syndrome and correction stream paths remain identity paths: this mailbox does not dispatch records, commit corrections, or implement policy.
