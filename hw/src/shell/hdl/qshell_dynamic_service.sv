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

// Private registered copy of a service-wide control (reset, epoch flush).
// Every block reads its own copy, all copies have the same depth from the
// common source, and none may be merged with another, so each copy is placed
// with the block it serves and no control net spans the service.
// Synthesis merged identical copies across instances despite dont_touch on
// the register (2026-12-18 probe); a kept hierarchy prevents that.
(* keep_hierarchy = "yes" *)
module qshell_control_copy (
    input  logic aclk,
    input  logic d,
    output logic q
);
    (* dont_touch = "true", keep = "true" *) logic copy;
    always_ff @(posedge aclk) copy <= d;
    assign q = copy;
endmodule

// Registered per-consumer copy of control-target authority. Each consuming
// block reads its own copy, so it sees a local register instead of the
// control target's decode; all copies have the same depth, which is the
// same as the control target publishing one cycle later.
(* keep_hierarchy = "yes" *)
module qshell_authority_copy #(
    parameter int W = 1
) (
    input  logic         aclk,
    input  logic [W-1:0] d,
    output logic [W-1:0] q
);
    (* dont_touch = "true", keep = "true" *) logic [W-1:0] copy;
    always_ff @(posedge aclk) copy <= d;
    assign q = copy;
endmodule

