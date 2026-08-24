`timescale 1ns / 1ps

// A registered event boundary keeps event classification out of every counter's
// feedback path. Each generated counter has a local constant-index enable.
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
    for (genvar counter = 0; counter < COUNTERS; counter++) begin : counter_bank
        always_ff @(posedge aclk) begin
            if (!aresetn || clear) begin
                counters[counter] <= '0;
            end else if (event_valid && event_index == INDEX_W'(counter) &&
                         !(&counters[counter])) begin
                counters[counter] <= counters[counter] + 1'b1;
            end
        end
    end

    initial begin
        if (COUNTERS < 1 || INDEX_W < 1 || COUNTER_W < 1)
            $fatal(1, "event counter dimensions must be positive");
        if (COUNTERS > (1 << INDEX_W))
            $fatal(1, "event index width cannot address every counter");
    end
endmodule
