`timescale 1ns / 1ps

module qshell_correction_model_top (
    input  logic         aclk,
    input  logic         aresetn,

    input  logic         cfg_valid,
    output logic         cfg_ready,
    input  logic [3:0]   cfg_op,
    input  logic [31:0]  cfg_capability_id,
    input  logic [31:0]  cfg_context_id,
    input  logic [31:0]  cfg_source_endpoint_id,
    input  logic [31:0]  cfg_decoder_endpoint_id,
    input  logic [31:0]  cfg_correction_endpoint_id,
    input  logic [31:0]  cfg_syndrome_schema_id,
    input  logic [31:0]  cfg_correction_schema_id,
    input  logic [31:0]  cfg_initial_round_id,
    input  logic [31:0]  cfg_initial_route_version,
    input  logic [31:0]  cfg_output_window_rounds,
    input  logic [31:0]  cfg_queue_limit_records,
    output logic         cfg_response_valid,
    input  logic         cfg_response_ready,
    output logic [15:0]  cfg_result,

    input  logic [31:0]  service_endpoint_id,
    input  logic         service_available,
    input  logic         service_quarantined,
    input  logic [31:0]  service_generation,
    input  logic         release_valid,
    input  logic [31:0]  release_context,
    output logic         release_ready,
    output logic         release_permitted,

    input  logic [511:0] syndrome_s_data,
    input  logic [63:0]  syndrome_s_keep,
    input  logic         syndrome_s_last,
    input  logic         syndrome_s_valid,
    output logic         syndrome_s_ready,
    output logic [511:0] syndrome_m_data,
    output logic [63:0]  syndrome_m_keep,
    output logic         syndrome_m_last,
    output logic         syndrome_m_valid,
    input  logic         syndrome_m_ready,
    output logic         syndrome_error_valid,
    input  logic         syndrome_error_ready,
    output logic [15:0]  syndrome_error_code,
    output logic [63:0]  ingress_accepted,
    output logic [63:0]  ingress_rejected,
    output logic [63:0]  route_commits,

    input  logic [511:0] correction_s_data,
    input  logic [63:0]  correction_s_keep,
    input  logic         correction_s_last,
    input  logic         correction_s_valid,
    output logic         correction_s_ready,
    output logic [511:0] correction_m_data,
    output logic [63:0]  correction_m_keep,
    output logic         correction_m_last,
    output logic         correction_m_valid,
    input  logic         correction_m_ready,
    output logic         correction_error_valid,
    input  logic         correction_error_ready,
    output logic [15:0]  correction_error_code,
    output logic [31:0]  correction_error_capability_id,
    output logic [63:0]  correction_error_observed,
    output logic [63:0]  correction_error_expected,
    output logic [63:0]  corrections_accepted,
    output logic [63:0]  corrections_rejected,
    output logic         ownership_query_valid,
    output logic         ownership_response_valid
);
    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();
    assign ownership_query_valid = correction_ownership.query_valid;
    assign ownership_response_valid = correction_ownership.response_valid;
    logic [31:0] unused_syndrome_error_capability;
    logic [63:0] unused_syndrome_error_observed;
    logic [63:0] unused_syndrome_error_expected;
    logic [63:0] telemetry_cycle;
    logic round_trip_event_valid;
    logic [31:0] round_trip_event_route_slot;
    logic [31:0] round_trip_event_route_version;
    logic [31:0] round_trip_event_service_generation;
    logic [63:0] round_trip_event_latency;
    logic [31:0] correction_return_route_slot;
    logic [63:0] correction_input_complete_cycle;
    logic correction_m_valid_d;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            telemetry_cycle <= '0;
            correction_m_valid_d <= 1'b0;
        end else begin
            telemetry_cycle <= telemetry_cycle + 1'b1;
            correction_m_valid_d <= correction_m_valid;
        end
    end

    assign route_config.valid = cfg_valid;
    assign cfg_ready = route_config.ready;
    assign route_config.op = cfg_op;
    assign route_config.capability_id = cfg_capability_id;
    assign route_config.context_id = cfg_context_id;
    assign route_config.source_endpoint_id = cfg_source_endpoint_id;
    assign route_config.decoder_endpoint_id = cfg_decoder_endpoint_id;
    assign route_config.correction_endpoint_id = cfg_correction_endpoint_id;
    assign route_config.syndrome_schema_id = cfg_syndrome_schema_id;
    assign route_config.correction_schema_id = cfg_correction_schema_id;
    assign route_config.initial_round_id = cfg_initial_round_id;
    assign route_config.initial_route_version = cfg_initial_route_version;
    assign route_config.output_window_rounds = cfg_output_window_rounds;
    assign route_config.queue_limit_records = cfg_queue_limit_records;
    assign cfg_response_valid = route_config.response_valid;
    assign route_config.response_ready = cfg_response_ready;
    assign cfg_result = route_config.result;

    qshell_route_dispatcher #(
        .ROUTE_SLOTS(2),
        .MAX_RECORD_BEATS(4),
        .OWNERSHIP_SLOTS_PER_ROUTE(4)
    ) inst_dispatcher (
        .aclk(aclk),
        .aresetn(aresetn),
        .route_config(route_config),
        .correction_ownership(correction_ownership),
        .release_context_valid(release_valid),
        .release_context_id(release_context),
        .release_context_ready(release_ready),
        .release_context_permitted(release_permitted),
        .service_state_valid(1'b1),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(service_generation),
        .service_scheduler_configured(1'b0),
        .service_scheduler_shared(1'b0),
        .service_scheduler_max_streams(32'd1),
        .service_scheduler_max_records(32'd1),
        .service_scheduler_max_record_beats(32'd1),
        .route_occupancy('0),
        .scheduler_route_enabled(),
        .scheduler_route_queue_limit(),
        .telemetry_route_capability_id(),
        .telemetry_route_overflow_attempts(),
        .telemetry_cycle(telemetry_cycle),
        .telemetry_dispatch_latency_samples(),
        .telemetry_dispatch_latency_minimum(),
        .telemetry_dispatch_latency_maximum(),
        .telemetry_dispatch_latency_total(),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency),
        .route_health_event_valid(),
        .route_health_event_route_version(),
        .route_health_event_service_generation(),
        .route_health_event_observed_cycles(),
        .route_health_event_threshold_cycles(),
        .route_health_event_cycle(),
        .quiesced(1'b0),
        .configuration_safe(1'b1),
        .s_tdata(syndrome_s_data),
        .s_tkeep(syndrome_s_keep),
        .s_tlast(syndrome_s_last),
        .s_tvalid(syndrome_s_valid),
        .s_tready(syndrome_s_ready),
        .m_tdata(syndrome_m_data),
        .m_tkeep(syndrome_m_keep),
        .m_tlast(syndrome_m_last),
        .m_tvalid(syndrome_m_valid),
        .m_tready(syndrome_m_ready),
        .m_service_slot(),
        .m_service_generation(),
        .m_route_slot(),
        .error_valid(syndrome_error_valid),
        .error_ready(syndrome_error_ready),
        .error_code(syndrome_error_code),
        .error_capability_id(unused_syndrome_error_capability),
        .error_observed(unused_syndrome_error_observed),
        .error_expected(unused_syndrome_error_expected),
        .ingress_accepted(ingress_accepted),
        .ingress_rejected(ingress_rejected),
        .rejection_snapshot_capture(1'b0),
        .rejection_snapshot_busy(),
        .rejection_snapshot_done(),
        .rejection_snapshot_read_index('0),
        .rejection_snapshot_read_data(),
        .route_installs(),
        .route_commits(route_commits),
        .route_removals(),
        .threshold_crossings(),
        .route_change_reason_commits()
    );

    qshell_correction_router #(
        .MAX_RECORD_BEATS(4),
        .ROUTE_SLOTS(2),
        .SERVICE_SLOTS(1)
    ) inst_validator (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(1'b0),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(service_endpoint_id),
        .service_generation(service_generation),
        .telemetry_cycle(telemetry_cycle),
        .s_tdata(correction_s_data),
        .s_tkeep(correction_s_keep),
        .s_tlast(correction_s_last),
        .s_tvalid(correction_s_valid),
        .s_tready(correction_s_ready),
        .m_tdata(correction_m_data),
        .m_tkeep(correction_m_keep),
        .m_tlast(correction_m_last),
        .m_tvalid(correction_m_valid),
        .m_tready(correction_m_ready),
        .m_return_route_slot(correction_return_route_slot),
        .m_input_complete_cycle(correction_input_complete_cycle),
        .return_presented_valid(correction_m_valid && !correction_m_valid_d),
        .return_presented_route_slot(correction_return_route_slot),
        .return_presented_input_cycle(correction_input_complete_cycle),
        .error_valid(correction_error_valid),
        .error_ready(correction_error_ready),
        .error_code(correction_error_code),
        .error_capability_id(correction_error_capability_id),
        .error_observed(correction_error_observed),
        .error_expected(correction_error_expected),
        .corrections_accepted(corrections_accepted),
        .corrections_rejected(corrections_rejected),
        .rejection_snapshot_capture(1'b0),
        .rejection_snapshot_busy(),
        .rejection_snapshot_done(),
        .rejection_snapshot_read_index('0),
        .rejection_snapshot_read_data(),
        .route_return_latency_samples(),
        .route_return_latency_minimum(),
        .route_return_latency_maximum(),
        .route_return_latency_total(),
        .service_round_trip_latency_samples(),
        .service_round_trip_latency_minimum(),
        .service_round_trip_latency_maximum(),
        .service_round_trip_latency_total(),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency)
    );
endmodule
