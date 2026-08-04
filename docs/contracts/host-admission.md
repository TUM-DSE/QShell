# Host admission and control-plane transactions

QShell admission separates deterministic planning from device effects. The
planner consumes an immutable `fleet_snapshot` and either returns a complete
primary/fallback plan with timing composition or a structured rejection. A
`host_registry` serializes reservations, assigns compact hardware capability
IDs, accounts capacity, and publishes opaque process-local handles only after
hardware installation succeeds.

`admission_executor` materializes a reserved plan in dependency order:

1. load and identify missing images;
2. bind each resident service unavailable;
3. configure its scheduler, make it available, and wait for healthy binding
   readback;
4. initialize the optional resident frame and decoder contexts;
5. install the route and optional fallback and verify live bindings;
6. publish the registry capability.

Failures roll back in reverse dependency order. Cleanup failure quarantines
surviving registry services, marks operator recovery required, and blocks new
admissions. Capability release removes fallback, route, decoder contexts, and
resident frame before releasing registry capacity; partial release likewise
requires recovery.

## Driver boundary

`control_plane_driver` implements `qshell_driver` over a `resident_control`.
`control_client_resident_control` is the production adapter for the QShell MMIO
mailbox. It uses authoritative service and route binding readback, including
physical slot, independent service generation, scheduler state, lifecycle,
decouple state, route generation, and fallback generation. Loaded-service
reuse fails closed if this readback differs from the generation admitted by the
planner.

Image reconfiguration and decoder-specific context setup are supplied through
`image_backend` and `context_backend`. This keeps planning device-free and
allows deployment policy, bitstream storage, and decoder initialization to be
replaced without weakening QShell's transaction ordering. An image load must
return only after the selected resident slot is recoupled; backend methods are
synchronous and must throw on incomplete effects.

## Identity rules

Artifact ID, logical slot ID, physical slot, endpoint ID, decoder context,
hardware capability ID, opaque capability handle, service generation, route
version, frame generation, and reset/snapshot generations are distinct. No ID
is inferred from another. The registry validates physical-slot and endpoint
provenance, while the driver obtains generation from live binding readback
rather than predicting command-side increments.
