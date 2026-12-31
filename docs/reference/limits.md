# Limits

Fixed sizes of the resident shell. The source is given for each.

| Item | Limit | Source |
|---|---|---|
| Stream beat | 64 bytes | `abi/qshell-abi.json` |
| Record header | 48 bytes; up to 16 payload bytes in the first beat | `abi/qshell-abi.json` |
| Control command, response | 64 bytes each: 16-byte header plus up to 48 body bytes | `qshell_control_target.sv` |
| Routes | 4 per shell | `ROUTE_SLOTS` |
| Service slots | one per application region (1 in single-slot shells, 3 in the V80 multi-slot layout) | `N_REGIONS`, `nix/v80-region-layout.nix` |
| Closed-round owners per route | 16, so `output_window_rounds` is 0–15 | `OWNERSHIP_SLOTS_PER_ROUTE` |
| `queue_limit_records` | nonzero, below 2^31 | `qshell_route_dispatcher.sv` |
| Route version | nonzero; a route at `0xffffffff` cannot advance | `qshell_route_dispatcher.sv` |
| Frame contexts | 4 | `CONTEXT_SLOTS` |
| Qubits per frame context | 1–256 (four 64-bit X/Z words) | `WORDS_PER_CONTEXT` |
| Frame update | 0–4 entries and 0–4 residual entries | `MAX_UPDATE_ENTRIES`, `RESIDUAL_WORDS` |
| Frame store time | at most `2*C + 3*E` cycles from accepted update to response, with `C` contexts and `E` entries: 20 cycles | `qshell_pauli_frame_store_tb.sv` |
| Slot trace | 16 records, in images built with the trace | `qshell_slot_boundary_trace.sv` |
| Slot link relay stages `S` | 2 in all shipped shells | `SLOT_RELAY_STAGES` |
| Timing gate | the 333 MHz static clock must pass; other clocks are reported | `nix/hardware-test.nix` |

The frame store time excludes waiting for the request and for response backpressure. A timing budget for a frame path must add it, plus correction checks and record adapter time.

## Slot link cycles

Each slot is reached through a credit link with `S` relay stages (see [slot pipelining](../design/slot-pipelining.md)):

| Direction | Cycles | Buffer depth |
|---|---:|---:|
| Request | `S + 1` | `2*S + 3` |
| Return | `S + 2` | `2*S + 4` |

The host ingress cut, host egress cut, dispatch token and output-queue stage add one cycle each (`qshell_slot_link_pkg`). None of these depend on the slot count.
