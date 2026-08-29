`timescale 1ns / 1ps

// Board-independent framing parser. It emits one held result per accepted beat
// and discards a malformed record through tlast before accepting a new one.
module qshell_record_parser (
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
logic first_valid;
logic [15:0] first_error_code;
logic first_record_complete;
logic [31:0] first_remaining_payload;
logic [31:0] first_payload_bytes;
logic [7:0] first_record_class;

qshell_record_first_beat inst_first_beat_checker (
    .data(s_tdata),
    .keep(s_tkeep),
    .last(s_tlast),
    .valid(first_valid),
    .error_code(first_error_code),
    .record_complete(first_record_complete),
    .remaining_payload(first_remaining_payload),
    .payload_bytes(first_payload_bytes),
    .record_class(first_record_class),
    .flags(),
    .context_id(),
    .round_id(),
    .schema_id(),
    .source_endpoint_id(),
    .destination_endpoint_id(),
    .route_capability_id(),
    .route_version(),
    .record_sequence()
);

wire input_fire = s_tvalid && s_tready;
wire event_fire = event_valid && event_ready;
assign s_tready = !event_valid || event_ready;

function automatic logic [3:0] keep_octet_bytes(input logic [7:0] keep);
    begin
        case (keep)
            8'h00: keep_octet_bytes = 4'd0;
            8'h01: keep_octet_bytes = 4'd1;
            8'h03: keep_octet_bytes = 4'd2;
            8'h07: keep_octet_bytes = 4'd3;
            8'h0f: keep_octet_bytes = 4'd4;
            8'h1f: keep_octet_bytes = 4'd5;
            8'h3f: keep_octet_bytes = 4'd6;
            8'h7f: keep_octet_bytes = 4'd7;
            8'hff: keep_octet_bytes = 4'd8;
            default: keep_octet_bytes = 4'd0;
        endcase
    end
endfunction

function automatic logic keep_is_contiguous(input logic [63:0] keep);
    keep_is_contiguous = !(|(keep[63:1] & ~keep[62:0]));
endfunction

function automatic logic [6:0] low_valid_bytes(input logic [63:0] keep);
    logic [5:0] lower_half;
    logic [5:0] upper_half;
    begin
        lower_half =
            (6'(keep_octet_bytes(keep[7:0])) +
             6'(keep_octet_bytes(keep[15:8]))) +
            (6'(keep_octet_bytes(keep[23:16])) +
             6'(keep_octet_bytes(keep[31:24])));
        upper_half =
            (6'(keep_octet_bytes(keep[39:32])) +
             6'(keep_octet_bytes(keep[47:40]))) +
            (6'(keep_octet_bytes(keep[55:48])) +
             6'(keep_octet_bytes(keep[63:56])));
        low_valid_bytes = 7'(lower_half) + 7'(upper_half);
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
            logic [6:0] valid_bytes;

            valid_bytes = low_valid_bytes(s_tkeep);
            event_valid <= 1'b1;
            event_record_start <= state == ST_FIRST;
            event_record_end <= 1'b0;
            event_error <= 1'b0;
            event_error_code <= '0;

            if (state == ST_DISCARD) begin
                event_error <= 1'b1;
                event_error_code <= QSHELL_ERROR_MALFORMED_RECORD;
                event_record_end <= s_tlast;
                if (s_tlast) begin
                    state <= ST_FIRST;
                end
            end else if (!keep_is_contiguous(s_tkeep)) begin
                fail_beat(QSHELL_ERROR_INVALID_KEEP);
            end else if (state == ST_FIRST) begin
                event_payload_bytes <= first_payload_bytes;
                event_record_class <= first_record_class;
                if (!first_valid) begin
                    fail_beat(first_error_code);
                end else if (first_record_complete) begin
                    event_record_end <= 1'b1;
                    state <= ST_FIRST;
                end else begin
                    remaining_payload <= first_remaining_payload;
                    state <= ST_CONTINUATION;
                end
            end else begin
                if (valid_bytes == 0) begin
                    fail_beat(QSHELL_ERROR_INVALID_KEEP);
                end else if (remaining_payload <= 64) begin
                    if (valid_bytes != remaining_payload) begin
                        fail_beat(QSHELL_ERROR_INVALID_LENGTH);
                    end else if (!s_tlast) begin
                        fail_beat(QSHELL_ERROR_UNEXPECTED_LAST);
                    end else begin
                        remaining_payload <= '0;
                        event_record_end <= 1'b1;
                        state <= ST_FIRST;
                    end
                end else begin
                    if (valid_bytes != 64) begin
                        fail_beat(QSHELL_ERROR_INVALID_KEEP);
                    end else if (s_tlast) begin
                        fail_beat(QSHELL_ERROR_UNEXPECTED_LAST);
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
