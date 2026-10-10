# Resident and control/stream locality; decoder RP geometry is unchanged.
# Use the central corridor and adjacent fabric east of the small application RP.
# The native placement admission checks remain authoritative for each build.
let
  columns = builtins.genList (index: 164 + index) 40;
  rows = builtins.genList (index: 332 + index) 288;
  slices = builtins.concatLists (map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) columns);
  upperSlices = builtins.concatLists (
    map (x: map (y: "SLICE_X${toString x}Y${toString y}") (builtins.genList (i: 620 + i) 96)) (
      builtins.genList (i: 124 + i) 80
    )
  );
  upperBrams = builtins.concatLists (
    map (x: map (y: "RAMB36_X${toString x}Y${toString y}") (builtins.genList (i: 156 + i) 24)) (
      builtins.genList (i: 4 + i) 5
    )
  );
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
        "inst_shell/inst_shell_control_splitter"
        "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_interconnect_0"
        "inst_shell/inst_dynamic/inst_mmu_top"
        "inst_shell/inst_dynamic/inst_host_axis_reg_arr_s0_in"
        "inst_shell/inst_dynamic/inst_host_axis_reg_arr_s0_out"
        "inst_shell/inst_dynamic/inst_host_mux_in"
      ];
      sites = slices ++ brams ++ upperSlices ++ upperBrams;
    }
  ];
}
