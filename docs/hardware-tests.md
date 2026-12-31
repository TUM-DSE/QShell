# Hardware tests

A hardware test runs the images of one example on a board and checks the
results. Tests are defined with `lib.mkHardwareTest` and exposed as
`hardwareTests.<name>`; QShell itself defines none, the decoder repositories
do (for example helios-coyote's `v80-multislot` and `v80-peer`).

A test consists of:

- the images of an example (`nix build .#examples.<name>`), so the tested
  images are exactly the built ones;
- a plan with the expected results, computed from RTL simulation in a
  derivation;
- a runner that handles the board with the coyote-nix tools (claim,
  deploy-hw, insert-driver, unload-driver, reconfigure-app) and board facts
  looked up by host and board name.

A `service` step runs a qshelld scenario on the image: starts and restarts of
the service, clients that request decoders and decode through them, crashed
and released clients (see [decoder-service.md](decoder-service.md)).

## Running a test

On the board host, from the repository that defines the test:

```sh
nix run .#hardwareTests.v80-multislot -- --board v80
```

Useful options:

- `--dry-run` prints every command that would touch the board and runs
  nothing.
- `--out DIR` sets the result directory (default `<test>-<timestamp>`).
- `--host`, `--partner-host`, `--partner-board` select the boards of a
  two-board test such as `v80-peer`; the other host is reached over ssh.
- `--bdf`, `--root-port` override single board facts.

The runner stops the test when an image fails its 333 MHz timing verdict,
when a QDMA error register is set (other than values the image declares as
known), on a kernel AER, DPC, lockup or hung-task message, or when another
FPGA's binding changes. It always unloads the driver and releases its claim;
the last image stays programmed.

## Results

The run writes `DIR/report.json` and the outputs of each step. The runner then
calls `qshell check-results`, which compares the outputs with the plan's
expected results byte for byte and writes `DIR/check.json`. The test passes
when every step ran, cleanup succeeded and the check passed. The exit status
is 0 on pass.

A latency step declares its scheduler mode (`mode = "exclusive"`, `"bounded"`
or `"auto"`, which is exclusive for its one route). The step sets that mode up,
the replay reads it back from the service, and the check fails if the service
ran another one. `check.json` reports each latency with its `mode` and
`scheduler`; a step with a `baseline` also reports the baseline's
`baseline_scheduler` and `same_scheduler`, so a comparison across modes is
visible. The runner prints one line per latency step with its mode, p50/p99
and the p50 difference to its baseline. Latency is reported, never gated.
