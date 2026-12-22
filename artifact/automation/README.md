# Table 3 automation bench

Table 3 reports that reusing a running decoder service takes 7 µs and installing a syndrome route
takes 4 µs. Both are operations of the QShell host runtime (§6): the admission of a request onto
an already loaded service (`admission_executor::admit`) and `control_plane_driver::install_route`.
Each issues control commands to the resident shell. On a board, every command is a sequence of
Coyote ioctls whose register accesses are PCIe MMIO, and every register read is a PCIe round trip.
The paper's times therefore include PCIe latency, which no simulation reproduces.

`evaluate-automation` measures everything else. `automation-bench` links the production runtime of
this branch (`src/`, `include/`) with a Verilator model of the resident QShell service
(`hw/src`, top `qshell_dynamic_service`, wrapped by `control_top.sv`). Its `control_io` turns
every register access into an AXI-Lite transaction on the simulated control port. After a
doorbell it lets the mailbox finish before the next access, as on a board, where one PCIe read
outlasts any of these commands. It reports per operation:

- host software time: wall time in the runtime outside the transport, median over the
  repetitions (it depends on the evaluator's CPU);
- ioctls: `control_io::transact()` batches, one Coyote ioctl each on a board;
- MMIO reads and writes;
- shell processing: mailbox cycles at 250 MHz from the doorbell to the response, per command.

The bench admits one request to load the image (a no-op backend), releases it, and then measures
repeated admissions that reuse the loaded service. Image loading and decoder contexts are
deployment backends without a concrete implementation in the runtime, so the bench uses no-op
backends. Reuse never loads an image.

Result on the build host, a shared server under load (1000 repetitions):

| Operation | Paper | Host software | ioctls | MMIO reads / writes | Shell processing |
|---|---:|---:|---:|---:|---:|
| Reuse a running service | 7 µs | 4.5 µs | 24 | 44 / 40 | 90 cycles (360 ns) |
| Install a syndrome route | 4 µs | 1.4 µs | 12 | 22 / 20 | 62 cycles (248 ns) |

A reuse runs four commands (`read_service_binding`, `initialize_frame_context`, `install_route`,
`read_route_binding`). A route installation runs the last two. To reach the paper's values on a
board, the remaining time would have to cover all PCIe round trips and ioctls: about 2.2 µs for
the 44 reads and 24 ioctls of a reuse (at most 0.05 µs per read) and about 2.4 µs for the 22 reads
and 12 ioctls of a route installation (at most 0.11 µs per read). A board measurement of these two
calls is needed to confirm or replace the paper's values.
