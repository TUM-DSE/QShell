`timescale 1ns / 1ps

// Indexed event accounting with one shared incrementer and an atomic,
// serialized snapshot. Events switch to the other delta bank at capture time;
// the frozen bank is then accumulated into snapshot memory one index at a time.
module qshell_event_counter_bank #(
    parameter int COUNTERS = 1,
    parameter int INDEX_W = 1,
    parameter int COUNTER_W = 64
) (
    input  logic                       aclk,
    input  logic                       aresetn,
    input  logic                       clear,
    input  logic                       event_valid,
    input  logic [INDEX_W-1:0]         event_index,
    input  logic                       snapshot_capture,
    output logic                       snapshot_busy,
    output logic                       snapshot_done,
    input  logic [INDEX_W-1:0]         snapshot_read_index,
    output logic [COUNTER_W-1:0]       snapshot_read_data
);

    (* ram_style = "block" *) logic [COUNTER_W-1:0] snapshot_memory[COUNTERS];
    logic [COUNTERS-1:0] event_valid_bits[2];
    logic [COUNTERS-1:0] snapshot_valid_bits;
    logic active_bank;

    logic frozen_bank;
    logic [1:0] snapshot_read_phase;
    logic [1:0] snapshot_drain_count;
    logic [INDEX_W-1:0] snapshot_scan_index;
    logic [COUNTER_W-1:0] frozen_value;
    logic [COUNTER_W-1:0] snapshot_value;
    logic [COUNTER_W:0] snapshot_sum;
    logic [COUNTER_W-1:0] event_snapshot_read_data;

    qshell_event_delta_memory #(
        .COUNTERS(COUNTERS),
        .INDEX_W(INDEX_W),
        .COUNTER_W(COUNTER_W)
    ) inst_event_memory (
        .clk(aclk),
        .pipeline_reset(!aresetn || clear),
        .event_valid(event_valid && int'(event_index) < COUNTERS),
        .event_bank(active_bank),
        .event_index(event_index),
        .event_initialized(event_valid_bits[active_bank][event_index]),
        .snapshot_read_enable(snapshot_busy && snapshot_drain_count == 0 &&
                              snapshot_read_phase == 0),
        .snapshot_bank(frozen_bank),
        .snapshot_index(snapshot_scan_index),
        .snapshot_read_data(event_snapshot_read_data)
    );

    always_comb begin
        snapshot_sum = {1'b0, snapshot_value} + {1'b0, frozen_value};
    end

    always_ff @(posedge aclk) begin
        snapshot_read_data <=
            snapshot_valid_bits[snapshot_read_index] ?
                snapshot_memory[snapshot_read_index] : {COUNTER_W{1'b0}};

        if (!aresetn || clear) begin
            event_valid_bits[0] <= '0;
            event_valid_bits[1] <= '0;
            snapshot_valid_bits <= '0;
            active_bank <= 1'b0;
            frozen_bank <= 1'b0;
            snapshot_busy <= 1'b0;
            snapshot_done <= 1'b0;
            snapshot_read_phase <= '0;
            snapshot_drain_count <= '0;
            snapshot_scan_index <= '0;
            frozen_value <= '0;
            snapshot_value <= '0;
        end else begin
            snapshot_done <= 1'b0;
            if (event_valid && int'(event_index) < COUNTERS)
                event_valid_bits[active_bank][event_index] <= 1'b1;

            if (snapshot_capture && !snapshot_busy) begin
                frozen_bank <= active_bank;
                active_bank <= !active_bank;
                event_valid_bits[!active_bank] <= '0;
                snapshot_busy <= 1'b1;
                snapshot_read_phase <= '0;
                // Two cycles drain event reads accepted into the old bank
                // before the frozen-bank scan begins.
                snapshot_drain_count <= 2;
                snapshot_scan_index <= '0;
            end else if (snapshot_busy && snapshot_drain_count != 0) begin
                snapshot_drain_count <= snapshot_drain_count - 1'b1;
            end else if (snapshot_busy && snapshot_read_phase == 0) begin
                snapshot_value <=
                    snapshot_valid_bits[snapshot_scan_index] ?
                        snapshot_memory[snapshot_scan_index] :
                        {COUNTER_W{1'b0}};
                snapshot_read_phase <= 1;
            end else if (snapshot_busy && snapshot_read_phase == 1) begin
                frozen_value <=
                    event_valid_bits[frozen_bank][snapshot_scan_index] ?
                        event_snapshot_read_data : {COUNTER_W{1'b0}};
                snapshot_read_phase <= 2;
            end else if (snapshot_busy) begin
                snapshot_memory[snapshot_scan_index] <= snapshot_sum[COUNTER_W] ?
                    {COUNTER_W{1'b1}} : snapshot_sum[COUNTER_W-1:0];
                snapshot_valid_bits[snapshot_scan_index] <= 1'b1;
                if (snapshot_scan_index == INDEX_W'(COUNTERS - 1)) begin
                    snapshot_busy <= 1'b0;
                    snapshot_done <= 1'b1;
                    snapshot_read_phase <= '0;
                end else begin
                    snapshot_scan_index <= snapshot_scan_index + 1'b1;
                    snapshot_read_phase <= '0;
                end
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

// True dual-port BRAM delta store. Port A accepts one event every cycle and
// forwards read-during-write hazards; port B scans the inactive snapshot bank.
module qshell_event_delta_memory #(
    parameter int COUNTERS = 1,
    parameter int INDEX_W = 1,
    parameter int COUNTER_W = 64,
    parameter int DEPTH = 2 * COUNTERS,
    parameter int ADDR_W = $clog2(DEPTH)
) (
    input  logic                       clk,
    input  logic                       pipeline_reset,
    input  logic                       event_valid,
    input  logic                       event_bank,
    input  logic [INDEX_W-1:0]         event_index,
    input  logic                       event_initialized,
    input  logic                       snapshot_read_enable,
    input  logic                       snapshot_bank,
    input  logic [INDEX_W-1:0]         snapshot_index,
    output logic [COUNTER_W-1:0]       snapshot_read_data
);
    (* ram_style = "block" *) logic [COUNTER_W-1:0] memory[0:DEPTH-1];
    logic event_read_valid;
    logic [ADDR_W-1:0] event_read_address;
    logic [COUNTER_W-1:0] event_read_data;
    logic event_read_initialized;
    logic event_read_bypass_valid;
    logic [COUNTER_W-1:0] event_read_bypass_data;
    logic [COUNTER_W-1:0] event_current_value;
    logic [COUNTER_W:0] event_incremented_value;
    logic [ADDR_W-1:0] requested_event_address;
    logic [ADDR_W-1:0] requested_snapshot_address;

    always_comb begin
        requested_event_address = ADDR_W'(
            (event_bank ? COUNTERS : 0) + int'(event_index));
        requested_snapshot_address = ADDR_W'(
            (snapshot_bank ? COUNTERS : 0) + int'(snapshot_index));
        event_current_value = event_read_bypass_valid ?
                              event_read_bypass_data :
                              (event_read_initialized ? event_read_data : '0);
        event_incremented_value =
            {1'b0, event_current_value} + {{COUNTER_W{1'b0}}, 1'b1};
    end

    always_ff @(posedge clk) begin
        if (pipeline_reset) begin
            event_read_valid <= 1'b0;
            event_read_bypass_valid <= 1'b0;
        end else begin
            event_read_valid <= event_valid;
            if (event_valid) begin
                event_read_address <= requested_event_address;
                event_read_data <= memory[requested_event_address];
                event_read_initialized <= event_initialized;
                event_read_bypass_valid <=
                    event_read_valid &&
                    event_read_address == requested_event_address;
                event_read_bypass_data <= event_incremented_value[COUNTER_W] ?
                    {COUNTER_W{1'b1}} :
                    event_incremented_value[COUNTER_W-1:0];
            end else begin
                event_read_bypass_valid <= 1'b0;
            end
            if (event_read_valid)
                memory[event_read_address] <=
                    event_incremented_value[COUNTER_W] ?
                        {COUNTER_W{1'b1}} :
                        event_incremented_value[COUNTER_W-1:0];
            if (snapshot_read_enable)
                snapshot_read_data <= memory[requested_snapshot_address];
        end
    end
endmodule

module qshell_small_event_counter_bank #(
    parameter int COUNTERS = 1,
    parameter int INDEX_W = 1,
    parameter int COUNTER_W = 64
) (
    input  logic                               aclk,
    input  logic                               aresetn,
    input  logic                               clear,
    input  logic                               event_valid,
    input  logic [INDEX_W-1:0]                 event_index,
    output logic [COUNTERS-1:0][COUNTER_W-1:0] counters
);
    // Reset and clear are registered once per counter, next to it, so a far
    // reset/clear source drives COUNTERS flops instead of every counter bit
    // (b3-v71/v74: route-change counters R). While the registered copy is
    // set the output reads zero, and the counter restarts from the event of
    // that cycle, so the visible counts equal an undelayed clear.
    (* dont_touch = "true" *) logic [COUNTERS-1:0] clear_q = '1;
    logic [COUNTERS-1:0][COUNTER_W-1:0] count_q;

    always_comb
        for (int counter = 0; counter < COUNTERS; counter++)
            counters[counter] = clear_q[counter] ? '0 : count_q[counter];

    always_ff @(posedge aclk) begin
        // Keep event selection out of the counter data path: static
        // per-counter enables leave only the saturating increment on each
        // counter's data input.
        for (int counter = 0; counter < COUNTERS; counter++) begin
            clear_q[counter] <= !aresetn || clear;
            if (clear_q[counter])
                count_q[counter] <= COUNTER_W'(
                    event_valid && event_index == INDEX_W'(counter));
            else if (event_valid && event_index == INDEX_W'(counter))
                count_q[counter] <= &count_q[counter] ?
                    {COUNTER_W{1'b1}} : count_q[counter] + 1'b1;
        end
    end
endmodule
