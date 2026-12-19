`timescale 1ns / 1ps

module qshell_route_dispatcher_model_top (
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
    input  logic         cfg_threshold_enabled,
    input  logic [63:0]  cfg_maximum_round_trip_cycles,
    output logic         cfg_response_valid,
    input  logic         cfg_response_ready,
    output logic [15:0]  cfg_result,

    input  logic [31:0]  service_endpoint_id,
    input  logic         service_available,
    input  logic         service_quarantined,
    input  logic [31:0]  service_generation,
    input  logic [31:0]  fallback_service_endpoint_id,
    input  logic         fallback_service_available,
    input  logic         fallback_service_quarantined,
    input  logic [31:0]  fallback_service_generation,
    input  logic         health_event_valid,
    input  logic [31:0]  health_event_route_version,
    input  logic [31:0]  health_event_service_generation,
    input  logic [63:0]  health_event_latency,
    output logic [31:0]  cfg_read_active_endpoint,
    output logic [31:0]  cfg_read_active_version,
    output logic         cfg_read_pending_valid,
    output logic [7:0]   cfg_read_pending_reason,
    output logic         cfg_read_fallback_valid,
    output logic [7:0]   cfg_read_last_commit_reason,
    input  logic         quiesced,

    input  logic [511:0] s_tdata,
    input  logic [63:0]  s_tkeep,
    input  logic         s_tlast,
    input  logic         s_tvalid,
    output logic         s_tready,
    output logic [511:0] m_tdata,
    output logic [63:0]  m_tkeep,
    output logic         m_tlast,
    output logic         m_tvalid,
    input  logic         m_tready,

    output logic         error_valid,
    input  logic         error_ready,
    output logic [15:0]  error_code,
    output logic [31:0]  error_capability_id,
    output logic [63:0]  error_observed,
    output logic [63:0]  error_expected,
    output logic [63:0]  ingress_accepted,
    output logic [63:0]  ingress_rejected,
    output logic [63:0]  route_commits
);
    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();
    logic [63:0] telemetry_cycle;
    logic [1:0][31:0] service_endpoints;
    logic [1:0] service_availability;
    logic [1:0] service_quarantine;
    logic [1:0][31:0] service_generations;

    assign service_endpoints = {
        fallback_service_endpoint_id, service_endpoint_id};
    assign service_availability = {
        fallback_service_available, service_available};
    assign service_quarantine = {
        fallback_service_quarantined, service_quarantined};
    assign service_generations = {
        fallback_service_generation, service_generation};

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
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
    assign route_config.threshold_enabled = cfg_threshold_enabled;
    assign route_config.maximum_round_trip_cycles =
        cfg_maximum_round_trip_cycles;
    assign cfg_response_valid = route_config.response_valid;
    assign route_config.response_ready = cfg_response_ready;
    assign cfg_result = route_config.result;
    assign cfg_read_active_endpoint = route_config.read_decoder_endpoint_id;
    assign cfg_read_active_version = route_config.read_active_route_version;
    assign cfg_read_pending_valid = route_config.read_pending_valid;
    assign cfg_read_pending_reason = route_config.read_pending_reason;
    assign cfg_read_fallback_valid = route_config.read_fallback_valid;
    assign cfg_read_last_commit_reason = route_config.read_last_commit_reason;
    assign correction_ownership.query_valid = 1'b0;
    assign correction_ownership.query_capability_id = '0;
    assign correction_ownership.query_round_id = '0;
    assign correction_ownership.accept_valid = 1'b0;
    assign correction_ownership.accept_offered = 1'b0;
    assign correction_ownership.accept_route_slot = '0;
    assign correction_ownership.accept_owner_slot = '0;
    assign correction_ownership.accept_end_of_round = 1'b0;
    assign correction_ownership.validator_idle = 1'b1;

    qshell_route_dispatcher #(
        .ROUTE_SLOTS(4),
        .MAX_RECORD_BEATS(4),
        .SERVICE_SLOTS(2)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .route_config(route_config),
        .correction_ownership(correction_ownership),
        .service_state_valid(2'b11),
        .service_endpoint_id(service_endpoints),
        .service_available(service_availability),
        .service_quarantined(service_quarantine),
        .service_generation(service_generations),
        .service_scheduler_configured(2'b11),
        .service_scheduler_shared(2'b11),
        .service_scheduler_max_streams({32'd4, 32'd4}),
        .service_scheduler_max_records({32'd8, 32'd8}),
        .service_scheduler_max_record_beats({32'd4, 32'd4}),
        .route_occupancy('0),
        .retirement_safe(1'b1),
        .release_context_valid(1'b0),
        .release_context_id('0),
        .release_context_ready(),
        .release_context_permitted(),
        .scheduler_route_enabled(),
        .scheduler_route_queue_limit(),
        .telemetry_route_capability_id(),
        .telemetry_route_overflow_attempts(),
        .telemetry_cycle(telemetry_cycle),
        .telemetry_dispatch_latency_samples(),
        .telemetry_dispatch_latency_minimum(),
        .telemetry_dispatch_latency_maximum(),
        .telemetry_dispatch_latency_total(),
        .round_trip_event_valid(health_event_valid),
        .round_trip_event_route_slot(32'd0),
        .round_trip_event_route_version(health_event_route_version),
        .round_trip_event_service_generation(
            health_event_service_generation),
        .round_trip_event_latency(health_event_latency),
        .route_health_event_valid(),
        .route_health_event_route_version(),
        .route_health_event_service_generation(),
        .route_health_event_observed_cycles(),
        .route_health_event_threshold_cycles(),
        .route_health_event_cycle(),
        .quiesced(quiesced),
        .configuration_safe(1'b1),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tkeep_bytes('0),
        .s_tkeep_contiguous(1'b0),
        .s_tlast(s_tlast),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .ingress_drain_active(),
        .ingress_packet_active(),
        .configuration_reserved(),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .m_service_slot(),
        .m_service_generation(),
        .m_route_slot(),
        .error_valid(error_valid),
        .error_ready(error_ready),
        .error_code(error_code),
        .error_capability_id(error_capability_id),
        .error_observed(error_observed),
        .error_expected(error_expected),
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
endmodule
