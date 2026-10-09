# V80 decoder-slot profile

The experimental V80 profile has three application regions: small (region 0),
medium (region 1), and large (region 2). QShell remains in Coyote's configurable
services layer, outside every decoder RP. Decoder PR preserves that layer;
changing the services configuration requires a new full image in this V80 flow.

The default one-region outputs are unchanged. The additional outputs are:

- `qshell-v80-slots-project`: project generation and all three application
  elaborations, including required block-design synthesis. This is not placement,
  routing or DFX acceptance.
- `qshell-v80-slots-synthesis-check`: rejecting resident synthesis evidence gate.
- `qshell-v80-slots-timing-check`: rejecting early physical timing gate.
- `qshell-v80-slots-shell`: complete seeded shell with region-specific seed
  artifacts and exact parent compatibility metadata.

These outputs require the matching generic multi-region Coyote/coyote-nix
feature implementations. Use temporary command-line input overrides during local
integration; do not commit workspace paths or relabel old artifacts as new builds.
Dependency pins will be updated in publication order when the features are ready.

## Geometry is provisional

`hw/floorplans/qshell_v80_slots.xdc` is a native-device-derived candidate, not an
accepted placement contract. Its separated placement sites exclude the historical
parent's placed resident logic. However, the medium divider tile intersects the
historical large RP's routing footprint. Real three-region linking must generate
partition/NoC metadata and establish clock/PU/route legality. Do not treat an
empty footprint on a synthetic black box as proof of isolation.

Slot metadata includes the floorplan digest, physical target and experimental
qualification status. Geometric resource maxima are not service admission budgets.
The medium region has more physical memory than the large region, so monotone
class budgets must be defined separately after representative decoder placement.
No partial image relocation is assumed, even between otherwise equivalent classes.

The profile uses PCIe Gen4, a 333 MHz static clock and 250 MHz application clock,
matching its historical PL-only reference. It does not enable R5 or peer support;
those integrations retain their separate topology restrictions.

## Configuration and tests

`N_REGIONS` comes from Coyote configuration or the imported parent. Multi-region
QShell requires an explicit `QSHELL_APPLICATION_FLOORPLAN`. The normal loopback
source is used for every seed unless `QSHELL_APPLICATION_SOURCE_DIRS_<region>`
overrides that region. Empty region sources are rejected. There is one complete
configuration, not one configuration per slot.

The configuration check exercises default one-region behavior, explicit three-region
export, missing-layout rejection and empty last-region rejection without executing
vendor tools. The lifecycle test runs two and three slots, including third-slot
allocation, selective decoupling, sibling generation preservation, capacity failure
and epoch reset. Neither check proves physical reconfiguration or traffic continuity.

`lib.<system>.mkQshellAppPackage` can receive an explicit `shellPackage`,
`targetRegion`, `implementedParentReference`, and verified `appflowSourceDelta`.
The default remains the ordinary one-region shell for the selected board. An
imported shell binds the base Coyote identity to that exact immutable export;
only separately verified application-flow changes may supply newer build machinery.
The implemented reference must retain sibling applications, not the ordinary
locked shell checkpoint in which all application regions are black boxes.
`lib.<system>.slotApplicationFloorplan` supplies the target-only membership hook
for `APP_TARGET_FLOORPLAN_TCL`. The generic flow must first restore the exact
selected descendant pblocks captured from the parent; the hook only attaches
selected unplaced fabric to its primary child. It does not recreate geometry,
replay the whole shell XDC, or change sibling memberships.

Independent selected-region application builds remain guarded until the generic
flow has a natively validated sibling-reference strategy. Seed partial generation
alone does not establish that workflow. No hardware programming is part of project
or source checks; runtime acceptance requires separate authorization and selective
PR while resident state and unrelated-slot traffic remain correct.
