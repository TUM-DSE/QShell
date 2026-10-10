# Resident and stream clock-conversion locality; decoder RP geometry is unchanged.
# Keep both logic and RAM in the SLR1 corridor between the application RPs.
# The native placement admission checks remain authoritative for each build.
let
  columns = builtins.genList (index: 164 + index) 40;
  rows = builtins.genList (index: 332 + index) 288;
  slices = builtins.concatLists (map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) columns);
  brams = builtins.concatLists (
    map (x: map (y: "RAMB36_X${toString x}Y${toString y}") (builtins.genList (i: 84 + i) 72)) [
      6
      7
      8
    ]
  );
in
{
  requirePlacement = true;
  groups = [
    {
      name = "resident_locality";
      cells = [
        "inst_shell/inst_dynamic/inst_external_dynamic_service"
        "inst_shell/inst_shell_data_cc"
      ];
      sites = slices ++ brams;
    }
  ];
}
