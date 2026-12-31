# Getting started

All commands run from the QShell repository unless noted. Everything comes from the flake. Builds that use Vivado need the site's Xilinx installation (`/share/xilinx`).

## 1. Check without a board

```sh
nix flake check
```

This runs the host and RTL tests, the simulations and small synthesis checks.

## 2. Simulate

One record through the resident service and the loopback app, in XSim:

```sh
nix run .#sim-loopback-u280
```

It checks the service magic, a control register write, the returned correction and the completion, and prints `PASS` or `FAIL`. `nix run .#sim-loopback-v80` does the same for the V80. Add `--out DIR` to keep the outputs.

Windowed decoding through the QShell RTL in Verilator ([design](design/windowed-decoding.md)):

```sh
nix run .#qshell-windowed-decoding -- --distance 5 --rounds 20 --p 0.003 --shots 1000
```

Workload simulation of the admission policies ([design](design/evaluation-simulation.md)):

```sh
nix run .#qshell-evaluate -- tests/fixtures/evaluation/basic.json result.json
```

## 3. Build a shell

```sh
nix build .#qshell-v80-regions-packed-shell -o result-shell
nix run .#qshell-timing-verdict -- ./result-shell
```

This is the V80 shell with three slots. It takes hours. The verdict passes when the 333 MHz static clock meets timing. Other shells are listed in [build outputs](reference/build.md#shells).

## 4. Build decoder images

Decoders are built in their own repositories, against an exact QShell shell. For example, in helios-coyote:

```sh
nix build .#examples.v80-multislot -o result-multislot
```

`result-multislot/images/shell` is the shell. Each `result-multislot/images/slots-*` is one app configuration with an image per slot in `bitstreams/config_0/vfpga_c0_<slot>.pdi`. An image fits only its own shell and slot.

## 5. Load a decoder into a slot

On the board host. `deploy-hw` claims the board if needed, programs the shell and loads the Coyote driver:

```sh
nix run .#deploy-hw -- --board v80 result-multislot/images/shell/bitstreams/cyt_top.pdi
```

Load one slot, here slot 1, without touching the others:

```sh
nix run .#reconfigure-app -- --vfpga 1 result-multislot/images/slots-d3-d9-lb/bitstreams/config_0/vfpga_c0_1.pdi
nix run .#qshell -- control-status
```

`reconfigure-app` and `qshell` open the Coyote device. The hardware test runner runs them with `sudo`. All board tools take `--dry-run`. See [multi-slot](design/multi-slot.md#swapping-a-slot) for swapping a slot while others run.

## 6. Run a hardware test

A hardware test does steps 5 and onward by itself and compares every result with RTL simulation. In helios-coyote, on the board host:

```sh
nix run .#hardwareTests.v80-multislot -- --board v80
```

Add `--dry-run` to see the board commands without running them. The result is in `<test>-<timestamp>/check.json`. See [hardware tests](reference/hardware-tests.md).