// A request is announced for one cycle before it is accepted: the fences
// that stop new record starts are registers that rise in the announce
// cycle, one cycle before the dispatcher can see the request (+1 control
// cycle per route request, never on the record path).
module qshell_route_config_pipeline (
    input logic aclk,
    input logic aresetn,
    qshell_route_config.responder upstream,
    qshell_route_config.requester downstream,
    output logic configuration_fence,
    // Any mutating request (op not 4/12) announced, held or in flight.
    output logic request_fence,
    // Any request other than op 4 announced or held.
    output logic start_fence
);
    logic pending;
    logic announced;
    logic announce_request_fence, announce_start_fence;

    logic [3:0] op_reg;
    logic [31:0] capability_id_reg, context_id_reg, source_endpoint_id_reg;
    logic [31:0] decoder_endpoint_id_reg, correction_endpoint_id_reg;
    logic [31:0] syndrome_schema_id_reg, correction_schema_id_reg;
    logic [31:0] initial_round_id_reg, initial_route_version_reg;
    logic [31:0] output_window_rounds_reg, queue_limit_records_reg;
    logic threshold_enabled_reg;
    logic [63:0] maximum_round_trip_cycles_reg;

    assign request_fence = configuration_fence || announce_request_fence ||
                           (pending && op_reg != 4'd4 && op_reg != 4'd12);
    assign start_fence = announce_start_fence || (pending && op_reg != 4'd4);

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            announced <= 1'b0;
            announce_request_fence <= 1'b0;
            announce_start_fence <= 1'b0;
        end else begin
            announced <= upstream.valid && !(upstream.valid && upstream.ready);
            announce_request_fence <= upstream.valid &&
                upstream.op != 4'd4 && upstream.op != 4'd12;
            announce_start_fence <= upstream.valid && upstream.op != 4'd4;
        end
    end

    always_comb begin
        upstream.ready = !pending && announced;
        downstream.valid = pending;
        downstream.op = op_reg;
        downstream.capability_id = capability_id_reg;
        downstream.context_id = context_id_reg;
        downstream.source_endpoint_id = source_endpoint_id_reg;
        downstream.decoder_endpoint_id = decoder_endpoint_id_reg;
        downstream.correction_endpoint_id = correction_endpoint_id_reg;
        downstream.syndrome_schema_id = syndrome_schema_id_reg;
        downstream.correction_schema_id = correction_schema_id_reg;
        downstream.initial_round_id = initial_round_id_reg;
        downstream.initial_route_version = initial_route_version_reg;
        downstream.output_window_rounds = output_window_rounds_reg;
        downstream.queue_limit_records = queue_limit_records_reg;
        downstream.threshold_enabled = threshold_enabled_reg;
        downstream.maximum_round_trip_cycles = maximum_round_trip_cycles_reg;

        upstream.response_valid = downstream.response_valid;
        downstream.response_ready = upstream.response_ready;
        upstream.result = downstream.result;
        upstream.read_context_id = downstream.read_context_id;
        upstream.read_source_endpoint_id = downstream.read_source_endpoint_id;
        upstream.read_decoder_endpoint_id = downstream.read_decoder_endpoint_id;
        upstream.read_correction_endpoint_id = downstream.read_correction_endpoint_id;
        upstream.read_syndrome_schema_id = downstream.read_syndrome_schema_id;
        upstream.read_correction_schema_id = downstream.read_correction_schema_id;
        upstream.read_expected_round_id = downstream.read_expected_round_id;
        upstream.read_active_route_version = downstream.read_active_route_version;
        upstream.read_output_window_rounds = downstream.read_output_window_rounds;
        upstream.read_queue_limit_records = downstream.read_queue_limit_records;
        upstream.read_pending_valid = downstream.read_pending_valid;
        upstream.read_pending_endpoint_id = downstream.read_pending_endpoint_id;
        upstream.read_pending_service_generation = downstream.read_pending_service_generation;
        upstream.read_pending_reason = downstream.read_pending_reason;
        upstream.read_fallback_valid = downstream.read_fallback_valid;
        upstream.read_fallback_endpoint_id = downstream.read_fallback_endpoint_id;
        upstream.read_fallback_service_generation = downstream.read_fallback_service_generation;
        upstream.read_last_commit_reason = downstream.read_last_commit_reason;
        upstream.read_last_commit_route_version = downstream.read_last_commit_route_version;
        upstream.read_last_commit_endpoint_id = downstream.read_last_commit_endpoint_id;
        upstream.read_active_service_generation = downstream.read_active_service_generation;
        upstream.read_threshold_enabled = downstream.read_threshold_enabled;
        upstream.read_maximum_round_trip_cycles = downstream.read_maximum_round_trip_cycles;
        upstream.table_nonempty = downstream.table_nonempty;
        upstream.summary_capability_id = downstream.summary_capability_id;
        upstream.summary_route_version = downstream.summary_route_version;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            pending <= 1'b0;
            configuration_fence <= 1'b0;
            op_reg <= '0;
            capability_id_reg <= '0;
            context_id_reg <= '0;
            source_endpoint_id_reg <= '0;
            decoder_endpoint_id_reg <= '0;
            correction_endpoint_id_reg <= '0;
            syndrome_schema_id_reg <= '0;
            correction_schema_id_reg <= '0;
            initial_round_id_reg <= '0;
            initial_route_version_reg <= '0;
            output_window_rounds_reg <= '0;
            queue_limit_records_reg <= '0;
            threshold_enabled_reg <= 1'b0;
            maximum_round_trip_cycles_reg <= '0;
        end else begin
            if (downstream.response_valid && upstream.response_ready)
                configuration_fence <= 1'b0;
            if (pending && downstream.ready)
                pending <= 1'b0;
            if (upstream.valid && upstream.ready) begin
                if (upstream.op != 4'd4 && upstream.op != 4'd12)
                    configuration_fence <= 1'b1;
                pending <= 1'b1;
                op_reg <= upstream.op;
                capability_id_reg <= upstream.capability_id;
                context_id_reg <= upstream.context_id;
                source_endpoint_id_reg <= upstream.source_endpoint_id;
                decoder_endpoint_id_reg <= upstream.decoder_endpoint_id;
                correction_endpoint_id_reg <= upstream.correction_endpoint_id;
                syndrome_schema_id_reg <= upstream.syndrome_schema_id;
                correction_schema_id_reg <= upstream.correction_schema_id;
                initial_round_id_reg <= upstream.initial_round_id;
                initial_route_version_reg <= upstream.initial_route_version;
                output_window_rounds_reg <= upstream.output_window_rounds;
                queue_limit_records_reg <= upstream.queue_limit_records;
                threshold_enabled_reg <= upstream.threshold_enabled;
                maximum_round_trip_cycles_reg <= upstream.maximum_round_trip_cycles;
            end
        end
    end
endmodule

module qshell_dynamic_service #(
    parameter bit PACKED_HOST_RETURN_CAPABLE = 1'b0,
    parameter bit SLOT_TRACE_ENABLE = 1'b0,
    parameter bit SLOT_TRACE_FIFO = 1'b0,
    // Register stages between each slot's edge and the shared service.
    parameter int SLOT_RELAY_STAGES = 2,
    // Forward residual syndromes from each committed decoding window into
    // the same stream's next window (qshell_residual_syndromes.sv). Adds one
    // cycle to the first beat of every window's first syndrome record.
    parameter bit RESIDUAL_FORWARDING = 1'b0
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
    // The whole service uses one registered reset. Slot edges register the
    // same first stage, so every part of the service leaves and enters reset
    // in the same cycle.
    logic reset_stage_n;
    (* max_fanout = 64 *) logic service_aresetn;
    always_ff @(posedge aclk) begin
        reset_stage_n <= aresetn;
        service_aresetn <= reset_stage_n;
    end
    // The epoch flush is high in the cycle after reset_epoch_commit, and
    // held low during reset; every block registers it from this source.
    logic flush_source, flush_gate_n;
    logic dispatcher_aresetn, scheduler_aresetn, scheduler_block_flush;
    logic return_aresetn, return_flush, validator_aresetn, validator_flush;
    logic frame_aresetn, frame_flush;
    qshell_control_copy inst_flush_gate (.aclk(aclk), .d(reset_stage_n), .q(flush_gate_n));
    assign flush_source = flush_gate_n && reset_epoch_commit;
    qshell_control_copy inst_dispatcher_reset (.aclk(aclk), .d(reset_stage_n), .q(dispatcher_aresetn));
    qshell_control_copy inst_scheduler_reset (.aclk(aclk), .d(reset_stage_n), .q(scheduler_aresetn));
    qshell_control_copy inst_scheduler_flush (.aclk(aclk), .d(flush_source), .q(scheduler_block_flush));
    qshell_control_copy inst_return_reset (.aclk(aclk), .d(reset_stage_n), .q(return_aresetn));
    qshell_control_copy inst_return_flush (.aclk(aclk), .d(flush_source), .q(return_flush));
    qshell_control_copy inst_validator_reset (.aclk(aclk), .d(reset_stage_n), .q(validator_aresetn));
    qshell_control_copy inst_validator_flush (.aclk(aclk), .d(flush_source), .q(validator_flush));
    qshell_control_copy inst_frame_reset (.aclk(aclk), .d(reset_stage_n), .q(frame_aresetn));
    qshell_control_copy inst_frame_flush (.aclk(aclk), .d(flush_source), .q(frame_flush));

    qshell_route_config control_route_config();
    qshell_route_config dispatcher_route_config();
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
    logic service_directory_nonempty;
    logic service_zero_usable;
    logic zero_usable_ingress, zero_usable_return, zero_usable_egress;
    logic [31:0] reset_generation;
    logic [63:0] telemetry_cycle;
    logic slot_trace_clear;
    logic slot_trace_clear_effective;
    logic [31:0] slot_trace_reset_generation;
    logic slot_trace_arm;
    logic slot_trace_freeze;
    logic slot_trace_read_request;
    logic [4:0] slot_trace_read_index;
    logic slot_trace_enabled;
    logic slot_trace_frozen;
    logic [31:0] slot_trace_epoch;
    logic [4:0] slot_trace_count;
    logic slot_trace_overflow;
    logic slot_trace_invalid;
    logic slot_trace_read_valid;
    logic [415:0] slot_trace_read_record;
    logic [N_REGIONS-1:0] slot_trace_request_accept;
    logic [N_REGIONS-1:0] slot_trace_request_last;
    logic [N_REGIONS-1:0] slot_trace_correction_accept;
    logic [N_REGIONS-1:0][511:0] slot_trace_request_data;
    logic [N_REGIONS-1:0][63:0] slot_trace_request_keep;
    logic [N_REGIONS-1:0] slot_trace_correction_last_accept;

    logic passthrough_record_active;
    logic passthrough_correction_active;
    logic configuration_safe;
    logic configuration_request_fence;
    logic correction_start_fence;
    logic dispatcher_configuration_reserved;
    logic registered_configuration_fence;
    logic pipeline_request_fence, pipeline_start_fence;
    logic dispatcher_s_ready;
    logic dispatcher_ingress_drain_active;
    logic dispatcher_ingress_packet_active;
    logic [511:0] dispatcher_m_data;
    logic [63:0] dispatcher_m_keep;
    logic dispatcher_m_last;
    logic dispatcher_m_valid;
    logic dispatcher_m_ready;
    logic [31:0] dispatcher_service_slot;
    logic [31:0] dispatcher_service_generation;
    logic [31:0] dispatcher_route_slot;
    logic [3:0][31:0] scheduler_route_occupancy;
    logic [3:0][31:0] scheduler_route_occupancy_raw;
    logic [3:0][31:0] admission_route_occupancy;
    localparam int REQUEST_LINK_DEPTH =
        qshell_slot_link_pkg::request_depth(SLOT_RELAY_STAGES);
    localparam int RETURN_LINK_DEPTH =
        qshell_slot_link_pkg::return_depth(SLOT_RELAY_STAGES);
    localparam int REQUEST_LINK_COUNT_W = $clog2(REQUEST_LINK_DEPTH + 1);
    // Per slot and route: two cut entries plus the link's undelivered beats.
    localparam int SLOT_RECORDS_W = $clog2(2 + REQUEST_LINK_DEPTH + 1);
    localparam int OCC_W = $clog2(9 + (2 + REQUEST_LINK_DEPTH) * N_REGIONS + 1);
    localparam int OCC_LEAVES = 2 ** $clog2(N_REGIONS + 1);
    logic [3:0][2*OCC_LEAVES-1:1][OCC_W-1:0] occupancy_tree;
    logic [3:0] occupancy_reservation, occupancy_settle, route_idle_reservation;
    logic [3:0] occupancy_settle_q;
    logic [3:0][2:0] occupancy_inflight;
    logic dispatcher_record_open;
    logic [3:0][N_REGIONS-1:0] request_busy_by_route, request_capture_by_route;
    logic [3:0] request_route_clear;
    logic [N_REGIONS-1:0][3:0][SLOT_RECORDS_W-1:0] request_complete_records;
    logic [N_REGIONS-1:0][3:0][1:0] request_cut_complete_records;
    logic [N_REGIONS-1:0][3:0][REQUEST_LINK_COUNT_W-1:0] request_link_complete_records;
    logic [N_REGIONS-1:0][3:0] request_cut_busy_routes, request_link_busy_routes;
    logic [N_REGIONS-1:0] request_cut_legacy_busy, request_link_legacy_busy;
    logic [N_REGIONS-1:0] return_rx_empty;
    logic [3:0] scheduler_route_idle;
    logic [3:0] scheduler_route_idle_raw;
    // Registered scheduler idle and token-cut busy. The idle view is one
    // cycle old; the release below also waits for the registered busy, so a
    // record that just left the token cut keeps its reservation until the
    // registered idle has seen it in the scheduler.
    logic [3:0] scheduler_route_idle_q;
    logic [3:0] dispatch_token_route_busy_q;
    logic [N_REGIONS-1:0][3:0] request_busy_routes;
    logic [N_REGIONS-1:0] request_legacy_busy, return_legacy_busy;
    logic [N_REGIONS-1:0] return_empty;
    logic [N_REGIONS-1:0][1:0] scheduler_m_route_slot;
    logic [N_REGIONS-1:0][1:0] request_route;
    logic [N_REGIONS-1:0] request_legacy;
    logic [N_REGIONS-1:0][31:0] return_endpoint, return_generation;
    logic [31:0] correction_captured_generation;
    logic [511:0] correction_merge_data;
    logic [63:0] correction_merge_keep;
    logic correction_merge_last, correction_merge_valid, correction_merge_ready;
    logic [31:0] correction_merge_endpoint;
    logic correction_merge_empty;
    logic [(N_REGIONS <= 1 ? 1 : $clog2(N_REGIONS))-1:0] correction_merge_slot;
    logic [N_REGIONS-1:0] return_legacy;
    logic [N_REGIONS-1:0][511:0] return_raw_data;
    logic [N_REGIONS-1:0][63:0] return_raw_keep;
    logic [N_REGIONS-1:0] return_raw_last, return_raw_valid, return_raw_ready;
    logic [N_REGIONS-1:0] return_cut_ready, return_capture_allowed;
    logic [N_REGIONS-1:0] return_packet_open, return_packet_legacy;
    logic [N_REGIONS-1:0] return_raw_drain, return_drain_legacy;
    logic [N_REGIONS-1:0][31:0] return_beat_generation, return_beat_endpoint;
    logic legacy_boundary_busy;
    // Per-slot registered isolation: the decoupler output reaches only a
    // local FF, not the request-cut valid/ready or the shared validator.
    logic [N_REGIONS-1:0] slot_decoupled_q;
    always_ff @(posedge aclk) slot_decoupled_q <= s_slot_decoupled;
    logic [3:0][31:0] scheduler_route_high_water_occupancy;
    logic [3:0][63:0] scheduler_route_enqueued_records;
    logic [3:0][63:0] scheduler_route_dequeued_records;
    logic [3:0][63:0] scheduler_route_backpressure_cycles;
    logic [N_REGIONS-1:0][63:0] scheduler_service_request_records;
    logic [N_REGIONS-1:0][63:0] scheduler_service_output_beats;
    logic [N_REGIONS-1:0][63:0] scheduler_service_backpressure_cycles;
    // Service backpressure is measured where the slot holds off a presented
    // beat, at its edge; boundary buffering hides it from the scheduler.
    logic [N_REGIONS-1:0][63:0] service_backpressure_cycles;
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
    // Scheduler output after residual-syndrome forwarding.
    logic [N_REGIONS-1:0][511:0] slot_request_data;
    logic [N_REGIONS-1:0][63:0] slot_request_keep;
    logic [N_REGIONS-1:0] slot_request_last;
    logic [N_REGIONS-1:0] slot_request_valid;
    logic [N_REGIONS-1:0] slot_request_ready;
    logic [N_REGIONS-1:0][31:0] residual_view_context_id;
    logic [N_REGIONS-1:0] residual_view_enabled;
    logic [N_REGIONS-1:0][1:0] residual_view_slot;
    logic [N_REGIONS-1:0][1:0] residual_view_state;
    logic [N_REGIONS-1:0][31:0] residual_view_window_round;
    logic [N_REGIONS-1:0] residual_view_ready;
    logic [N_REGIONS-1:0][2:0] residual_view_count;
    logic [N_REGIONS-1:0][4*9-1:0] residual_view_indices;
    logic [N_REGIONS-1:0][4*64-1:0] residual_view_masks;
    logic [N_REGIONS-1:0] residual_claim_valid;
    logic [N_REGIONS-1:0][1:0] residual_claim_slot;
    logic [N_REGIONS-1:0][1:0] residual_claim_state;
    logic [N_REGIONS-1:0][31:0] residual_claim_round;
    logic [N_REGIONS-1:0] residual_claim_granted;
    logic [N_REGIONS-1:0] residual_held;
    logic [N_REGIONS-1:0] residual_applied;
    logic residual_commit_valid;
    logic reset_epoch_commit;
    (* max_fanout = 64 *) logic scheduler_flush;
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
    logic correction_return_drain_active;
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
    // Return-path idleness, registered for the dispatcher's CFG_FENCE
    // check (b3-v64: Pauli store response → frame_idle → retirement_safe →
    // route_* CE, L6). A fence applies only to a disabled route with no open
    // corrections, so no return for that route can start in the extra
    // cycle; the other terms are conservative, as before.
    logic retirement_safe_q;
    logic frame_release_check_ready;
    logic frame_release_permitted;
    logic correction_input_valid;
    logic [511:0] correction_input_data;
    logic [63:0] correction_input_keep;
    logic correction_input_last;
    logic [31:0] correction_input_endpoint;
    logic [31:0] correction_input_generation;
    logic correction_source_active;
    logic correction_source_record_ended;
    logic [31:0] correction_source_slot;
    logic [31:0] correction_selected_slot;
    logic correction_selected_valid;
    logic correction_selection_pending;
    logic [31:0] correction_candidate_slot;
    logic correction_candidate_valid;
    logic [31:0] correction_pending_slot;
    localparam int RETURN_INDEX_W = N_REGIONS <= 1 ? 1 : $clog2(N_REGIONS);
    localparam int RETURN_LEAVES = 2 ** $clog2(N_REGIONS);
    logic [RETURN_INDEX_W-1:0] correction_rr_cursor;
    logic [2*RETURN_LEAVES-1:1][RETURN_INDEX_W:0] return_priority_tree, return_wrap_tree;
    (* keep = "true", dont_touch = "true" *)
    logic configuration_safe_registered;

    logic [N_REGIONS-1:0][511:0] host_in_s_data;
    logic [N_REGIONS-1:0][63:0] host_in_s_keep;
    logic [N_REGIONS-1:0][31:0] host_in_s_keep_summary;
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
        if (slot == 0) begin : host_ingress
            // Registered host ingress: the host stream sees a local
            // occupancy credit, never dispatcher, fence or flush state.
            logic ingress_aresetn;
            qshell_control_copy inst_ingress_reset (
                .aclk(aclk), .d(reset_stage_n), .q(ingress_aresetn));
            // The keep summary rides in the cut's metadata field, so the
            // dispatcher's framing checks start from a register.
            logic [6:0] ingress_keep_bytes;
            logic ingress_keep_contiguous;
            assign ingress_keep_bytes = 7'($countones(s_axis_host_in[slot].tkeep));
            assign ingress_keep_contiguous = !(|(s_axis_host_in[slot].tkeep[63:1] &
                                                 ~s_axis_host_in[slot].tkeep[62:0]));
            qshell_stream_skid_stage #(.STALE_FLUSH(1'b0), .CAPTURE_METADATA(1'b1))
            inst_ingress_cut (
                .aclk(aclk), .aresetn(ingress_aresetn), .invalidate(1'b0),
                .service_generation('0), .service_endpoint('0),
                .s_generation({24'd0, ingress_keep_contiguous, ingress_keep_bytes}),
                .s_endpoint('0),
                .s_data(s_axis_host_in[slot].tdata), .s_keep(s_axis_host_in[slot].tkeep),
                .s_last(s_axis_host_in[slot].tlast), .s_route('0), .s_legacy(1'b0),
                .s_valid(s_axis_host_in[slot].tvalid), .s_ready(s_axis_host_in[slot].tready),
                .m_data(host_in_s_data[slot]), .m_keep(host_in_s_keep[slot]),
                .m_last(host_in_s_last[slot]), .m_route(), .m_legacy(),
                .m_endpoint(), .m_generation(host_in_s_keep_summary[slot]),
                .m_valid(host_in_s_valid[slot]), .m_ready(host_in_s_ready[slot]),
                .empty(), .busy_routes(), .complete_records(), .legacy_busy(),
                .dropping()
            );
        end else begin : host_ingress_unused
            assign host_in_s_data[slot] = s_axis_host_in[slot].tdata;
            assign host_in_s_keep[slot] = s_axis_host_in[slot].tkeep;
            assign host_in_s_last[slot] = s_axis_host_in[slot].tlast;
            assign host_in_s_valid[slot] = s_axis_host_in[slot].tvalid;
            assign s_axis_host_in[slot].tready = host_in_s_ready[slot];
            assign host_in_s_keep_summary[slot] =
                {24'd0, !(|(s_axis_host_in[slot].tkeep[63:1] &
                            ~s_axis_host_in[slot].tkeep[62:0])),
                 7'($countones(s_axis_host_in[slot].tkeep))};
        end
        logic slot_aresetn, slot_flush;
        qshell_control_copy inst_reset_copy (.aclk(aclk), .d(reset_stage_n), .q(slot_aresetn));
        qshell_control_copy inst_flush_copy (.aclk(aclk), .d(flush_source), .q(slot_flush));
        logic [511:0] request_cut_data;
        logic [63:0] request_cut_keep;
        logic request_cut_last, request_cut_valid, request_cut_ready;
        logic [1:0] request_cut_route;
        logic request_cut_legacy, request_cut_dropping, request_send;
        logic [1+512+64+1+2+1-1:0] request_relay_in, request_relay_out;
        logic [1+1+1+2+1-1:0] ack_relay_in, ack_relay_out;
        logic [1+512+64+1+32+32-1:0] return_relay_in, return_relay_out;
        logic credit_relay_in, credit_relay_out;
        logic edge_request_valid, edge_request_last, edge_request_legacy;
        logic [511:0] edge_request_data;
        logic [63:0] edge_request_keep;
        logic [1:0] edge_request_route;
        logic edge_ack_valid, edge_ack_last, edge_ack_legacy, edge_ack_stall;
        logic [1:0] edge_ack_route;
        logic tx_ack_valid, tx_ack_last, tx_ack_legacy, tx_ack_stall, slot_stall_event;
        logic [1:0] tx_ack_route;
        logic edge_return_valid, edge_return_last;
        logic [511:0] edge_return_data;
        logic [63:0] edge_return_keep;
        logic [31:0] edge_return_generation, edge_return_endpoint;
        logic rx_valid, rx_last;
        logic [511:0] rx_data;
        logic [63:0] rx_keep;
        logic [31:0] rx_generation, rx_endpoint;
        assign {edge_request_valid, edge_request_data, edge_request_keep, edge_request_last,
                edge_request_route, edge_request_legacy} = request_relay_out;
        assign ack_relay_in = {edge_ack_stall, edge_ack_valid, edge_ack_last, edge_ack_route,
                               edge_ack_legacy};
        assign {tx_ack_stall, tx_ack_valid, tx_ack_last, tx_ack_route, tx_ack_legacy} =
            ack_relay_out;
        assign return_relay_in = {edge_return_valid, edge_return_data, edge_return_keep,
                                  edge_return_last, edge_return_generation,
                                  edge_return_endpoint};
        assign {rx_valid, rx_data, rx_keep, rx_last, rx_generation, rx_endpoint} =
            return_relay_out;

        qshell_stream_skid_stage #(.RECORD_LOCK(1'b1)) inst_request_cut (
            .aclk(aclk), .aresetn(slot_aresetn),
            .invalidate(slot_decoupled_q[slot] || slot_flush),
            .service_generation(service_generation[slot]),
            .service_endpoint(service_endpoint_id[slot]),
            .s_generation('0), .s_endpoint('0),
            .s_data(host_in_m_data[slot]), .s_keep(host_in_m_keep[slot]),
            .s_last(host_in_m_last[slot]), .s_route(request_route[slot]),
            .s_legacy(request_legacy[slot]), .s_valid(host_in_m_valid[slot]),
            .s_ready(host_in_m_ready[slot]),
            .m_data(request_cut_data), .m_keep(request_cut_keep),
            .m_last(request_cut_last), .m_valid(request_cut_valid),
            .m_ready(request_cut_ready),
            .m_route(request_cut_route), .m_legacy(request_cut_legacy),
            .m_endpoint(), .m_generation(),
            .empty(), .busy_routes(request_cut_busy_routes[slot]),
            .complete_records(request_cut_complete_records[slot]),
            .legacy_busy(request_cut_legacy_busy[slot]),
            .dropping(request_cut_dropping)
        );

        // Forwarded beats stay in the slot's accounting until the edge
        // reports their physical delivery.
        qshell_slot_request_tx #(
            .RELAY_STAGES(SLOT_RELAY_STAGES), .DEPTH(REQUEST_LINK_DEPTH)
        ) inst_request_tx (
            .aclk(aclk), .aresetn(slot_aresetn),
            .invalidate(request_cut_dropping),
            .s_valid(request_cut_valid), .s_ready(request_cut_ready),
            .s_last(request_cut_last), .s_route(request_cut_route),
            .s_legacy(request_cut_legacy), .send(request_send),
            .ack_valid(tx_ack_valid), .ack_last(tx_ack_last),
            .ack_route(tx_ack_route), .ack_legacy(tx_ack_legacy),
            .ack_stall(tx_ack_stall), .stall_event(slot_stall_event),
            .busy_routes(request_link_busy_routes[slot]),
            .complete_records(request_link_complete_records[slot]),
            .legacy_busy(request_link_legacy_busy[slot])
        );
        assign request_relay_in = {request_send, request_cut_data, request_cut_keep,
                                   request_cut_last, request_cut_route, request_cut_legacy};
        for (genvar route = 0; route < 4; route++) begin : request_accounting
            assign request_busy_routes[slot][route] =
                request_cut_busy_routes[slot][route] || request_link_busy_routes[slot][route];
            assign request_complete_records[slot][route] =
                SLOT_RECORDS_W'(request_cut_complete_records[slot][route]) +
                SLOT_RECORDS_W'(request_link_complete_records[slot][route]);
        end
        assign request_legacy_busy[slot] =
            request_cut_legacy_busy[slot] || request_link_legacy_busy[slot];

        qshell_slot_pipe #(.WIDTH($bits(request_relay_in)), .STAGES(SLOT_RELAY_STAGES))
            inst_slot_relay_request (.aclk(aclk), .d(request_relay_in), .q(request_relay_out));
        qshell_slot_pipe #(.WIDTH($bits(ack_relay_in)), .STAGES(SLOT_RELAY_STAGES))
            inst_slot_relay_ack (.aclk(aclk), .d(ack_relay_in), .q(ack_relay_out));
        qshell_slot_pipe #(.WIDTH($bits(return_relay_in)), .STAGES(SLOT_RELAY_STAGES))
            inst_slot_relay_return (.aclk(aclk), .d(return_relay_in), .q(return_relay_out));
        qshell_slot_pipe #(.WIDTH(1), .STAGES(SLOT_RELAY_STAGES))
            inst_slot_relay_credit (.aclk(aclk), .d(credit_relay_in), .q(credit_relay_out));

        // Relay register for the edge's generation/endpoint copies: the edge
        // sits next to the slot, far from the control target (b2-v40: wire
        // only, L0). The edge therefore sees an authority change one cycle
        // after the shared request cut. Its drop window still covers the
        // cut's last forwarded beats, the cut's refill bubble keeps the first
        // new beat out of that window, and the request tx ignores one more
        // cycle of acknowledgements (RELAY_STAGES + 1) for deliveries the
        // edge made in that cycle. Return stamps can only become older.
        (* dont_touch = "true" *) logic [31:0] edge_generation_relay;
        (* dont_touch = "true" *) logic [31:0] edge_endpoint_relay;
        always_ff @(posedge aclk) begin
            edge_generation_relay <= service_generation[slot];
            edge_endpoint_relay <= service_endpoint_id[slot];
        end

        qshell_slot_edge #(
            .RELAY_STAGES(SLOT_RELAY_STAGES),
            .REQUEST_DEPTH(REQUEST_LINK_DEPTH),
            .RETURN_DEPTH(RETURN_LINK_DEPTH)
        ) inst_slot_edge (
            .aclk(aclk),
            .reset_source_n(reset_stage_n),
            .decouple_source(s_slot_decoupled[slot]),
            .flush_source(reset_epoch_commit),
            .service_generation(edge_generation_relay),
            .service_endpoint(edge_endpoint_relay),
            .req_valid(edge_request_valid), .req_data(edge_request_data),
            .req_keep(edge_request_keep), .req_last(edge_request_last),
            .req_route(edge_request_route), .req_legacy(edge_request_legacy),
            .m_valid(m_axis_host_in[slot].tvalid),
            .m_ready(m_axis_host_in[slot].tready),
            .m_data(m_axis_host_in[slot].tdata),
            .m_keep(m_axis_host_in[slot].tkeep),
            .m_last(m_axis_host_in[slot].tlast),
            .ack_valid(edge_ack_valid), .ack_last(edge_ack_last),
            .ack_route(edge_ack_route), .ack_legacy(edge_ack_legacy),
            .ack_stall(edge_ack_stall),
            .s_valid(s_axis_host_out[slot].tvalid),
            .s_ready(s_axis_host_out[slot].tready),
            .s_data(s_axis_host_out[slot].tdata),
            .s_keep(s_axis_host_out[slot].tkeep),
            .s_last(s_axis_host_out[slot].tlast),
            .ret_valid(edge_return_valid), .ret_data(edge_return_data),
            .ret_keep(edge_return_keep), .ret_last(edge_return_last),
            .ret_generation(edge_return_generation),
            .ret_endpoint(edge_return_endpoint),
            .ret_credit(credit_relay_out)
        );

        qshell_slot_return_rx #(
            .RELAY_STAGES(SLOT_RELAY_STAGES), .DEPTH(RETURN_LINK_DEPTH)
        ) inst_return_rx (
            .aclk(aclk), .aresetn(slot_aresetn),
            .s_valid(rx_valid), .s_data(rx_data), .s_keep(rx_keep),
            .s_last(rx_last), .s_generation(rx_generation),
            .s_endpoint(rx_endpoint),
            .m_valid(return_raw_valid[slot]),
            .m_ready(return_raw_ready[slot]),
            .m_data(return_raw_data[slot]),
            .m_keep(return_raw_keep[slot]),
            .m_last(return_raw_last[slot]),
            .m_generation(return_beat_generation[slot]),
            .m_endpoint(return_beat_endpoint[slot]),
            .empty(return_rx_empty[slot]),
            .credit(credit_relay_in)
        );

        always_ff @(posedge aclk) begin
            if (!slot_aresetn || slot_flush)
                service_backpressure_cycles[slot] <= '0;
            else if (slot_stall_event && service_backpressure_cycles[slot] != '1)
                service_backpressure_cycles[slot] <= service_backpressure_cycles[slot] + 1'b1;
        end

`ifndef SYNTHESIS
        // Both link ends discard in the same cycles for reset, decouple and
        // flush; an authority change reaches the edge one cycle after the
        // cut (edge relay register). The check starts with the first reset
        // cycle: before it, four-state simulators still hold X.
        logic request_cut_stale_q;
        logic link_check_armed = 1'b0;
        always @(posedge aclk) begin
            request_cut_stale_q <= inst_request_cut.stale;
            if (slot_aresetn === 1'b0)
                link_check_armed <= 1'b1;
            if (link_check_armed &&
                ((!slot_aresetn || slot_decoupled_q[slot] || slot_flush ||
                  request_cut_stale_q) !== inst_slot_edge.invalidate))
                $fatal(1, "slot %0d link invalidation diverged", slot);
        end
`endif

        assign return_capture_allowed[slot] =
            (!correction_start_fence || return_packet_open[slot] ||
             (correction_source_active && correction_source_slot == slot &&
              !correction_source_record_ended)) &&
            (correction_ownership.validation_active || correction_return_drain_active ||
             (slot == 0 && zero_usable_return));
        assign return_raw_ready[slot] = slot_aresetn &&
            (return_raw_drain[slot] ||
             (return_cut_ready[slot] && return_capture_allowed[slot]));
        always_ff @(posedge aclk) begin
            if (!slot_aresetn) begin
                return_packet_open[slot] <= 1'b0;
                return_packet_legacy[slot] <= 1'b0;
                return_raw_drain[slot] <= 1'b0;
                return_drain_legacy[slot] <= 1'b0;
            end else if (slot_flush) begin
                // Reset destroys all acknowledged local/shared beats. Only
                // the physical producer's still-unacknowledged packet suffix
                // remains a drain obligation. Repeated resets retain it.
                if (return_raw_valid[slot] && return_raw_ready[slot]) begin
                    return_raw_drain[slot] <= !return_raw_last[slot];
                    return_packet_open[slot] <= !return_raw_last[slot];
                    return_drain_legacy[slot] <= !return_raw_last[slot] &&
                        (return_raw_drain[slot] ? return_drain_legacy[slot] :
                         return_packet_open[slot] ? return_packet_legacy[slot] :
                         !correction_ownership.validation_active);
                end else begin
                    return_raw_drain[slot] <= return_raw_drain[slot] || return_packet_open[slot];
                    return_drain_legacy[slot] <= return_drain_legacy[slot] ||
                        (return_packet_open[slot] && return_packet_legacy[slot]);
                end
                return_packet_legacy[slot] <= 1'b0;
            end else if (return_raw_drain[slot]) begin
                if (return_raw_valid[slot] && return_raw_ready[slot]) begin
                    return_packet_open[slot] <= !return_raw_last[slot];
                    if (return_raw_last[slot]) begin
                        return_raw_drain[slot] <= 1'b0;
                        return_drain_legacy[slot] <= 1'b0;
                    end
                end
            end else if (return_raw_valid[slot] && return_raw_ready[slot]) begin
                return_packet_open[slot] <= !return_raw_last[slot];
                if (!return_packet_open[slot])
                    return_packet_legacy[slot] <=
                        !correction_ownership.validation_active &&
                        !correction_return_drain_active;
            end
        end
        // Authority belongs to the physical packet, not to the cycle a beat
        // arrives in: the slot edge stamps each beat with the generation and
        // endpoint captured with its packet's first beat. A delayed tail that
        // outlives a reinstall therefore still names the old generation and
        // is rejected, whatever its payload looks like. Raw framing is
        // cleared only by TLAST or by the common producer reset.
        qshell_stream_skid_stage #(.CAPTURE_METADATA(1'b1), .STALE_FLUSH(1'b0))
            inst_return_cut (
            .aclk(aclk), .aresetn(slot_aresetn),
            .invalidate(slot_flush),
            .service_generation(service_generation[slot]),
            .service_endpoint(service_endpoint_id[slot]),
            .s_generation(return_beat_generation[slot]),
            .s_endpoint(return_beat_endpoint[slot]),
            .s_data(return_raw_data[slot]), .s_keep(return_raw_keep[slot]),
            .s_last(return_raw_last[slot]), .s_route(2'd0),
            .s_legacy(return_packet_open[slot] ? return_packet_legacy[slot] :
                      (!correction_ownership.validation_active &&
                       !correction_return_drain_active)),
            .s_valid(return_raw_valid[slot] && return_capture_allowed[slot] &&
                     !return_raw_drain[slot]),
            .s_ready(return_cut_ready[slot]),
            .m_data(host_out_s_data[slot]), .m_keep(host_out_s_keep[slot]),
            .m_last(host_out_s_last[slot]), .m_valid(host_out_s_valid[slot]),
            .m_ready(host_out_s_ready[slot]), .m_route(),
            .m_legacy(return_legacy[slot]), .m_endpoint(return_endpoint[slot]),
            .m_generation(return_generation[slot]), .empty(return_empty[slot]), .busy_routes(),
            .complete_records(),
            .legacy_busy(return_legacy_busy[slot])
        );
        if (slot == 0) begin : host_egress
            // Registered host egress: the Coyote-facing valid, data and
            // keep come straight from this cut's registers, never from the
            // enforcement/legacy selection between the frame stage and the
            // passthrough return (+1 return cycle, independent of N).
            // The epoch flush empties it like the frame stage and return
            // cuts it follows: no pre-epoch beat reaches the host afterwards.
            logic egress_aresetn, egress_flush;
            qshell_control_copy inst_egress_reset (
                .aclk(aclk), .d(reset_stage_n), .q(egress_aresetn));
            qshell_control_copy inst_egress_flush (
                .aclk(aclk), .d(flush_source), .q(egress_flush));
            qshell_token_cut #(.W(512 + 64 + 1)) inst_egress_cut (
                .aclk(aclk), .aresetn(egress_aresetn), .flush(egress_flush),
                .s_data({host_out_m_last[slot], host_out_m_keep[slot],
                         host_out_m_data[slot]}),
                .s_valid(host_out_m_valid[slot]), .s_ready(host_out_m_ready[slot]),
                .m_data({m_axis_host_out[slot].tlast, m_axis_host_out[slot].tkeep,
                         m_axis_host_out[slot].tdata}),
                .m_valid(m_axis_host_out[slot].tvalid),
                .m_ready(m_axis_host_out[slot].tready),
                .entry_valid(), .entry_data()
            );
        end else begin : host_egress_unused
            assign m_axis_host_out[slot].tdata = host_out_m_data[slot];
            assign m_axis_host_out[slot].tkeep = host_out_m_keep[slot];
            assign m_axis_host_out[slot].tlast = host_out_m_last[slot];
            assign m_axis_host_out[slot].tvalid = host_out_m_valid[slot];
            assign host_out_m_ready[slot] = m_axis_host_out[slot].tready;
        end
    end

    qshell_route_config_pipeline inst_route_config_pipeline (
        .aclk(aclk),
        .aresetn(service_aresetn),
        .upstream(control_route_config),
        .downstream(dispatcher_route_config),
        .configuration_fence(registered_configuration_fence),
        .request_fence(pipeline_request_fence),
        .start_fence(pipeline_start_fence)
    );

    qshell_control_target #(
        .SERVICE_SLOTS(N_REGIONS),
        .PACKED_HOST_RETURN_CAPABLE(PACKED_HOST_RETURN_CAPABLE),
        .SLOT_TRACE_SUPPORTED(SLOT_TRACE_ENABLE)
    ) inst_control_target (
        .s_axi_ctrl(s_axi_ctrl),
        .route_config(control_route_config),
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
        .reset_epoch_commit(reset_epoch_commit),
        .datapath_shell_cycles(telemetry_cycle),
        .telemetry_snapshot_capture(telemetry_snapshot_capture),
        .telemetry_snapshot_ready(telemetry_snapshot_ready),
        .telemetry_rejection_read_index(telemetry_rejection_read_index),
        .telemetry_ingress_rejection_read_data(
            ingress_rejection_snapshot_read_data),
        .telemetry_correction_rejection_read_data(
            correction_rejection_snapshot_read_data),
        .slot_trace_clear(slot_trace_clear),
        .slot_trace_arm(slot_trace_arm),
        .slot_trace_freeze(slot_trace_freeze),
        .slot_trace_read_request(slot_trace_read_request),
        .slot_trace_read_index(slot_trace_read_index),
        .slot_trace_enabled(slot_trace_enabled),
        .slot_trace_frozen(slot_trace_frozen),
        .slot_trace_epoch(slot_trace_epoch),
        .slot_trace_count(slot_trace_count),
        .slot_trace_overflow(slot_trace_overflow),
        .slot_trace_invalid(slot_trace_invalid),
        .slot_trace_read_valid(slot_trace_read_valid),
        .slot_trace_read_record(slot_trace_read_record),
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
        .datapath_service_backpressure_cycles(service_backpressure_cycles),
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
        // The control target makes its own per-group copies from the
        // first stage, at the same depth as every other block's copy.
        .aresetn(reset_stage_n)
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

    assign service_directory_nonempty = |service_state_valid;
    assign service_zero_usable = !service_directory_nonempty ||
                                 (service_state_valid[0] &&
                                  service_available[0] &&
                                  !service_quarantined[0] && !quiesced);
    // Legacy slot-0 usability, one registered copy per consumer: host
    // ingress steering, raw return capture and the egress selection.
    qshell_authority_copy inst_zero_usable_ingress (
        .aclk(aclk), .d(service_zero_usable), .q(zero_usable_ingress));
    qshell_authority_copy inst_zero_usable_return (
        .aclk(aclk), .d(service_zero_usable), .q(zero_usable_return));
    qshell_authority_copy inst_zero_usable_egress (
        .aclk(aclk), .d(service_zero_usable), .q(zero_usable_egress));

    // The dispatcher's copy of the published service directory and quiesce
    // state, all at the same depth.
    typedef struct packed {
        logic [N_REGIONS-1:0] state_valid;
        logic [N_REGIONS-1:0][31:0] endpoint_id;
        logic [N_REGIONS-1:0] available;
        logic [N_REGIONS-1:0] quarantined;
        logic [N_REGIONS-1:0][31:0] generation;
        logic [N_REGIONS-1:0] scheduler_configured;
        logic [N_REGIONS-1:0] scheduler_shared;
        logic [N_REGIONS-1:0][31:0] scheduler_max_streams;
        logic [N_REGIONS-1:0][31:0] scheduler_max_records;
        logic [N_REGIONS-1:0][31:0] scheduler_max_record_beats;
        logic quiesced;
    } dispatcher_authority_t;
    dispatcher_authority_t dispatcher_authority_d, dispatcher_authority;
    assign dispatcher_authority_d = '{
        state_valid: service_state_valid,
        endpoint_id: service_endpoint_id,
        available: service_available,
        quarantined: service_quarantined,
        generation: service_generation,
        scheduler_configured: service_scheduler_configured,
        scheduler_shared: service_scheduler_shared,
        scheduler_max_streams: service_scheduler_max_streams,
        scheduler_max_records: service_scheduler_max_records,
        scheduler_max_record_beats: service_scheduler_max_record_beats,
        quiesced: quiesced};
    qshell_authority_copy #(.W($bits(dispatcher_authority_t))) inst_dispatcher_authority (
        .aclk(aclk), .d(dispatcher_authority_d), .q(dispatcher_authority));
    // Fences are pipeline registers (announced one cycle before the
    // request is accepted), never the control target's state decode.
    assign configuration_request_fence = pipeline_request_fence;
    assign correction_start_fence = configuration_request_fence ||
        dispatcher_configuration_reserved || pipeline_start_fence;
    assign configuration_safe =
        (dispatcher_route_config.op != 4'd0 ||
         dispatcher_route_config.table_nonempty || !legacy_boundary_busy) &&
        (correction_ownership.validation_active ||
                                (!passthrough_record_active &&
                                 (configuration_request_fence ||
                                  !host_in_s_valid[0]) &&
                                 !passthrough_correction_active &&
                                 (configuration_request_fence ||
                                  !return_raw_valid[0])));

    // Mutating requests already fence new record starts. Sample the complete
    // legacy/buffer fence before the dispatcher's independent grant stage;
    // keep the wide slot-accounting reduction off management register enables.
    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush || !configuration_request_fence)
            configuration_safe_registered <= 1'b0;
        else
            configuration_safe_registered <= configuration_safe;
    end

    qshell_route_dispatcher #(
        .SERVICE_SLOTS(N_REGIONS),
        .KEEP_SUMMARY_INPUT(1'b1)
    ) inst_route_dispatcher (
        .aclk(aclk),
        .aresetn(dispatcher_aresetn),
        .route_config(dispatcher_route_config),
        .correction_ownership(correction_ownership),
        .service_state_valid(dispatcher_authority.state_valid),
        .service_endpoint_id(dispatcher_authority.endpoint_id),
        .service_available(dispatcher_authority.available),
        .service_quarantined(dispatcher_authority.quarantined),
        .service_generation(dispatcher_authority.generation),
        .service_scheduler_configured(dispatcher_authority.scheduler_configured),
        .service_scheduler_shared(dispatcher_authority.scheduler_shared),
        .service_scheduler_max_streams(dispatcher_authority.scheduler_max_streams),
        .service_scheduler_max_records(dispatcher_authority.scheduler_max_records),
        .service_scheduler_max_record_beats(
            dispatcher_authority.scheduler_max_record_beats),
        .route_occupancy(admission_route_occupancy),
        .scheduler_route_idle(scheduler_route_idle),
        .retirement_safe(retirement_safe_q),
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
        .quiesced(dispatcher_authority.quiesced),
        .configuration_safe(configuration_safe_registered),
        .s_tdata(host_in_s_data[0]),
        .s_tkeep(host_in_s_keep[0]),
        .s_tkeep_bytes(host_in_s_keep_summary[0][6:0]),
        .s_tkeep_contiguous(host_in_s_keep_summary[0][7]),
        .s_tlast(host_in_s_last[0]),
        .s_tvalid(host_in_s_valid[0] &&
                  (correction_ownership.validation_active ||
                   dispatcher_ingress_drain_active) &&
                  (!configuration_request_fence ||
                   dispatcher_ingress_packet_active)),
        .s_tready(dispatcher_s_ready),
        .ingress_drain_active(dispatcher_ingress_drain_active),
        .ingress_packet_active(dispatcher_ingress_packet_active),
        .configuration_reserved(dispatcher_configuration_reserved),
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

    // A balanced, narrow count tree ends at a register. Reserve immediately
    // while an admitted record changes the count; release only after a complete
    // post-transfer sample. Delayed decreases are conservative for admission.
    for (genvar route = 0; route < 4; route++) begin : occupancy_accounting
        assign occupancy_tree[route][OCC_LEAVES] = OCC_W'(scheduler_route_occupancy_raw[route]);
        for (genvar leaf = 1; leaf < OCC_LEAVES; leaf++) begin : leaves
            if (leaf <= N_REGIONS)
                assign occupancy_tree[route][OCC_LEAVES + leaf] =
                    OCC_W'(request_complete_records[leaf - 1][route]);
            else
                assign occupancy_tree[route][OCC_LEAVES + leaf] = '0;
        end
        for (genvar node = 1; node < OCC_LEAVES; node++) begin : reduce_counts
            assign occupancy_tree[route][node] = occupancy_tree[route][2*node] +
                                                 occupancy_tree[route][2*node+1];
        end
        // Admission counts every record the dispatcher has handed on but the
        // registered scheduler count does not yet include. The scheduler
        // counts a record two cycles after its last beat enters it, and the
        // registered copy one cycle later, so a record leaves the in-flight
        // count exactly when the registered count includes it. A stale low
        // count would admit a record the scheduler cannot hold; the
        // dispatcher would then wait for decoder progress while the decoder
        // waits for correction acceptance, which needs an idle dispatcher.
        assign admission_route_occupancy[route] =
            scheduler_route_occupancy[route] + 32'(occupancy_inflight[route]);
        assign scheduler_route_idle[route] = scheduler_route_idle_q[route] &&
                                            !route_idle_reservation[route];
        for (genvar slot = 0; slot < N_REGIONS; slot++) begin : route_clear_inputs
            assign request_busy_by_route[route][slot] = request_busy_routes[slot][route];
            assign request_capture_by_route[route][slot] = host_in_m_valid[slot] &&
                host_in_m_ready[slot] && !request_legacy[slot] && request_route[slot] == route;
        end
        always_ff @(posedge aclk) begin
            if (!service_aresetn || scheduler_flush || (|request_capture_by_route[route]))
                request_route_clear[route] <= 1'b0;
            else
                request_route_clear[route] <= !(|request_busy_by_route[route]);
        end
        always_ff @(posedge aclk) begin
            if (!service_aresetn || scheduler_flush) begin
                occupancy_inflight[route] <= '0;
                occupancy_settle_q[route] <= 1'b0;
            end else begin
                occupancy_settle_q[route] <= occupancy_settle[route];
                case ({dispatcher_m_valid && dispatcher_m_ready && !dispatcher_record_open &&
                           dispatcher_route_slot == route,
                       occupancy_settle_q[route]})
                    2'b10: occupancy_inflight[route] <= occupancy_inflight[route] + 1'b1;
                    2'b01: occupancy_inflight[route] <= occupancy_inflight[route] - 1'b1;
                    default: ;
                endcase
            end
        end
        always_ff @(posedge aclk) begin
            if (!service_aresetn || scheduler_flush) begin
                scheduler_route_occupancy[route] <= '0;
                occupancy_reservation[route] <= 1'b0;
                occupancy_settle[route] <= 1'b0;
                route_idle_reservation[route] <= 1'b0;
                scheduler_route_idle_q[route] <= 1'b1;
                dispatch_token_route_busy_q[route] <= 1'b0;
            end else begin
                scheduler_route_idle_q[route] <= scheduler_route_idle_raw[route];
                dispatch_token_route_busy_q[route] <= dispatch_token_route_busy[route];
                scheduler_route_occupancy[route] <= 32'(occupancy_tree[route][1]);
                occupancy_settle[route] <= dispatch_token_valid && dispatch_token_ready &&
                    dispatch_token_out.route == route && dispatch_token_out.last;
                // Every record in the dispatch token cut ends with a last
                // beat that settles again, so a busy cut only defers release.
                if (occupancy_settle[route] && !dispatch_token_route_busy[route])
                    occupancy_reservation[route] <= 1'b0;
                if (scheduler_route_idle_q[route] && request_route_clear[route] &&
                    !dispatch_token_route_busy[route] &&
                    !dispatch_token_route_busy_q[route])
                    route_idle_reservation[route] <= 1'b0;
                if (dispatcher_m_valid && dispatcher_m_ready && dispatcher_route_slot == route) begin
                    occupancy_reservation[route] <= 1'b1;
                    route_idle_reservation[route] <= 1'b1;
                end
            end
        end
    end
    assign legacy_boundary_busy = (|request_legacy_busy) || (|return_legacy_busy) ||
                                  (|return_drain_legacy);
    // High in the cycle in which reset_generation has advanced.
    always_ff @(posedge aclk)
        scheduler_flush <= flush_source;

    // Record boundary of the dispatcher output, for admission accounting.
    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush)
            dispatcher_record_open <= 1'b0;
        else if (dispatcher_m_valid && dispatcher_m_ready)
            dispatcher_record_open <= !dispatcher_m_last;
    end

    // Dispatch token: the dispatcher's output is registered before the
    // scheduler, so scheduler enables never see dispatcher route tables
    // combinationally (+1 request cycle, independent of N_REGIONS).
    typedef struct packed {
        logic [AXI_DATA_BITS-1:0] data;
        logic [AXI_DATA_BITS/8-1:0] keep;
        logic last;
        logic [31:0] route;
        logic [31:0] service;
        logic [31:0] generation;
    } dispatch_token_t;
    dispatch_token_t dispatch_token_in, dispatch_token_out;
    dispatch_token_t [1:0] dispatch_token_entries;
    logic [1:0] dispatch_token_entry_valid;
    logic dispatch_token_valid, dispatch_token_ready;
    logic [3:0] dispatch_token_route_busy;
    always_comb begin
        dispatch_token_in.data = dispatcher_m_data;
        dispatch_token_in.keep = dispatcher_m_keep;
        dispatch_token_in.last = dispatcher_m_last;
        dispatch_token_in.route = dispatcher_route_slot;
        dispatch_token_in.service = dispatcher_service_slot;
        dispatch_token_in.generation = dispatcher_service_generation;
        dispatch_token_route_busy = '0;
        for (int entry = 0; entry < 2; entry++)
            if (dispatch_token_entry_valid[entry] && dispatch_token_entries[entry].route < 4)
                dispatch_token_route_busy[dispatch_token_entries[entry].route[1:0]] = 1'b1;
    end
    qshell_token_cut #(.W($bits(dispatch_token_t))) inst_dispatch_token (
        .aclk(aclk), .aresetn(scheduler_aresetn), .flush(scheduler_block_flush),
        .s_data(dispatch_token_in), .s_valid(dispatcher_m_valid), .s_ready(dispatcher_m_ready),
        .m_data(dispatch_token_out), .m_valid(dispatch_token_valid), .m_ready(dispatch_token_ready),
        .entry_valid(dispatch_token_entry_valid), .entry_data(dispatch_token_entries)
    );

    qshell_record_scheduler #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .ROUTE_SLOTS(4),
        .SERVICE_SLOTS(N_REGIONS),
        .QUEUE_DEPTH(8),
        .MAX_RECORD_BEATS(65)
    ) inst_record_scheduler (
        .aclk(aclk),
        .aresetn(scheduler_aresetn),
        .flush(scheduler_block_flush),
        .route_enabled(scheduler_route_enabled),
        .route_queue_limit(scheduler_route_queue_limit),
        .service_shared(service_scheduler_configured & service_scheduler_shared),
        .service_available(service_available & {N_REGIONS{!quiesced}}),
        .service_generation(service_generation),
        .route_occupancy(scheduler_route_occupancy_raw),
        .route_idle(scheduler_route_idle_raw),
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
        .s_route_slot(dispatch_token_out.route),
        .s_service_slot(dispatch_token_out.service),
        .s_service_generation(dispatch_token_out.generation),
        .s_tdata(dispatch_token_out.data),
        .s_tkeep(dispatch_token_out.keep),
        .s_tlast(dispatch_token_out.last),
        .s_tvalid(dispatch_token_valid),
        .s_tready(dispatch_token_ready),
        .m_tdata(scheduler_m_data),
        .m_tkeep(scheduler_m_keep),
        .m_tlast(scheduler_m_last),
        .m_tvalid(scheduler_m_valid),
        .m_route_slot(scheduler_m_route_slot),
        .m_tready(scheduler_m_ready)
    );

    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : residual_forwarding
        if (RESIDUAL_FORWARDING) begin : stage
            logic stage_aresetn, stage_flush;
            logic [31:0] observed_generation;
            qshell_control_copy inst_reset_copy (
                .aclk(aclk), .d(reset_stage_n), .q(stage_aresetn));
            qshell_control_copy inst_flush_copy (
                .aclk(aclk), .d(flush_source), .q(stage_flush));
            always_ff @(posedge aclk)
                observed_generation <= service_generation[slot];
            qshell_residual_syndrome_apply inst_apply (
                .aclk(aclk), .aresetn(stage_aresetn),
                .invalidate(stage_flush || slot_decoupled_q[slot] ||
                            observed_generation != service_generation[slot]),
                .s_tdata(scheduler_m_data[slot]), .s_tkeep(scheduler_m_keep[slot]),
                .s_tlast(scheduler_m_last[slot]), .s_tvalid(scheduler_m_valid[slot]),
                .s_tready(scheduler_m_ready[slot]),
                .m_tdata(slot_request_data[slot]), .m_tkeep(slot_request_keep[slot]),
                .m_tlast(slot_request_last[slot]), .m_tvalid(slot_request_valid[slot]),
                .m_tready(slot_request_ready[slot]),
                .view_context_id(residual_view_context_id[slot]),
                .view_enabled(residual_view_enabled[slot]),
                .view_slot(residual_view_slot[slot]),
                .view_state(residual_view_state[slot]),
                .view_window_round(residual_view_window_round[slot]),
                .view_ready(residual_view_ready[slot]),
                .view_count(residual_view_count[slot]),
                .view_indices(residual_view_indices[slot]),
                .view_masks(residual_view_masks[slot]),
                .claim_valid(residual_claim_valid[slot]),
                .claim_slot(residual_claim_slot[slot]),
                .claim_state(residual_claim_state[slot]),
                .claim_round(residual_claim_round[slot]),
                .claim_granted(residual_claim_granted[slot]),
                .held(residual_held[slot]),
                .applied(residual_applied[slot])
            );
        end else begin : direct
            assign slot_request_data[slot] = scheduler_m_data[slot];
            assign slot_request_keep[slot] = scheduler_m_keep[slot];
            assign slot_request_last[slot] = scheduler_m_last[slot];
            assign slot_request_valid[slot] = scheduler_m_valid[slot];
            assign scheduler_m_ready[slot] = slot_request_ready[slot];
            assign residual_view_context_id[slot] = '0;
            assign residual_view_window_round[slot] = '0;
            assign residual_claim_valid[slot] = 1'b0;
            assign residual_claim_slot[slot] = '0;
            assign residual_claim_state[slot] = '0;
            assign residual_claim_round[slot] = '0;
            assign residual_held[slot] = 1'b0;
            assign residual_applied[slot] = 1'b0;
        end
    end

    always_comb begin : ingress_slot_steering
        for (int slot = 0; slot < N_REGIONS; slot++) begin
            host_in_s_ready[slot] = 1'b0;
            slot_request_ready[slot] = 1'b0;
            // Payload is not zeroed while invalid: only valid gates it, so
            // the mode logic never reaches the request-cut payload pins.
            host_in_m_data[slot] = slot_request_data[slot];
            host_in_m_keep[slot] = slot_request_keep[slot];
            host_in_m_last[slot] = slot_request_last[slot];
            host_in_m_valid[slot] = 1'b0;
            request_route[slot] = '0;
            request_legacy[slot] = 1'b0;
        end

        if (correction_ownership.validation_active ||
            dispatcher_ingress_drain_active) begin
            host_in_s_ready[0] = dispatcher_s_ready;
            for (int slot = 0; slot < N_REGIONS; slot++) begin
                host_in_m_valid[slot] = slot_request_valid[slot];
                request_route[slot] = scheduler_m_route_slot[slot];
                slot_request_ready[slot] = host_in_m_ready[slot];
            end
        end else if (zero_usable_ingress &&
                     (!configuration_request_fence ||
                      passthrough_record_active)) begin
            host_in_s_ready[0] = host_in_m_ready[0];
            host_in_m_valid[0] = host_in_s_valid[0];
            request_legacy[0] = 1'b1;
        end
        // Slot 0 payload source: the passthrough stream whenever the
        // dispatcher path is not selected (valid decides whether it is used).
        if (!(correction_ownership.validation_active ||
              dispatcher_ingress_drain_active)) begin
            host_in_m_data[0] = host_in_s_data[0];
            host_in_m_keep[0] = host_in_s_keep[0];
            host_in_m_last[0] = host_in_s_last[0];
        end
    end

    always_ff @(posedge aclk) begin
        if (!service_aresetn) begin
            passthrough_record_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_record_active <= 1'b0;
        end else if (host_in_s_valid[0] && host_in_s_ready[0]) begin
            passthrough_record_active <= !host_in_s_last[0];
        end
    end

    // Registered shared link after the physical-slot payload mux. Both its
    // upstream credit and downstream payload/authority are local registers.
    qshell_stream_skid_stage #(.RECORD_LOCK(1'b1), .CAPTURE_METADATA(1'b1),
                               .STALE_FLUSH(1'b0), .ROUTE_SLOTS(N_REGIONS))
        inst_correction_merge_cut (
        .aclk(aclk), .aresetn(return_aresetn),
        .invalidate(return_flush),
        .service_generation(correction_input_generation),
        .service_endpoint(correction_merge_endpoint),
        .s_endpoint(return_endpoint[correction_selected_slot]),
        .s_generation(return_generation[correction_selected_slot]),
        .s_data(correction_merge_data), .s_keep(correction_merge_keep),
        .s_last(correction_merge_last),
        .s_route((N_REGIONS <= 1 ? 1 : $clog2(N_REGIONS))'(correction_selected_slot)),
        .s_legacy(1'b0), .s_valid(correction_merge_valid), .s_ready(correction_merge_ready),
        .m_data(correction_input_data), .m_keep(correction_input_keep),
        .m_last(correction_input_last), .m_valid(correction_input_valid),
        .m_ready(correction_s_ready), .m_endpoint(correction_input_endpoint),
        .m_generation(correction_captured_generation), .m_route(correction_merge_slot),
        .m_legacy(), .empty(correction_merge_empty), .busy_routes(),
        .complete_records(), .legacy_busy()
    );

    // The validator sees the selected slot's authority through registers:
    // a generation or decouple change reaches it one cycle after publication,
    // like every other per-slot authority copy, instead of through the slot
    // selection and the selected slot's live state in one cycle.
    logic validator_producer_invalidated;
    logic [31:0] validator_service_generation;
    always_ff @(posedge aclk) begin
        validator_producer_invalidated <= correction_selected_valid &&
            slot_decoupled_q[correction_selected_slot];
        validator_service_generation <= correction_input_generation;
    end

    qshell_correction_router #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8),
        .PACKED_HOST_RETURN(PACKED_HOST_RETURN_CAPABLE),
        .BUFFERED_PRODUCER_METADATA(1'b1),
        .EXTERNAL_PACKET_DRAIN(1'b1),
        .ROUTE_SLOTS(4),
        .SERVICE_SLOTS(N_REGIONS)
    ) inst_correction_validator (
        .aclk(aclk),
        .aresetn(validator_aresetn),
        .flush(validator_flush),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(correction_input_endpoint),
        .physical_producer_generation(correction_captured_generation),
        .physical_producer_invalidated(validator_producer_invalidated),
        .service_generation(validator_service_generation),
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
        .return_drain_active(correction_return_drain_active),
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

    if (SLOT_TRACE_ENABLE) begin : slot_trace_observer_gen
        for (genvar trace_slot = 0; trace_slot < N_REGIONS; trace_slot++) begin : inputs
            // Observed where the shared service hands a request to the
            // slot link and takes a raw return beat from it.
            assign slot_trace_request_accept[trace_slot] =
                stream_array_adapter[trace_slot].request_send;
            assign slot_trace_request_last[trace_slot] =
                stream_array_adapter[trace_slot].request_cut_last;
            assign slot_trace_correction_accept[trace_slot] =
                return_raw_valid[trace_slot] && return_raw_ready[trace_slot];
            assign slot_trace_request_data[trace_slot] =
                stream_array_adapter[trace_slot].request_cut_data;
            assign slot_trace_request_keep[trace_slot] =
                stream_array_adapter[trace_slot].request_cut_keep;
            assign slot_trace_correction_last_accept[trace_slot] =
                return_raw_valid[trace_slot] && return_raw_ready[trace_slot] &&
                return_raw_last[trace_slot];
        end

        always_ff @(posedge aclk) begin
            if (!service_aresetn)
                slot_trace_reset_generation <= reset_generation;
            else
                slot_trace_reset_generation <= reset_generation;
        end
        assign slot_trace_clear_effective = slot_trace_clear ||
            (reset_generation != slot_trace_reset_generation);

        qshell_slot_boundary_trace #(
            .SLOT_COUNT(N_REGIONS),
            .CAPACITY(16),
            .FIFO_MODE(SLOT_TRACE_FIFO)
        ) inst_slot_boundary_trace (
            .aclk(aclk),
            .aresetn(service_aresetn),
            .request_accept(slot_trace_request_accept),
            .request_last(slot_trace_request_last),
            .request_data(slot_trace_request_data),
            .request_keep(slot_trace_request_keep),
            .correction_accept(slot_trace_correction_accept),
            .correction_last_accept(slot_trace_correction_last_accept),
            .correction_data(return_raw_data),
            .correction_keep(return_raw_keep),
            .endpoint_id(service_endpoint_id),
            .owner_generation(service_generation),
            .telemetry_cycle(telemetry_cycle),
            .clear(slot_trace_clear_effective),
            .arm(slot_trace_arm),
            .freeze(slot_trace_freeze),
            .read_request(slot_trace_read_request),
            .read_index(slot_trace_read_index),
            .enabled(slot_trace_enabled),
            .frozen(slot_trace_frozen),
            .epoch(slot_trace_epoch),
            .count(slot_trace_count),
            .overflow(slot_trace_overflow),
            .invalid(slot_trace_invalid),
            .read_valid(slot_trace_read_valid),
            .read_record(slot_trace_read_record)
        );
    end else begin : slot_trace_disabled
        assign slot_trace_enabled = 1'b0;
        assign slot_trace_frozen = 1'b0;
        assign slot_trace_epoch = '0;
        assign slot_trace_count = '0;
        assign slot_trace_overflow = 1'b0;
        assign slot_trace_invalid = 1'b0;
        assign slot_trace_read_valid = 1'b0;
        assign slot_trace_read_record = '0;
    end

    always_ff @(posedge aclk)
        retirement_safe_q <= correction_router_idle && frame_idle &&
                             correction_merge_empty && (&return_empty) &&
                             (&return_rx_empty) && !(|return_raw_drain);

    qshell_pauli_frame_commit #(
        .RESIDUAL_FORWARDING(RESIDUAL_FORWARDING),
        .RESIDUAL_PORTS(N_REGIONS)
    ) inst_pauli_frame_commit (
        .aclk(aclk),
        .aresetn(frame_aresetn),
        .flush(frame_flush),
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
        .m_tready(host_out_m_ready[0]),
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
        .idle(frame_idle),
        .residual_view_context_id(residual_view_context_id),
        .residual_view_enabled(residual_view_enabled),
        .residual_view_slot(residual_view_slot),
        .residual_view_state(residual_view_state),
        .residual_view_window_round(residual_view_window_round),
        .residual_view_ready(residual_view_ready),
        .residual_view_count(residual_view_count),
        .residual_view_indices(residual_view_indices),
        .residual_view_masks(residual_view_masks),
        .residual_claim_valid(residual_claim_valid),
        .residual_claim_slot(residual_claim_slot),
        .residual_claim_state(residual_claim_state),
        .residual_claim_round(residual_claim_round),
        .residual_claim_granted(residual_claim_granted),
        .residual_commit_valid(residual_commit_valid)
    );

    function automatic logic [511:0] packed_tail_data(
        input logic [511:0] data,
        input logic [63:0] keep
    );
        logic [511:0] result;
        begin
            result = '0;
            for (int byte_index = 0; byte_index < 64; byte_index++) begin
                if (keep[byte_index])
                    result[byte_index * 8 +: 8] = data[byte_index * 8 +: 8];
            end
            packed_tail_data = result;
        end
    endfunction

    always_comb begin : correction_slot_arbitration
        correction_selected_slot = correction_source_active ?
            correction_source_slot : correction_pending_slot;
        correction_selected_valid = correction_source_active || correction_selection_pending;

        correction_merge_data = '0;
        correction_merge_keep = '0;
        correction_merge_last = 1'b0;
        correction_merge_valid = 1'b0;
        correction_merge_endpoint = '0;
        correction_input_generation = '0;
        for (int slot = 0; slot < N_REGIONS; slot++) begin
            host_out_s_ready[slot] = 1'b0;
            host_out_m_data[slot] = '0;
            host_out_m_keep[slot] = '0;
            host_out_m_last[slot] = 1'b0;
            host_out_m_valid[slot] = 1'b0;
            if ((correction_ownership.validation_active ||
                 correction_return_drain_active) &&
                correction_selected_valid && correction_selected_slot == slot) begin
                correction_merge_data = host_out_s_data[slot];
                correction_merge_keep = host_out_s_keep[slot];
                correction_merge_last = host_out_s_last[slot];
                // Already captured returns must drain across a management
                // fence; only new physical first beats are fenced at the cut.
                if (!return_legacy[slot] && !correction_source_record_ended) begin
                    correction_merge_valid = host_out_s_valid[slot];
                    host_out_s_ready[slot] = correction_merge_ready;
                end
                correction_merge_endpoint = service_endpoint_id[slot];
                correction_input_generation = service_generation[slot];
            end
        end

        if (correction_ownership.validation_active) begin
            host_out_m_data[0] = frame_m_data;
            host_out_m_keep[0] = frame_m_keep;
            host_out_m_last[0] = frame_m_last;
            host_out_m_valid[0] = frame_m_valid;
        end else if (!correction_return_drain_active && zero_usable_egress &&
                     return_legacy[0]) begin
            host_out_s_ready[0] = host_out_m_ready[0];
            host_out_m_data[0] = PACKED_HOST_RETURN_CAPABLE
                                    ? packed_tail_data(host_out_s_data[0],
                                                       host_out_s_keep[0])
                                    : host_out_s_data[0];
            host_out_m_keep[0] = PACKED_HOST_RETURN_CAPABLE
                                     ? '1
                                     : host_out_s_keep[0];
            host_out_m_last[0] = host_out_s_last[0];
            host_out_m_valid[0] = host_out_s_valid[0];
        end
    end

    // Parallel request vector, balanced preferred/wrap trees, registered RR
    // grant. Acquisition is one grant cycle independent of slot count; tree
    // logic depth is logarithmic, with no serial probing or ready chain.
    for (genvar leaf = 0; leaf < RETURN_LEAVES; leaf++) begin : return_requests
        if (leaf < N_REGIONS) begin
            assign return_wrap_tree[RETURN_LEAVES + leaf] = {
                host_out_s_valid[leaf] && !return_legacy[leaf], RETURN_INDEX_W'(leaf)};
            assign return_priority_tree[RETURN_LEAVES + leaf] = {
                host_out_s_valid[leaf] && !return_legacy[leaf] &&
                    RETURN_INDEX_W'(leaf) > correction_rr_cursor, RETURN_INDEX_W'(leaf)};
        end else begin
            assign return_wrap_tree[RETURN_LEAVES + leaf] = '0;
            assign return_priority_tree[RETURN_LEAVES + leaf] = '0;
        end
    end
    for (genvar node = 1; node < RETURN_LEAVES; node++) begin : return_grant_tree
        assign return_wrap_tree[node] = return_wrap_tree[2*node][RETURN_INDEX_W] ?
            return_wrap_tree[2*node] : return_wrap_tree[2*node+1];
        assign return_priority_tree[node] = return_priority_tree[2*node][RETURN_INDEX_W] ?
            return_priority_tree[2*node] : return_priority_tree[2*node+1];
    end
    assign correction_candidate_valid = return_wrap_tree[1][RETURN_INDEX_W];
    assign correction_candidate_slot = 32'(return_priority_tree[1][RETURN_INDEX_W] ?
        return_priority_tree[1][RETURN_INDEX_W-1:0] : return_wrap_tree[1][RETURN_INDEX_W-1:0]);
    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush)
            correction_rr_cursor <= RETURN_INDEX_W'(N_REGIONS - 1);
        else if (!correction_source_active && !correction_selection_pending && correction_candidate_valid)
            correction_rr_cursor <= RETURN_INDEX_W'(correction_candidate_slot);
    end
    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush) begin
            correction_selection_pending <= 1'b0;
            correction_pending_slot <= '0;
        end else if (!correction_ownership.validation_active &&
                     !correction_return_drain_active) begin
            correction_selection_pending <= 1'b0;
        end else if (correction_selection_pending) begin
            if ((!host_out_s_valid[correction_pending_slot] && correction_merge_empty) ||
                (correction_input_valid && correction_s_ready))
                correction_selection_pending <= 1'b0;
        end else if (!correction_source_active && correction_candidate_valid) begin
            correction_selection_pending <= 1'b1;
            correction_pending_slot <= correction_candidate_slot;
        end
    end

    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush) begin
            correction_source_active <= 1'b0;
            correction_source_record_ended <= 1'b0;
            correction_source_slot <= '0;
        end else if (correction_source_active &&
                     correction_return_drain_active) begin
            if (correction_input_valid && correction_s_ready &&
                correction_input_last) begin
                correction_source_active <= 1'b0;
                correction_source_record_ended <= 1'b0;
                correction_source_slot <= '0;
            end
        end else if (!correction_ownership.validation_active) begin
            correction_source_active <= 1'b0;
            correction_source_record_ended <= 1'b0;
            correction_source_slot <= '0;
        end else if (!correction_source_active && correction_input_valid &&
                     correction_s_ready) begin
            correction_source_active <= 1'b1;
            correction_source_record_ended <= correction_input_last;
            correction_source_slot <= correction_selected_slot;
        end else if (correction_source_active && correction_input_valid &&
                     correction_s_ready && correction_input_last) begin
            correction_source_record_ended <= 1'b1;
        end else if (correction_source_active &&
                     correction_ownership.validator_idle &&
                     correction_source_record_ended) begin
            correction_source_active <= 1'b0;
            correction_source_record_ended <= 1'b0;
            correction_source_slot <= '0;
        end
    end

    always_ff @(posedge aclk) begin
        if (!service_aresetn || scheduler_flush) begin
            passthrough_correction_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            passthrough_correction_active <= 1'b0;
        end else if (return_raw_valid[0] &&
                     return_raw_ready[0] && !return_raw_drain[0]) begin
            passthrough_correction_active <= !return_raw_last[0];
        end
    end

    initial begin
        if (N_REGIONS < 1)
            $fatal(1, "QShell requires at least one application region");
        if (AXI_DATA_BITS != 512)
            $fatal(1, "QShell requires a 512-bit stream");
    end
endmodule

module qshell_dynamic_service_fifo (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_dynamic_service #(
        .SLOT_TRACE_ENABLE(1'b1),
        .SLOT_TRACE_FIFO(1'b1)
    ) inst_dynamic_service (
        .s_axi_ctrl(s_axi_ctrl),
        .s_axis_host_in(s_axis_host_in),
        .m_axis_host_in(m_axis_host_in),
        .s_axis_host_out(s_axis_host_out),
        .m_axis_host_out(m_axis_host_out),
        .s_slot_decoupled(s_slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );
endmodule

// Service top with residual-syndrome forwarding between decoding windows.
module qshell_dynamic_service_residual_forwarding (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_dynamic_service #(
        .RESIDUAL_FORWARDING(1'b1)
    ) inst_dynamic_service (
        .s_axi_ctrl(s_axi_ctrl),
        .s_axis_host_in(s_axis_host_in),
        .m_axis_host_in(m_axis_host_in),
        .s_axis_host_out(s_axis_host_out),
        .m_axis_host_out(m_axis_host_out),
        .s_slot_decoupled(s_slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );
endmodule
