`timescale 1ns / 1ps

module tb;
    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    logic clear = 1'b0;
    logic event_valid = 1'b0;
    logic event_index = 1'b0;
    logic [3:0] event_value = '0;
    logic [1:0][3:0] samples;
    logic [1:0][3:0] minimum;
    logic [1:0][3:0] maximum;
    logic [1:0][3:0] total;

    always #5 aclk = ~aclk;

    qshell_latency_statistics #(
        .SLOTS(2),
        .INDEX_W(1),
        .VALUE_W(4)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .clear(clear),
        .event_valid(event_valid),
        .event_index(event_index),
        .event_value(event_value),
        .samples(samples),
        .minimum(minimum),
        .maximum(maximum),
        .total(total)
    );

    // Events and clear are registered once inside the module: results are
    // visible one cycle after the cycle the plain update would land.
    task automatic settle;
        @(posedge aclk);
        @(negedge aclk);
    endtask

    task automatic record(input logic index, input logic [3:0] value);
        @(negedge aclk);
        event_valid = 1'b1;
        event_index = index;
        event_value = value;
        @(posedge aclk);
        @(negedge aclk);
        event_valid = 1'b0;
    endtask

    initial begin
        repeat (2) @(posedge aclk);
        aresetn = 1'b1;

        record(1'b0, 4'd3);
        record(1'b0, 4'd5);
        settle();
        if (samples[0] != 2 || minimum[0] != 3 || maximum[0] != 5 ||
            total[0] != 8)
            $fatal(1, "latency summary mismatch");

        for (int event_number = 0; event_number < 20; event_number++)
            record(1'b1, 4'd15);
        settle();
        if (samples[1] != 4'hf || minimum[1] != 4'hf ||
            maximum[1] != 4'hf || total[1] != 4'hf)
            $fatal(1, "latency summary did not saturate");

        @(negedge aclk);
        clear = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        clear = 1'b0;
        settle();
        if (samples != '0 || minimum != '0 || maximum != '0 || total != '0)
            $fatal(1, "latency summary did not clear");

        $display("qshell_latency_statistics_tb: PASS");
        $finish;
    end
endmodule
