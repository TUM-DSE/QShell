# Hardware tests

A hardware test runs the images of one example on a board and checks the results. Tests are made with `lib.<system>.mkHardwareTest` and exposed as `hardwareTests.<name>`. QShell defines none. The decoder repositories do, for example helios-coyote's `v80-multislot` and `v80-peer` and micro-blossom's `a72-lattice-surgery`.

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

The runner stops when:

- an image fails its 333 MHz timing verdict;
- a QDMA error register is set, other than values the image declares as known;
- the kernel logs an AER, DPC, lockup or hung-task message;
- the binding of another FPGA on the host changes.

It always unloads the driver and releases its claim. The last image stays programmed.

## A72 images

An image with `apu` boots the board's A72 after programming. The runner waits for U-Boot on the console UART and pushes Linux with the image's boot tool (coyote-nix `coyote-v80-apu-boot`). Such an image runs without a host driver (`driver = false`). The host reads its QDMA error registers through the BAR before boot, after boot and after every step. The root port stays runtime-active until cleanup. An image may declare `identity` words in a BAR. They must read back right after programming.

A `console` step runs a command on the A72 Linux. The A72 frames the output with its exit status, sha256 and line count. A copy that differs, for example because of a kernel message inside the transfer, stops the run. The test's `process` program turns the copy into files that the check compares byte for byte with the expected files, plus an optional JSON summary that is reported with the check.

## Results

The run writes `DIR/report.json` and the output of each step. `qshell check-results` then compares the outputs with the plan byte for byte and writes `DIR/check.json`. The test passes when every step ran, cleanup succeeded and the check passed. The exit status is 0 on pass.

A latency step declares its scheduler mode: `exclusive`, `bounded`, or `auto` (exclusive for its one route). The step sets that mode up, the replay reads it back from the service, and the check fails if the service ran another mode. `check.json` reports each latency with its `mode` and `scheduler`. A step with a `baseline` also reports `baseline_scheduler` and `same_scheduler`, so comparisons across modes are visible. The runner prints one line per latency step with its mode, p50, p99 and the p50 difference to its baseline. Latency is reported, never gated.
