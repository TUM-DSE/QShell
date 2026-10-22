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

The flake pins the generic multi-region Coyote/coyote-nix full-shell extensions
and physical iteration tools. All region seed checkpoints and partial images
participate in the immutable build and exported topology contract. Selected-region
application replacement remains fail-closed pending its separate integrity flow.
Do not commit workspace paths or relabel old artifacts as new builds.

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

## Regional delivery state

Delivery permission copies use the same next-state expressions and clock edge as
the authoritative control state. Each regional helper retains its own reset
polarity conversion beside its three state registers, avoiding a shared remote
inverter in their reset paths. This adds no reset or permission cycle. The helper
and its delivery qualifier are placed with the corresponding output queue.

## Placement-only locality experiment

`qshell-v80-slots-locality-shell` uses the same RTL, hard geometry and clocks as
`qshell-v80-slots-shell`, adding only `nix/slot-placement-hints.nix`. That file is
outside the hardware source fileset and is passed only to the place-stage API.
The resident and management logic share the northern SLR to avoid sending
wide telemetry and control readback bundles across the static SLL cut. The
platform reset controller retains its separate central placement area. These
placement groups use only fabric and RAM outside the unchanged RP footprints;
native admission checks capacity and membership, while routing must still
establish SLL feasibility and timing.

Physical implementation declares an eight-core tool budget. The source,
static input and clock/partition constraints are unchanged by this budget;
implementation artifacts retain the resource setting in their provenance.
Static synthesis uses only the static-only CMake configuration and fixture,
not resident/application RTL or the application floorplan flag. A dependency
check verifies that resident RTL edits invalidate resident synthesis without
rebuilding static synthesis; Coyote/platform changes still invalidate static.
The `qshell-v80-slots-locality-place`, `-route` and `-validate` outputs expose
physical stages for inspection and retention. `coyote-compare-physical` and
`coyote-retain-physical` are available from this flake as well.

The resident control target is preceded by one existing Coyote AXI-Lite
register slice, placed with the target. This adds elastic MMIO latency without
changing stream latency, address apertures, or the same-edge configuration fence.

The resident core uses free SLR2 fabric at
`SLICE_X148..203,Y620..715` and `SLICE_X84..147,Y716..767`, with
`RAMB36_X6..8,Y156..191`. The control target occupies
`SLICE_X148..203,Y716..767`. Keeping their wide telemetry/readback bundles
within one SLR reduces static SLL demand. The correction validator and its
host-return register stage occupy `SLICE_X132..147,Y620..715`, with
`RAMB36_X4,Y156..179`, so configuration acceptance and RP0 readiness do not
bounce between SLRs. Exact subtree exclusions keep these groups and the
application-facing output queues distinct. `requirePlacement = true` keeps
selected cells inside their regions; protected-cell/site admission still applies,
and routing containment is not enabled.

The static-fabric groups explicitly opt into `allowUnplacedStatic`. Native
admission has been checked before placement and rejection verified against a
placed static reference. Clock resources,
fixed or already located cells, RP geometry, and existing Pblock ownership remain
protected. It is not permission to relocate an implemented static image.

NoC control bridges use free east fabric `SLICE_X324..371,Y332..619`.
The debug router's ingress/demultiplexer uses `SLICE_X164..171,Y596..619`,
near the upper edge of SLR1. Its RP0 request/response buffers and matching
reset copy use `SLICE_X124..131,Y620..643`, at the adjacent lower edge of
SLR2. This shortens the remaining 333 MHz request-valid crossing without
adding pipeline or reset cycles. Other RP-facing debug buffers remain with
their respective regional interface groups.
DMA fabric and stream clock bridges use
`SLICE_X68..123,Y144..283`, near CPM in SLR0. The MMU has its own SLR0 region,
`SLICE_X124..203,Y144..331` and `RAMB36_X4..8,Y36..83`, rather than sharing a
multi-SLR region with the resident service. The dynamic AXI crossbars share this
region with their MMU consumers, avoiding internal SmartConnect logic spanning
SLRs; their channel pipelines remain distinct registered boundaries.

