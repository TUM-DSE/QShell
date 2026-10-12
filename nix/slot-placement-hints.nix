# Keep hard-block bridges local and anchor the register stages facing each RP.
# Only resident fabric placement changes; RP geometry and clocks are unchanged.
let
  range = first: count: builtins.genList (i: first + i) count;
  rectangle =
    kind: x: nx: y: ny:
    builtins.concatLists (
      map (column: map (row: "${kind}_X${toString column}Y${toString row}") (range y ny)) (range x nx)
    );
  residentSlices = builtins.concatLists (
    map (
      x:
      map (y: "SLICE_X${toString x}Y${toString y}") (
        builtins.filter (y: y < 428 || y > 523 || (x >= 168 && x <= 199)) (range 332 288)
      )
    ) (range 164 40)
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
  gatewayCells =
    region:
    let
      prefix = "inst_shell/inst_dynamic/region_control_pipeline[${toString region}]";
    in
    [
      "${prefix}.inst_control/stages[2].inst_reg"
      "${prefix}.inst_notify/stages[0].inst_reg"
      "${prefix}.inst_host_sq/stages[2].inst_reg"
      "${prefix}.inst_read_sq/stages[0].inst_reg"
      "${prefix}.inst_write_sq/stages[0].inst_reg"
      "${prefix}.inst_read_cq/stages[2].inst_reg"
      "${prefix}.inst_write_cq/stages[2].inst_reg"
      "inst_shell/inst_dynamic/inst_debug_router/buffered.endpoint[${toString region}].boundary"
    ];
in
{
  requirePlacement = true;
  allowUnplacedStatic = true;
  groups = [
    {
      name = "resident_locality";
      cells = [ "inst_shell/inst_dynamic/inst_external_dynamic_service" ];
      sites = residentSlices ++ rectangle "RAMB36" 6 3 84 72;
    }
    {
      name = "mmu_locality";
      cells = [ "inst_shell/inst_dynamic/inst_mmu_top" ];
      sites = rectangle "SLICE" 124 80 144 188 ++ rectangle "RAMB36" 4 5 36 48;
    }
    {
      name = "qdma_fabric";
      cells = [
        "inst_static/inst_int_static/versal_cips_0/inst/cpm_0/inst/qdma_0_wrapper_i"
        "inst_static/inst_qdma_reg_slice"
        "inst_shell/inst_shell_data_cc"
      ]
      ++ dmaBridgeCells;
      sites = rectangle "SLICE" 68 56 144 140;
    }
    {
      name = "platform_bridges";
      cells = [
        "inst_static/inst_int_static/smartconnect_1"
        "inst_static/inst_cnvrt_static/inst_s0_axi_main"
        "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_interconnect_0"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.ingress"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.demux"
      ];
      sites = rectangle "SLICE" 324 48 332 288;
    }
    {
      name = "region_control_north";
      cells = gatewayCells 0;
      sites = rectangle "SLICE" 124 8 620 96;
    }
    {
      name = "region_control_west";
      cells = gatewayCells 1;
      sites = rectangle "SLICE" 164 4 428 96;
    }
    {
      name = "region_control_east";
      cells = gatewayCells 2;
      sites = rectangle "SLICE" 200 4 428 96;
    }
  ];
}
