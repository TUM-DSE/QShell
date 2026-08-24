# QShell Coyote build and simulation

QShell is a resident dynamic service with canonical QSH2 routing, bounded
scheduling, correction validation, frame commit, service MMIO, and one
reconfigurable loopback seed application. U280 additionally terminates one
Coyote peer endpoint backed by QSFP1 Aurora; V80 remains peer-disabled.

## Source and package split

- `hw/src/shell`: resident service implementation registered with Coyote.
- `hw/src/abi`: record ABI shared with independently compiled applications.
- `hw/src/app/service`: stable loopback vFPGA. The shell build uses it only as
  config 0 to route and lock the shell; the app packages build the same source
  again with `BUILD_APP=1`.
- `hw/floorplans`: one application RP for U280 and V80.

The service implements QShell service ABI 2 over Coyote's resident-service
host streams, privileged AXI-Lite control, slot status, and optional peer
endpoint contract. On U280 the additional ports are:

```systemverilog
AXI4SR.s s_axis_peer_recv [N_PEER_AXI];
AXI4SR.m m_axis_peer_send [N_PEER_AXI];
logic [N_PEER_LINKS-1:0] peer_link_up;
logic [(4*N_PEER_LINKS)-1:0] peer_lane_up;
```

Peer port zero is bound to QShell endpoint `0x80000001`. Peer ingress stamps
that trusted identity before entering the same dispatcher as host/debug
traffic; applied records whose validated destination matches the endpoint
return through peer egress. The Aurora RX path uses a finite CDC FIFO and does
not yet claim arbitrary-backpressure tolerance; this is tracked as a separate
transport-hardening issue.

The flake exposes these two-stage packages:

| Board | Reusable shell | Separate loopback app |
| --- | --- | --- |
| U280 | `qshell-u280-shell` | `qshell-loopback-u280-app` |
| V80 | `qshell-v80-shell` | `qshell-loopback-v80-app` |

Each app derivation is created by `mkCoyoteAppPackage` with the exact matching
`mkCoyoteShellPackage` derivation as `SHELL_PATH`. A downstream decoder can use
`lib.${system}.mkQshellAppPackage` with its own Coyote app hardware source; the
helper selects the corresponding QShell shell package by `board`.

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

## Service-aware packaged simulation

`qshell-u280-service-sim` and `qshell-v80-service-sim` set
`SIM_EXTERNAL_DYNAMIC_SERVICE=1`. U280 simulation uses the Coyote
`host_stream` backend: stream zero remains the host/debug path and stream one
models the resident peer endpoint. V80 keeps its peer path disabled.

The focused peer-path regression covers endpoint stamping, record-boundary
host/peer arbitration, applied-record egress selection, output backpressure,
and link-down gating:

```sh
nix build .#checks.x86_64-linux.qshell-peer-path
```

The packaged XSim compile/elaboration smoke is:

```sh
sim_package="$(nix build .#qshell-u280-service-sim --no-link --print-out-paths)"
export XDB_SIM_PACKAGE_RUNTIME="$sim_package/project/sim"
nix develop .#ultrascale --command bash -c '
  qshell-xdb-u280 sim relaunch --fresh
  qshell-xdb-u280 sim run 100 ns
  qshell-xdb-u280 sim close
'
```

A functional peer-to-decoder trace additionally requires installing QSH2
service, frame, and route state through the resident control ABI; an empty route
table intentionally does not authorize peer records.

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
