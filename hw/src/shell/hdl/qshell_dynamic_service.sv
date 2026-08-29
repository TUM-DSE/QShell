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

module qshell_dynamic_service #(
    parameter logic [31:0] PEER_ENDPOINT_ID = 32'h8000_0001
) (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
`ifdef EN_PEER
    AXI4SR.s    s_axis_peer_recv [N_PEER_AXI],
    AXI4SR.m    m_axis_peer_send [N_PEER_AXI],
    input logic [N_PEER_LINKS-1:0] peer_link_up,
    input logic [(4*N_PEER_LINKS)-1:0] peer_lane_up,
`endif
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_route_config route_config();
    qshell_frame_config frame_config();
    qshell_correction_ownership correction_ownership();

    logic [N_REGIONS-1:0] service_state_valid;
    logic [N_REGIONS-1:0][31:0] service_endpoint_id;
    logic [N_REGIONS-1:0] service_available;
    logic [N_REGIONS-1:0] service_quarantined;
    logic [N_REGIONS-1:0][31:0] service_generation;
    logic [N_REGIONS-1:0][2:0] service_lifecycle;
    logic [N_REGIONS-1:0] service_scheduler_configured;
    logic [N_REGIONS-1:0] service_scheduler_shared;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_streams;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_records;
    logic [N_REGIONS-1:0][31:0] service_scheduler_max_record_beats;
    logic [N_REGIONS-1:0][31:0] service_scheduler_interval_cycles;
    logic quiesced;
    logic [31:0] reset_generation;
    logic [63:0] telemetry_cycle;

    logic passthrough_record_active;
    logic passthrough_correction_active;
    logic configuration_safe;
    logic dispatcher_s_ready;
    logic [511:0] ingress_data;
    logic [63:0] ingress_keep;
    logic ingress_last;
    logic ingress_valid;
    logic ingress_abort;
    logic [63:0] ingress_accept_cycle;
    logic [511:0] arbiter_data;
    logic [63:0] arbiter_keep;
    logic arbiter_last;
    logic arbiter_valid;
    logic arbiter_ready;
    logic arbiter_abort;
    logic host_ingress_ready;
    logic [511:0] dispatcher_m_data;
    logic [63:0] dispatcher_m_keep;
    logic dispatcher_m_last;
    logic dispatcher_m_valid;
    logic dispatcher_m_ready;
    logic [31:0] dispatcher_service_slot;
    logic [31:0] dispatcher_service_generation;
    logic [31:0] dispatcher_route_slot;
    logic [3:0][31:0] scheduler_route_occupancy;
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
    logic [31:0] scheduler_reset_generation;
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
    logic [511:0] correction_frame_data;
    logic [63:0] correction_frame_keep;
    logic correction_frame_last;
    logic correction_frame_valid;
    logic correction_frame_ready;
    logic [95:0] correction_frame_metadata;
    logic frame_return_presented_valid;
    logic [31:0] frame_return_presented_route_slot;
    logic [63:0] frame_return_presented_input_cycle;
    logic [511:0] frame_m_data;
    logic [63:0] frame_m_keep;
    logic frame_m_last;
    logic frame_m_valid;
    logic frame_m_ready;
    logic [511:0] frame_host_data;
    logic [63:0] frame_host_keep;
    logic frame_host_last;
    logic frame_host_valid;
    logic frame_host_ready;
`ifdef EN_PEER
    logic [511:0] peer_ingress_data;
    logic [63:0] peer_ingress_keep;
    logic peer_ingress_last;
    logic peer_ingress_valid;
    logic peer_ingress_ready;
    logic peer_record_abort;
    logic [511:0] peer_egress_data;
    logic [63:0] peer_egress_keep;
    logic peer_egress_last;
    logic peer_egress_valid;
    logic peer_ingress_link_up;
    logic peer_egress_link_up;
`endif
    logic frame_error_valid;
    logic [15:0] frame_error_code;
    logic [31:0] frame_error_context;
    logic [63:0] frame_committed_records;
    logic [63:0] frame_rejected_records;
    logic frame_idle;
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
    logic [N_REGIONS-1:0][511:0] host_in_m_data;
    logic [N_REGIONS-1:0][63:0] host_in_m_keep;
    logic [N_REGIONS-1:0] host_in_m_last;
    logic [N_REGIONS-1:0] host_in_m_valid;
    logic [N_REGIONS-1:0] host_in_m_ready;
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

    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : stream_array_adapter
        assign host_in_s_data[slot] = s_axis_host_in[slot].tdata;
        assign host_in_s_keep[slot] = s_axis_host_in[slot].tkeep;
        assign host_in_s_last[slot] = s_axis_host_in[slot].tlast;
        assign host_in_s_valid[slot] = s_axis_host_in[slot].tvalid;
        assign s_axis_host_in[slot].tready = host_in_s_ready[slot];
        assign m_axis_host_in[slot].tdata = host_in_m_data[slot];
        assign m_axis_host_in[slot].tkeep = host_in_m_keep[slot];
        assign m_axis_host_in[slot].tlast = host_in_m_last[slot];
        assign m_axis_host_in[slot].tvalid = host_in_m_valid[slot];
        assign host_in_m_ready[slot] = m_axis_host_in[slot].tready;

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

    qshell_control_target #(
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_control_target (
        .s_axi_ctrl(s_axi_ctrl),
        .route_config(route_config),
        .frame_config(frame_config),
        .slot_decoupled(s_slot_decoupled),
        .service_state_valid(service_state_valid),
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

`ifdef EN_PEER
    // Endpoint health is sampled independently at each transport consumer.
    // The extra cycle is part of link-loss recovery and prevents the Aurora
    // status cone from spanning ingress, Pauli, correction, and egress logic.
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            peer_ingress_link_up <= 1'b0;
            peer_egress_link_up <= 1'b0;
        end else begin
            peer_ingress_link_up <= peer_link_up[0];
            peer_egress_link_up <= peer_link_up[0];
        end
    end

    qshell_peer_ingress #(
        .ENDPOINT_ID(PEER_ENDPOINT_ID)
    ) inst_peer_ingress (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .link_up(peer_ingress_link_up),
        .s_tdata(s_axis_peer_recv[0].tdata),
        .s_tkeep(s_axis_peer_recv[0].tkeep),
        .s_tlast(s_axis_peer_recv[0].tlast),
        .s_tvalid(s_axis_peer_recv[0].tvalid),
        .s_tready(s_axis_peer_recv[0].tready),
        .m_tdata(peer_ingress_data),
        .m_tkeep(peer_ingress_keep),
        .m_tlast(peer_ingress_last),
        .m_tvalid(peer_ingress_valid),
        .m_tready(peer_ingress_ready &&
                  correction_ownership.validation_active),
        .record_abort(peer_record_abort)
    );

    qshell_record_arbiter inst_ingress_arbiter (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .s_host_tdata(s_axis_host_in[0].tdata),
        .s_host_tkeep(s_axis_host_in[0].tkeep),
        .s_host_tlast(s_axis_host_in[0].tlast),
        .s_host_tvalid(s_axis_host_in[0].tvalid &&
                       correction_ownership.validation_active),
        .s_host_tready(host_ingress_ready),
        .s_peer_tdata(peer_ingress_data),
        .s_peer_tkeep(peer_ingress_keep),
        .s_peer_tlast(peer_ingress_last),
        .s_peer_tvalid(peer_ingress_valid &&
                       correction_ownership.validation_active),
        .s_peer_tready(peer_ingress_ready),
        .s_peer_abort(peer_record_abort),
        .m_abort(arbiter_abort),
        .m_tdata(arbiter_data),
        .m_tkeep(arbiter_keep),
        .m_tlast(arbiter_last),
        .m_tvalid(arbiter_valid),
        .m_tready(arbiter_ready)
    );

`else
    assign arbiter_data = s_axis_host_in[0].tdata;
    assign arbiter_keep = s_axis_host_in[0].tkeep;
    assign arbiter_last = s_axis_host_in[0].tlast;
    assign arbiter_valid = s_axis_host_in[0].tvalid &&
                           correction_ownership.validation_active;
    assign arbiter_abort = 1'b0;
    assign host_ingress_ready = arbiter_ready;
`endif

    qshell_axis_elastic_buffer inst_ingress_register (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .s_abort(arbiter_abort),
        .s_accept_cycle(telemetry_cycle),
        .s_tdata(arbiter_data),
        .s_tkeep(arbiter_keep),
        .s_tlast(arbiter_last),
        .s_tvalid(arbiter_valid),
        .s_tready(arbiter_ready),
        .m_abort(ingress_abort),
        .m_accept_cycle(ingress_accept_cycle),
        .m_tdata(ingress_data),
        .m_tkeep(ingress_keep),
        .m_tlast(ingress_last),
        .m_tvalid(ingress_valid),
        .m_tready(dispatcher_s_ready)
    );

    // Unadmitted peer traffic is held at the endpoint boundary and cannot make
    // the internal configuration state unsafe. This also prevents an external
    // sender from blocking the first route installation.
    assign configuration_safe = correction_ownership.validation_active ||
                                (!passthrough_record_active &&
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
        .s_tdata(ingress_data),
        .s_tkeep(ingress_keep),
        .s_tlast(ingress_last),
        .s_tvalid(ingress_valid),
        .s_tready(dispatcher_s_ready),
        .s_abort(ingress_abort),
        .s_accept_cycle(ingress_accept_cycle),
        .m_tdata(dispatcher_m_data),
        .m_tkeep(dispatcher_m_keep),
        .m_tlast(dispatcher_m_last),
        .m_tvalid(dispatcher_m_valid),
        .m_tready(dispatcher_m_ready),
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

    // Convert the management generation change into a registered one-cycle
    // pulse. The previous combinational comparison fed arbitration, parsing,
    // and ownership write enables in one 250 MHz path.
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            scheduler_reset_generation <= '0;
            scheduler_flush <= 1'b0;
        end else begin
            scheduler_flush <= reset_generation != scheduler_reset_generation;
            scheduler_reset_generation <= reset_generation;
        end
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
        .service_generation(service_generation),
        .route_occupancy(scheduler_route_occupancy),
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
        .m_tdata(scheduler_m_data),
        .m_tkeep(scheduler_m_keep),
        .m_tlast(scheduler_m_last),
        .m_tvalid(scheduler_m_valid),
        .m_tready(scheduler_m_ready)
    );

    always_comb begin : ingress_slot_steering
        for (int slot = 0; slot < N_REGIONS; slot++) begin
            host_in_s_ready[slot] = 1'b0;
            scheduler_m_ready[slot] = 1'b0;
            host_in_m_data[slot] = '0;
            host_in_m_keep[slot] = '0;
            host_in_m_last[slot] = 1'b0;
            host_in_m_valid[slot] = 1'b0;
        end

        if (correction_ownership.validation_active) begin
            host_in_s_ready[0] = host_ingress_ready;
            for (int slot = 0; slot < N_REGIONS; slot++) begin
                host_in_m_data[slot] = scheduler_m_data[slot];
                host_in_m_keep[slot] = scheduler_m_keep[slot];
                host_in_m_last[slot] = scheduler_m_last[slot];
                host_in_m_valid[slot] = scheduler_m_valid[slot];
                scheduler_m_ready[slot] = host_in_m_ready[slot];
            end
        end else begin
            host_in_s_ready[0] = host_in_m_ready[0];
            host_in_m_data[0] = host_in_s_data[0];
            host_in_m_keep[0] = host_in_s_keep[0];
            host_in_m_last[0] = host_in_s_last[0];
            host_in_m_valid[0] = host_in_s_valid[0];
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            passthrough_record_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_record_active <= 1'b0;
        end else if (s_axis_host_in[0].tvalid && s_axis_host_in[0].tready) begin
            passthrough_record_active <= !s_axis_host_in[0].tlast;
        end
    end

    qshell_correction_router #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .ROUTE_SLOTS(4),
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_correction_validator (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(correction_input_endpoint),
        .service_generation(correction_input_generation),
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

    // Correction output terminates in a local two-entry FF queue. Its ready
    // signal depends only on local occupancy, so Pauli destination policy and
    // peer health cannot reach correction-record BRAM read controls.
    qshell_axis_local_queue #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .USER_W(96)
    ) inst_correction_output_queue (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .s_tdata(correction_m_data),
        .s_tkeep(correction_m_keep),
        .s_tlast(correction_m_last),
        .s_tuser({correction_return_route_slot,
                  correction_input_complete_cycle}),
        .s_tvalid(correction_m_valid),
        .s_tready(correction_m_ready),
        .m_tdata(correction_frame_data),
        .m_tkeep(correction_frame_keep),
        .m_tlast(correction_frame_last),
        .m_tuser(correction_frame_metadata),
        .m_tvalid(correction_frame_valid),
        .m_tready(correction_frame_ready)
    );

    qshell_pauli_frame_commit inst_pauli_frame_commit (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .frame_config(frame_config),
        .release_permitted(!route_config.table_nonempty && frame_idle),
        .s_tdata(correction_frame_data),
        .s_tkeep(correction_frame_keep),
        .s_tlast(correction_frame_last),
        .s_tvalid(correction_frame_valid),
        .s_tready(correction_frame_ready),
        .m_tdata(frame_m_data),
        .m_tkeep(frame_m_keep),
        .m_tlast(frame_m_last),
        .m_tvalid(frame_m_valid),
        .m_tready(frame_m_ready),
        .s_return_route_slot(correction_frame_metadata[95:64]),
        .s_input_complete_cycle(correction_frame_metadata[63:0]),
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

    assign frame_host_ready = host_out_m_ready[0];
`ifdef EN_PEER
    qshell_peer_egress #(
        .ENDPOINT_ID(PEER_ENDPOINT_ID)
    ) inst_peer_egress (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(scheduler_flush),
        .link_up(peer_egress_link_up),
        .s_tdata(frame_m_data),
        .s_tkeep(frame_m_keep),
        .s_tlast(frame_m_last),
        .s_tvalid(frame_m_valid),
        .s_tready(frame_m_ready),
        .m_host_tdata(frame_host_data),
        .m_host_tkeep(frame_host_keep),
        .m_host_tlast(frame_host_last),
        .m_host_tvalid(frame_host_valid),
        .m_host_tready(frame_host_ready),
        .m_peer_tdata(peer_egress_data),
        .m_peer_tkeep(peer_egress_keep),
        .m_peer_tlast(peer_egress_last),
        .m_peer_tvalid(peer_egress_valid),
        .m_peer_tready(m_axis_peer_send[0].tready),
        .record_abort()
    );

    assign m_axis_peer_send[0].tdata = peer_egress_data;
    assign m_axis_peer_send[0].tkeep = peer_egress_keep;
    assign m_axis_peer_send[0].tlast = peer_egress_last;
    assign m_axis_peer_send[0].tvalid = peer_egress_valid;
    assign m_axis_peer_send[0].tid = '0;
`else
    assign frame_m_ready = frame_host_ready;
    assign frame_host_data = frame_m_data;
    assign frame_host_keep = frame_m_keep;
    assign frame_host_last = frame_m_last;
    assign frame_host_valid = frame_m_valid;
`endif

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

        correction_input_data = '0;
        correction_input_keep = '0;
        correction_input_last = 1'b0;
        correction_input_valid = 1'b0;
        correction_input_endpoint = '0;
        correction_input_generation = '0;
        for (int slot = 0; slot < N_REGIONS; slot++) begin
            host_out_s_ready[slot] = 1'b0;
            host_out_m_data[slot] = '0;
            host_out_m_keep[slot] = '0;
            host_out_m_last[slot] = 1'b0;
            host_out_m_valid[slot] = 1'b0;
            if (correction_ownership.validation_active &&
                correction_selected_valid && correction_selected_slot == slot) begin
                correction_input_data = host_out_s_data[slot];
                correction_input_keep = host_out_s_keep[slot];
                correction_input_last = host_out_s_last[slot];
                correction_input_valid = host_out_s_valid[slot];
                correction_input_endpoint = service_endpoint_id[slot];
                correction_input_generation = service_generation[slot];
                host_out_s_ready[slot] = correction_s_ready;
            end
        end

        if (correction_ownership.validation_active) begin
            host_out_m_data[0] = frame_host_data;
            host_out_m_keep[0] = frame_host_keep;
            host_out_m_last[0] = frame_host_last;
            host_out_m_valid[0] = frame_host_valid;
        end else begin
            host_out_s_ready[0] = host_out_m_ready[0];
            host_out_m_data[0] = host_out_s_data[0];
            host_out_m_keep[0] = host_out_s_keep[0];
            host_out_m_last[0] = host_out_s_last[0];
            host_out_m_valid[0] = host_out_s_valid[0];
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || !correction_ownership.validation_active) begin
            correction_source_active <= 1'b0;
            correction_source_slot <= '0;
        end else if (!correction_source_active && correction_input_valid &&
                     correction_s_ready) begin
            correction_source_active <= 1'b1;
            correction_source_slot <= correction_selected_slot;
        end else if (correction_source_active &&
                     correction_ownership.validator_idle &&
                     !correction_input_valid) begin
            correction_source_active <= 1'b0;
            correction_source_slot <= '0;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            passthrough_correction_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_correction_active <= 1'b0;
        end else if (s_axis_host_out[0].tvalid &&
                     s_axis_host_out[0].tready) begin
            passthrough_correction_active <= !s_axis_host_out[0].tlast;
        end
    end

`ifdef EN_PEER
    wire _unused_peer_lane_status = &{1'b0, peer_lane_up};
`endif

    initial begin
        if (N_REGIONS < 1)
            $fatal(1, "QShell requires at least one application region");
        if (AXI_DATA_BITS != 512)
            $fatal(1, "QShell requires a 512-bit stream");
`ifdef EN_PEER
        if (N_PEER_AXI != 1 || N_PEER_LINKS != 1)
            $fatal(1, "QShell currently supports exactly one peer endpoint");
`endif
    end
endmodule
