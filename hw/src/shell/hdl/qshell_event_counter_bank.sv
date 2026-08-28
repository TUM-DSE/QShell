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

    (* ram_style = "block" *) logic [COUNTER_W-1:0] event_memory[2][COUNTERS];
    (* ram_style = "block" *) logic [COUNTER_W-1:0] snapshot_memory[COUNTERS];
    logic [COUNTERS-1:0] event_valid_bits[2];
    logic [COUNTERS-1:0] snapshot_valid_bits;
    logic active_bank;

    logic event_command_valid;
    logic event_command_bank;
    logic [INDEX_W-1:0] event_command_index;
    logic [COUNTER_W:0] event_incremented_value;

    logic frozen_bank;
    logic snapshot_read_phase;
    logic [INDEX_W-1:0] snapshot_scan_index;
    logic [COUNTER_W-1:0] frozen_value;
    logic [COUNTER_W-1:0] snapshot_value;
    logic [COUNTER_W:0] snapshot_sum;

    always_comb begin
        event_incremented_value =
            {1'b0, event_valid_bits[event_command_bank][event_command_index] ?
                event_memory[event_command_bank][event_command_index] :
                {COUNTER_W{1'b0}}} + {{COUNTER_W{1'b0}}, 1'b1};
        snapshot_sum = {1'b0, snapshot_value} + {1'b0, frozen_value};
    end

    always_ff @(posedge aclk) begin
        snapshot_read_data <=
            snapshot_valid_bits[snapshot_read_index] ?
                snapshot_memory[snapshot_read_index] : {COUNTER_W{1'b0}};

        if (!aresetn || clear) begin
            event_command_valid <= 1'b0;
            event_valid_bits[0] <= '0;
            event_valid_bits[1] <= '0;
            snapshot_valid_bits <= '0;
            active_bank <= 1'b0;
            frozen_bank <= 1'b0;
            snapshot_busy <= 1'b0;
            snapshot_done <= 1'b0;
            snapshot_read_phase <= 1'b0;
            snapshot_scan_index <= '0;
            frozen_value <= '0;
            snapshot_value <= '0;
        end else begin
            snapshot_done <= 1'b0;
            event_command_valid <= event_valid && event_index < COUNTERS;
            if (event_valid && event_index < COUNTERS) begin
                event_command_bank <= active_bank;
                event_command_index <= event_index;
            end
            if (event_command_valid) begin
                event_memory[event_command_bank][event_command_index] <=
                    event_incremented_value[COUNTER_W] ?
                        {COUNTER_W{1'b1}} :
                        event_incremented_value[COUNTER_W-1:0];
                event_valid_bits[event_command_bank][event_command_index] <=
                    1'b1;
            end

            if (snapshot_capture && !snapshot_busy) begin
                frozen_bank <= active_bank;
                active_bank <= !active_bank;
                event_valid_bits[!active_bank] <= '0;
                snapshot_busy <= 1'b1;
                snapshot_read_phase <= 1'b0;
                snapshot_scan_index <= '0;
            end else if (snapshot_busy && !snapshot_read_phase) begin
                frozen_value <=
                    event_valid_bits[frozen_bank][snapshot_scan_index] ?
                        event_memory[frozen_bank][snapshot_scan_index] :
                        {COUNTER_W{1'b0}};
                snapshot_value <=
                    snapshot_valid_bits[snapshot_scan_index] ?
                        snapshot_memory[snapshot_scan_index] :
                        {COUNTER_W{1'b0}};
                snapshot_read_phase <= 1'b1;
            end else if (snapshot_busy) begin
                snapshot_memory[snapshot_scan_index] <= snapshot_sum[COUNTER_W] ?
                    {COUNTER_W{1'b1}} : snapshot_sum[COUNTER_W-1:0];
                snapshot_valid_bits[snapshot_scan_index] <= 1'b1;
                if (snapshot_scan_index == INDEX_W'(COUNTERS - 1)) begin
                    snapshot_busy <= 1'b0;
                    snapshot_done <= 1'b1;
                    snapshot_read_phase <= 1'b0;
                end else begin
                    snapshot_scan_index <= snapshot_scan_index + 1'b1;
                    snapshot_read_phase <= 1'b0;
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
    logic [COUNTER_W:0] incremented_value;

    always_comb begin
        incremented_value = {1'b0, counters[event_index]} +
                            {{COUNTER_W{1'b0}}, 1'b1};
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || clear)
            counters <= '0;
        else if (event_valid && event_index < COUNTERS)
            counters[event_index] <= incremented_value[COUNTER_W] ?
                {COUNTER_W{1'b1}} : incremented_value[COUNTER_W-1:0];
    end
endmodule
