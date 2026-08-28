`timescale 1ns / 1ps

// Indexed event accounting with one shared incrementer. The registered command
// boundary keeps event classification out of the counter feedback path and
// avoids instantiating one 64-bit carry chain per error code.
module qshell_event_counter_bank #(
    parameter int COUNTERS = 1,
    parameter int INDEX_W = 1,
    parameter int COUNTER_W = 64
) (
    input  logic                                  aclk,
    input  logic                                  aresetn,
    input  logic                                  clear,
    input  logic                                  event_valid,
    input  logic [INDEX_W-1:0]                    event_index,
    output logic [COUNTERS-1:0][COUNTER_W-1:0]    counters
);
    logic event_command_valid;
    logic [INDEX_W-1:0] event_command_index;
    logic [COUNTER_W:0] incremented_value;

    always_comb begin
        incremented_value =
            {1'b0, counters[event_command_index]} + {{COUNTER_W{1'b0}}, 1'b1};
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || clear) begin
            event_command_valid <= 1'b0;
            counters <= '0;
        end else begin
            event_command_valid <= event_valid && event_index < COUNTERS;
            if (event_valid && event_index < COUNTERS)
                event_command_index <= event_index;

            if (event_command_valid)
                counters[event_command_index] <= incremented_value[COUNTER_W] ?
                    {COUNTER_W{1'b1}} : incremented_value[COUNTER_W-1:0];
        end
    end

    initial begin
        if (COUNTERS < 1 || INDEX_W < 1 || COUNTER_W < 1)
            $fatal(1, "event counter dimensions must be positive");
        if (COUNTERS > (1 << INDEX_W))
            $fatal(1, "event index width cannot address every counter");
    end
endmodule
