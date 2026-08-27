# QShell Coyote build and simulation

QShell is packaged as a resident dynamic service with canonical QSH2 routing,
bounded scheduling, correction validation, frame commit, service MMIO, and an
independently reconfigurable application. The loopback application remains the
default seed and simulation fixture; downstream decoders can replace it without
changing the resident-service source boundary. U280 additionally terminates one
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
return through peer egress. Aurora packs and unpacks its 256-bit transfers in
the generated user-clock domain, while both asynchronous FIFOs carry complete
512-bit shell beats; the 250 MHz FIFO side therefore exceeds the four-lane wire
rate. Immediate Native Flow Control pauses the remote transmitter before the RX
FIFO reaches its safety threshold. Refusal after that threshold is a transport
fault: the endpoint is withdrawn and Aurora restarts to create a new transport
epoch. Link loss aborts incoming partial records and drains/discards the local
remainder of outgoing partial records so no continuation crosses reconnect.
Physical flow-control response and latency bounds still require hardware proof.

Ingress crosses a one-beat elastic register before authorization. The dispatcher
registers its route/service decision, stores complete records in synchronous
block-style memory, and performs end-of-round ownership commits in a separate
cycle. Dispatch telemetry starts at the pre-register acceptance cycle, so the
added deterministic pipeline latency remains included in admission evidence.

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
link-down gating, and ingress/egress partial-record abort on a transport epoch
change:

```sh
nix build .#checks.x86_64-linux.qshell-peer-path
```

The packaged XSim compile/elaboration smoke is:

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

For V80 hardware debug, `qshell-xdb-v80` uses the pinned XDB Versal environment and the explicit Doctor `rose.v80` context: ChipScoPy, part `xcv80`, JTAG target `XFL1EZVSAG4SA`, local `hw_server` port `3122`, and local `cs_server` port `3042`. Target discovery is safe to run only when those servers are intentionally available; programming and capture require separate hardware authorization.

```sh
qshell-xdb-v80 targets
qshell-xdb-v80 program --bit /path/to/cyt_top.pdi
qshell-xdb-v80 ilas --ltx /path/to/cyt_top.ltx
```

Programming does not require an LTX. Program output records the selected backend/server/device identity and the PDI SHA-256. ILA discovery and capture use an LTX when supplied. Matching multiple V80 devices without the declared JTAG target is rejected.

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
