`timescale 1ns / 1ps

module qshell_route_dispatcher_timing_top #(
    parameter int ROUTE_SLOTS = 4,
    parameter int SERVICE_SLOTS = 1,
    parameter int ERROR_CODE_COUNT = 66
) (
    input  logic aclk,
    input  logic aresetn,

    input  logic cfg_valid,
    output logic cfg_ready,
    input  logic [3:0] cfg_op,
    input  logic [31:0] cfg_capability_id,
    input  logic [31:0] cfg_context_id,
    input  logic [31:0] cfg_source_endpoint_id,
    input  logic [31:0] cfg_decoder_endpoint_id,
    input  logic [31:0] cfg_correction_endpoint_id,
    input  logic [31:0] cfg_syndrome_schema_id,
    input  logic [31:0] cfg_correction_schema_id,
    input  logic [31:0] cfg_initial_round_id,
    input  logic [31:0] cfg_initial_route_version,
    input  logic [31:0] cfg_output_window_rounds,
    input  logic [31:0] cfg_queue_limit_records,
    input  logic cfg_threshold_enabled,
    input  logic [63:0] cfg_maximum_round_trip_cycles,
    output logic cfg_response_valid,
    input  logic cfg_response_ready,
    output logic [15:0] cfg_result,
    output logic [31:0] cfg_read_context_id,
    output logic [31:0] cfg_read_source_endpoint_id,
    output logic [31:0] cfg_read_decoder_endpoint_id,
    output logic [31:0] cfg_read_correction_endpoint_id,
    output logic [31:0] cfg_read_syndrome_schema_id,
    output logic [31:0] cfg_read_correction_schema_id,
    output logic [31:0] cfg_read_expected_round_id,
    output logic [31:0] cfg_read_active_route_version,
    output logic [31:0] cfg_read_output_window_rounds,
    output logic [31:0] cfg_read_queue_limit_records,
    output logic cfg_read_pending_valid,
    output logic [31:0] cfg_read_pending_endpoint_id,
    output logic [31:0] cfg_read_pending_service_generation,
    output logic [7:0] cfg_read_pending_reason,
    output logic cfg_read_fallback_valid,
    output logic [31:0] cfg_read_fallback_endpoint_id,
    output logic [31:0] cfg_read_fallback_service_generation,
    output logic [7:0] cfg_read_last_commit_reason,
    output logic [31:0] cfg_read_last_commit_route_version,
    output logic [31:0] cfg_read_last_commit_endpoint_id,
    output logic [31:0] cfg_read_active_service_generation,
    output logic cfg_read_threshold_enabled,
    output logic [63:0] cfg_read_maximum_round_trip_cycles,
    output logic cfg_table_nonempty,
    output logic [31:0] cfg_summary_capability_id,
    output logic [31:0] cfg_summary_route_version,

    input  logic ownership_query_valid,
    input  logic [31:0] ownership_query_capability_id,
    input  logic [31:0] ownership_query_round_id,
    output logic ownership_route_found,
    output logic ownership_owner_found,
    output logic [31:0] ownership_route_slot,
    output logic [31:0] ownership_owner_slot,
    output logic [31:0] ownership_context_id,
    output logic [31:0] ownership_producer_endpoint_id,
    output logic [31:0] ownership_destination_endpoint_id,
    output logic [31:0] ownership_correction_schema_id,
    output logic [31:0] ownership_route_version,
    output logic [31:0] ownership_service_generation,
    output logic [31:0] ownership_service_slot,
    output logic [63:0] ownership_request_start_cycle,
    output logic [31:0] ownership_expected_sequence,
    output logic ownership_correction_closed,
    input  logic ownership_accept_valid,
    output logic ownership_accept_ready,
    input  logic [31:0] ownership_accept_route_slot,
    input  logic [31:0] ownership_accept_owner_slot,
    input  logic ownership_accept_end_of_round,
    input  logic ownership_validator_idle,
    output logic ownership_validation_active,

    input  logic [SERVICE_SLOTS-1:0] service_state_valid,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_endpoint_id,
    input  logic [SERVICE_SLOTS-1:0] service_available,
    input  logic [SERVICE_SLOTS-1:0] service_quarantined,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_generation,
    input  logic [SERVICE_SLOTS-1:0] service_scheduler_configured,
    input  logic [SERVICE_SLOTS-1:0] service_scheduler_shared,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_streams,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_records,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_record_beats,
    input  logic [ROUTE_SLOTS-1:0][31:0] route_occupancy,
    input  logic [ROUTE_SLOTS-1:0] scheduler_route_idle,
    input  logic retirement_safe,
    input  logic release_context_valid,
    input  logic [31:0] release_context_id,
    output logic release_context_ready,
    output logic release_context_permitted,
    output logic [ROUTE_SLOTS-1:0] scheduler_route_enabled,
    output logic [ROUTE_SLOTS-1:0][31:0] scheduler_route_queue_limit,
    output logic [ROUTE_SLOTS-1:0][31:0] telemetry_route_capability_id,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_route_overflow_attempts,
    input  logic [63:0] telemetry_cycle,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_samples,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_minimum,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_maximum,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_total,
    input  logic round_trip_event_valid,
    input  logic [31:0] round_trip_event_route_slot,
    input  logic [31:0] round_trip_event_route_version,
    input  logic [31:0] round_trip_event_service_generation,
    input  logic [63:0] round_trip_event_latency,
    output logic [ROUTE_SLOTS-1:0] route_health_event_valid,
    output logic [ROUTE_SLOTS-1:0][31:0] route_health_event_route_version,
    output logic [ROUTE_SLOTS-1:0][31:0] route_health_event_service_generation,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_observed_cycles,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_threshold_cycles,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_cycle,
    input  logic quiesced,
    input  logic configuration_safe,

    input  logic [511:0] s_tdata,
    input  logic [63:0] s_tkeep,
    input  logic s_tlast,
    input  logic s_tvalid,
    output logic s_tready,
    output logic [511:0] m_tdata,
    output logic [63:0] m_tkeep,
    output logic m_tlast,
    output logic m_tvalid,
    input  logic m_tready,
    output logic [31:0] m_service_slot,
    output logic [31:0] m_service_generation,
    output logic [31:0] m_route_slot,
    output logic error_valid,
    input  logic error_ready,
    output logic [15:0] error_code,
    output logic [31:0] error_capability_id,
    output logic [63:0] error_observed,
    output logic [63:0] error_expected,
    output logic [63:0] ingress_accepted,
    output logic [63:0] ingress_rejected,
    input  logic rejection_snapshot_capture,
    output logic rejection_snapshot_busy,
    output logic rejection_snapshot_done,
    input  logic [$clog2(ERROR_CODE_COUNT)-1:0] rejection_snapshot_read_index,
    output logic [63:0] rejection_snapshot_read_data,
    output logic [63:0] route_installs,
    output logic [63:0] route_commits,
    output logic [63:0] route_removals,
    output logic [63:0] threshold_crossings,
    output logic [6:0][63:0] route_change_reason_commits
);
    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();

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
    assign route_config.maximum_round_trip_cycles = cfg_maximum_round_trip_cycles;
    assign cfg_response_valid = route_config.response_valid;
    assign route_config.response_ready = cfg_response_ready;
    assign cfg_result = route_config.result;
    assign cfg_read_context_id = route_config.read_context_id;
    assign cfg_read_source_endpoint_id = route_config.read_source_endpoint_id;
    assign cfg_read_decoder_endpoint_id = route_config.read_decoder_endpoint_id;
    assign cfg_read_correction_endpoint_id = route_config.read_correction_endpoint_id;
    assign cfg_read_syndrome_schema_id = route_config.read_syndrome_schema_id;
    assign cfg_read_correction_schema_id = route_config.read_correction_schema_id;
    assign cfg_read_expected_round_id = route_config.read_expected_round_id;
    assign cfg_read_active_route_version = route_config.read_active_route_version;
    assign cfg_read_output_window_rounds = route_config.read_output_window_rounds;
    assign cfg_read_queue_limit_records = route_config.read_queue_limit_records;
    assign cfg_read_pending_valid = route_config.read_pending_valid;
    assign cfg_read_pending_endpoint_id = route_config.read_pending_endpoint_id;
    assign cfg_read_pending_service_generation = route_config.read_pending_service_generation;
    assign cfg_read_pending_reason = route_config.read_pending_reason;
    assign cfg_read_fallback_valid = route_config.read_fallback_valid;
    assign cfg_read_fallback_endpoint_id = route_config.read_fallback_endpoint_id;
    assign cfg_read_fallback_service_generation = route_config.read_fallback_service_generation;
    assign cfg_read_last_commit_reason = route_config.read_last_commit_reason;
    assign cfg_read_last_commit_route_version = route_config.read_last_commit_route_version;
    assign cfg_read_last_commit_endpoint_id = route_config.read_last_commit_endpoint_id;
    assign cfg_read_active_service_generation = route_config.read_active_service_generation;
    assign cfg_read_threshold_enabled = route_config.read_threshold_enabled;
    assign cfg_read_maximum_round_trip_cycles = route_config.read_maximum_round_trip_cycles;
    assign cfg_table_nonempty = route_config.table_nonempty;
    assign cfg_summary_capability_id = route_config.summary_capability_id;
    assign cfg_summary_route_version = route_config.summary_route_version;

    assign correction_ownership.query_valid = ownership_query_valid;
    assign correction_ownership.query_capability_id = ownership_query_capability_id;
    assign correction_ownership.query_round_id = ownership_query_round_id;
    assign ownership_route_found = correction_ownership.route_found;
    assign ownership_owner_found = correction_ownership.owner_found;
    assign ownership_route_slot = correction_ownership.route_slot;
    assign ownership_owner_slot = correction_ownership.owner_slot;
    assign ownership_context_id = correction_ownership.context_id;
    assign ownership_producer_endpoint_id = correction_ownership.producer_endpoint_id;
    assign ownership_destination_endpoint_id = correction_ownership.destination_endpoint_id;
    assign ownership_correction_schema_id = correction_ownership.correction_schema_id;
    assign ownership_route_version = correction_ownership.route_version;
    assign ownership_service_generation = correction_ownership.service_generation;
    assign ownership_service_slot = correction_ownership.service_slot;
    assign ownership_request_start_cycle = correction_ownership.request_start_cycle;
    assign ownership_expected_sequence = correction_ownership.expected_sequence;
    assign ownership_correction_closed = correction_ownership.correction_closed;
    assign correction_ownership.accept_valid = ownership_accept_valid;
    assign ownership_accept_ready = correction_ownership.accept_ready;
    assign correction_ownership.accept_route_slot = ownership_accept_route_slot;
    assign correction_ownership.accept_owner_slot = ownership_accept_owner_slot;
    assign correction_ownership.accept_end_of_round = ownership_accept_end_of_round;
    assign correction_ownership.validator_idle = ownership_validator_idle;
    assign ownership_validation_active = correction_ownership.validation_active;

    (* keep_hierarchy = "yes" *) qshell_route_dispatcher #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .ERROR_CODE_COUNT(ERROR_CODE_COUNT)
    ) dut (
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
        .route_occupancy(route_occupancy),
        .scheduler_route_idle(scheduler_route_idle),
        .retirement_safe(retirement_safe),
        .release_context_valid(release_context_valid),
        .release_context_id(release_context_id),
        .release_context_ready(release_context_ready),
        .release_context_permitted(release_context_permitted),
        .scheduler_route_enabled(scheduler_route_enabled),
        .scheduler_route_queue_limit(scheduler_route_queue_limit),
        .telemetry_route_capability_id(telemetry_route_capability_id),
        .telemetry_route_overflow_attempts(telemetry_route_overflow_attempts),
        .telemetry_cycle(telemetry_cycle),
        .telemetry_dispatch_latency_samples(telemetry_dispatch_latency_samples),
        .telemetry_dispatch_latency_minimum(telemetry_dispatch_latency_minimum),
        .telemetry_dispatch_latency_maximum(telemetry_dispatch_latency_maximum),
        .telemetry_dispatch_latency_total(telemetry_dispatch_latency_total),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency),
        .route_health_event_valid(route_health_event_valid),
        .route_health_event_route_version(route_health_event_route_version),
        .route_health_event_service_generation(route_health_event_service_generation),
        .route_health_event_observed_cycles(route_health_event_observed_cycles),
        .route_health_event_threshold_cycles(route_health_event_threshold_cycles),
        .route_health_event_cycle(route_health_event_cycle),
        .quiesced(quiesced),
        .configuration_safe(configuration_safe),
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
        .m_service_slot(m_service_slot),
        .m_service_generation(m_service_generation),
        .m_route_slot(m_route_slot),
        .error_valid(error_valid),
        .error_ready(error_ready),
        .error_code(error_code),
        .error_capability_id(error_capability_id),
        .error_observed(error_observed),
        .error_expected(error_expected),
        .ingress_accepted(ingress_accepted),
        .ingress_rejected(ingress_rejected),
        .rejection_snapshot_capture(rejection_snapshot_capture),
        .rejection_snapshot_busy(rejection_snapshot_busy),
        .rejection_snapshot_done(rejection_snapshot_done),
        .rejection_snapshot_read_index(rejection_snapshot_read_index),
        .rejection_snapshot_read_data(rejection_snapshot_read_data),
        .route_installs(route_installs),
        .route_commits(route_commits),
        .route_removals(route_removals),
        .threshold_crossings(threshold_crossings),
        .route_change_reason_commits(route_change_reason_commits)
    );
endmodule
