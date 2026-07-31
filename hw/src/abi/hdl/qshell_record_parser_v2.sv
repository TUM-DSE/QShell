`timescale 1ns / 1ps

// Board-independent ABI-2 framing parser. It emits one held result per accepted
// beat and discards a malformed record through tlast before accepting a new one.
module qshell_record_parser_v2 (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic [511:0] s_tdata,
    input  logic [63:0]  s_tkeep,
    input  logic         s_tlast,
    input  logic         s_tvalid,
    output logic         s_tready,

    output logic         event_valid,
    input  logic         event_ready,
    output logic         event_record_start,
    output logic         event_record_end,
    output logic         event_error,
    output logic [15:0]  event_error_code,
    output logic [31:0]  event_payload_bytes,
    output logic [7:0]   event_record_class
);

`include "qshell_abi_generated.svh"

typedef enum logic [1:0] {ST_FIRST, ST_CONTINUATION, ST_DISCARD} state_t;
state_t state;
logic [31:0] remaining_payload;

wire input_fire = s_tvalid && s_tready;
wire event_fire = event_valid && event_ready;
assign s_tready = !event_valid || event_ready;

function automatic int low_valid_bytes(input logic [63:0] keep);
    int count;
    logic found_zero;
    begin
        count = 0;
        found_zero = 1'b0;
        low_valid_bytes = 0;
        for (int lane = 0; lane < 64; lane++) begin
            if (keep[lane]) begin
                if (found_zero) begin
                    low_valid_bytes = -1;
                end else begin
                    count++;
                end
            end else begin
                found_zero = 1'b1;
            end
        end
        if (low_valid_bytes != -1) begin
            low_valid_bytes = count;
        end
    end
endfunction

function automatic logic class_valid(input logic [7:0] record_class);
    class_valid =
        record_class == QSHELL_V2_CLASS_SYNDROME ||
        record_class == QSHELL_V2_CLASS_CORRECTION ||
        record_class == QSHELL_V2_CLASS_CONTROL ||
        record_class == QSHELL_V2_CLASS_ERROR;
endfunction

function automatic logic flags_valid(
    input logic [7:0] record_class,
    input logic [15:0] flags
);
    logic [15:0] allowed;
    begin
        if (record_class == QSHELL_V2_CLASS_SYNDROME ||
            record_class == QSHELL_V2_CLASS_CORRECTION) begin
            allowed = QSHELL_V2_FLAG_END_OF_ROUND;
        end else if (record_class == QSHELL_V2_CLASS_CONTROL) begin
            allowed = QSHELL_V2_FLAG_CONTROL_RESPONSE;
        end else begin
            allowed = '0;
        end
        flags_valid = (flags & ~allowed) == 0;
    end
endfunction

task automatic fail_beat(input logic [15:0] code);
    begin
        event_error <= 1'b1;
        event_error_code <= code;
        event_record_end <= s_tlast;
        remaining_payload <= '0;
        state <= s_tlast ? ST_FIRST : ST_DISCARD;
    end
