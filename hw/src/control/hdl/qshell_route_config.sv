`timescale 1ns / 1ps

interface qshell_route_config;
    logic valid;
    logic ready;
    logic [3:0] op;
    logic [31:0] capability_id;
    logic [31:0] context_id;
    logic [31:0] source_endpoint_id;
    logic [31:0] decoder_endpoint_id;
    logic [31:0] correction_endpoint_id;
    logic [31:0] syndrome_schema_id;
    logic [31:0] correction_schema_id;
    logic [31:0] initial_round_id;
    logic [31:0] initial_route_version;
    logic [31:0] output_window_rounds;
    logic [31:0] queue_limit_records;
    logic threshold_enabled;
    logic [63:0] maximum_round_trip_cycles;

    logic response_valid;
    logic response_ready;
    logic [15:0] result;
    logic [31:0] read_context_id;
    logic [31:0] read_source_endpoint_id;
    logic [31:0] read_decoder_endpoint_id;
    logic [31:0] read_correction_endpoint_id;
    logic [31:0] read_syndrome_schema_id;
    logic [31:0] read_correction_schema_id;
    logic [31:0] read_expected_round_id;
    logic [31:0] read_active_route_version;
    logic [31:0] read_output_window_rounds;
    logic [31:0] read_queue_limit_records;
    logic read_pending_valid;
    logic [31:0] read_pending_endpoint_id;
    logic [31:0] read_pending_service_generation;
    logic [7:0] read_pending_reason;
    logic read_fallback_valid;
    logic [31:0] read_fallback_endpoint_id;
    logic [31:0] read_fallback_service_generation;
    logic [7:0] read_last_commit_reason;
    logic [31:0] read_last_commit_route_version;
    logic [31:0] read_last_commit_endpoint_id;
    logic [31:0] read_active_service_generation;
    logic read_threshold_enabled;
    logic [63:0] read_maximum_round_trip_cycles;

    logic table_nonempty;
    logic [31:0] summary_capability_id;
    logic [31:0] summary_route_version;

    modport requester (
        output valid,
        input ready,
        output op,
        output capability_id,
        output context_id,
        output source_endpoint_id,
        output decoder_endpoint_id,
        output correction_endpoint_id,
        output syndrome_schema_id,
        output correction_schema_id,
        output initial_round_id,
        output initial_route_version,
        output output_window_rounds,
        output queue_limit_records,
        output threshold_enabled,
        output maximum_round_trip_cycles,
        input response_valid,
        output response_ready,
        input result,
        input read_context_id,
        input read_source_endpoint_id,
        input read_decoder_endpoint_id,
        input read_correction_endpoint_id,
        input read_syndrome_schema_id,
        input read_correction_schema_id,
        input read_expected_round_id,
        input read_active_route_version,
        input read_output_window_rounds,
        input read_queue_limit_records,
        input read_pending_valid,
        input read_pending_endpoint_id,
        input read_pending_service_generation,
        input read_pending_reason,
        input read_fallback_valid,
        input read_fallback_endpoint_id,
        input read_fallback_service_generation,
        input read_last_commit_reason,
        input read_last_commit_route_version,
        input read_last_commit_endpoint_id,
        input read_active_service_generation,
        input read_threshold_enabled,
        input read_maximum_round_trip_cycles,
        input table_nonempty,
        input summary_capability_id,
        input summary_route_version
    );

    modport responder (
        input valid,
        output ready,
        input op,
        input capability_id,
        input context_id,
        input source_endpoint_id,
        input decoder_endpoint_id,
        input correction_endpoint_id,
        input syndrome_schema_id,
        input correction_schema_id,
        input initial_round_id,
        input initial_route_version,
        input output_window_rounds,
        input queue_limit_records,
        input threshold_enabled,
        input maximum_round_trip_cycles,
        output response_valid,
        input response_ready,
        output result,
        output read_context_id,
        output read_source_endpoint_id,
        output read_decoder_endpoint_id,
        output read_correction_endpoint_id,
        output read_syndrome_schema_id,
        output read_correction_schema_id,
        output read_expected_round_id,
        output read_active_route_version,
        output read_output_window_rounds,
        output read_queue_limit_records,
        output read_pending_valid,
        output read_pending_endpoint_id,
        output read_pending_service_generation,
        output read_pending_reason,
        output read_fallback_valid,
        output read_fallback_endpoint_id,
        output read_fallback_service_generation,
        output read_last_commit_reason,
        output read_last_commit_route_version,
        output read_last_commit_endpoint_id,
        output read_active_service_generation,
        output read_threshold_enabled,
        output read_maximum_round_trip_cycles,
        output table_nonempty,
        output summary_capability_id,
        output summary_route_version
    );
endinterface
