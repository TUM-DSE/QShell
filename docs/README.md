# QShell documentation

Start with [getting started](getting-started.md): build a shell, load a decoder into a slot, run a hardware test, simulate.

## Reference

- [Record ABI](reference/record-abi.md): record header, framing, order, errors
- [Control MMIO](reference/control-mmio.md): registers, mailbox operations, layouts
- [Limits](reference/limits.md): fixed sizes of the shell
- [Host admission](reference/host-admission.md): planner inputs and timing bound
- [Build outputs](reference/build.md): shells, apps, simulations, build stages
- [Hardware tests](reference/hardware-tests.md): runner options and results
- [Decoder service](decoder-service.md): qshelld, clients, catalog

## Design

- [Multi-slot shells](design/multi-slot.md)
- [Slot pipelining](design/slot-pipelining.md)
- [Distributed service structure](design/distributed-slots.md)
- [Windowed decoding](design/windowed-decoding.md)
- [Mixed replay](design/mixed-replay.md)
- [Evaluation simulation](design/evaluation-simulation.md)
- [Reference model](design/reference-model.md)
