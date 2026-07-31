`timescale 1ns / 1ps

// Checks the common record header and first-beat framing. Transport adapters
// must authenticate source_endpoint_id before presenting a record here.
module qshell_record_first_beat (
    input  logic [511:0] data,
    input  logic [63:0]  keep,
    input  logic         last,

    output logic         valid,
    output logic [15:0]  error_code,
    output logic         record_complete,
    output logic [31:0]  remaining_payload,
    output logic [31:0]  payload_bytes,
    output logic [7:0]   record_class,
    output logic [15:0]  flags,
    output logic [31:0]  context_id,
    output logic [31:0]  round_id,
    output logic [31:0]  schema_id,
    output logic [31:0]  source_endpoint_id,
    output logic [31:0]  destination_endpoint_id,
    output logic [31:0]  route_capability_id,
    output logic [31:0]  route_version,
    output logic [31:0]  record_sequence
);
    `include "qshell_abi_generated.svh"

    function automatic int low_valid_bytes(input logic [63:0] keep_value);
        int count;
        logic found_zero;
        begin
            count = 0;
            found_zero = 1'b0;
            low_valid_bytes = 0;
            for (int lane = 0; lane < 64; lane++) begin
                if (keep_value[lane]) begin
                    if (found_zero)
                        low_valid_bytes = -1;
                    else
                        count++;
                end else begin
                    found_zero = 1'b1;
                end
            end
            if (low_valid_bytes != -1)
                low_valid_bytes = count;
        end
    endfunction

    function automatic logic class_valid(input logic [7:0] class_value);
        class_valid =
            class_value == QSHELL_V2_CLASS_SYNDROME ||
            class_value == QSHELL_V2_CLASS_CORRECTION ||
            class_value == QSHELL_V2_CLASS_CONTROL ||
            class_value == QSHELL_V2_CLASS_ERROR;
    endfunction

    function automatic logic flags_valid(
        input logic [7:0] class_value,
        input logic [15:0] flags_value
    );
        logic [15:0] allowed;
        begin
            if (class_value == QSHELL_V2_CLASS_SYNDROME ||
                class_value == QSHELL_V2_CLASS_CORRECTION)
                allowed = QSHELL_V2_FLAG_END_OF_ROUND;
            else if (class_value == QSHELL_V2_CLASS_CONTROL)
                allowed = QSHELL_V2_FLAG_CONTROL_RESPONSE;
            else
                allowed = '0;
            flags_valid = (flags_value & ~allowed) == 0;
        end
    endfunction

    always_comb begin : check_first_beat
        int valid_bytes;
        int first_payload_bytes;

        payload_bytes = data[QSHELL_V2_PAYLOAD_BYTES_LSB +: 32];
        record_class = data[QSHELL_V2_RECORD_CLASS_LSB +: 8];
        flags = data[QSHELL_V2_FLAGS_LSB +: 16];
        context_id = data[QSHELL_V2_CONTEXT_ID_LSB +: 32];
        round_id = data[QSHELL_V2_ROUND_ID_LSB +: 32];
        schema_id = data[QSHELL_V2_SCHEMA_ID_LSB +: 32];
        source_endpoint_id = data[QSHELL_V2_SOURCE_ENDPOINT_ID_LSB +: 32];
        destination_endpoint_id = data[QSHELL_V2_DESTINATION_ENDPOINT_ID_LSB +: 32];
        route_capability_id = data[QSHELL_V2_ROUTE_CAPABILITY_ID_LSB +: 32];
        route_version = data[QSHELL_V2_ROUTE_VERSION_LSB +: 32];
        record_sequence = data[QSHELL_V2_RECORD_SEQUENCE_LSB +: 32];

        valid = 1'b0;
        error_code = '0;
        record_complete = 1'b0;
        remaining_payload = '0;
        valid_bytes = low_valid_bytes(keep);
        first_payload_bytes = valid_bytes - QSHELL_V2_HEADER_BYTES;

        if (valid_bytes < 0 || valid_bytes < QSHELL_V2_HEADER_BYTES) begin
            error_code = QSHELL_V2_ERROR_INVALID_KEEP;
        end else if (data[QSHELL_V2_MAGIC_LSB +: 32] != QSHELL_V2_MAGIC) begin
            error_code = QSHELL_V2_ERROR_MALFORMED_RECORD;
        end else if (data[QSHELL_V2_ABI_VERSION_LSB +: 8] !=
                     QSHELL_V2_ABI_VERSION[7:0]) begin
            error_code = QSHELL_V2_ERROR_UNSUPPORTED_ABI;
        end else if (data[QSHELL_V2_HEADER_BYTES_LSB +: 16] !=
                         QSHELL_V2_HEADER_BYTES[15:0] ||
                     data[QSHELL_V2_RESERVED_LSB +: 16] != 0) begin
            error_code = QSHELL_V2_ERROR_MALFORMED_RECORD;
        end else if (!class_valid(record_class)) begin
            error_code = QSHELL_V2_ERROR_UNKNOWN_RECORD_CLASS;
        end else if (!flags_valid(record_class, flags)) begin
            error_code = QSHELL_V2_ERROR_INVALID_FLAGS;
        end else if (payload_bytes <= 16) begin
            if (first_payload_bytes != payload_bytes)
                error_code = QSHELL_V2_ERROR_INVALID_LENGTH;
            else if (!last)
                error_code = QSHELL_V2_ERROR_UNEXPECTED_LAST;
            else begin
                valid = 1'b1;
                record_complete = 1'b1;
            end
        end else if (valid_bytes != 64) begin
            error_code = QSHELL_V2_ERROR_INVALID_KEEP;
        end else if (last) begin
            error_code = QSHELL_V2_ERROR_UNEXPECTED_LAST;
        end else begin
            valid = 1'b1;
            remaining_payload = payload_bytes - 16;
        end
    end
endmodule
