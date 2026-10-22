# Keep hard-block bridges local and anchor the register stages facing each RP.
# Only resident fabric placement changes; RP geometry and clocks are unchanged.
let
  range = first: count: builtins.genList (i: first + i) count;
  rectangle =
    kind: x: nx: y: ny:
    builtins.concatLists (
      map (column: map (row: "${kind}_X${toString column}Y${toString row}") (range y ny)) (range x nx)
    );
  residentRoot = "inst_shell/inst_dynamic/inst_external_dynamic_service";
  outputQueue =
    region: "${residentRoot}/inst_record_scheduler/output_queues[${toString region}].inst_output_queue";
  sourceMux = "${residentRoot}/inst_record_scheduler/output_queues[0].gateway.inst_source_mux";
  returnReady =
    region: "${residentRoot}/return_ready_selection[${toString region}].inst_return_ready_boundary";
  returnBuffer = region: "${residentRoot}/correction_return_buffers[${toString region}].inst_buffer";
  deliveryPermissionCells = region: [
    "${residentRoot}/delivery_permission[${toString region}].inst_permission"
    "${residentRoot}/inst_control_target/delivery_service_state_valid_ff_reg[${toString region}]"
    "${residentRoot}/inst_control_target/delivery_service_healthy_ff_reg[${toString region}]"
    "${residentRoot}/inst_control_target/delivery_quiesced_ff_reg[${toString region}]"
  ];
  applicationResetCopy =
    region:
    "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/proc_sys_reset_a/U0/ACTIVE_LOW_PR_OUT_DFF[${toString (2 - region)}].FDRE_PER_N";
  debugReady =
    region:
    "inst_shell/inst_dynamic/inst_debug_router/buffered.demux/routed.leaf[${toString region}].response_ready";
  decoupleRoot = "inst_static/inst_cnvrt_static/inst_decouple_pipeline/buffered";
  resetRoot = "inst_static/inst_int_static/proc_sys_reset_x/U0";
  # The VHDL output is ascending; its Verilog wrapper reverses primitive indices.
  # Index here is the logical reset output (normal, router, then each region).
  resetCopy = index: "${resetRoot}/ACTIVE_LOW_PR_OUT_DFF[${toString (4 - index)}].FDRE_PER_N";
  residentBrams = rectangle "RAMB36" 6 3 156 36;
  residentSlices = rectangle "SLICE" 148 56 620 96 ++ rectangle "SLICE" 84 64 716 52;
  resetControlSlices = builtins.concatLists (
    map (
      x:
      map (y: "SLICE_X${toString x}Y${toString y}") (
        builtins.filter (
          y:
          (y < 428 || y > 523 || (x >= 172 && x <= 195))
          && (y < 524 || x >= 180)
          && !(x >= 180 && x <= 195 && y >= 572)
          && !(x >= 180 && y >= 524 && y <= 571)
        ) (range 332 288)
      )
    ) (range 164 40)
  );
  hostStreamStage =
    direction: stage:
    "inst_shell/inst_dynamic/host_stream_pipeline[0].inst_host_axis_reg_arr_s1_${direction}/stages[${toString stage}].inst_reg";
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
  controlStage =
    region: channel: stage:
    "inst_shell/inst_dynamic/region_control_pipeline[${toString region}].${channel}/stages[${toString stage}].inst_reg";
  towardApplication = [
    "inst_control"
    "inst_host_sq"
    "inst_read_cq"
    "inst_write_cq"
  ];
  fromApplication = [
    "inst_notify"
    "inst_read_sq"
    "inst_write_sq"
  ];
  mmuStages = builtins.concatLists (
    map
      (
        region:
        map (channel: controlStage region channel 0) towardApplication
        ++ map (channel: controlStage region channel 2) fromApplication
      )
      [
        0
        1
        2
      ]
  );
  relayStages =
    builtins.concatLists (
      map (region: map (channel: controlStage region channel 1) (towardApplication ++ fromApplication)) [
        0
        1
        2
      ]
    )
    ++ [
      (hostStreamStage "in" 1)
      (hostStreamStage "out" 1)
    ];
  debugGatewayCells = region: [
    "inst_shell/inst_dynamic/inst_debug_router/buffered.endpoint[${toString region}].boundary"
    (resetCopy (region + 2))
    "inst_shell/inst_dynamic/HD_PR_InsertedStaticInst_SharedDriver_inst_shell_inst_dynamic_inst_user_wrapper_${toString region}_dresetn"
    (debugReady region)
  ];
  controlIngressStages =
    stage:
    builtins.concatLists (
      map
        (
          region:
          map
            (
              kind:
              "inst_shell/inst_dynamic/${kind}[${toString region}].inst_control/stages[${toString stage}].inst_reg"
            )
            [
              "control_ingress_pipeline"
              "avx_control_ingress_pipeline"
            ]
        )
        [
          0
          1
          2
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
      "inst_shell/inst_dynamic/inst_host_dcpl_in/channels[${toString region}].inst_gate"
      "inst_shell/inst_dynamic/inst_host_dcpl_out/channels[${toString region}].inst_gate"
      (returnReady region)
      (returnBuffer region)
      (applicationResetCopy region)
    ]
    ++ deliveryPermissionCells region
    ++ (if region == 0 then [ ] else debugGatewayCells region);
in
{
  requirePlacement = true;
  allowUnplacedStatic = true;
  groups = [
    {
      name = "resident_locality";
      cells = [
        residentRoot
        "inst_shell/inst_dynamic/host_stream_pipeline[0].inst_host_axis_reg_arr_s1_in/stages[2].inst_reg"
      ];
      excludeCells = [
        sourceMux
        "${residentRoot}/inst_control_target"
        "${residentRoot}/inst_control_boundary"
        "${residentRoot}/inst_correction_validator"
        "${residentRoot}/inst_correction_ingress_boundary"
        "${residentRoot}/inst_legacy_return_boundary"
        "${residentRoot}/inst_legacy_permission_boundary"
      ]
      ++ map (region: "${residentRoot}/delivery_permission[${toString region}].inst_permission") [
        0
        1
        2
      ]
      ++ map returnReady [
        0
        1
        2
      ]
      ++ map returnBuffer [
        0
        1
        2
      ]
      ++ map outputQueue [
        0
        1
        2
      ];
      sites = residentSlices ++ residentBrams;
    }
    {
      name = "reset_control";
      cells = [
        resetRoot
        "${decoupleRoot}.prefix[1].inst_stage"
      ];
      excludeCells = map resetCopy [
        1
        2
        3
        4
      ];
      sites = resetControlSlices;
    }
    {
      name = "service_control";
      cells = [
        "${residentRoot}/inst_control_target"
        "${residentRoot}/inst_control_boundary"
      ];
      excludeCells = builtins.concatLists (
        map (region: builtins.tail (deliveryPermissionCells region)) [
          0
          1
          2
        ]
      );
      sites = rectangle "SLICE" 148 56 716 52;
    }
    {
      name = "correction_path";
      cells = [
        "${residentRoot}/inst_correction_validator"
        "${residentRoot}/inst_correction_ingress_boundary"
        "inst_shell/inst_dynamic/host_stream_pipeline[0].inst_host_axis_reg_arr_s1_out/stages[0].inst_reg"
      ];
      sites = rectangle "SLICE" 132 16 620 96 ++ rectangle "RAMB36" 4 1 156 24;
    }
    {
      name = "control_relay";
      cells = relayStages;
      sites = rectangle "SLICE" 180 24 524 48;
    }
    {
      name = "control_ingress_source";
      cells = controlIngressStages 0;
      sites = rectangle "SLICE" 340 16 332 48;
    }
    {
      name = "control_ingress_transit";
      cells = controlIngressStages 1;
      sites = rectangle "SLICE" 340 16 144 48;
    }
    {
      name = "control_ingress_target";
      cells = controlIngressStages 2;
      sites = rectangle "SLICE" 188 16 144 48;
    }
    {
      name = "mmu_locality";
      cells = [
        "inst_shell/inst_dynamic/inst_mmu_top"
        "inst_shell/inst_dynamic/inst_dyn_crossbar"
      ]
      ++ mmuStages;
      sites =
        rectangle "SLICE" 124 64 144 188
        ++ rectangle "SLICE" 188 16 192 140
        ++ rectangle "RAMB36" 4 5 36 48;
    }
    {
      name = "qdma_fabric";
      cells = [
        "inst_static/inst_int_static/versal_cips_0/inst/cpm_0/inst/qdma_0_wrapper_i"
        "inst_static/inst_qdma_reg_slice"
        "inst_shell/inst_shell_data_cc"
        "${decoupleRoot}.copies[0].inst_stage"
      ]
      ++ dmaBridgeCells
      ++ [
        (hostStreamStage "in" 0)
        (hostStreamStage "out" 2)
      ];
      sites = rectangle "SLICE" 68 56 144 140;
    }
    {
      name = "platform_bridges";
      cells = [
        "inst_static/inst_int_static/smartconnect_1"
        "inst_static/inst_cnvrt_static/inst_s0_axi_main"
        "inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_interconnect_0"
        "${decoupleRoot}.copies[1].inst_stage"
      ];
      sites =
        rectangle "SLICE" 324 16 332 288
        ++ rectangle "SLICE" 340 16 380 240
        ++ rectangle "SLICE" 356 16 332 288;
    }
    {
      name = "debug_control";
      cells = [
        "inst_shell/inst_dynamic/inst_debug_router/buffered.ingress"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.request_relay[0].boundary"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.request_relay[1].boundary"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.request_relay[2].boundary"
        "inst_shell/inst_dynamic/inst_debug_router/buffered.demux"
        (resetCopy 1)
      ];
      excludeCells = map debugReady [
        0
        1
        2
      ];
      sites = rectangle "SLICE" 164 8 596 24;
    }
    {
      name = "debug_north";
      cells = debugGatewayCells 0;
      sites = rectangle "SLICE" 124 8 620 24;
    }
    {
      name = "region_control_north";
      cells = gatewayCells 0 ++ [
        sourceMux
        (outputQueue 0)
        "${residentRoot}/inst_legacy_return_boundary"
        "${residentRoot}/inst_legacy_permission_boundary"
      ];
      sites = rectangle "SLICE" 124 8 644 72;
    }
    {
      name = "region_control_west";
      cells = gatewayCells 1 ++ [ (outputQueue 1) ];
      sites = rectangle "SLICE" 164 8 428 96;
    }
    {
      name = "region_control_east";
      cells = gatewayCells 2 ++ [ (outputQueue 2) ];
      sites = rectangle "SLICE" 196 8 428 96;
    }
  ];
}
