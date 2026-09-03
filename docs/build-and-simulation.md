# QShell Coyote build and simulation

QShell is packaged as a resident dynamic service with an independently
reconfigurable application. The loopback application remains the default seed
and simulation fixture; downstream decoders can replace it without changing
the resident-service source boundary.

## Source and package split

- `hw/src/shell`: resident service implementation registered with Coyote.
- `hw/src/abi`: record ABI shared with independently compiled applications.
- `hw/src/app/service`: stable loopback vFPGA. The shell build uses it only as
  config 0 to route and lock the shell; the app packages build the same source
  again with `BUILD_APP=1`.
- `hw/floorplans`: one application RP for U280 and V80.

The service implements Coyote external-service ABI 1 exactly:

```systemverilog
AXI4S.s s_axis_host_in  [N_REGIONS];
AXI4S.m m_axis_host_in  [N_REGIONS];
AXI4S.s s_axis_host_out [N_REGIONS];
AXI4S.m m_axis_host_out [N_REGIONS];
```

The flake exposes these two-stage packages:

| Board | Reusable shell | Separate loopback app |
| --- | --- | --- |
| U280 | `qshell-u280-shell` | `qshell-loopback-u280-app` |
| V80 | `qshell-v80-shell` | `qshell-loopback-v80-app` |

Each app derivation is created by `mkCoyoteAppPackage` with the exact matching
`mkCoyoteShellPackage` derivation as `SHELL_PATH`. A downstream decoder can use
`lib.${system}.mkQshellAppPackage` with its own Coyote app hardware source; the
helper selects the corresponding QShell shell package by `board`.

Device-free consumers can use `lib.${system}.mkQshellSimulationPackage` with
that same immutable application hardware source. The helper composes the
resident QShell sources and the downstream application into a Coyote
service-aware behavioral runtime without depending on either shell or
application synthesis outputs. `applicationSourceDirs` names the downstream
Coyote source directories relative to its hardware-source root and defaults to
`[ "src" ]`. Every runtime includes `qshell-simulation.json` with exact QShell,
Coyote, XDB, board, application-source selection, and caller provenance.
Simulation callers may set `serviceSlots = 2` and optionally provide
`slot1ApplicationSourceDirs`; the hardware CMake boundary maps these to two
config-0 applications. More than one slot is rejected outside
`SIM_EXTERNAL_DYNAMIC_SERVICE`, so this parameter does not imply a board
floorplan or physical multi-region support.

## Cheap validation

```sh
nix flake show
nix fmt -- --check flake.nix
nix flake check

nix eval --raw .#packages.x86_64-linux.qshell-u280-shell.coyoteTwoStage.board
nix eval --raw .#packages.x86_64-linux.qshell-loopback-u280-app.coyoteTwoStage.board
nix eval --raw .#packages.x86_64-linux.qshell-v80-shell.coyoteTwoStage.board
nix eval --raw .#packages.x86_64-linux.qshell-loopback-v80-app.coyoteTwoStage.board
```

These commands evaluate the two-stage graphs; they do not route either shell.

## Device-free two-service regression

`qshell-two-service-simulation` is a CPU/Verilator package that composes the
resident datapath with two flow-controllable loopback decoder stubs. Its
self-checking run covers slot-local lifecycle changes, progress on one service
while the other is stalled, activation of an already-healthy second service,
complete-record routing to the new owner, draining records retained by the old
owner, and the declared two-route/two-record/three-beat test caps. The installed
`topology.json` explicitly marks the topology as non-physical.

```sh
nix build .#checks.x86_64-linux.qshell-two-service-simulation --no-link
nix build .#checks.x86_64-linux.two-stage-package-api --no-link
```

`qshell-u280-two-service-sim` also exposes the two-config-0-application Coyote
simulation package graph for downstream package composition. Evaluating its
package contract is device-free; realizing that XSim runtime is a separate
Xilinx-backed operation and is not part of this regression.

## Service-aware packaged simulation

`qshell-u280-service-sim` and `qshell-v80-service-sim` set
`SIM_EXTERNAL_DYNAMIC_SERVICE=1`. The flake pins `xdb` and provides board-aware
wrappers in the Xilinx development shells. The smallest smoke test is U280:

```sh
sim_package="$(nix build .#qshell-u280-service-sim --no-link --print-out-paths)"
nix develop .#ultrascale

qshell-xdb-u280 sim launch "$sim_package"
qshell-xdb-u280 sim provenance --summary

# Persistent XSim starts at 0 fs; advance past the 80 ns testbench reset.
qshell-xdb-u280 sim run 100 ns
qshell-xdb-u280 sim assert-signal /tb_user/aresetn 1

# Resident-service CSR space is distinct from application `csr` operations.
# QShell's read-only magic is "QSC1"; command staging is readable/writable.
qshell-xdb-u280 sim service-csr read 0x000
qshell-xdb-u280 sim service-csr write 0x100 0x123456789abcdef0
qshell-xdb-u280 sim service-csr read 0x100

# One 64-byte record. Byte 8 is flags (01); loopback returns it as 03.
qshell-xdb-u280 sim mem write host 0x1000 --hex \
  3412efcdab89674501777701deadbeef000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000
qshell-xdb-u280 sim mem write host 0x2000 --hex \
  00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000
qshell-xdb-u280 sim with-trace --transactions --for 2 us -- \
  xdb sim invoke local-transfer --src-addr 0x1000 --dst-addr 0x2000 --len 64
qshell-xdb-u280 sim completed local-transfer --count 1 --timeout 10
qshell-xdb-u280 sim mem read host 0x2000 64
qshell-xdb-u280 sim close
```

The returned prefix must be
`34 12 ef cd ab 89 67 45 03 77 77 01 de ad be ef`: the resident service preserves
both directions, while the loopback vFPGA sets the correction flag.

## Full two-stage builds

These are expensive routed builds and are separate from the simulation smoke:

```sh
nix build .#qshell-u280-shell
nix build .#qshell-loopback-u280-app
nix build .#qshell-v80-shell
nix build .#qshell-loopback-v80-app
```

The app build depends on and validates its exact shell export. Evaluating or
simulating these derivations is not evidence that full routing or timing closure
has completed.
