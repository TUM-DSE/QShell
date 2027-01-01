# Deployment configuration. Runtime slot handling derives its dimensions from
# this list; the names are catalog labels, not built-in placement policies.
{
  pkgs,
  mkCoyoteRegionLayout,
  # Service placement of the A72 shell. Its static layer holds the A72, and
  # it was placed and tested with a taller shared area and a band for the
  # region ends of Coyote's control pipelines instead of the medium slot's
  # east-edge band.
  a72 ? false,
}:
let
  declarations = [
    {
      label = "small";
      ranges = [
        "SLICE_X28Y428:SLICE_X67Y619"
        "RAMB36_X0Y108:RAMB36_X0Y155"
        "RAMB18_X0Y216:RAMB18_X0Y311"
      ];
      clockRanges = [ "BUFGCE_DIV_X2Y0:BUFGCE_DIV_X2Y3" ];
      nocHighIds = {
        min = 6;
        max = 7;
      };
    }
    {
      label = "medium";
      ranges = [
        "SLICE_X84Y332:SLICE_X163Y619"
        "RAMB36_X2Y84:RAMB36_X5Y155"
        "RAMB18_X2Y168:RAMB18_X5Y311"
      ];
      clockRanges = [ "BUFGCE_DIV_X5Y0:BUFGCE_DIV_X5Y3" ];
      nocHighIds = {
        min = 8;
        max = 15;
      };
    }
    {
      label = "large";
      ranges = [
        "SLICE_X204Y192:SLICE_X323Y767"
        "DSP58_CPLX_X6Y96:DSP58_CPLX_X11Y191"
        "DSP_X12Y96:DSP_X23Y191"
        "RAMB18_X9Y98:RAMB18_X13Y193"
        "RAMB36_X9Y49:RAMB36_X13Y96"
        "URAM288_X5Y49:URAM288_X7Y96"
        "URAM_CAS_DLY_X5Y2:URAM_CAS_DLY_X7Y3"
      ];
      clockRanges = [ "BUFGCE_DIV_X6Y0:BUFGCE_DIV_X6Y3" ];
      nocHighIds = {
        min = 16;
        max = 63;
      };
    }
  ];
  regionLayout = mkCoyoteRegionLayout {
    inherit pkgs;
    board = "v80";
    regions = map (region: builtins.removeAttrs region [ "label" ]) declarations;
  };
  servicePlacement = import ./service-placement.nix (
    {
      inherit (pkgs) lib;
      regions = regionLayout.description.regions;
      # Shared service logic stays in one compact static area south of the
      # application regions. Each slot's boundary stage is placed in a band
      # of static rows directly below that slot. Rows 188–299 closed 250 MHz
      # in probe b2-v43 (2026-12-20); the wider 156–315 and 124–315 areas did
      # not place or close as reliably without the A72's region-end band.
      edgeRows = 16;
    }
    // (
      if a72 then
        {
          serviceRanges = [ "SLICE_X48Y124:SLICE_X203Y315" ];
          regionEndRows = 24;
        }
      else
        {
          serviceRanges = [ "SLICE_X48Y188:SLICE_X203Y299" ];
          # The medium slot's band sits beside the slot's east edge, outside the
          # slot's DFX column footprint (static ends from SLICE X168 eastwards get
          # partition pins for this slot). Below the slot, its boundary nets had no
          # partition pins, and application builds could not route them through the
          # locked static routing of the dense band. The band spans 104 rows of the
          # edge, above the slot's lower corner, so its partition pins spread along
          # the edge instead of crowding the corner tiles.
          bandRanges."1" = "SLICE_X170Y340:SLICE_X203Y443";
        }
    )
  );
  floorplan = pkgs.concatText "qshell-v80-region-floorplan.xdc" [
    regionLayout.floorplan
    (pkgs.writeText "qshell-v80-service-placement.xdc" servicePlacement.xdc)
  ];
  floorplanFlag = "-DFPLAN_PATH:FILEPATH=${floorplan}";
  layout = regionLayout // {
    inherit floorplan;
    cmakeFlags =
      map (
        flag: if pkgs.lib.hasPrefix "-DFPLAN_PATH:" flag then floorplanFlag else flag
      ) regionLayout.cmakeFlags
      # With the application regions and the service area floorplanned, the
      # placer can spread the CPM DMA shim over two clock regions, and its
      # internal paths miss 333 MHz. Coyote then keeps the shim beside the CPM5.
      ++ [ "-DEN_CPM_SHIM_PBLOCK:STRING=1" ];
  };
in
{
  inherit layout servicePlacement;
  slotDescriptors = pkgs.lib.imap0 (index: region: {
    region = index;
    targetBoard = "v80";
    slotClass = region.label;
    resourceEnvelope = "explicit-site-ranges";
    physicalEnvelope = builtins.elemAt layout.description.regions index;
    streamAbi = "1";
    controlAbi = "qshell-control";
  }) declarations;
}