endtask

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        state <= ST_FIRST;
        remaining_payload <= '0;
        event_valid <= 1'b0;
        event_record_start <= 1'b0;
        event_record_end <= 1'b0;
        event_error <= 1'b0;
        event_error_code <= '0;
        event_payload_bytes <= '0;
        event_record_class <= '0;
    end else begin
        if (event_fire && !input_fire) begin
            event_valid <= 1'b0;
        end

        if (input_fire) begin : parse_beat
            int valid_bytes;
            int first_payload_bytes;
            logic [31:0] declared_payload;
            logic [7:0] record_class;
            logic [15:0] flags;

            valid_bytes = low_valid_bytes(s_tkeep);
            event_valid <= 1'b1;
            event_record_start <= state == ST_FIRST;
            event_record_end <= 1'b0;
            event_error <= 1'b0;
            event_error_code <= '0;

            if (state == ST_DISCARD) begin
                event_error <= 1'b1;
                event_error_code <= QSHELL_V2_ERROR_MALFORMED_RECORD;
                event_record_end <= s_tlast;
                if (s_tlast) begin
                    state <= ST_FIRST;
                end
            end else if (valid_bytes < 0) begin
                fail_beat(QSHELL_V2_ERROR_INVALID_KEEP);
            end else if (state == ST_FIRST) begin
                declared_payload = s_tdata[QSHELL_V2_PAYLOAD_BYTES_LSB +: QSHELL_V2_PAYLOAD_BYTES_W];
                record_class = s_tdata[QSHELL_V2_RECORD_CLASS_LSB +: QSHELL_V2_RECORD_CLASS_W];
                flags = s_tdata[QSHELL_V2_FLAGS_LSB +: QSHELL_V2_FLAGS_W];
                event_payload_bytes <= declared_payload;
                event_record_class <= record_class;
                first_payload_bytes = valid_bytes - QSHELL_V2_HEADER_BYTES;

                if (valid_bytes < QSHELL_V2_HEADER_BYTES) begin
                    fail_beat(QSHELL_V2_ERROR_INVALID_KEEP);
                end else if (s_tdata[QSHELL_V2_MAGIC_LSB +: QSHELL_V2_MAGIC_W] != QSHELL_V2_MAGIC) begin
                    fail_beat(QSHELL_V2_ERROR_MALFORMED_RECORD);
                end else if (s_tdata[QSHELL_V2_ABI_VERSION_LSB +: QSHELL_V2_ABI_VERSION_W] != QSHELL_V2_ABI_VERSION[7:0]) begin
                    fail_beat(QSHELL_V2_ERROR_UNSUPPORTED_ABI);
                end else if (s_tdata[QSHELL_V2_HEADER_BYTES_LSB +: QSHELL_V2_HEADER_BYTES_W] != QSHELL_V2_HEADER_BYTES[15:0] ||
                             s_tdata[QSHELL_V2_RESERVED_LSB +: QSHELL_V2_RESERVED_W] != 0) begin
                    fail_beat(QSHELL_V2_ERROR_MALFORMED_RECORD);
                end else if (!class_valid(record_class)) begin
                    fail_beat(QSHELL_V2_ERROR_UNKNOWN_RECORD_CLASS);
                end else if (!flags_valid(record_class, flags)) begin
                    fail_beat(QSHELL_V2_ERROR_INVALID_FLAGS);
                end else if (declared_payload <= 16) begin
                    if (first_payload_bytes != declared_payload) begin
                        fail_beat(QSHELL_V2_ERROR_INVALID_LENGTH);
                    end else if (!s_tlast) begin
                        fail_beat(QSHELL_V2_ERROR_UNEXPECTED_LAST);
                    end else begin
                        event_record_end <= 1'b1;
                        state <= ST_FIRST;
                    end
                end else begin
                    if (valid_bytes != 64) begin
                        fail_beat(QSHELL_V2_ERROR_INVALID_KEEP);
                    end else if (s_tlast) begin
                        fail_beat(QSHELL_V2_ERROR_UNEXPECTED_LAST);
                    end else begin
                        remaining_payload <= declared_payload - 16;
                        state <= ST_CONTINUATION;
                    end
                end
            end else begin
                if (valid_bytes == 0) begin
                    fail_beat(QSHELL_V2_ERROR_INVALID_KEEP);
                end else if (remaining_payload <= 64) begin
                    if (valid_bytes != remaining_payload) begin
                        fail_beat(QSHELL_V2_ERROR_INVALID_LENGTH);
                    end else if (!s_tlast) begin
                        fail_beat(QSHELL_V2_ERROR_UNEXPECTED_LAST);
                    end else begin
                        remaining_payload <= '0;
                        event_record_end <= 1'b1;
                        state <= ST_FIRST;
                    end
                end else begin
                    if (valid_bytes != 64) begin
                        fail_beat(QSHELL_V2_ERROR_INVALID_KEEP);
                    end else if (s_tlast) begin
                        fail_beat(QSHELL_V2_ERROR_UNEXPECTED_LAST);
                    end else begin
                        remaining_payload <= remaining_payload - 64;
                    end
                end
            end
        end
    end
end

`ifndef SYNTHESIS
always_ff @(posedge aclk) begin
    if (aresetn && event_valid && !event_ready) begin
        assert (!s_tready);
    end
end
`endif

endmodule
