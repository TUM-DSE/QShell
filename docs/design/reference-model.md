# Reference model

`qshell::model::reference_model` (`include/qshell/reference_model.hpp`) is a software model of what the resident shell accepts and rejects. RTL tests compare against it, and the [evaluation simulator](evaluation-simulation.md) runs on it. It applies the policy that admission chose. It does not check deadlines or read decoder payloads.

## Services and queues

A service is usable only when it is registered, available, not quarantined and has nonzero bounds. It is either exclusive, with one stream, or bounded, with a fixed number of streams. A full queue rejects a record without changing round or sequence state.

Each route has a queue of whole records. A service takes its route queues in round-robin order, one whole record at a time. A queued record keeps the decoder it was given on entry, so a later route change cannot move it.

## Routes

```text
absent --install--> active
active --stage(endpoint)--> active + pending (planned)
active --install fallback--> active + fallback
active + fallback --trigger, no open round--> active (fallback endpoint, version + 1)
active + fallback --trigger, round open--> active + pending (fallback)
active + pending --accepted syndrome EOR--> active (new endpoint, version + 1)
active + pending --cancel--> active
active --remove, no open round--> disabled
any --reset epoch--> absent
```

These fail and change nothing: a duplicate or zero capability, an unavailable target, removing a route with an open round, and staging or triggering at version `0xffffffff`. A fallback reserves stream capacity but is not active. Every trigger (explicit, latency, unavailable, quarantined, generation change) uses the same pending-then-commit step.

## Syndromes and corrections

A syndrome must match class, capability, enabled route, zero route version, source, zero destination, context, schema, round and sequence. The first accepted record of a round takes ownership, and every forwarded record gets that decoder and version.

Only an accepted EOR closes the round. It keeps the owner for correction checks, advances the round, resets the sequence, and then commits any pending change. So a round is never split between two decoders.

A correction needs a kept `(capability, round, version)` owner and matching context, decoder, destination, schema and sequence. EOR closes the round's output. Owners older than `output_window_rounds + 1` rounds are stale.

## Reset

`reset_epoch()` clears services, routes, owners, queues, counters and used IDs. The model counts accepted and rejected records, route commits and queue overflows. RTL counters may add detail but must agree with these.
