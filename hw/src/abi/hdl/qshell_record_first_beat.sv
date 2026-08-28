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

    function automatic logic class_valid(input logic [7:0] class_value);
        class_valid =
            class_value == QSHELL_CLASS_SYNDROME ||
            class_value == QSHELL_CLASS_CORRECTION ||
            class_value == QSHELL_CLASS_CONTROL ||
            class_value == QSHELL_CLASS_ERROR;
    endfunction

    function automatic logic flags_valid(
        input logic [7:0] class_value,
        input logic [15:0] flags_value
    );
        logic [15:0] allowed;
        begin
            if (class_value == QSHELL_CLASS_SYNDROME ||
                class_value == QSHELL_CLASS_CORRECTION)
                allowed = QSHELL_FLAG_END_OF_ROUND;
            else if (class_value == QSHELL_CLASS_CONTROL)
                allowed = QSHELL_FLAG_CONTROL_RESPONSE;
            else
                allowed = '0;
            flags_valid = (flags_value & ~allowed) == 0;
        end
    endfunction

    function automatic logic [15:0] low_keep_mask(input logic [4:0] byte_count);
        case (byte_count)
            5'd0: low_keep_mask = 16'h0000;
            5'd1: low_keep_mask = 16'h0001;
            5'd2: low_keep_mask = 16'h0003;
            5'd3: low_keep_mask = 16'h0007;
            5'd4: low_keep_mask = 16'h000f;
            5'd5: low_keep_mask = 16'h001f;
            5'd6: low_keep_mask = 16'h003f;
            5'd7: low_keep_mask = 16'h007f;
            5'd8: low_keep_mask = 16'h00ff;
            5'd9: low_keep_mask = 16'h01ff;
            5'd10: low_keep_mask = 16'h03ff;
            5'd11: low_keep_mask = 16'h07ff;
            5'd12: low_keep_mask = 16'h0fff;
            5'd13: low_keep_mask = 16'h1fff;
            5'd14: low_keep_mask = 16'h3fff;
            5'd15: low_keep_mask = 16'h7fff;
            default: low_keep_mask = 16'hffff;
        endcase
    endfunction

    always_comb begin : check_first_beat
        logic keep_is_contiguous;
        logic [15:0] expected_payload_keep;

        payload_bytes = data[QSHELL_PAYLOAD_BYTES_LSB +: 32];
        record_class = data[QSHELL_RECORD_CLASS_LSB +: 8];
        flags = data[QSHELL_FLAGS_LSB +: 16];
        context_id = data[QSHELL_CONTEXT_ID_LSB +: 32];
        round_id = data[QSHELL_ROUND_ID_LSB +: 32];
        schema_id = data[QSHELL_SCHEMA_ID_LSB +: 32];
        source_endpoint_id = data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32];
        destination_endpoint_id = data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32];
        route_capability_id = data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32];
        route_version = data[QSHELL_ROUTE_VERSION_LSB +: 32];
        record_sequence = data[QSHELL_RECORD_SEQUENCE_LSB +: 32];

        valid = 1'b0;
        error_code = '0;
        record_complete = 1'b0;
        remaining_payload = '0;
        // A canonical keep cannot transition from zero back to one.  This
        // transition check is carry-free; avoid a 64-bit keep increment in the
        // acceptance cone.
        keep_is_contiguous = !(|(keep[63:1] & ~keep[62:0]));
        expected_payload_keep = payload_bytes <= 16 ?
            low_keep_mask(payload_bytes[4:0]) : 16'hffff;

        if (!keep_is_contiguous || !(&keep[QSHELL_HEADER_BYTES-1:0])) begin
            error_code = QSHELL_ERROR_INVALID_KEEP;
        end else if (data[QSHELL_MAGIC_LSB +: 32] != QSHELL_MAGIC) begin
            error_code = QSHELL_ERROR_MALFORMED_RECORD;
        end else if (data[QSHELL_ABI_VERSION_LSB +: 8] !=
                     QSHELL_ABI_VERSION[7:0]) begin
            error_code = QSHELL_ERROR_UNSUPPORTED_ABI;
        end else if (data[QSHELL_HEADER_BYTES_LSB +: 16] !=
                         QSHELL_HEADER_BYTES[15:0] ||
                     data[QSHELL_RESERVED_LSB +: 16] != 0) begin
            error_code = QSHELL_ERROR_MALFORMED_RECORD;
        end else if (!class_valid(record_class)) begin
            error_code = QSHELL_ERROR_UNKNOWN_RECORD_CLASS;
        end else if (!flags_valid(record_class, flags)) begin
            error_code = QSHELL_ERROR_INVALID_FLAGS;
        end else if (payload_bytes <= 16) begin
            if (keep[63:QSHELL_HEADER_BYTES] != expected_payload_keep)
                error_code = QSHELL_ERROR_INVALID_LENGTH;
            else if (!last)
                error_code = QSHELL_ERROR_UNEXPECTED_LAST;
            else begin
                valid = 1'b1;
                record_complete = 1'b1;
            end
        end else if (!(&keep)) begin
            error_code = QSHELL_ERROR_INVALID_KEEP;
        end else if (last) begin
            error_code = QSHELL_ERROR_UNEXPECTED_LAST;
        end else begin
            valid = 1'b1;
            remaining_payload = payload_bytes - 16;
        end
    end
endmodule
