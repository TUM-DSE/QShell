# Required resident-service and unplaced QDMA locality; RP geometry is unchanged.
# Keep both logic and RAM in the SLR1 corridor between the application RPs.
# The native placement admission checks remain authoritative for each build.
let
  columns = builtins.genList (index: 164 + index) 40;
  rows = builtins.genList (index: 332 + index) 288;
  slices = builtins.concatLists (map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) columns);
  platformSlices = builtins.concatLists (
    map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) (builtins.genList (i: 324 + i) 48)
  );
  qdmaSlices = builtins.concatLists (
    map (x: map (y: "SLICE_X${toString x}Y${toString y}") (builtins.genList (i: 236 + i) 48)) (
      builtins.genList (i: 68 + i) 24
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
  allowUnplacedStatic = true;
  groups = [
    {
      name = "resident_locality";
      cells = [ "inst_shell/inst_dynamic/inst_external_dynamic_service" ];
      sites = slices ++ brams;
    }
    {
      name = "qdma_input_logic";
      cells = [
        "inst_static/inst_int_static/versal_cips_0/inst/cpm_0/inst/qdma_0_wrapper_i/AXIST.u_demux/u_h2c_axis_desegmenter"
      ];
      sites = qdmaSlices;
    }
    {
      name = "platform_bridges";
      cells = [
        "inst_static/inst_int_static/smartconnect_1"
        "inst_static/inst_cnvrt_static"
        "inst_shell/inst_shell_data_cc"
        "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_interconnect_0"
      ];
      sites = platformSlices;
    }
  ];
}
