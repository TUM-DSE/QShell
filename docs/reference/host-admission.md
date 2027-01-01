# Host admission

Admission decides on the host whether a decoder can serve a request within its deadline. The planner (`admission_planner::plan` in `include/qshell/host_os.hpp`) reads a `fleet_snapshot` and a `decoder_request`. It returns a plan for a primary and an optional fallback service, or a rejection with a reason. Planning has no device effects.

## Inputs

`decoder_request`:

| Field | Meaning |
|---|---|
| `context_id` | stream context |
| `code_family`, `problem_size`, `decoder_class`, `quality_classes` | what the decoder must solve |
| `syndrome_schema_id`, `correction_schema_id` | record schemas |
| `maximum_syndrome_payload_bytes`, `maximum_correction_payload_bytes` | payload sizes |
| `source_endpoint_id`, `correction_endpoint_id` | where syndromes come from and corrections go |
| `deadline_ns` | round deadline |
| `queue_limit_records` | per-route queue limit (default 1) |
| `initial_round_id`, `initial_route_version` | route start values (version default 1) |
| `resident_frame_qubits` | qubits of a resident Pauli frame, 0 for none |
| `allow_time_sharing` | may share a service with other routes |
| `fallback` | whether a fallback is required, and its allowed decoder and quality classes |

`fleet_snapshot`:

| Part | Contents |
|---|---|
| `shell` | FPGA, target, compatibility ID, `clock_hz`, `dispatch_cycles`, `return_cycles`, route limit (default 4), queue record limit (default 8), record beat limit (default 65), co-processor ports |
| `endpoints` | per endpoint: may source syndromes, may receive corrections, transport bound in ns, allowed schemas, resident-frame need and qubit limit |
| `artifacts` | decoder contracts, see below |
| `slots` | per slot: ID, physical slot, class, endpoint, resource capacity, auxiliary resources, availability, loaded service |
| `services` | loaded services: artifact, slot, endpoint, generation, health, scheduler policy, admitted routes and fallback reservations |
| `coprocessors` | co-processor providers and their bindings |

A decoder contract follows [`contracts/decoder-contract.schema.json`](../../contracts/decoder-contract.schema.json). It names the code family and problem sizes, decoder and quality class, targets and slot classes, resources, auxiliary resources, stream schemas and payload limits, context and queue model, timing and lifecycle. Its timing gives `decoder_latency_ns`, `service_rate_records_per_second`, `clock_hz` and `output_window_rounds`. The fixtures in `contracts/fixtures/` are examples, not measured values.

`dispatch_cycles` and `return_cycles` must be measured for the deployed shell. They exclude the scheduler cycles below.

## Timing

```text
total = peer + dispatch + queue + decoder + return
peer     = source endpoint transport bound
dispatch = dispatch_cycles at clock_hz
queue    = queue_cycles at clock_hz
decoder  = decoder_latency_ns of the contract
return   = return_cycles at clock_hz + correction endpoint transport bound
```

Cycles convert to nanoseconds rounded up. The plan is accepted only if `total < deadline_ns`. All sums are checked for overflow.

The queue bound (`queue_delay_cycles` in `include/qshell/reference_model.hpp`):

```text
queue_cycles = (n * q - 1) * max(b + g, p) + L
```

| Symbol | Meaning |
|---|---|
| `n` | routes on the service, including the new one and fallback reservations |
| `q` | largest per-route queue limit on the service |
| `b` | maximum record beats |
| `p` | service interval in cycles |
| `L`, `g` | startup and per-record gap: 11 and 4 in bounded mode, 6 and 2 in exclusive mode (shipped shells, two relay stages per slot link; `qshell_record_latency_tb` holds the RTL to them) |

Exclusive mode also pays for its own backlog. Zero bounds are invalid. Overflow rejects the plan.

When a new route shares a loaded service, the planner checks the deadline of every route already on it again, with the new `n` and `q`.

## Rejection reasons

`invalid_request`, `source_endpoint_not_found`, `correction_endpoint_not_found`, `endpoint_unauthorized`, `endpoint_schema_mismatch`, `endpoint_timing_unbounded`, `artifact_not_found`, `code_family_mismatch`, `problem_size_unsupported`, `decoder_class_mismatch`, `quality_class_disallowed`, `syndrome_schema_mismatch`, `correction_schema_mismatch`, `payload_too_large`, `shell_incompatible`, `target_incompatible`, `slot_class_incompatible`, `resource_capacity_exceeded`, `auxiliary_unavailable`, `coprocessor_unavailable`, `coprocessor_incompatible`, `coprocessor_unhealthy`, `coprocessor_faulted`, `coprocessor_occupied`, `coprocessor_generation_invalid`, `service_unhealthy`, `service_generation_invalid`, `context_capacity_exceeded`, `time_sharing_disallowed`, `stream_capacity_exceeded`, `queue_capacity_exceeded`, `queue_model_invalid`, `frame_capacity_exceeded`, `timing_bound_missing`, `timing_overflow`, `deadline_not_met`, `fallback_unavailable`.

## Applying a plan

`host_registry` reserves capacity and assigns hardware capability IDs. `admission_executor` then applies the plan in this order:

1. Load missing images.
2. Bind each service as unavailable.
3. Set its scheduler, make it available, and wait until its binding reads back healthy.
4. Set up the resident frame and decoder contexts, if any.
5. Install the route and the fallback, and read both back.
6. Publish the capability handle.

A failure undoes the steps in reverse order. If the undo fails, the surviving services are quarantined, recovery is marked as required and new admissions are blocked. Releasing a capability removes fallback, route, decoder contexts and frame before it frees capacity.

`control_plane_driver` talks to the shell through the control mailbox. It reads slot, service generation, scheduler, lifecycle, decouple state, route version and fallback back from the hardware. Reusing a loaded service fails if the read-back generation differs from the planned one. Image loading and decoder context setup are plug-ins (`image_backend`, `context_backend`). An image load returns only after the slot is coupled again.

## Identifiers

These are all separate: artifact ID, logical slot ID, physical slot, endpoint ID, decoder context, hardware capability ID, capability handle, service generation, route version, frame generation, reset generation and snapshot generation. None is derived from another. Generations are read from the hardware, not predicted.
