# Multi-slot shells

One shell can hold several application slots. Each slot runs its own decoder and can be reloaded alone while the others keep working. The resident QShell service routes each record to its decoder's slot and checks every correction that comes back.

## Layout

The slot layout is a deployment choice. [`nix/v80-region-layout.nix`](../../nix/v80-region-layout.nix) defines three V80 slots (small, medium, large) by site ranges, clock ranges and NoC IDs. The number of entries sets the slot count. The V80 shells reuse Coyote's shipped static checkpoint, so the slot count does not change the static layer. A shell on another static layer (`staticPath`, or `a72 = true`) needs its own app builds.

A decoder repository builds one app configuration with an image for every slot. Coyote builds all slots of a configuration together, so changing one slot's app rebuilds the configuration. The images can still be loaded one at a time. An image fits only the shell and slot it was built for.

## Host streams

The host sends every DMA descriptor through vFPGA 0. QShell moves each record to its slot and each correction back to vFPGA 0. Coyote's app wrappers normally pass host data only for their own vFPGA, which would stall every slot but 0. So multi-slot builds turn on Coyote's `EN_USER_HOST_FORWARD`: the wrappers forward host streams and QShell does the flow control. Images built without it do not work in a multi-slot shell. Single-slot apps forward too by default (`mkQshellAppPackage`'s `hostForward`); single-slot shells keep Coyote's credits.

## Binding services

`set_service_state` binds each new endpoint to the first free slot. The control ABI cannot ask for a given slot. Tools that set up several services, such as [`qshell mixed-replay`](mixed-replay.md), bind them in slot order and then check the slot each one got.

## Swapping a slot

1. Stop traffic to the slot and let it drain.
2. Load the new image into that slot only: `nix run .#reconfigure-app -- --vfpga <slot> <image.pdi>`. The shell and the other slots are not touched.
3. Coyote decouples the slot while it loads. Its service generation goes up, so old routes to it become stale.
4. Bind the service and its routes again before sending work.

Only one partial reconfiguration runs on a device at a time.

## A72 slots

`qshell-v80-regions-packed-a72-shell` puts the same slots on a static layer with the V80's A72. Coyote-Nix's `v80Apu.mkShellBootImage` makes a boot image with Linux for it. The A72 reaches slot `i`'s 64 KiB user window at `0x4_0010_0000 + 0x40000*i + 0x20000` (`lib.<system>.a72.v80.slotWindows`). A slot driven by the A72 is not part of any QShell route. Before the host swaps such a slot, the A72 must stop using it, because Coyote stalls control accesses to a decoupled slot.
