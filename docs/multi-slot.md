# Multi-slot V80

QShell's slot layout is a deployment choice, not a decoder-specific Coyote feature.
See [`nix/v80-region-layout.nix`](../nix/v80-region-layout.nix) for the three-slot
example. The number of entries determines the region count; each entry declares
site `ranges`, optional `clockRanges`, and `nocHighIds`. Labels are descriptive.
Other Coyote consumers use `coyote-nix.lib.mkCoyoteRegionLayout` directly; see
Coyote-Nix's `docs/region-layouts.md`. Site ranges must fit the target device.

## Build

Use the repositories' Nix environments and matching, pinned dependencies.
Network-service builds additionally need access to the private
`TUM-DSE/fpga-network-stack`; the V80 configurations here do not use it.
From QShell:

```sh
nix build .#qshell-v80-regions-packed-shell -o result-shell
```

V80 shell construction reuses Coyote's shipped static checkpoint; the dynamic
region count does not require regenerating static IP. The shell constructor's
`staticPath` option can select another compatible checkpoint directory through
Coyote-Nix's generic interface. A different static checkpoint creates a different
shell parent: rebuild applications against that exact parent.

The default production image has no hardware trace observer. The optional
slot-trace FIFO is experimental and unsupported: its known 250 MHz timing result
is −1.743 ns WNS, so it is not suitable for production builds. The observer is
retained in the [archive branch](https://github.com/TUM-DSE/QShell/tree/archive/slot-boundary-trace)
and tracked in [issue #16](https://github.com/TUM-DSE/QShell/issues/16). Timing, partition
layout and PR compatibility findings are reports/warnings unless explicitly
made strict; they are not a guarantee of correct operation. Native tool errors,
unrouted nets and bitstream DRC/write failures remain fatal.

From Helios-Coyote, build the matching three-slot application configurations:

```sh
nix build .#helios-mixed-qshell-v80-app -o result-apps
nix build .#helios-mixed-decoders-qshell-v80-app -o result-decoders
```

These supply d3/loopback/d13 and d3/d9/d13 respectively. A configuration builds
all its RMs, but emits independent physical-region images under
`bitstreams/config_0/vfpga_c0_REGION.pdi`. Use the app package's artifact metadata
for the exact paths. An image is tied to its shell and physical region: do not
load a region1 PDI into region0, or mix independently built shell revisions.

**Current limitation:** app construction declares all regions, as upstream
Coyote does. There is no target-slot-only build or generic empty-region shorthand;
changing one app can rebuild a complete configuration. This does not require
loading all of its partial images together.

For a custom consumer, pass the same shell derivation to
`qshell.lib.<system>.mkQshellAppPackage { shellPackage = shell; ...; }`, with
application source directories for each region. The shell's topology and layout
must match the app configuration. Keep Coyote code generic.

### Host streams of the application regions

The host issues every DMA descriptor on gateway vFPGA 0, and QShell moves
records between vFPGA 0 and the regions. Coyote's application wrappers
normally pass host data only for their own vFPGA's descriptors, which would
stall every region but 0. Multi-region builds therefore enable Coyote's
`EN_USER_HOST_FORWARD` by default: the wrappers forward their host streams and
QShell does the flow control. Single-region builds keep Coyote's credits.

The setting belongs to each application partition, so an application built
without it does not work in a multi-region shell. A build can still pass
`-DEN_USER_HOST_FORWARD:BOOL=OFF`; such a shell accepts forwarding
applications, but its own initial partials keep the credits. An application
always forwards when its shell export does. `qshell-multislot-coyote-path`
checks both modes with Coyote's real wrapper modules.

## Shell with the A72

`mkQshellShellPackage { board = "v80"; regionConfiguration = ...; a72 = true; }`
(output `qshell-v80-regions-packed-a72-shell`) builds the same slots on a static
that also enables the V80's A72 (`EN_APU=1`). The shipped static has no A72, so
such a shell regenerates its static synthesis; it never takes a `staticPath`.
Clocks and slot geometry are unchanged. Coyote-Nix's
`v80Apu.mkShellBootImage { shell = ...; }` turns the shell's full image into a
boot image with the A72 Linux boot chain.

The A72 reaches slot *i*'s 64 KiB Coyote user window at
`0x4_0010_0000 + 0x40000·i + 0x20000` (host BAR4 offset without the
`0x4_0000_0000`); `lib.<system>.a72.v80.slotWindows` lists them. A slot driven
by the A72 (for example MicroBlossom) takes part in no QShell record route.
The host owns slot assignment: before it swaps an A72-driven slot, the A72
must stop accessing it. Coyote stalls control accesses to a decoupled slot
until it is coupled again, and those accesses share the control path with the
host.

## Deploy and swap

Program the shell on a board you have claimed (`deploy-hw` claims it, programs
it and loads the driver), then load or swap single regions:

```sh
nix run .#deploy-hw -- --board v80 result-shell/bitstreams/cyt_top.pdi
nix run .#reconfigure-app -- --device 0 --vfpga 1 \
  result-decoders/bitstreams/config_0/vfpga_c0_1.pdi
```

`reconfigure-app` calls Coyote's `cRcnfg::reconfigureApp(path,
physical_region)`; it does not reprogram the shell. For a swap, quiesce and
drain only the target app (for example region 1, between d3 in region 0 and
d13 in region 2), load its new image and rebind QShell's ownership and routes
for that slot before sending work. Do not reprogram the shell or reload the
other slots. PR operations are serialized device-wide; continuity of the other
slots must still be checked on hardware.

The `hardwareTests` of helios-coyote run these steps; `qshell mixed-replay`
([`mixed-replay.md`](mixed-replay.md)) checks every correction byte for byte
while traffic on an unaffected slot keeps running. Release the board when
finished.
