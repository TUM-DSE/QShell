`timescale 1ns / 1ps

// Accumulates one registered latency event per cycle. Constant-index generated
// banks avoid the large variable-index read/modify/write muxes inferred when a
// full statistics array is updated directly from a datapath decision cone.
module qshell_latency_statistics #(
    parameter int SLOTS = 1,
    parameter int INDEX_W = 1,
    parameter int VALUE_W = 64
) (
    input  logic                              aclk,
    input  logic                              aresetn,
    input  logic                              clear,
    input  logic                              event_valid,
    input  logic [INDEX_W-1:0]                event_index,
    input  logic [VALUE_W-1:0]                event_value,
    output logic [SLOTS-1:0][VALUE_W-1:0]     samples,
    output logic [SLOTS-1:0][VALUE_W-1:0]     minimum,
    output logic [SLOTS-1:0][VALUE_W-1:0]     maximum,
    output logic [SLOTS-1:0][VALUE_W-1:0]     total
);
    function automatic logic [VALUE_W-1:0] saturating_add(
        input logic [VALUE_W-1:0] left,
        input logic [VALUE_W-1:0] right
    );
        logic [VALUE_W:0] sum;
        begin
            sum = {1'b0, left} + {1'b0, right};
            saturating_add = sum[VALUE_W] ? {VALUE_W{1'b1}} : sum[VALUE_W-1:0];
        end
    endfunction

    for (genvar slot = 0; slot < SLOTS; slot++) begin : statistics_bank
        always_ff @(posedge aclk) begin
            if (!aresetn || clear) begin
                samples[slot] <= '0;
                minimum[slot] <= '0;
                maximum[slot] <= '0;
                total[slot] <= '0;
            end else if (event_valid && event_index == INDEX_W'(slot)) begin
                if (samples[slot] == 0 || event_value < minimum[slot])
                    minimum[slot] <= event_value;
                if (samples[slot] == 0 || event_value > maximum[slot])
                    maximum[slot] <= event_value;
                if (!(&samples[slot]))
                    samples[slot] <= samples[slot] + 1'b1;
                total[slot] <= saturating_add(total[slot], event_value);
            end
        end
    end

    initial begin
        if (SLOTS < 1 || INDEX_W < 1 || VALUE_W < 1)
            $fatal(1, "latency statistics dimensions must be positive");
        if (SLOTS > (1 << INDEX_W))
            $fatal(1, "latency index width cannot address every slot");
    end
endmodule
