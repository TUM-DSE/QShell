# Deployment configuration. Runtime slot handling derives its dimensions from
# this list; the names are catalog labels, not built-in placement policies.
{ pkgs, mkCoyoteRegionLayout }:
let
  declarations = [
    {
      label = "small";
      ranges = [
        "SLICE_X28Y428:SLICE_X67Y619"
        "RAMB36_X0Y108:RAMB36_X0Y155"
        "RAMB18_X0Y216:RAMB18_X0Y311"
      ];
      clockRegionRanges = [ "CLOCKREGION_X0Y6:CLOCKREGION_X1Y7" ];
      nocHighIds = {
        min = 6;
        max = 7;
      };
    }
    {
      label = "medium";
      ranges = [
        "SLICE_X84Y332:SLICE_X177Y619"
        "RAMB36_X2Y84:RAMB36_X5Y155"
        "RAMB18_X2Y168:RAMB18_X5Y311"
      ];
      clockRegionRanges = [ "CLOCKREGION_X2Y5:CLOCKREGION_X5Y7" ];
      nocHighIds = {
        min = 8;
        max = 15;
      };
    }
    {
      label = "large";
      ranges = [
        "SLICE_X0Y716:SLICE_X391Y903"
        "DSP58_CPLX_X0Y310:DSP58_CPLX_X11Y451"
        "DSP_X0Y310:DSP_X23Y451"
        "RAMB18_X0Y312:RAMB18_X16Y454"
        "RAMB36_X0Y156:RAMB36_X16Y227"
        "URAM288_X0Y156:URAM288_X8Y227"
        "URAM_CAS_DLY_X0Y7:URAM_CAS_DLY_X8Y9"
      ];
      clockRegionRanges = [ "CLOCKREGION_X0Y8:CLOCKREGION_X9Y10" ];
      nocHighIds = {
        min = 16;
        max = 63;
      };
    }
  ];
  layout = mkCoyoteRegionLayout {
    inherit pkgs;
    board = "v80";
    staticFloorplanStrategy = "slr0-only";
    regions = map (region: builtins.removeAttrs region [ "label" ]) declarations;
  };
in
{
  inherit layout;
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