The static control stages facing each RP, its debug request/response buffers
and its registered output queue use adjacent regions: X124..131/Y644..715 for RP0 (with the separate debug band below), X164..171/Y428..523 for RP1,
and X196..203/Y428..523 for RP2. The existing three control pipeline stages
are distributed between the MMU, the central SLR1 relay at
X180..203/Y524..571, and each RP-facing group. Requests/completions sent to
an RP have their first stage beside the MMU and last stage beside the RP;
requests/notifications returning from an RP use the reverse arrangement.
The active host-stream pipelines similarly use DMA-facing, central-relay,
and resident-facing stages. This prevents several nominal pipeline stages
from clustering at one end of a long crossing without changing their latency.
The north interface also owns the legacy return buffer. Each RP-facing group
also contains its grant-qualified correction return buffer. Accepted beats carry
the service generation observed at RP capture; that tag and the current live
generation must both match retained ownership before a correction can commit.
A shared registered ingress boundary beside the validator follows the selected
regional buffer. The two capture stages add two registered transfers before
validator input; return-path admission budgets must include them. Validator
ready terminates at the shared core FIFO, while regional pop readiness uses
core capacity and locally qualified ownership. Legacy pass-through is unchanged. Static
control and stream decouplers use separate final registers with the same two
cycles of latency; their shared prefix stays in the central reset/control
area rather than moving north with the resident service.
The per-channel host-stream decoupler gates, return-ready selection gates,
legacy permission/fence state, debug response-ready gates, and north queue's
record/legacy source mux are placed with the corresponding output queues, preventing combinational valid
qualification from detouring through distant scheduler logic. The profile enables
`EN_DEBUG_RESET_COPIES`: the vendor reset controller supplies independent,
cycle-equivalent final registers for the router and three debug hubs. Its shared
control logic stays centrally placed; each final debug reset register is grouped
with its consumer. This adds no reset cycles or timing exceptions. Native
integrated checks must prove distinct drivers with identical clock/data/reset/
enable/initial-state signatures before placement. Debug request buffers and
response-ready gates use their hub's matching reset copy; the admission audit
checks these actual connections, not just nominal primitive indices. Debug
responses are captured only against endpoint-local accepted-transaction
ownership and capacity; registered request selection removes address decoding
from the long request-valid path. These elastic stages add debug transaction
latency without changing address apertures, ordering, or reset semantics.
Vivado's
DFX shared-driver isolation LUTs are grouped with their RP reset consumers;
the equivalence audit permits only a verified identity LUT between a reset
register and its public sink, never an inversion or additional state.

The slot profile also enables `EN_APP_RESET_COPIES`. Independent vendor reset
FFs feed each application's existing scalar reset pin with exactly the same
assertion/deassertion cycles as the normal application-domain reset. Their
actual drivers and INIT/C/CE/R/D signatures must be checked after integration;
transparent BUFG_FABRIC distribution or identity DFX LUTs add no state. Reset
timing is still enforced, and RP reset copies are placed with their interfaces.

These constraints use the producer's named pipeline hierarchy,
not generated source-line names. Every new netlist still requires native
membership, capacity, routing and timing validation.

The slot profile enables `EN_USER_HOST_OUTPUT_REG`. The producer places a fully
registered host-return stage inside each application RP, after its host-write
mux. Native vendor-IP simulation measures one additional egress cycle, preserves
one beat per cycle when unstalled, and checks backpressure/reset behavior. Native
synthesis confirms all 577 payload/keep/last output bits have FF drivers. Matching
applications inherit the setting from the shell export. This is a repair
candidate for the observed LUT-driven partition-pin failures, not evidence of
successful DFX routing until the complete image is validated.

The purpose is to reduce repeated long intra-service routes between fragmented
placement islands, rather than moving just one output queue. The current queues
remain monolithic two-entry FIFOs. Inspect input/output paths to every RP,
reverse ready/accounting paths, all clocks and DRCs; a selected-path improvement
or resource-fit check is not timing closure. An earlier resident-only controlled
placement with required membership improved overall setup WNS from -5.438 ns to -3.120 ns and
TNS from -174802 ns to -124216 ns, but setup/hold still failed and the static
clock domain regressed. These observations justify routed investigation, not
strict signoff or deployment.
Hard RP geometry, clock periods and RTL are not changed by this experiment.
The existing experimental profile reports timing without enforcing final timing
closure; successful construction is not strict signoff or deployment approval.

## Payload capture and ownership

The scheduler keeps payload selection separate from generation/availability
qualification. Only valid handshakes advance output-queue ownership; a known-free
queue bank may capture invalid input without affecting the occupied head. RAM
write payload and address are registered with a separate write-enable token.
These boundaries retain the same queue capacity and latency while avoiding global
admission/generation signals on every wide payload register enable.

Output queues register their retirement owner locally. Shared buffered-record
accounting commits registered enqueue/retirement events; its visible occupancy
includes pending events so admission limits and queue-idle timing are unchanged.
The epoch reset is a registered control event rather than a wide comparison of
current and delayed generation counters. Input enqueue reservations are charged
before their accounting commit, and a pending selection is cancelled when its
referenced queue head retires.

The dispatcher presents its registered stamped first beat while prefetching the
second RAM word. Continuations use the scheduler's registered capture/drop grant;
ordinary consumers can connect regular ready to that grant input. Simulation
asserts agreement with actual ready for offered continuations. This does not add
an external queue or a dispatch cycle. Multi-region platform debug AXI routing
has separate registered boundaries; its control-path latency is independent of
record dispatch.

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
