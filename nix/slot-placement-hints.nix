# Keep DMA fabric near CPM and control fabric near NoC; RP geometry is unchanged.
# Resident logic and MMU use the central corridor and fabric east of the small RP.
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
  dmaBridgeCells = builtins.concatLists (
    map
      (
        channel:
        map (name: "inst_static/inst_cnvrt_static/genblk1[${toString channel}].${name}") [
          "inst_s0_axis_dyn_out"
          "inst_s0_axis_dyn_in"
          "inst_s0_dma_rd_req"
          "inst_s0_dma_wr_req"
        ]
      )
      [
        0
        1
      ]
  );
  platformSlices = builtins.concatLists (
    map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) (builtins.genList (i: 324 + i) 48)
  );
  qdmaSlices = builtins.concatLists (
    map (x: map (y: "SLICE_X${toString x}Y${toString y}") (builtins.genList (i: 144 + i) 140)) (
      builtins.genList (i: 68 + i) 96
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
      cells = [
        "inst_shell/inst_dynamic/inst_external_dynamic_service"
        "inst_shell/inst_dynamic/inst_mmu_top"
      ];
      sites = slices ++ brams ++ upperSlices ++ upperBrams;
    }
    {
      name = "qdma_fabric";
      cells = [
        "inst_static/inst_int_static/versal_cips_0/inst/cpm_0/inst/qdma_0_wrapper_i"
        "inst_static/inst_qdma_reg_slice"
        "inst_shell/inst_shell_data_cc"
      ]
      ++ dmaBridgeCells;
      sites = qdmaSlices;
    }
    {
      name = "platform_bridges";
      cells = [
        "inst_static/inst_int_static/smartconnect_1"
        "inst_static/inst_cnvrt_static/inst_s0_axi_main"
        "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_interconnect_0"
      ];
      sites = platformSlices;
    }
  ];
}
