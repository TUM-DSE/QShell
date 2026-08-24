`timescale 1ns / 1ps

module qshell_latency_statistics_timing_top (
    input  logic aclk,
    input  logic aresetn,
    input  logic clear,
    input  logic event_valid,
    input  logic [1:0] event_index,
    input  logic [63:0] event_value,
    output logic [3:0][63:0] samples,
    output logic [3:0][63:0] minimum,
    output logic [3:0][63:0] maximum,
    output logic [3:0][63:0] total
);
    (* keep_hierarchy = "yes" *) qshell_latency_statistics #(
        .SLOTS(4),
        .INDEX_W(2),
        .VALUE_W(64)
    ) dut (.*);
endmodule
