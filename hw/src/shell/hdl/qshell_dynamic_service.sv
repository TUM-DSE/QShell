`timescale 1ns / 1ps

import lynxTypes::*;

// Producer-local atomic snapshot boundary. Payload is inaccessible until the
// control plane publishes the corresponding snapshot epoch.
(* keep_hierarchy = "yes" *)
module qshell_snapshot_bank #(
    parameter int WIDTH = 64
) (
    input  logic             aclk,
    input  logic             capture,
    input  logic [WIDTH-1:0] live_value,
    output logic [WIDTH-1:0] snapshot_value
);
    always_ff @(posedge aclk) begin
        if (capture)
            snapshot_value <= live_value;
    end
endmodule

(* keep_hierarchy = "yes" *)
module qshell_delivery_permission (
    input  logic service_valid,
    input  logic service_healthy,
    input  logic quiesced,
    input  logic slot_decoupled,
    output logic delivery_available
);
    assign delivery_available = service_valid && service_healthy &&
                                !quiesced && !slot_decoupled;
endmodule

(* keep_hierarchy = "yes" *)
module qshell_legacy_permission_boundary (
    input  logic aclk,
    input  logic aresetn,
    input  logic service_directory_nonempty,
    input  logic service_zero_valid,
    input  logic service_zero_available,
    input  logic service_zero_quarantined,
    input  logic quiesced,
    input  logic validation_active,
    input  logic configuration_reserved,
    input  logic configuration_safe,
    input  logic route_config_valid,
    input  logic route_config_ready,
    input  logic route_config_response_valid,
    input  logic route_config_response_ready,
    input  logic scheduler_flush,
    input  logic slot_zero_decoupled,
    input  logic service_zero_binding_changed,
    output logic service_zero_usable,
    output logic legacy_enable,
    output logic legacy_flush,
    output logic scheduler_passthrough_enable,
    output logic scheduler_passthrough_flush,
    output logic legacy_configuration_pending
);
    assign service_zero_usable = !service_directory_nonempty ||
                                 (service_zero_valid && service_zero_available &&
                                  !service_zero_quarantined && !quiesced);
    assign legacy_flush = scheduler_flush || slot_zero_decoupled ||
                          service_zero_binding_changed;
    assign legacy_enable = !validation_active && !legacy_configuration_pending &&
                           !configuration_reserved && service_zero_usable;
    assign scheduler_passthrough_enable = legacy_enable && !legacy_flush;
    assign scheduler_passthrough_flush = legacy_flush && !validation_active;

    // Extend the reservation through the response, even if late source valid
    // invalidates the original idle predicate after reservation. Diagnostic
    // requests admitted during a partial record do not reserve the boundary.
    always_ff @(posedge aclk) begin
        if (!aresetn || scheduler_flush)
            legacy_configuration_pending <= 1'b0;
        else if (route_config_response_valid && route_config_response_ready)
            legacy_configuration_pending <= 1'b0;
        else if (!validation_active &&
                 (configuration_reserved || configuration_safe) &&
                 route_config_valid && route_config_ready)
            legacy_configuration_pending <= 1'b1;
    end
endmodule

(* keep_hierarchy = "yes" *)
module qshell_slot_return_ready_boundary #(
    parameter int REGION = 0
) (
    input  logic        aresetn,
    input  logic        flush,
    input  logic        correction_owned,
    input  logic        correction_source_active,
    input  logic [31:0] correction_source_slot,
    input  logic        raw_producer_valid,
    input  logic        local_capacity_ready,
    input  logic        core_capacity_ready,
    input  logic        legacy_usable,
    input  logic        legacy_ready,
    output logic        correction_grant,
    output logic        qualified_capture_valid,
    output logic        regional_pop_ready,
    output logic        producer_ready
);
    (* keep = "true", dont_touch = "true" *) logic regional_pop_ready_i;
    assign correction_grant = aresetn && !flush && correction_owned &&
                              correction_source_active &&
                              correction_source_slot == 32'(REGION);
    assign qualified_capture_valid = raw_producer_valid && correction_grant;
    assign regional_pop_ready_i = correction_grant && core_capacity_ready;
    assign regional_pop_ready = regional_pop_ready_i;
    assign producer_ready = correction_owned
        ? (correction_grant && local_capacity_ready)
        : (legacy_usable && legacy_ready);
endmodule

(* keep_hierarchy = "yes" *)
module qshell_dynamic_service (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_route_config route_config();
    qshell_frame_config frame_config();
    qshell_correction_ownership correction_ownership();

    logic [N_REGIONS-1:0] service_state_valid;
    logic [N_REGIONS-1:0] delivery_service_state_valid;
    logic [N_REGIONS-1:0] delivery_service_healthy;
    logic [N_REGIONS-1:0] delivery_quiesced;
    logic [N_REGIONS-1:0] delivery_available;
    logic [N_REGIONS-1:0][31:0] service_endpoint_id;
    logic [N_REGIONS-1:0] service_available;
    logic [N_REGIONS-1:0] service_quarantined;
    logic [N_REGIONS-1:0][31:0] service_generation;
    logic [N_REGIONS-1:0] service_generation_changed;
    logic [N_REGIONS-1:0][2:0] service_lifecycle;
    logic [N_REGIONS-1:0] service_scheduler_configured;
    logic [N_REGIONS-1:0] service_scheduler_shared;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_streams;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_records;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_record_beats;
    logic [N_REGIONS-1:0][31:0] service_scheduler_interval_cycles;
    logic quiesced;
    logic service_directory_nonempty;
    logic service_zero_usable;
    logic [31:0] reset_generation;
    logic [63:0] telemetry_cycle;

    logic passthrough_record_active;
    logic passthrough_correction_active;
    logic [31:0] legacy_service_generation;
    logic [N_REGIONS-1:0] service_binding_changed;
    logic legacy_flush;
    logic legacy_enable;
    logic legacy_configuration_pending;
    logic scheduler_passthrough_enable;
    logic scheduler_passthrough_flush;
    logic legacy_ingress_idle;
    logic [N_REGIONS-1:0] scheduler_output_queue_idle;
    logic legacy_return_idle;
    logic legacy_ingress_ready;
    logic legacy_output_ready;
    logic legacy_return_ready;
    logic [511:0] legacy_ingress_data, legacy_return_data;
    logic [63:0] legacy_ingress_keep, legacy_return_keep;
    logic legacy_ingress_last, legacy_return_last;
    logic legacy_ingress_valid, legacy_return_valid;
    logic configuration_safe;
    logic configuration_reserved;
    logic dispatcher_s_ready;
    logic [511:0] dispatcher_m_data;
    logic [63:0] dispatcher_m_keep;
    logic dispatcher_m_last;
    logic dispatcher_m_valid;
    logic dispatcher_m_ready;
    logic dispatcher_continuation_ready;
    logic [31:0] dispatcher_service_slot;
    logic [31:0] dispatcher_service_generation;
    logic [31:0] dispatcher_route_slot;
    logic [3:0][31:0] scheduler_route_occupancy;
    logic [3:0] scheduler_route_idle;
    logic [3:0][31:0] scheduler_route_high_water_occupancy;
    logic [3:0][63:0] scheduler_route_enqueued_records;
    logic [3:0][63:0] scheduler_route_dequeued_records;
    logic [3:0][63:0] scheduler_route_backpressure_cycles;
    logic [N_REGIONS-1:0][63:0] scheduler_service_request_records;
    logic [N_REGIONS-1:0][63:0] scheduler_service_output_beats;
    logic [N_REGIONS-1:0][63:0] scheduler_service_backpressure_cycles;
    logic [N_REGIONS-1:0][63:0] scheduler_service_invalidated_records;
    logic [3:0][31:0] telemetry_route_capability_id;
    logic [3:0][63:0] telemetry_route_overflow_attempts;
    logic telemetry_snapshot_capture;
    logic telemetry_snapshot_ready;
    logic [6:0] telemetry_rejection_read_index;
    logic ingress_rejection_snapshot_busy;
    logic ingress_rejection_snapshot_done;
    logic [63:0] ingress_rejection_snapshot_read_data;
    logic correction_rejection_snapshot_busy;
    logic correction_rejection_snapshot_done;
    logic [63:0] correction_rejection_snapshot_read_data;
    (* max_fanout = 64 *) logic [3:0] telemetry_snapshot_capture_local;
    logic [3:0][63:0] dispatcher_route_latency_samples_live;
    logic [3:0][63:0] dispatcher_route_latency_minimum_live;
    logic [3:0][63:0] dispatcher_route_latency_maximum_live;
    logic [3:0][63:0] dispatcher_route_latency_total_live;
    logic [3:0][63:0] dispatcher_route_latency_samples;
    logic [3:0][63:0] dispatcher_route_latency_minimum;
    logic [3:0][63:0] dispatcher_route_latency_maximum;
    logic [3:0][63:0] dispatcher_route_latency_total;
    logic [3:0][63:0] scheduler_route_latency_samples_live;
    logic [3:0][63:0] scheduler_route_latency_minimum_live;
    logic [3:0][63:0] scheduler_route_latency_maximum_live;
    logic [3:0][63:0] scheduler_route_latency_total_live;
    logic [3:0][63:0] scheduler_route_latency_samples;
    logic [3:0][63:0] scheduler_route_latency_minimum;
    logic [3:0][63:0] scheduler_route_latency_maximum;
    logic [3:0][63:0] scheduler_route_latency_total;
    logic [3:0][63:0] return_route_latency_samples_live;
    logic [3:0][63:0] return_route_latency_minimum_live;
    logic [3:0][63:0] return_route_latency_maximum_live;
    logic [3:0][63:0] return_route_latency_total_live;
    logic [3:0][63:0] return_route_latency_samples;
    logic [3:0][63:0] return_route_latency_minimum;
    logic [3:0][63:0] return_route_latency_maximum;
    logic [3:0][63:0] return_route_latency_total;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_samples_live;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_minimum_live;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_maximum_live;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_total_live;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_samples;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_minimum;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_maximum;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_total;
    logic round_trip_event_valid;
    logic [31:0] round_trip_event_route_slot;
    logic [31:0] round_trip_event_route_version;
    logic [31:0] round_trip_event_service_generation;
    logic [63:0] round_trip_event_latency;
    logic [3:0] route_health_event_valid;
    logic [3:0][31:0] route_health_event_route_version;
    logic [3:0][31:0] route_health_event_service_generation;
    logic [3:0][63:0] route_health_event_observed_cycles;
    logic [3:0][63:0] route_health_event_threshold_cycles;
    logic [3:0][63:0] route_health_event_cycle;
    logic [3:0] scheduler_route_enabled;
    logic [3:0][31:0] scheduler_route_queue_limit;
    logic [N_REGIONS-1:0][511:0] scheduler_m_data;
    logic [N_REGIONS-1:0][63:0] scheduler_m_keep;
    logic [N_REGIONS-1:0] scheduler_m_last;
    logic [N_REGIONS-1:0] scheduler_m_valid;
    logic [N_REGIONS-1:0] scheduler_m_ready;
    logic scheduler_flush;
    logic dispatcher_error_valid;
    logic [15:0] dispatcher_error_code;
    logic [31:0] dispatcher_error_capability;
    logic [63:0] dispatcher_error_observed;
    logic [63:0] dispatcher_error_expected;
    logic [63:0] ingress_accepted;
    logic [63:0] ingress_rejected;
    logic [63:0] route_installs;
    logic [63:0] route_commits;
    logic [63:0] route_removals;
    logic [63:0] threshold_crossings;
    logic [6:0][63:0] route_change_reason_commits;
    logic correction_error_valid;
    logic correction_router_idle;
    logic [15:0] correction_error_code;
    logic [31:0] correction_error_capability;
    logic [63:0] correction_error_observed;
    logic [63:0] correction_error_expected;
    logic [63:0] corrections_accepted;
    logic [63:0] corrections_rejected;
    logic correction_s_ready;
    logic [511:0] correction_m_data;
    logic [63:0] correction_m_keep;
    logic correction_m_last;
    logic correction_m_valid;
    logic correction_m_ready;
    logic [31:0] correction_return_route_slot;
    logic [63:0] correction_input_complete_cycle;
    logic frame_return_presented_valid;
    logic [31:0] frame_return_presented_route_slot;
    logic [63:0] frame_return_presented_input_cycle;
    logic [511:0] frame_m_data;
    logic [63:0] frame_m_keep;
    logic frame_m_last;
    logic frame_m_valid;
    logic frame_error_valid;
    logic [15:0] frame_error_code;
    logic [31:0] frame_error_context;
    logic [63:0] frame_committed_records;
    logic [63:0] frame_rejected_records;
    logic frame_idle;
    logic frame_release_check_ready;
    logic frame_release_permitted;
    logic correction_input_valid;
    logic [511:0] correction_input_data;
    logic [63:0] correction_input_keep;
    logic correction_input_last;
    logic [31:0] correction_input_endpoint;
    logic [31:0] correction_input_generation;
    logic correction_source_active;
    logic [31:0] correction_source_slot;
    logic [31:0] correction_selected_slot;
    logic correction_selected_valid;

    logic [N_REGIONS-1:0][511:0] host_in_s_data;
    logic [N_REGIONS-1:0][63:0] host_in_s_keep;
    logic [N_REGIONS-1:0] host_in_s_last;
    logic [N_REGIONS-1:0] host_in_s_valid;
    logic [N_REGIONS-1:0] host_in_s_ready;
    logic [N_REGIONS-1:0][511:0] host_out_s_data;
    logic [N_REGIONS-1:0][63:0] host_out_s_keep;
    logic [N_REGIONS-1:0] host_out_s_last;
    logic [N_REGIONS-1:0] host_out_s_valid;
    logic [N_REGIONS-1:0] host_out_s_ready;
    logic [N_REGIONS-1:0][511:0] host_out_m_data;
    logic [N_REGIONS-1:0][63:0] host_out_m_keep;
    logic [N_REGIONS-1:0] host_out_m_last;
    logic [N_REGIONS-1:0] host_out_m_valid;
    logic [N_REGIONS-1:0] host_out_m_ready;
    logic [N_REGIONS-1:0][511:0] correction_buffer_data;
    logic [N_REGIONS-1:0][63:0] correction_buffer_keep;
    logic [N_REGIONS-1:0] correction_buffer_last;
    logic [N_REGIONS-1:0][31:0] correction_buffer_generation;
    logic [N_REGIONS-1:0] correction_buffer_valid;
    logic [N_REGIONS-1:0] correction_buffer_ready;
    logic [N_REGIONS-1:0] correction_buffer_idle;
    logic [N_REGIONS-1:0] correction_buffer_grant;
    logic [N_REGIONS-1:0] correction_core_owner;
    logic [N_REGIONS-1:0] correction_buffer_s_ready;
    logic [N_REGIONS-1:0] correction_buffer_push_valid;
    logic [N_REGIONS-1:0] correction_buffer_pop_valid;
    logic [511:0] correction_ingress_input_data;
    logic [63:0] correction_ingress_input_keep;
    logic correction_ingress_input_last;
    logic [31:0] correction_ingress_input_generation;
    logic correction_ingress_input_valid;
    logic correction_ingress_input_ready;
    logic [511:0] correction_ingress_data;
    logic [63:0] correction_ingress_keep;
    logic correction_ingress_last;
    logic [31:0] correction_ingress_generation;
    logic correction_ingress_valid;
    logic correction_ingress_ready;
    logic correction_ingress_idle;
    logic [31:0] correction_input_capture_generation;

    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : stream_array_adapter
        assign host_in_s_data[slot] = s_axis_host_in[slot].tdata;
        assign host_in_s_keep[slot] = s_axis_host_in[slot].tkeep;
        assign host_in_s_last[slot] = s_axis_host_in[slot].tlast;
        assign host_in_s_valid[slot] = s_axis_host_in[slot].tvalid;
        assign s_axis_host_in[slot].tready = host_in_s_ready[slot];
        assign m_axis_host_in[slot].tdata = scheduler_m_data[slot];
        assign m_axis_host_in[slot].tkeep = scheduler_m_keep[slot];
        assign m_axis_host_in[slot].tlast = scheduler_m_last[slot];
        assign m_axis_host_in[slot].tvalid = scheduler_m_valid[slot];
        assign scheduler_m_ready[slot] = m_axis_host_in[slot].tready;

        assign host_out_s_data[slot] = s_axis_host_out[slot].tdata;
        assign host_out_s_keep[slot] = s_axis_host_out[slot].tkeep;
        assign host_out_s_last[slot] = s_axis_host_out[slot].tlast;
        assign host_out_s_valid[slot] = s_axis_host_out[slot].tvalid;
        assign s_axis_host_out[slot].tready = host_out_s_ready[slot];
        assign m_axis_host_out[slot].tdata = host_out_m_data[slot];
        assign m_axis_host_out[slot].tkeep = host_out_m_keep[slot];
        assign m_axis_host_out[slot].tlast = host_out_m_last[slot];
        assign m_axis_host_out[slot].tvalid = host_out_m_valid[slot];
        assign host_out_m_ready[slot] = m_axis_host_out[slot].tready;
    end

    AXI4L control_target_axi_ctrl(aclk, aresetn);
    (* keep_hierarchy = "yes" *)
    axil_reg inst_control_boundary (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_axi(s_axi_ctrl),
        .m_axi(control_target_axi_ctrl)
    );

    qshell_control_target #(
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_control_target (
        .s_axi_ctrl(control_target_axi_ctrl),
        .route_config(route_config),
        .frame_config(frame_config),
        .slot_decoupled(s_slot_decoupled),
        .service_binding_changed(service_binding_changed),
        .service_generation_changed(service_generation_changed),
        .service_state_valid(service_state_valid),
        .delivery_service_state_valid(delivery_service_state_valid),
        .delivery_service_healthy(delivery_service_healthy),
        .delivery_quiesced(delivery_quiesced),
        .service_directory_nonempty(service_directory_nonempty),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(service_generation),
        .service_lifecycle(service_lifecycle),
        .service_scheduler_configured(service_scheduler_configured),
        .service_scheduler_shared(service_scheduler_shared),
        .service_scheduler_max_streams(service_scheduler_max_streams),
        .service_scheduler_max_records(service_scheduler_max_records),
        .service_scheduler_max_record_beats(service_scheduler_max_record_beats),
        .service_scheduler_interval_cycles(service_scheduler_interval_cycles),
        .quiesced(quiesced),
        .reset_generation(reset_generation),
        .epoch_reset_pulse(scheduler_flush),
        .datapath_shell_cycles(telemetry_cycle),
        .telemetry_snapshot_capture(telemetry_snapshot_capture),
        .telemetry_snapshot_ready(telemetry_snapshot_ready),
        .telemetry_rejection_read_index(telemetry_rejection_read_index),
        .telemetry_ingress_rejection_read_data(
            ingress_rejection_snapshot_read_data),
        .telemetry_correction_rejection_read_data(
            correction_rejection_snapshot_read_data),
        .datapath_ingress_accepted(ingress_accepted),
        .datapath_ingress_rejected(ingress_rejected),
        .datapath_corrections_accepted(corrections_accepted),
        .datapath_corrections_rejected(corrections_rejected),
        .datapath_route_installs(route_installs),
        .datapath_route_commits(route_commits),
        .datapath_route_removals(route_removals),
        .datapath_threshold_crossings(threshold_crossings),
        .datapath_route_change_reason_commits(route_change_reason_commits),
        .datapath_route_capability_id(telemetry_route_capability_id),
        .datapath_route_occupancy(scheduler_route_occupancy),
        .datapath_route_high_water_occupancy(scheduler_route_high_water_occupancy),
        .datapath_route_enqueued_records(scheduler_route_enqueued_records),
        .datapath_route_dequeued_records(scheduler_route_dequeued_records),
        .datapath_route_overflow_attempts(telemetry_route_overflow_attempts),
        .datapath_route_backpressure_cycles(scheduler_route_backpressure_cycles),
        .datapath_service_request_records(scheduler_service_request_records),
        .datapath_service_output_beats(scheduler_service_output_beats),
        .datapath_service_backpressure_cycles(scheduler_service_backpressure_cycles),
        .datapath_service_invalidated_records(scheduler_service_invalidated_records),
        .datapath_route_dispatch_latency_samples(dispatcher_route_latency_samples),
        .datapath_route_dispatch_latency_minimum(dispatcher_route_latency_minimum),
        .datapath_route_dispatch_latency_maximum(dispatcher_route_latency_maximum),
        .datapath_route_dispatch_latency_total(dispatcher_route_latency_total),
        .datapath_route_queue_latency_samples(scheduler_route_latency_samples),
        .datapath_route_queue_latency_minimum(scheduler_route_latency_minimum),
        .datapath_route_queue_latency_maximum(scheduler_route_latency_maximum),
        .datapath_route_queue_latency_total(scheduler_route_latency_total),
        .datapath_route_return_latency_samples(return_route_latency_samples),
        .datapath_route_return_latency_minimum(return_route_latency_minimum),
        .datapath_route_return_latency_maximum(return_route_latency_maximum),
        .datapath_route_return_latency_total(return_route_latency_total),
        .datapath_service_round_trip_latency_samples(service_round_trip_latency_samples),
        .datapath_service_round_trip_latency_minimum(service_round_trip_latency_minimum),
        .datapath_service_round_trip_latency_maximum(service_round_trip_latency_maximum),
        .datapath_service_round_trip_latency_total(service_round_trip_latency_total),
        .datapath_route_health_event_valid(route_health_event_valid),
        .datapath_route_health_event_route_version(route_health_event_route_version),
        .datapath_route_health_event_service_generation(
            route_health_event_service_generation),
        .datapath_route_health_event_observed_cycles(
            route_health_event_observed_cycles),
        .datapath_route_health_event_threshold_cycles(
            route_health_event_threshold_cycles),
        .datapath_route_health_event_cycle(route_health_event_cycle),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    always_ff @(posedge aclk) begin
        telemetry_snapshot_capture_local <=
            {4{telemetry_snapshot_capture}};
    end

    assign telemetry_snapshot_ready = ingress_rejection_snapshot_done &&
                                        correction_rejection_snapshot_done;

    qshell_snapshot_bank #(.WIDTH(4 * 4 * 64)) inst_dispatch_latency_snapshot (
        .aclk(aclk),
        .capture(telemetry_snapshot_capture_local[0]),
        .live_value({dispatcher_route_latency_samples_live,
                     dispatcher_route_latency_minimum_live,
                     dispatcher_route_latency_maximum_live,
                     dispatcher_route_latency_total_live}),
        .snapshot_value({dispatcher_route_latency_samples,
                         dispatcher_route_latency_minimum,
                         dispatcher_route_latency_maximum,
                         dispatcher_route_latency_total})
    );

    qshell_snapshot_bank #(.WIDTH(4 * 4 * 64)) inst_queue_latency_snapshot (
        .aclk(aclk),
        .capture(telemetry_snapshot_capture_local[1]),
        .live_value({scheduler_route_latency_samples_live,
                     scheduler_route_latency_minimum_live,
                     scheduler_route_latency_maximum_live,
                     scheduler_route_latency_total_live}),
        .snapshot_value({scheduler_route_latency_samples,
                         scheduler_route_latency_minimum,
                         scheduler_route_latency_maximum,
                         scheduler_route_latency_total})
    );

    qshell_snapshot_bank #(.WIDTH(4 * 4 * 64)) inst_return_latency_snapshot (
        .aclk(aclk),
        .capture(telemetry_snapshot_capture_local[2]),
        .live_value({return_route_latency_samples_live,
                     return_route_latency_minimum_live,
                     return_route_latency_maximum_live,
                     return_route_latency_total_live}),
        .snapshot_value({return_route_latency_samples,
                         return_route_latency_minimum,
                         return_route_latency_maximum,
                         return_route_latency_total})
    );

    qshell_snapshot_bank #(.WIDTH(N_REGIONS * 4 * 64))
        inst_service_latency_snapshot (
        .aclk(aclk),
        .capture(telemetry_snapshot_capture_local[3]),
        .live_value({service_round_trip_latency_samples_live,
                     service_round_trip_latency_minimum_live,
                     service_round_trip_latency_maximum_live,
                     service_round_trip_latency_total_live}),
        .snapshot_value({service_round_trip_latency_samples,
                         service_round_trip_latency_minimum,
                         service_round_trip_latency_maximum,
                         service_round_trip_latency_total})
    );

    // A generation/decouple transition cancels old slot ownership. Global
    // quiesce is only a pause: it must not discard an accepted record prefix.
    qshell_legacy_permission_boundary inst_legacy_permission_boundary (
        .service_directory_nonempty(service_directory_nonempty),
        .service_zero_valid(service_state_valid[0]),
        .service_zero_available(service_available[0]),
        .service_zero_quarantined(service_quarantined[0]),
        .quiesced(quiesced),
        .validation_active(correction_ownership.validation_active),
        .legacy_configuration_pending(legacy_configuration_pending),
        .configuration_reserved(configuration_reserved),
        .configuration_safe(configuration_safe),
        .route_config_valid(route_config.valid),
        .route_config_ready(route_config.ready),
        .route_config_response_valid(route_config.response_valid),
        .route_config_response_ready(route_config.response_ready),
        .aclk(aclk),
        .aresetn(aresetn),
        .scheduler_flush(scheduler_flush),
        .slot_zero_decoupled(s_slot_decoupled[0]),
        .service_zero_binding_changed(service_binding_changed[0]),
        .service_zero_usable(service_zero_usable),
        .legacy_enable(legacy_enable),
        .legacy_flush(legacy_flush),
        .scheduler_passthrough_enable(scheduler_passthrough_enable),
        .scheduler_passthrough_flush(scheduler_passthrough_flush)
    );
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            legacy_service_generation <= '0;
        end else begin
            legacy_service_generation <= service_generation[0];
        end
    end

    qshell_stream_boundary inst_legacy_ingress_boundary (
        .aclk(aclk), .aresetn(aresetn), .flush(legacy_flush),
        .enable(legacy_enable),
        .s_tdata(host_in_s_data[0]), .s_tkeep(host_in_s_keep[0]),
        .s_tlast(host_in_s_last[0]), .s_generation(32'd0),
        .s_tvalid(host_in_s_valid[0]),
        .s_tready(legacy_ingress_ready),
        .m_tdata(legacy_ingress_data), .m_tkeep(legacy_ingress_keep),
        .m_tlast(legacy_ingress_last), .m_generation(),
        .m_tvalid(legacy_ingress_valid),
        .m_tready(legacy_output_ready), .idle(legacy_ingress_idle)
    );
    qshell_stream_boundary inst_legacy_return_boundary (
        .aclk(aclk), .aresetn(aresetn), .flush(legacy_flush),
        .enable(legacy_enable),
        .s_tdata(host_out_s_data[0]), .s_tkeep(host_out_s_keep[0]),
        .s_tlast(host_out_s_last[0]), .s_generation(legacy_service_generation),
        .s_tvalid(host_out_s_valid[0]),
        .s_tready(legacy_return_ready),
        .m_tdata(legacy_return_data), .m_tkeep(legacy_return_keep),
        .m_tlast(legacy_return_last), .m_generation(),
        .m_tvalid(legacy_return_valid),
        .m_tready(host_out_m_ready[0]), .idle(legacy_return_idle)
    );

    assign configuration_safe = correction_ownership.validation_active ||
                                (legacy_ingress_idle &&
                                 (&scheduler_output_queue_idle) &&
                                 legacy_return_idle &&
                                 !passthrough_record_active &&
                                 !s_axis_host_in[0].tvalid &&
                                 !passthrough_correction_active &&
                                 !s_axis_host_out[0].tvalid);

    qshell_route_dispatcher #(
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_route_dispatcher (
        .aclk(aclk),
        .aresetn(aresetn),
        .route_config(route_config),
        .correction_ownership(correction_ownership),
        .service_state_valid(service_state_valid),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(service_generation),
        .service_scheduler_configured(service_scheduler_configured),
        .service_scheduler_shared(service_scheduler_shared),
        .service_scheduler_max_streams(service_scheduler_max_streams),
        .service_scheduler_max_records(service_scheduler_max_records),
        .service_scheduler_max_record_beats(service_scheduler_max_record_beats),
        .route_occupancy(scheduler_route_occupancy),
        .scheduler_route_idle(scheduler_route_idle),
        // With the source-lock invariant, no queued regional/core beat can
        // exist without correction_source_active. Keep retirement local to
        // this resident owner state; equivalence to the full queue-idle
        // predicate is asserted below.
        .retirement_safe(correction_router_idle && frame_idle &&
                         !correction_source_active),
        .release_context_valid(frame_config.valid && frame_config.op == 3'd4),
        .release_context_id(frame_config.context_id),
        .release_context_ready(frame_release_check_ready),
        .release_context_permitted(frame_release_permitted),
        .scheduler_route_enabled(scheduler_route_enabled),
        .scheduler_route_queue_limit(scheduler_route_queue_limit),
        .telemetry_route_capability_id(telemetry_route_capability_id),
        .telemetry_route_overflow_attempts(telemetry_route_overflow_attempts),
        .telemetry_cycle(telemetry_cycle),
        .telemetry_dispatch_latency_samples(dispatcher_route_latency_samples_live),
        .telemetry_dispatch_latency_minimum(dispatcher_route_latency_minimum_live),
        .telemetry_dispatch_latency_maximum(dispatcher_route_latency_maximum_live),
        .telemetry_dispatch_latency_total(dispatcher_route_latency_total_live),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency),
        .route_health_event_valid(route_health_event_valid),
        .route_health_event_route_version(route_health_event_route_version),
        .route_health_event_service_generation(
            route_health_event_service_generation),
        .route_health_event_observed_cycles(route_health_event_observed_cycles),
        .route_health_event_threshold_cycles(route_health_event_threshold_cycles),
        .route_health_event_cycle(route_health_event_cycle),
        .quiesced(quiesced),
        .configuration_safe(configuration_safe),
        .configuration_reserved(configuration_reserved),
        .s_tdata(s_axis_host_in[0].tdata),
        .s_tkeep(s_axis_host_in[0].tkeep),
        .s_tlast(s_axis_host_in[0].tlast),
        .s_tvalid(s_axis_host_in[0].tvalid &&
                  correction_ownership.validation_active),
        .s_tready(dispatcher_s_ready),
        .m_tdata(dispatcher_m_data),
        .m_tkeep(dispatcher_m_keep),
        .m_tlast(dispatcher_m_last),
        .m_tvalid(dispatcher_m_valid),
        .m_tready(dispatcher_m_ready),
        .m_continuation_ready(dispatcher_continuation_ready),
        .m_service_slot(dispatcher_service_slot),
        .m_service_generation(dispatcher_service_generation),
        .m_route_slot(dispatcher_route_slot),
        .error_valid(dispatcher_error_valid),
        .error_ready(1'b1),
        .error_code(dispatcher_error_code),
        .error_capability_id(dispatcher_error_capability),
        .error_observed(dispatcher_error_observed),
        .error_expected(dispatcher_error_expected),
        .ingress_accepted(ingress_accepted),
        .ingress_rejected(ingress_rejected),
        .rejection_snapshot_capture(telemetry_snapshot_capture),
        .rejection_snapshot_busy(ingress_rejection_snapshot_busy),
        .rejection_snapshot_done(ingress_rejection_snapshot_done),
        .rejection_snapshot_read_index(telemetry_rejection_read_index),
        .rejection_snapshot_read_data(ingress_rejection_snapshot_read_data),
        .route_installs(route_installs),
        .route_commits(route_commits),
        .route_removals(route_removals),
        .threshold_crossings(threshold_crossings),
        .route_change_reason_commits(route_change_reason_commits)
    );

    // The control target publishes the epoch-reset event with its generation
    // update. Avoid reconstructing this pulse with a wide counter comparison.

    for (genvar permission_slot = 0; permission_slot < N_REGIONS;
         permission_slot++) begin : delivery_permission
        qshell_delivery_permission inst_permission (
            .service_valid(delivery_service_state_valid[permission_slot]),
            .service_healthy(delivery_service_healthy[permission_slot]),
            .quiesced(delivery_quiesced[permission_slot]),
            .slot_decoupled(s_slot_decoupled[permission_slot]),
            .delivery_available(delivery_available[permission_slot])
        );
`ifndef SYNTHESIS
        always_ff @(posedge aclk) begin
            if (aresetn)
                assert (delivery_available[permission_slot] ===
                    (service_available[permission_slot] && !quiesced));
        end
