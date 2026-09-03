`timescale 1ns / 1ps

import lynxTypes::*;

module qshell_dynamic_service #(
    parameter int ROUTE_SLOTS = 4,
    parameter int QUEUE_DEPTH = 8,
    parameter int MAX_RECORD_BEATS = 65,
    parameter int SERVICE_INIT_CYCLES = 2
) (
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
    logic [511:0] dispatcher_m_data;
    logic [63:0] dispatcher_m_keep;
    logic dispatcher_m_last;
    logic dispatcher_m_valid;
    logic dispatcher_m_ready;
    logic [31:0] dispatcher_service_slot;
    logic [31:0] dispatcher_service_generation;
    logic [31:0] dispatcher_route_slot;
    logic [ROUTE_SLOTS-1:0][31:0] scheduler_route_occupancy;
    logic [ROUTE_SLOTS-1:0][31:0] scheduler_route_high_water_occupancy;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_enqueued_records;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_dequeued_records;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_backpressure_cycles;
    logic [N_REGIONS-1:0][63:0] scheduler_service_request_records;
    logic [N_REGIONS-1:0][63:0] scheduler_service_output_beats;
    logic [N_REGIONS-1:0][63:0] scheduler_service_backpressure_cycles;
    logic [N_REGIONS-1:0][63:0] scheduler_service_invalidated_records;
    logic [ROUTE_SLOTS-1:0][31:0] telemetry_route_capability_id;
    logic [ROUTE_SLOTS-1:0][63:0] telemetry_route_overflow_attempts;
    logic [ROUTE_SLOTS-1:0][63:0] dispatcher_route_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] dispatcher_route_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] dispatcher_route_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] dispatcher_route_latency_total;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] scheduler_route_latency_total;
    logic [ROUTE_SLOTS-1:0][63:0] return_route_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] return_route_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] return_route_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] return_route_latency_total;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_samples;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_minimum;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_maximum;
    logic [N_REGIONS-1:0][63:0] service_round_trip_latency_total;
    logic round_trip_event_valid;
    logic [31:0] round_trip_event_route_slot;
    logic [31:0] round_trip_event_route_version;
    logic [31:0] round_trip_event_service_generation;
    logic [63:0] round_trip_event_latency;
    logic [ROUTE_SLOTS-1:0] route_health_event_valid;
    logic [ROUTE_SLOTS-1:0][31:0] route_health_event_route_version;
    logic [ROUTE_SLOTS-1:0][31:0] route_health_event_service_generation;
    logic [ROUTE_SLOTS-1:0][63:0] route_health_event_observed_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] route_health_event_threshold_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] route_health_event_cycle;
    logic [ROUTE_SLOTS-1:0] scheduler_route_enabled;
    logic [ROUTE_SLOTS-1:0][31:0] scheduler_route_queue_limit;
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
    logic [65:0][63:0] ingress_rejection_reasons;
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
    logic [65:0][63:0] correction_rejection_reasons;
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
        .SERVICE_SLOTS(N_REGIONS),
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_INIT_CYCLES(SERVICE_INIT_CYCLES)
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
        .datapath_ingress_accepted(ingress_accepted),
        .datapath_ingress_rejected(ingress_rejected),
        .datapath_corrections_accepted(corrections_accepted),
        .datapath_corrections_rejected(corrections_rejected),
        .datapath_ingress_rejection_reasons(ingress_rejection_reasons),
        .datapath_correction_rejection_reasons(correction_rejection_reasons),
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

    assign configuration_safe = correction_ownership.validation_active ||
                                (!passthrough_record_active &&
                                 !s_axis_host_in[0].tvalid &&
                                 !passthrough_correction_active &&
                                 !s_axis_host_out[0].tvalid);

    qshell_route_dispatcher #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .MAX_RECORD_BEATS(MAX_RECORD_BEATS),
        .SERVICE_SLOTS(N_REGIONS),
        .QUEUE_DEPTH(QUEUE_DEPTH)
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
        .telemetry_dispatch_latency_samples(dispatcher_route_latency_samples),
        .telemetry_dispatch_latency_minimum(dispatcher_route_latency_minimum),
        .telemetry_dispatch_latency_maximum(dispatcher_route_latency_maximum),
        .telemetry_dispatch_latency_total(dispatcher_route_latency_total),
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
        .ingress_rejection_reasons(ingress_rejection_reasons),
        .route_installs(route_installs),
        .route_commits(route_commits),
        .route_removals(route_removals),
        .threshold_crossings(threshold_crossings),
        .route_change_reason_commits(route_change_reason_commits)
    );

    assign scheduler_flush = reset_generation != scheduler_reset_generation;

    always_ff @(posedge aclk) begin
        if (!aresetn)
            scheduler_reset_generation <= '0;
        else
            scheduler_reset_generation <= reset_generation;
    end

    qshell_record_scheduler #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(N_REGIONS),
        .QUEUE_DEPTH(QUEUE_DEPTH),
        .MAX_RECORD_BEATS(MAX_RECORD_BEATS)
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
        .route_queue_latency_samples(scheduler_route_latency_samples),
        .route_queue_latency_minimum(scheduler_route_latency_minimum),
        .route_queue_latency_maximum(scheduler_route_latency_maximum),
        .route_queue_latency_total(scheduler_route_latency_total),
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
            host_in_s_ready[0] = dispatcher_s_ready;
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
        .ROUTE_SLOTS(ROUTE_SLOTS),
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
        .correction_rejection_reasons(correction_rejection_reasons),
        .route_return_latency_samples(return_route_latency_samples),
        .route_return_latency_minimum(return_route_latency_minimum),
        .route_return_latency_maximum(return_route_latency_maximum),
        .route_return_latency_total(return_route_latency_total),
        .service_round_trip_latency_samples(service_round_trip_latency_samples),
        .service_round_trip_latency_minimum(service_round_trip_latency_minimum),
        .service_round_trip_latency_maximum(service_round_trip_latency_maximum),
        .service_round_trip_latency_total(service_round_trip_latency_total),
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
        .release_permitted(!route_config.table_nonempty && frame_idle),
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
            host_out_m_data[0] = frame_m_data;
            host_out_m_keep[0] = frame_m_keep;
            host_out_m_last[0] = frame_m_last;
            host_out_m_valid[0] = frame_m_valid;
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

    initial begin
        if (N_REGIONS < 1)
            $fatal(1, "QShell requires at least one application region");
        if (ROUTE_SLOTS < 1 || QUEUE_DEPTH < 1 || MAX_RECORD_BEATS < 1)
            $fatal(1, "QShell topology bounds must be positive");
        if (SERVICE_INIT_CYCLES < 1)
            $fatal(1, "QShell service initialization bound must be positive");
        if (AXI_DATA_BITS != 512)
            $fatal(1, "QShell requires a 512-bit stream");
    end
endmodule
