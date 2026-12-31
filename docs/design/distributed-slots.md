# Distributed service structure

The shared parts of QShell are the control target, dispatcher, scheduler, correction validator and frame store. With three V80 slots, the paths that failed timing were not slot crossings. They were long logic paths between these shared blocks, mostly routing delay. Examples: a control write decoded straight into a wide buffer, route tables driving scheduler enables in the same cycle, and one reset register with thousands of loads.

The fix: blocks talk through narrow registered tokens, and each per-slot decision reads a local copy of the state it needs.

```text
host - ingress cut - dispatcher - dispatch token - scheduler (central arbiter)
       per slot: output queue - request cut - link - slot
       per slot: slot - link - return cut - correction validator
control target - registered tokens -> dispatcher, scheduler, per-slot copies
```

- **Per slot.** Each slot has its own output queue, request cut and copy of its service state (available, generation, endpoint). Its return buffer stays next to it and carries endpoint, generation and route to the validator in registers.
- **Arbiter.** The scheduler keeps one registered grant per service over all requests at once.
- **Dispatch token.** The dispatcher's output is registered before the scheduler, so the scheduler never sees the route tables directly.
- **Control tokens.** Control changes reach the blocks as registered tokens. They cost control-path cycles, never record-path cycles.
- **Resets.** Each block and slot gets its own copy of the reset register. Wide data registers have no reset.

## Cost

| Path | Added cycles |
|---|---:|
| Request: host ingress cut, dispatch token, output-queue stage | 1 each |
| Return: host egress cut | 1 |
| Correction acceptance right after a dispatcher state change | up to 1 |

None depend on the slot count. Single-beat records from one service go out every 3 cycles instead of 2.

## Safety

The local copies update one cycle after a change is published, the same for every block. A record dispatched in that cycle is dropped at the slot's request cut. A service's occupancy and its route's busy state are set at the dispatcher handshake and cleared only when the dispatch token holds no beat of that route. So admission and retirement never miss a record in flight.
