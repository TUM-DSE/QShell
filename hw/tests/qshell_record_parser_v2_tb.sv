`timescale 1ns / 1ps

module tb;
logic aclk = 1'b0;
logic aresetn = 1'b0;
logic [511:0] s_tdata;
logic [63:0] s_tkeep;
logic s_tlast;
logic s_tvalid;
logic s_tready;
logic event_valid;
logic event_ready;
logic event_record_start;
logic event_record_end;
logic event_error;
logic [15:0] event_error_code;
logic [31:0] event_payload_bytes;
logic [7:0] event_record_class;

`include "qshell_abi_generated.svh"
`include "qshell_golden_fixtures.svh"

qshell_record_parser_v2 dut (.*);
always #2 aclk = ~aclk;

task automatic reset_dut;
    begin
        @(negedge aclk);
        aresetn = 1'b0;
        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;
    end
endtask

task automatic send_and_check(
    input logic [511:0] data,
    input logic [63:0] keep,
    input logic last,
    input logic expected_start,
    input logic expected_end,
    input logic expected_error,
    input logic [15:0] expected_error_code,
    input logic hold_result
);
    logic held_start, held_end, held_error;
    logic [15:0] held_code;
    logic [31:0] held_payload;
    begin
        @(negedge aclk);
        event_ready = hold_result ? 1'b0 : 1'b1;
        s_tdata = data;
        s_tkeep = keep;
        s_tlast = last;
        s_tvalid = 1'b1;
        do @(posedge aclk); while (!s_tready);
        @(negedge aclk);
        s_tvalid = 1'b0;
        assert (event_valid) else $fatal(1, "parser produced no event");
        assert (event_record_start == expected_start) else $fatal(1, "record_start mismatch");
        assert (event_record_end == expected_end) else $fatal(1, "record_end mismatch");
        assert (event_error == expected_error) else $fatal(1, "event_error mismatch");
        if (expected_error) begin
            assert (event_error_code == expected_error_code)
                else $fatal(1, "error code mismatch: got %0d expected %0d", event_error_code, expected_error_code);
        end
        if (hold_result) begin
            held_start = event_record_start;
            held_end = event_record_end;
            held_error = event_error;
            held_code = event_error_code;
            held_payload = event_payload_bytes;
            repeat (3) begin
                @(posedge aclk);
                assert (event_valid && !s_tready) else $fatal(1, "event backpressure not held");
                assert (event_record_start == held_start && event_record_end == held_end &&
                        event_error == held_error && event_error_code == held_code &&
                        event_payload_bytes == held_payload)
                    else $fatal(1, "event changed under backpressure");
            end
            @(negedge aclk);
            event_ready = 1'b1;
        end
        @(posedge aclk);
        @(negedge aclk);
        event_ready = 1'b0;
    end
endtask

initial begin : tests
    int beat_index;
    s_tdata = '0;
    s_tkeep = '0;
    s_tlast = 1'b0;
    s_tvalid = 1'b0;
    event_ready = 1'b0;
    reset_dut();

    for (int fixture = 0; fixture < QSHELL_GOLDEN_FIXTURE_COUNT; fixture++) begin
        for (int beat = 0; beat < QSHELL_GOLDEN_FIXTURE_BEATS[fixture]; beat++) begin
            beat_index = QSHELL_GOLDEN_FIXTURE_OFFSET[fixture] + beat;
            send_and_check(
                QSHELL_GOLDEN_DATA[beat_index],
                QSHELL_GOLDEN_KEEP[beat_index],
                QSHELL_GOLDEN_LAST[beat_index],
                beat == 0,
                QSHELL_GOLDEN_LAST[beat_index],
                1'b0,
                '0,
                beat_index[0]
            );
        end
    end

    // Sparse keep fails closed.
    send_and_check(
        QSHELL_GOLDEN_DATA[1],
        QSHELL_GOLDEN_KEEP[1] & ~(64'd1 << 4),
        1'b1,
        1'b1,
        1'b1,
        1'b1,
        QSHELL_V2_ERROR_INVALID_KEEP,
        1'b1
    );

    // A malformed continuation is attributed to the same record.
    beat_index = QSHELL_GOLDEN_FIXTURE_OFFSET[2];
    send_and_check(QSHELL_GOLDEN_DATA[beat_index], QSHELL_GOLDEN_KEEP[beat_index],
                   1'b0, 1'b1, 1'b0, 1'b0, '0, 1'b0);
    send_and_check(QSHELL_GOLDEN_DATA[beat_index + 1],
                   QSHELL_GOLDEN_KEEP[beat_index + 1] >> 1,
                   1'b1, 1'b0, 1'b1, 1'b1,
                   QSHELL_V2_ERROR_INVALID_LENGTH, 1'b0);

    // Failure before tlast enters discard and does not reinterpret payload as a header.
    send_and_check(QSHELL_GOLDEN_DATA[1], 64'h0000_ffff_ffff_ffef,
                   1'b0, 1'b1, 1'b0, 1'b1, QSHELL_V2_ERROR_INVALID_KEEP, 1'b0);
    send_and_check('0, 64'h1, 1'b0, 1'b0, 1'b0, 1'b1,
                   QSHELL_V2_ERROR_MALFORMED_RECORD, 1'b0);
    send_and_check('0, 64'h1, 1'b1, 1'b0, 1'b1, 1'b1,
                   QSHELL_V2_ERROR_MALFORMED_RECORD, 1'b0);
    send_and_check(QSHELL_GOLDEN_DATA[0], QSHELL_GOLDEN_KEEP[0],
                   QSHELL_GOLDEN_LAST[0], 1'b1, 1'b1, 1'b0, '0, 1'b0);

    $display("QSHELL_ABI_V2_PARSER_PASS");
    $finish;
end

initial begin
    #10000;
    $fatal(1, "qshell_record_parser_v2_tb timeout");
end
endmodule
