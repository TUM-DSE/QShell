# Hardware tests

A hardware test runs the images of one example on a board and checks the results. Tests are made with `lib.<system>.mkHardwareTest` and exposed as `hardwareTests.<name>`. QShell defines `v80-peer` (below). The decoder repositories define their own, for example helios-coyote's `v80-multislot` and `v80-peer` and micro-blossom's `a72-lattice-surgery` and `r5-d9`.

A test has:

- the images of an example (`nix build .#examples.<name>`), so it tests exactly the built images;
- a plan with the expected results, computed from RTL simulation;
- a runner that drives the board with the coyote-nix tools (claim, deploy-hw, insert-driver, unload-driver, reconfigure-app) and the board facts of the host.

## Running

On the board host, in the repository that defines the test:

```sh
nix run .#hardwareTests.v80-multislot -- --board v80
```

| Option | Meaning |
|---|---|
| `--dry-run` | print every command that would touch the board; run none |
| `--out DIR` | result directory (default `<test>-<timestamp>`) |
| `--host`, `--partner-host`, `--partner-board` | boards of a two-board test such as `v80-peer`; the other host is reached over ssh |
| `--bdf`, `--root-port` | override board facts |
| `--driver`, `--partner-driver` | Coyote driver module to load |
| `--console` | the A72's console tty (default: the board facts' UART with role `console`) |
| `--jtag-serial` | JTAG cable of the board for R5 steps (default: the board facts' `jtagTarget`) |
| `--hw-server-port` | port of the run's own hw_server for R5 steps (default 3123) |

The runner stops when:

- an image fails its 333 MHz timing verdict;
- a QDMA error register is set, other than values the image declares as known;
- the kernel logs an AER, DPC, lockup or hung-task message;
- the binding of another FPGA on the host changes.

It always unloads the driver and releases its claim. The last image stays programmed.

## A72 images

An image with `apu` boots the board's A72 after programming. The runner waits for U-Boot on the console UART and pushes Linux with the image's boot tool (coyote-nix `coyote-v80-apu-boot`). Such an image runs without a host driver (`driver = false`). The host reads its QDMA error registers through the BAR before boot, after boot and after every step. The root port stays runtime-active until cleanup. An image may declare `identity` words in a BAR. They must read back right after programming.

A `console` step runs a command on the A72 Linux. The A72 frames the output with its exit status, sha256 and line count. A copy that differs, for example because of a kernel message inside the transfer, stops the run. The test's `process` program turns the copy into files that the check compares byte for byte with the expected files, plus an optional JSON summary that is reported with the check.

## R5 co-processor images

An image whose shell publishes one R5 provider (`metadata/shell.json`) runs with the host driver and takes three step kinds:

- `firmware = { package; place ? [ ... ]; }` places the partials, then loads an R5 firmware package (`firmware/r5.elf`, `metadata/firmware.json`, `metadata/platform-contract.json`) on Cortex-R5 #0 over JTAG. The runner starts an hw_server of its own, checks that the PLM answers, finds the core by cable serial and name, and loads only a core that is stopped or in reset. On a freshly programmed image the PLM sets split mode first. The step passes when the provider reports itself available and healthy with the firmware's runtime identity. The plan checks the firmware's ELF digest and platform contract before any board is touched.
- `bind = { port ? 0; endpoint ? <provider>; route ? { configure; teardown; }; }` binds the provider's endpoint at its current generation with the core halted (the bind steps the provider's transport epoch, and a read in flight across that step faults the core), then runs the test's route `configure` command as root.
- `unbind = { timeoutSeconds ? 10; }` runs the route's `teardown`, quiesces the binding, waits until it is quiesced with streams, MMIO and provider idle, and unbinds. An unbind the provider refuses as not idle is retried until the timeout. The binding must then read back unbound.

A binding still in place at the end, or after a stopped run, is unbound the same way before the driver is unloaded. A `host = { command; outputs; }` step runs a program of the test as root on the board host with an output prefix appended; its files are checked like a console step's. These steps run on the board's own host.

## Decoder service

A `service` step runs a qshelld scenario on the image: starts and restarts of the service, clients that request decoders and decode through them, crashed and released clients (see [decoder service](../decoder-service.md)).

## Results

The run writes `DIR/report.json` and the output of each step. `qshell check-results` then compares the outputs with the plan byte for byte and writes `DIR/check.json`. The test passes when every step ran, cleanup succeeded and the check passed. The exit status is 0 on pass.

A latency step declares its scheduler mode: `exclusive`, `bounded`, or `auto` (exclusive for its one route). The step sets that mode up, the replay reads it back from the service, and the check fails if the service ran another mode. `check.json` reports each latency with its `mode` and `scheduler`. A step with a `baseline` also reports `baseline_scheduler` and `same_scheduler`, so comparisons across modes are visible. The runner prints one line per latency step with its mode, p50, p99 and the p50 difference to its baseline. Latency is reported, never gated.

## v80-peer

`hardwareTests.v80-peer` runs `examples.v80-aurora-peer` on two V80s: QShell's peer image on the board host and the Coyote peer partner on the partner host.

```sh
nix run .#hardwareTests.v80-peer -- --host rose --partner-host amy --driver KO --partner-driver KO
```

It soaks the link, then measures the device round trip T_peer with `loopback` steps: records of one size (64 B and 4160 B, 48-byte header included) go from the partner through QShell's loopback decoder and back, one record in flight and loaded (four contexts, window two). The partner holds each record on the FPGA until its last beat has arrived and timestamps the start of its send, so the partner host's DMA is not in T_peer; QShell's store-and-forward receive is. Every returned record must equal the sent one byte for byte. `check.json` reports the first-beat and last-beat round trip, the host batch round trip and the partner's hold counters. Latency is reported, not gated.
