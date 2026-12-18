`timescale 1ns / 1ps

interface qshell_correction_ownership;
    logic query_valid;
    logic [31:0] query_capability_id;
    logic [31:0] query_round_id;
    logic response_valid;
    logic route_found;
    logic owner_found;
    logic [31:0] route_slot;
    logic [31:0] owner_slot;
    logic [31:0] context_id;
    logic [31:0] producer_endpoint_id;
    logic [31:0] destination_endpoint_id;
    logic [31:0] correction_schema_id;
    logic [31:0] route_version;
    logic [31:0] service_generation;
    logic [31:0] service_slot;
    logic [63:0] request_start_cycle;
    logic [31:0] expected_sequence;
    logic correction_closed;

    logic accept_valid;
    // Validator state alone, without its acceptance decision: a cheap
    // superset of accept_valid for mutual exclusion with other table users.
    logic accept_offered;
    logic accept_ready;
    logic [31:0] accept_route_slot;
    logic [31:0] accept_owner_slot;
    logic accept_end_of_round;

    logic validator_idle;
    logic validation_active;

    modport provider (
        input query_valid,
        input query_capability_id,
        input query_round_id,
        output response_valid,
        output route_found,
        output owner_found,
        output route_slot,
        output owner_slot,
        output context_id,
        output producer_endpoint_id,
        output destination_endpoint_id,
        output correction_schema_id,
        output route_version,
        output service_generation,
        output service_slot,
        output request_start_cycle,
        output expected_sequence,
        output correction_closed,
        input accept_valid,
        input accept_offered,
        output accept_ready,
        input accept_route_slot,
        input accept_owner_slot,
        input accept_end_of_round,
        input validator_idle,
        output validation_active
    );

    modport consumer (
        output query_valid,
        output query_capability_id,
        output query_round_id,
        input response_valid,
        input route_found,
        input owner_found,
        input route_slot,
        input owner_slot,
        input context_id,
        input producer_endpoint_id,
        input destination_endpoint_id,
        input correction_schema_id,
        input route_version,
        input service_generation,
        input service_slot,
        input request_start_cycle,
        input expected_sequence,
        input correction_closed,
        output accept_valid,
        output accept_offered,
        input accept_ready,
        output accept_route_slot,
        output accept_owner_slot,
        output accept_end_of_round,
        output validator_idle,
        input validation_active
    );
endinterface
