`timescale 1ns / 1ps

module qshell_correction_router_timing_top #(
    parameter int ROUTE_SLOTS = 4,
    parameter int SERVICE_SLOTS = 1,
    parameter int ERROR_CODE_COUNT = 66
) (
    input  logic aclk,
    input  logic aresetn,
    input  logic flush,
    input  logic configuration_accept,

    output logic ownership_query_valid,
    output logic [31:0] ownership_query_capability_id,
    output logic [31:0] ownership_query_round_id,
    input  logic ownership_route_found,
    input  logic ownership_owner_found,
    input  logic [31:0] ownership_route_slot,
    input  logic [31:0] ownership_owner_slot,
    input  logic [31:0] ownership_context_id,
    input  logic [31:0] ownership_producer_endpoint_id,
    input  logic [31:0] ownership_destination_endpoint_id,
    input  logic [31:0] ownership_correction_schema_id,
    input  logic [31:0] ownership_route_version,
    input  logic [31:0] ownership_service_generation,
    input  logic [31:0] ownership_service_slot,
    input  logic [63:0] ownership_request_start_cycle,
    input  logic [31:0] ownership_expected_sequence,
    input  logic ownership_correction_closed,
    output logic ownership_accept_valid,
    input  logic ownership_accept_ready,
    output logic [31:0] ownership_accept_route_slot,
    output logic [31:0] ownership_accept_owner_slot,
    output logic ownership_accept_end_of_round,
    output logic ownership_validator_idle,
    input  logic ownership_validation_active,

    input  logic [31:0] physical_producer_endpoint_id,
    input  logic [31:0] service_generation,
    input  logic [63:0] telemetry_cycle,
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
    output logic [31:0] m_return_route_slot,
    output logic [63:0] m_input_complete_cycle,
    output logic idle,
    input  logic return_presented_valid,
    input  logic [31:0] return_presented_route_slot,
    input  logic [63:0] return_presented_input_cycle,
    output logic error_valid,
    input  logic error_ready,
    output logic [15:0] error_code,
    output logic [31:0] error_capability_id,
    output logic [63:0] error_observed,
    output logic [63:0] error_expected,
    output logic [63:0] corrections_accepted,
    output logic [63:0] corrections_rejected,
    input  logic rejection_snapshot_capture,
    output logic rejection_snapshot_busy,
    output logic rejection_snapshot_done,
    input  logic [$clog2(ERROR_CODE_COUNT)-1:0] rejection_snapshot_read_index,
    output logic [63:0] rejection_snapshot_read_data,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_samples,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_minimum,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_maximum,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_total,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_samples,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_minimum,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_maximum,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_total,
    output logic round_trip_event_valid,
    output logic [31:0] round_trip_event_route_slot,
    output logic [31:0] round_trip_event_route_version,
    output logic [31:0] round_trip_event_service_generation,
    output logic [63:0] round_trip_event_latency
);
    qshell_correction_ownership correction_ownership();

    assign ownership_query_valid = correction_ownership.query_valid;
    assign ownership_query_capability_id = correction_ownership.query_capability_id;
    assign ownership_query_round_id = correction_ownership.query_round_id;
    assign correction_ownership.route_found = ownership_route_found;
    assign correction_ownership.owner_found = ownership_owner_found;
    assign correction_ownership.route_slot = ownership_route_slot;
    assign correction_ownership.owner_slot = ownership_owner_slot;
    assign correction_ownership.context_id = ownership_context_id;
    assign correction_ownership.producer_endpoint_id = ownership_producer_endpoint_id;
    assign correction_ownership.destination_endpoint_id = ownership_destination_endpoint_id;
    assign correction_ownership.correction_schema_id = ownership_correction_schema_id;
    assign correction_ownership.route_version = ownership_route_version;
    assign correction_ownership.service_generation = ownership_service_generation;
    assign correction_ownership.service_slot = ownership_service_slot;
    assign correction_ownership.request_start_cycle = ownership_request_start_cycle;
    assign correction_ownership.expected_sequence = ownership_expected_sequence;
    assign correction_ownership.correction_closed = ownership_correction_closed;
    assign ownership_accept_valid = correction_ownership.accept_valid;
    assign correction_ownership.accept_ready = ownership_accept_ready;
    assign ownership_accept_route_slot = correction_ownership.accept_route_slot;
    assign ownership_accept_owner_slot = correction_ownership.accept_owner_slot;
    assign ownership_accept_end_of_round = correction_ownership.accept_end_of_round;
    assign ownership_validator_idle = correction_ownership.validator_idle;
    assign correction_ownership.validation_active = ownership_validation_active;

    (* keep_hierarchy = "yes" *) qshell_correction_router #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .ERROR_CODE_COUNT(ERROR_CODE_COUNT)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(flush),
        .configuration_accept(configuration_accept),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(physical_producer_endpoint_id),
        .service_generation(service_generation),
        .s_service_generation(service_generation),
        .telemetry_cycle(telemetry_cycle),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tlast(s_tlast),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .m_return_route_slot(m_return_route_slot),
        .m_input_complete_cycle(m_input_complete_cycle),
        .idle(idle),
        .return_presented_valid(return_presented_valid),
        .return_presented_route_slot(return_presented_route_slot),
        .return_presented_input_cycle(return_presented_input_cycle),
        .error_valid(error_valid),
        .error_ready(error_ready),
        .error_code(error_code),
        .error_capability_id(error_capability_id),
        .error_observed(error_observed),
        .error_expected(error_expected),
        .corrections_accepted(corrections_accepted),
        .corrections_rejected(corrections_rejected),
        .rejection_snapshot_capture(rejection_snapshot_capture),
        .rejection_snapshot_busy(rejection_snapshot_busy),
        .rejection_snapshot_done(rejection_snapshot_done),
        .rejection_snapshot_read_index(rejection_snapshot_read_index),
        .rejection_snapshot_read_data(rejection_snapshot_read_data),
        .route_return_latency_samples(route_return_latency_samples),
        .route_return_latency_minimum(route_return_latency_minimum),
        .route_return_latency_maximum(route_return_latency_maximum),
        .route_return_latency_total(route_return_latency_total),
        .service_round_trip_latency_samples(service_round_trip_latency_samples),
        .service_round_trip_latency_minimum(service_round_trip_latency_minimum),
        .service_round_trip_latency_maximum(service_round_trip_latency_maximum),
        .service_round_trip_latency_total(service_round_trip_latency_total),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency)
    );
endmodule
