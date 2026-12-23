`timescale 1ns / 1ps

// Two-entry, non-fall-through stream stage. Its upstream ready depends only on
// registered occupancy, while data/valid are presented from storage.
module qshell_stream_skid_stage #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int ROUTE_SLOTS = 4,
    parameter int ROUTE_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS)
) (
    input  logic                  aclk,
    input  logic                  aresetn,
    input  logic                  invalidate,
    input  logic [31:0]           service_generation,
    input  logic [DATA_W-1:0]     s_data,
    input  logic [KEEP_W-1:0]     s_keep,
    input  logic                  s_last,
    input  logic [ROUTE_W-1:0]    s_route,
    input  logic                  s_legacy,
    input  logic                  s_valid,
    output logic                  s_ready,
    output logic [DATA_W-1:0]     m_data,
    output logic [KEEP_W-1:0]     m_keep,
    output logic                  m_last,
    output logic [ROUTE_W-1:0]    m_route,
    output logic                  m_valid,
    input  logic                  m_ready,
    output logic                  empty,
    output logic [ROUTE_SLOTS-1:0] busy_routes,
    output logic                  legacy_busy
);
    // Explicit registers avoid inferring LUTRAM at the decoder boundary.
    logic [DATA_W-1:0] data_slot0;
    logic [DATA_W-1:0] data_slot1;
    logic [KEEP_W-1:0] keep_slot0;
    logic [KEEP_W-1:0] keep_slot1;
    logic last_slot0;
    logic last_slot1;
    logic [ROUTE_W-1:0] route_slot0;
    logic [ROUTE_W-1:0] route_slot1;
    logic legacy_slot0;
    logic legacy_slot1;
    logic [31:0] generation_slot0;
    logic [31:0] generation_slot1;
    logic read_ptr;
    logic write_ptr;
    logic [1:0] count;
    logic push;
    logic pop;
    logic stale_generation;

    always_comb begin
        empty = (count == 0);
        stale_generation = count != 0 &&
            ((read_ptr ? generation_slot1 : generation_slot0) !=
                 service_generation ||
             (count == 2 &&
              (read_ptr ? generation_slot0 : generation_slot1) !=
                  service_generation));
        s_ready = (count != 2) && aresetn && !invalidate &&
                  !stale_generation;
        m_valid = !empty && aresetn && !invalidate &&
                  !stale_generation;
        m_data = read_ptr ? data_slot1 : data_slot0;
        m_keep = read_ptr ? keep_slot1 : keep_slot0;
        m_last = read_ptr ? last_slot1 : last_slot0;
        m_route = read_ptr ? route_slot1 : route_slot0;
        busy_routes = '0;
        legacy_busy = 1'b0;
        if (count != 0) begin
            busy_routes[read_ptr ? route_slot1 : route_slot0] = 1'b1;
            legacy_busy = read_ptr ? legacy_slot1 : legacy_slot0;
        end
        if (count == 2) begin
            busy_routes[read_ptr ? route_slot0 : route_slot1] = 1'b1;
            legacy_busy |= read_ptr ? legacy_slot0 : legacy_slot1;
        end
        push = s_valid && s_ready;
        pop = m_valid && m_ready;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || invalidate || stale_generation) begin
            read_ptr <= 1'b0;
            write_ptr <= 1'b0;
            count <= 2'd0;
        end else begin
            if (push) begin
                if (write_ptr) begin
                    data_slot1 <= s_data;
                    keep_slot1 <= s_keep;
                    last_slot1 <= s_last;
                    route_slot1 <= s_route;
                    legacy_slot1 <= s_legacy;
                    generation_slot1 <= service_generation;
                end else begin
                    data_slot0 <= s_data;
                    keep_slot0 <= s_keep;
                    last_slot0 <= s_last;
                    route_slot0 <= s_route;
                    legacy_slot0 <= s_legacy;
                    generation_slot0 <= service_generation;
                end
                write_ptr <= ~write_ptr;
            end
            if (pop)
                read_ptr <= ~read_ptr;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end
endmodule
