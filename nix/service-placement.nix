# Static placement of the resident QShell service relative to the
# application regions. Derived from the region layout, so it is generic in
# the number of slots: every region gets one boundary band directly below
# its first SLICE rectangle, and the remaining service logic is confined to
# one compact shared area.
#
# A band may instead be given an explicit SLICE range (`bandRanges`). On
# Versal, a boundary net whose static end lies in the columns a slot spans
# gets no partition pin: its static part is unrouted when the shell is
# locked and every application build routes it again through the locked
# static routing around it. A band placed outside the slot's columns gives
# its boundary nets partition pins, so their static routes are fixed in the
# shell. Such a band also holds the slot's host-stream decoupler gates,
# whose valid/ready nets cross the same boundary.
#
# A region may also get a separate return band (`returnBandRanges`). It
# holds the boundary stage's return registers and the slot's outbound
# decoupler gate, so the slot's inbound and outbound streams take partition
# pins on different edges.
{
  lib,
  regions,
  serviceRanges,
  edgeRows,
  # Region index (as a string) -> explicit SLICE range of its band.
  bandRanges ? { },
  # Region index (as a string) -> SLICE range of a separate return band.
  returnBandRanges ? { },
  servicePath ? "inst_shell/inst_dynamic/inst_external_dynamic_service",
  # Hierarchy below the service that holds a slot's boundary stage. "?"
  # matches the generate-array brackets, which are glob syntax otherwise.
  edgeCell ? index: "*/stream_array_adapter?${toString index}?.inst_slot_edge/*",
  edgeExclusion ? "*.inst_slot_edge/*",
  # Lane relay registers are placed freely between the two ends.
  relayExclusion ? "*.inst_slot_relay_*",
  # Return registers of a region's boundary stage.
  returnCell ? index: "*/stream_array_adapter?${toString index}?.inst_slot_edge/ret_*",
  # Host-stream decoupler gates of a region, placed with an explicit band.
  inboundGateCells ? index: [
    "inst_shell/inst_dynamic/inst_host_dcpl_in/channels?${toString index}?.inst_gate/*"
  ],
  outboundGateCells ? index: [
    "inst_shell/inst_dynamic/inst_host_dcpl_out/channels?${toString index}?.inst_gate/*"
  ],
}:
let
  sliceRectangle =
    range:
    let
      parsed = builtins.match "SLICE_X([0-9]+)Y([0-9]+):SLICE_X([0-9]+)Y([0-9]+)" range;
    in
    if parsed == null then
      null
    else
      {
        x0 = lib.toInt (builtins.elemAt parsed 0);
        y0 = lib.toInt (builtins.elemAt parsed 1);
        x1 = lib.toInt (builtins.elemAt parsed 2);
        y1 = lib.toInt (builtins.elemAt parsed 3);
      };
  firstSlice =
    region:
    let
      rectangles = builtins.filter (r: r != null) (map sliceRectangle region.ranges);
    in
    if rectangles == [ ] then
      throw "region ${toString region.region} has no SLICE range for its boundary band"
    else
      builtins.head rectangles;
  edgeBand =
    region:
    let
      r = firstSlice region;
      explicit = bandRanges.${toString region.region} or null;
    in
    if explicit != null then
      if sliceRectangle explicit == null then
        throw "band of region ${toString region.region} must be one SLICE range, got ${explicit}"
      else
        {
          inherit (region) region;
          range = explicit;
          withGates = true;
          returnRange = returnBandRanges.${toString region.region} or null;
        }
    else if r.y0 < edgeRows then
      throw "region ${toString region.region} has no room for a ${toString edgeRows}-row boundary band"
    else
      {
        inherit (region) region;
        range = "SLICE_X${toString r.x0}Y${toString (r.y0 - edgeRows)}:SLICE_X${toString r.x1}Y${toString (r.y0 - 1)}";
        withGates = false;
        returnRange = null;
      };
  bands = map edgeBand regions;
  placeable = "IS_PRIMITIVE == 1 && PRIMITIVE_GROUP != CLOCK && REF_NAME != GND && REF_NAME != VCC";
  bandXdc =
    band:
    let
      name = "pblock_qshell_slot_edge_${toString band.region}";
      returnName = "pblock_qshell_slot_return_${toString band.region}";
      split = band.returnRange != null;
      returnFilter = "${servicePath}/${returnCell band.region}";
      addCells = pblock: pattern: extra: ''
        add_cells_to_pblock [get_pblocks ${pblock}] [get_cells -quiet -hierarchical -filter {NAME =~ "${pattern}"${extra} && ${placeable}}]
      '';
    in
    ''
      create_pblock ${name}
      resize_pblock [get_pblocks ${name}] -add {${band.range}}
      set_property IS_SOFT FALSE [get_pblocks ${name}]
    ''
    + addCells name "${servicePath}/${edgeCell band.region}" (
      lib.optionalString split " && NAME !~ \"${returnFilter}\""
    )
    + lib.optionalString band.withGates (
      lib.concatMapStrings (gate: addCells name gate "") (
        inboundGateCells band.region ++ lib.optionals (!split) (outboundGateCells band.region)
      )
    )
    + lib.optionalString split (
      ''
        create_pblock ${returnName}
        resize_pblock [get_pblocks ${returnName}] -add {${band.returnRange}}
        set_property IS_SOFT FALSE [get_pblocks ${returnName}]
      ''
      + addCells returnName returnFilter ""
      + lib.concatMapStrings (gate: addCells returnName gate "") (outboundGateCells band.region)
    );
in
{
  inherit bands;
  xdc = ''

    # Resident QShell service placement.
    create_pblock pblock_qshell_service
    resize_pblock [get_pblocks pblock_qshell_service] -add {${lib.concatStringsSep " " serviceRanges}}
    set_property IS_SOFT FALSE [get_pblocks pblock_qshell_service]
    add_cells_to_pblock [get_pblocks pblock_qshell_service] [get_cells -quiet -hierarchical -filter {NAME =~ "${servicePath}/*" && NAME !~ "${edgeExclusion}" && NAME !~ "${relayExclusion}" && ${placeable}}]
  ''
  + lib.concatMapStrings bandXdc bands;
}
