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

The host issues every DMA descriptor on gateway vFPGA 0; QShell moves each
record to the region of its service and every correction back to vFPGA 0.
Coyote's application wrappers normally pass host data only against their own
vFPGA's descriptors, which would hold the traffic of every region but 0 (the
regions' input stalls and the packed host write never completes). Multi-region
QShell builds therefore enable Coyote's `EN_USER_HOST_FORWARD` by default: the
application wrappers forward their host streams and QShell provides the flow
control. A single-region build keeps Coyote's credits, because its only wrapper
is the gateway. The setting is part of each application partition: application
images built without it (for example by a Coyote revision without the option) do
not work in a multi-region shell. It remains a cache option, so a build can pass
`-DEN_USER_HOST_FORWARD:BOOL=OFF`; a shell built that way still accepts
application packages that forward, but its own initial partials keep the
credits. An application package always forwards when its shell export does. `qshell-multislot-coyote-path` checks the path
with Coyote's real wrapper modules in both modes.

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

Claim the board, program the shell through the project's `xdb program` workflow,
and load its matching driver. Do not program another user's board. Preserve the
shell and its locked export for every subsequent app build. With `FPGA_BDF`
set to the claimed board's PCI address:

```sh
nix develop .#versal --command env FDEV_NAME=v80 FPGA_BDF="$FPGA_BDF" \
  FPGA_BITSTREAM="$PWD/result-shell/bitstreams/cyt_top.pdi" xdb program
```

Load a single physical region through the existing Coyote driver helper:

```sh
nix run .#reconfigure-app -- --device 0 --vfpga 1 \
  result-apps/bitstreams/config_0/vfpga_c0_1.pdi
# Replace only that slot with d9:
nix run .#reconfigure-app -- --device 0 --vfpga 1 \
  result-decoders/bitstreams/config_0/vfpga_c0_1.pdi
```

This invokes Coyote's `cRcnfg::reconfigureApp(path, physical_region)` API, not a
whole-shell program operation.

Quiesce and drain the **target** app before replacing it. Load d3 into region0
and d13 into region2, then load only region1's loopback or d9 image to swap the
middle slot. Do not reset/reprogram the whole shell or reload other slots.
Rebind QShell's target-slot ownership/routes as required before submitting work
to the new app. Device-wide PR operations are serialized; other-slot continuity
must be checked on hardware, not inferred from that mutex.

Use `qshell mixed-replay` for byte-exact mixed-stream functional tests; see
[`mixed-replay.md`](mixed-replay.md). During a swap, keep traffic on an unaffected
slot running and check every correction against its RTL oracle. A short d9
p50/p99 comparison with a single-slot shell is a sanity check, not a paper study.
Release the board when finished.