`endif
    end

    qshell_record_scheduler #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .ROUTE_SLOTS(4),
        .SERVICE_SLOTS(N_REGIONS),
        .QUEUE_DEPTH(8),
        .MAX_RECORD_BEATS(65)
    ) inst_record_scheduler (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .route_enabled(scheduler_route_enabled),
        .route_queue_limit(scheduler_route_queue_limit),
        .service_shared(service_scheduler_configured & service_scheduler_shared),
        .service_available(service_available & {N_REGIONS{!quiesced}}),
        .delivery_available(delivery_available),
        .service_generation(service_generation),
        .service_generation_changed(service_generation_changed),
        .route_occupancy(scheduler_route_occupancy),
        .route_idle(scheduler_route_idle),
        .route_high_water_occupancy(scheduler_route_high_water_occupancy),
        .route_enqueued_records(scheduler_route_enqueued_records),
        .route_dequeued_records(scheduler_route_dequeued_records),
        .route_backpressure_cycles(scheduler_route_backpressure_cycles),
        .service_request_records(scheduler_service_request_records),
        .service_output_beats(scheduler_service_output_beats),
        .service_backpressure_cycles(scheduler_service_backpressure_cycles),
        .service_invalidated_records(scheduler_service_invalidated_records),
        .telemetry_cycle(telemetry_cycle),
        .route_queue_latency_samples(scheduler_route_latency_samples_live),
        .route_queue_latency_minimum(scheduler_route_latency_minimum_live),
        .route_queue_latency_maximum(scheduler_route_latency_maximum_live),
        .route_queue_latency_total(scheduler_route_latency_total_live),
        .s_route_slot(dispatcher_route_slot),
        .s_service_slot(dispatcher_service_slot),
        .s_service_generation(dispatcher_service_generation),
        .s_tdata(dispatcher_m_data),
        .s_tkeep(dispatcher_m_keep),
        .s_tlast(dispatcher_m_last),
        .s_tvalid(dispatcher_m_valid),
        .s_tready(dispatcher_m_ready),
        .continuation_ready(dispatcher_continuation_ready),
        .m_tdata(scheduler_m_data),
        .m_tkeep(scheduler_m_keep),
        .m_tlast(scheduler_m_last),
        .m_tvalid(scheduler_m_valid),
        .m_tready(scheduler_m_ready),
        .passthrough_enable(scheduler_passthrough_enable),
        .passthrough_flush(scheduler_passthrough_flush),
        .passthrough_generation(legacy_service_generation),
        .passthrough_tdata(legacy_ingress_data),
        .passthrough_tkeep(legacy_ingress_keep),
        .passthrough_tlast(legacy_ingress_last),
        .passthrough_tvalid(legacy_ingress_valid),
        .passthrough_tready(legacy_output_ready),
        .output_queue_idle(scheduler_output_queue_idle)
    );

    always_comb begin : ingress_source_control
        for (int slot = 0; slot < N_REGIONS; slot++)
            host_in_s_ready[slot] = 1'b0;

        if (correction_ownership.validation_active) begin
            host_in_s_ready[0] = dispatcher_s_ready;
        end else if (service_zero_usable) begin
            host_in_s_ready[0] = legacy_ingress_ready;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || legacy_flush) begin
            passthrough_record_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_record_active <= 1'b0;
        end else if (s_axis_host_in[0].tvalid && s_axis_host_in[0].tready) begin
            passthrough_record_active <= !s_axis_host_in[0].tlast;
        end
    end

    // CFG_RESET advances reset_generation and produces the one-cycle
    // scheduler_flush used to cancel validator state. Do not level-gate this
    // flush with !validation_active: that would hold correction rejection and
    // latency snapshot banks clear throughout LEGACY mode.
    qshell_correction_router #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .ROUTE_SLOTS(4),
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_correction_validator (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .configuration_accept(route_config.valid && route_config.ready),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(correction_input_endpoint),
        .service_generation(correction_input_generation),
        .s_service_generation(correction_input_capture_generation),
        .telemetry_cycle(telemetry_cycle),
        .s_tdata(correction_input_data),
        .s_tkeep(correction_input_keep),
        .s_tlast(correction_input_last),
        .s_tvalid(correction_input_valid),
        .s_tready(correction_s_ready),
        .m_tdata(correction_m_data),
        .m_tkeep(correction_m_keep),
        .m_tlast(correction_m_last),
        .m_tvalid(correction_m_valid),
        .m_tready(correction_m_ready),
        .m_return_route_slot(correction_return_route_slot),
        .m_input_complete_cycle(correction_input_complete_cycle),
        .return_presented_valid(frame_return_presented_valid),
        .return_presented_route_slot(frame_return_presented_route_slot),
        .return_presented_input_cycle(frame_return_presented_input_cycle),
        .error_valid(correction_error_valid),
        .error_ready(1'b1),
        .error_code(correction_error_code),
        .error_capability_id(correction_error_capability),
        .error_observed(correction_error_observed),
        .error_expected(correction_error_expected),
        .idle(correction_router_idle),
        .corrections_accepted(corrections_accepted),
        .corrections_rejected(corrections_rejected),
        .rejection_snapshot_capture(telemetry_snapshot_capture),
        .rejection_snapshot_busy(correction_rejection_snapshot_busy),
        .rejection_snapshot_done(correction_rejection_snapshot_done),
        .rejection_snapshot_read_index(telemetry_rejection_read_index),
        .rejection_snapshot_read_data(correction_rejection_snapshot_read_data),
        .route_return_latency_samples(return_route_latency_samples_live),
        .route_return_latency_minimum(return_route_latency_minimum_live),
        .route_return_latency_maximum(return_route_latency_maximum_live),
        .route_return_latency_total(return_route_latency_total_live),
        .service_round_trip_latency_samples(service_round_trip_latency_samples_live),
        .service_round_trip_latency_minimum(service_round_trip_latency_minimum_live),
        .service_round_trip_latency_maximum(service_round_trip_latency_maximum_live),
        .service_round_trip_latency_total(service_round_trip_latency_total_live),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency)
    );

    qshell_pauli_frame_commit inst_pauli_frame_commit (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .frame_config(frame_config),
        .release_check_ready(frame_release_check_ready),
        .release_permitted(frame_release_permitted && frame_idle),
        .s_tdata(correction_m_data),
        .s_tkeep(correction_m_keep),
        .s_tlast(correction_m_last),
        .s_tvalid(correction_m_valid),
        .s_tready(correction_m_ready),
        .m_tdata(frame_m_data),
        .m_tkeep(frame_m_keep),
        .m_tlast(frame_m_last),
        .m_tvalid(frame_m_valid),
        .m_tready(m_axis_host_out[0].tready),
        .s_return_route_slot(correction_return_route_slot),
        .s_input_complete_cycle(correction_input_complete_cycle),
        .return_presented_valid(frame_return_presented_valid),
        .return_presented_route_slot(frame_return_presented_route_slot),
        .return_presented_input_cycle(frame_return_presented_input_cycle),
        .error_valid(frame_error_valid),
        .error_ready(1'b1),
        .error_code(frame_error_code),
        .error_context_id(frame_error_context),
        .committed_records(frame_committed_records),
        .rejected_records(frame_rejected_records),
        .idle(frame_idle)
    );

    // Regional output-valid is raw occupancy in CORRECTION mode. The caller
    // masks core input valid and regional pop-ready with the registered owner,
    // mode and epoch so global cancellation never forms a ready/valid roundtrip.
    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : correction_return_buffers
        qshell_stream_boundary #(
            .LOCAL_CAPACITY_READY(1'b1),
            .LOCAL_OCCUPANCY_VALID(1'b1)
        ) inst_buffer (
            .aclk(aclk), .aresetn(aresetn),
            .flush(scheduler_flush || !correction_ownership.validation_active),
            .enable(correction_ownership.validation_active),
            .s_tdata(host_out_s_data[slot]),
            .s_tkeep(host_out_s_keep[slot]),
            .s_tlast(host_out_s_last[slot]),
            .s_generation(service_generation[slot]),
            .s_tvalid(correction_buffer_push_valid[slot]),
            .s_tready(correction_buffer_s_ready[slot]),
            .m_tdata(correction_buffer_data[slot]),
            .m_tkeep(correction_buffer_keep[slot]),
            .m_tlast(correction_buffer_last[slot]),
            .m_generation(correction_buffer_generation[slot]),
            .m_tvalid(correction_buffer_valid[slot]),
            .m_tready(correction_buffer_ready[slot]),
            .idle(correction_buffer_idle[slot])
        );
    end

    // Second capture stage between the selected regional return FIFO and the
    // validator. Validator ready controls only this core FIFO's pop interface.
    qshell_stream_boundary #(
        .LOCAL_CAPACITY_READY(1'b1)
    ) inst_correction_ingress_boundary (
        .aclk(aclk), .aresetn(aresetn),
        .flush(scheduler_flush || !correction_ownership.validation_active),
        .enable(correction_ownership.validation_active),
        .s_tdata(correction_ingress_input_data),
        .s_tkeep(correction_ingress_input_keep),
        .s_tlast(correction_ingress_input_last),
        .s_generation(correction_ingress_input_generation),
        .s_tvalid(correction_ingress_input_valid),
        .s_tready(correction_ingress_input_ready),
        .m_tdata(correction_ingress_data),
        .m_tkeep(correction_ingress_keep),
        .m_tlast(correction_ingress_last),
        .m_generation(correction_ingress_generation),
        .m_tvalid(correction_ingress_valid),
        .m_tready(correction_ingress_ready),
        .idle(correction_ingress_idle)
    );

    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : return_ready_selection
        qshell_slot_return_ready_boundary #(.REGION(slot))
            inst_return_ready_boundary (
            .aresetn(aresetn),
            .flush(scheduler_flush),
            .correction_owned(correction_ownership.validation_active),
            .correction_source_active(correction_source_active),
            .correction_source_slot(correction_source_slot),
            .raw_producer_valid(host_out_s_valid[slot]),
            .local_capacity_ready(correction_buffer_s_ready[slot]),
            .core_capacity_ready(correction_ingress_input_ready),
            .legacy_usable((slot == 0) && service_zero_usable),
            .legacy_ready((slot == 0) ? legacy_return_ready : 1'b0),
            .correction_grant(correction_buffer_grant[slot]),
            .qualified_capture_valid(correction_buffer_push_valid[slot]),
            .regional_pop_ready(correction_buffer_ready[slot]),
            .producer_ready(host_out_s_ready[slot])
        );

    end

    always_comb begin : correction_slot_arbitration
        correction_selected_slot = correction_source_slot;
        correction_selected_valid = correction_source_active;
        if (!correction_source_active) begin
            correction_selected_slot = '0;
            correction_selected_valid = 1'b0;
            for (int slot = 0; slot < N_REGIONS; slot++) begin
                if (!correction_selected_valid && host_out_s_valid[slot]) begin
                    correction_selected_slot = slot;
                    correction_selected_valid = 1'b1;
                end
            end
        end

        correction_ingress_input_data = '0;
        correction_ingress_input_keep = '0;
        correction_ingress_input_last = 1'b0;
        correction_ingress_input_generation = '0;
        correction_ingress_input_valid = 1'b0;
        correction_input_data = correction_ingress_data;
        correction_input_keep = correction_ingress_keep;
        correction_input_last = correction_ingress_last;
        correction_input_valid = correction_ingress_valid;
        correction_input_endpoint = '0;
        correction_input_generation = '0;
        correction_input_capture_generation = correction_ingress_generation;
        correction_ingress_ready = correction_s_ready;
        for (int slot = 0; slot < N_REGIONS; slot++) begin
            correction_core_owner[slot] =
                aresetn && !scheduler_flush &&
                correction_ownership.validation_active &&
                correction_source_active && correction_source_slot == slot;
            correction_buffer_pop_valid[slot] = 1'b0;
            host_out_m_data[slot] = '0;
            host_out_m_keep[slot] = '0;
            host_out_m_last[slot] = 1'b0;
            host_out_m_valid[slot] = 1'b0;
            // Occupancy-valid may remain high through global mode/flush. The
            // registered owner and global gates qualify both the core push
            // and regional pop; core ready is occupancy-only, never validator-ready.
            if (correction_core_owner[slot]) begin
                correction_ingress_input_data = correction_buffer_data[slot];
                correction_ingress_input_keep = correction_buffer_keep[slot];
                correction_ingress_input_last = correction_buffer_last[slot];
                correction_ingress_input_generation =
                    correction_buffer_generation[slot];
                correction_ingress_input_valid =
                    correction_buffer_valid[slot] && correction_core_owner[slot];
                correction_input_endpoint = service_endpoint_id[slot];
                correction_input_generation = service_generation[slot];
            end
            if (correction_buffer_grant[slot]) begin
                correction_buffer_pop_valid[slot] =
                    correction_buffer_valid[slot] && correction_buffer_ready[slot];
            end
        end

        if (correction_ownership.validation_active) begin
            host_out_m_data[0] = frame_m_data;
            host_out_m_keep[0] = frame_m_keep;
            host_out_m_last[0] = frame_m_last;
            host_out_m_valid[0] = frame_m_valid;
        end else begin
            // Pausing a legacy stream must not replace an offered, stalled
            // tuple with zeros. Ownership/enable gates the handshakes only.
            host_out_m_data[0] = legacy_return_data;
            host_out_m_keep[0] = legacy_return_keep;
            host_out_m_last[0] = legacy_return_last;
            if (service_zero_usable) begin
                host_out_m_valid[0] = legacy_return_valid;
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin : correction_return_capture_assertions
        if (aresetn && !scheduler_flush &&
            correction_ownership.validation_active) begin
            for (int slot = 0; slot < N_REGIONS; slot++) begin
                if (!correction_buffer_idle[slot])
                    assert (correction_buffer_grant[slot] &&
                            correction_source_active &&
                            correction_source_slot == slot)
                        else $fatal(1, "queued return lost its registered slot grant");
                assert (correction_buffer_pop_valid[slot] ==
                        (correction_ingress_input_valid &&
                         correction_ingress_input_ready &&
                         correction_core_owner[slot]))
                    else $fatal(1, "regional pop diverged from shared-core push");
                assert ((host_out_s_valid[slot] && host_out_s_ready[slot]) ==
                        (correction_buffer_push_valid[slot] &&
                         correction_buffer_s_ready[slot]))
                    else $fatal(1, "RP return handshake diverged from FIFO push");
                if (correction_buffer_push_valid[slot])
                    assert (correction_buffer_grant[slot] &&
                            correction_source_active &&
                            correction_source_slot == slot)
                        else $fatal(1, "ungranted correction return captured");
            end
            if (!correction_ingress_idle)
                assert (correction_source_active)
                    else $fatal(1, "shared core return data lost selected owner");
            assert ((correction_router_idle && frame_idle &&
                     !correction_source_active) ==
                    (correction_router_idle && frame_idle &&
                     (&correction_buffer_idle) && correction_ingress_idle &&
                     !correction_source_active))
                else $fatal(1, "local retirement state differs from complete FIFO-idle fence");
        end
    end
`endif

    always_ff @(posedge aclk) begin
        if (!aresetn || scheduler_flush ||
            !correction_ownership.validation_active) begin
            correction_source_active <= 1'b0;
            correction_source_slot <= '0;
        end else if (!correction_source_active && correction_selected_valid) begin
            correction_source_active <= 1'b1;
            correction_source_slot <= correction_selected_slot;
        end else if (correction_source_active &&
                     correction_ownership.validator_idle &&
                     !host_out_s_valid[correction_source_slot] &&
                     correction_buffer_idle[correction_source_slot] &&
                     correction_ingress_idle) begin
            correction_source_active <= 1'b0;
            correction_source_slot <= '0;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || legacy_flush) begin
            passthrough_correction_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_correction_active <= 1'b0;
        end else if (s_axis_host_out[0].tvalid &&
                     s_axis_host_out[0].tready) begin
            passthrough_correction_active <= !s_axis_host_out[0].tlast;
        end
    end

    initial begin
        if (N_REGIONS < 1)
            $fatal(1, "QShell requires at least one application region");
        if (AXI_DATA_BITS != 512)
            $fatal(1, "QShell requires a 512-bit stream");
    end
endmodule
