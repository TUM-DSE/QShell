# Slot pipelining

Rule: adding slots may cost a fixed number of cycles, never clock speed.

So nothing on a record's path looks at slots one by one. Where QShell picks one slot out of many, it uses a registered grant over all requests at once, or a balanced tree about log2(N) levels deep. One-per-cycle scans remain only in background work, such as finding a fallback endpoint.

## Path of a record

```text
request: dispatcher -> scheduler -> request cut -> link -> slot edge -> slot
return:  slot -> slot edge -> link -> return cut -> round-robin grant
         -> shared cut -> correction validator -> frame commit -> host
```

- **Cuts.** Each slot has a two-entry request buffer and a two-entry return buffer. Their ready signal comes from their own fill level, never from further down the path.
- **Link.** A credit link with `S` relay registers joins each slot to the shared service. Its slot end sits in a band of static logic next to the slot. No ready signal crosses the link. Credits cover one round trip, so it carries one beat per cycle. Shipped shells use `S` = 2.
- **Return grant.** A slot keeps the validator until its whole record is through. The round-robin pointer then moves past it, so no slot starves the others.
- **Placement.** [`nix/service-placement.nix`](../../nix/service-placement.nix) makes one placement block for the shared service and one band per slot. A band may get its own range (`bandRanges`). On Versal this gives the slot's boundary nets fixed static routes.

Cycle counts are in [limits](../reference/limits.md#slot-link-cycles). None grow with the slot count. The `qshell-record-latency` checks run 2, 3 and 5 slots and fail if latency grows.

## Who owns a returning packet

A return packet belongs to the image that started it.

- The slot edge records the service generation and endpoint with a packet's first beat. Later beats keep them.
- A late tail from a previous image therefore names the old generation, and the validator rejects it.
- If a slot is reloaded while a return packet is open, the new image's first record counts as that packet's tail and is rejected.

## Stale data

- Reset, decouple, epoch flush and generation changes reach both ends of a link in the same cycle. Beats still in the relay are dropped, so relay registers need no reset.
- The validator rejects a record whose slot was decoupled, or whose generation changed, before the record was accepted.
- Quiesce stops new work but keeps buffered requests. Removing a route keeps held traffic and correction owners until the route is fenced.
- A request stays in its route's queue count until the slot edge reports it delivered.
