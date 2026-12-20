`timescale 1ns / 1ps

// Non-fall-through local slot cut. Ready is a local occupancy credit, never a
// combinational function of downstream ready. Payload and authority travel
// together; reset/invalidation makes every stored beat inaccessible.
module qshell_stream_skid_stage #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter bit RECORD_LOCK = 1'b0,
    parameter bit CAPTURE_METADATA = 1'b0,
    // Request cuts flush on any live generation/endpoint change. Return cuts
    // carry the authority captured with each packet's first physical beat
    // and leave the decision to the validator (STALE_FLUSH = 0).
    parameter bit STALE_FLUSH = 1'b1,
    parameter int ROUTE_SLOTS = 4,
    parameter int ROUTE_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS)
) (
    input logic aclk, aresetn, invalidate,
    input logic [31:0] service_generation,
    input logic [31:0] service_endpoint,
    input logic [31:0] s_generation, s_endpoint,
    input logic [DATA_W-1:0] s_data,
    input logic [KEEP_W-1:0] s_keep,
    input logic s_last,
    input logic [ROUTE_W-1:0] s_route,
    input logic s_legacy,
    input logic s_valid,
    output logic s_ready,
    output logic [DATA_W-1:0] m_data,
    output logic [KEEP_W-1:0] m_keep,
    output logic m_last,
    output logic [ROUTE_W-1:0] m_route,
    output logic m_legacy,
    output logic [31:0] m_endpoint,
    output logic [31:0] m_generation,
    output logic m_valid,
    input logic m_ready,
    output logic empty,
    output logic [ROUTE_SLOTS-1:0] busy_routes,
    output logic [ROUTE_SLOTS-1:0][1:0] complete_records,
    output logic legacy_busy,
    // High in every cycle in which the stage discards its contents.
    output logic dropping
);
    // Explicit FF banks: no inferred LUTRAM at the physical boundary.
    logic [DATA_W-1:0] data_slot0, data_slot1;
    logic [KEEP_W-1:0] keep_slot0, keep_slot1;
    logic last_slot0, last_slot1, legacy_slot0, legacy_slot1;
    logic [ROUTE_W-1:0] route_slot0, route_slot1;
    logic [31:0] generation_slot0, generation_slot1;
    logic [31:0] endpoint_slot0, endpoint_slot1;
    // Local registered copies of the live authority: the stale decision uses
    // only FFs inside this stage, never a far register plus a wide compare.
    // A change is therefore observed one cycle after it is published, which
    // is equivalent to publishing it one cycle later.
    logic [31:0] observed_generation, observed_endpoint;
    // Registered "observed authority differs from the previous cycle".
    logic authority_changed;
    // Registered per-slot "captured authority differs from observed
    // authority", computed from the next-state values of both, so it equals
    // the direct compare exactly while keeping the 32-bit compares off the
    // valid/ready path.
    logic slot0_mismatch, slot1_mismatch;
    (* max_fanout = 32 *) logic read_ptr;
    (* max_fanout = 32 *) logic write_ptr;
    logic [1:0] count;
    logic push, pop, stale;
    logic input_record_active, completed_record_pending;

    always_comb begin
        empty = count == 0;
        m_data = read_ptr ? data_slot1 : data_slot0;
        m_keep = read_ptr ? keep_slot1 : keep_slot0;
        m_last = read_ptr ? last_slot1 : last_slot0;
        m_route = read_ptr ? route_slot1 : route_slot0;
        m_legacy = read_ptr ? legacy_slot1 : legacy_slot0;
        m_endpoint = read_ptr ? endpoint_slot1 : endpoint_slot0;
        m_generation = read_ptr ? generation_slot1 : generation_slot0;
        // An empty FIFO can still own an open record. Observe epochs even
        // without payload so an old tail cannot inherit a replacement image.
        // Without per-beat metadata every stored beat carries the observed
        // authority of its push, and any change flushes in the cycle it is
        // observed, so only captured metadata needs a content comparison.
        stale = STALE_FLUSH &&
                (authority_changed ||
                 (CAPTURE_METADATA && !empty &&
                  (read_ptr ? slot1_mismatch : slot0_mismatch)));
        s_ready = count != 2 && aresetn && !invalidate && !stale &&
                  (!RECORD_LOCK || input_record_active || !completed_record_pending);
        m_valid = !empty && aresetn && !invalidate && !stale;
        dropping = !aresetn || invalidate || stale;
        busy_routes = '0;
        complete_records = '0;
        legacy_busy = 1'b0;
        if (!empty) begin
            if (!m_legacy) begin
                busy_routes[m_route] = 1'b1;
                if (m_last)
                    complete_records[m_route] = 2'd1;
            end
            legacy_busy = m_legacy;
        end
        if (count == 2) begin
            if (!(read_ptr ? legacy_slot0 : legacy_slot1)) begin
                busy_routes[read_ptr ? route_slot0 : route_slot1] = 1'b1;
                if (read_ptr ? last_slot0 : last_slot1)
                    complete_records[read_ptr ? route_slot0 : route_slot1] =
                        complete_records[read_ptr ? route_slot0 : route_slot1] + 1'b1;
            end
            legacy_busy |= read_ptr ? legacy_slot0 : legacy_slot1;
        end
    end
    assign push = s_valid && s_ready;
    assign pop = m_valid && m_ready;

    // Payload banks carry no reset and their enables depend only on local
    // occupancy: the free entry is rewritten every cycle and becomes visible
    // only when a push advances the write pointer. Reset, invalidation and
    // upstream gating therefore never reach the wide data enables.
    // The bank enables are registered (computed from the next pointer and
    // count) and replicated, so no occupancy logic or wide fanout net sits
    // between the control registers and the bank CE pins.
    logic fill0, fill1;
    (* max_fanout = 32 *) logic fill0_q;
    (* max_fanout = 32 *) logic fill1_q;
    assign fill0 = fill0_q;
    assign fill1 = fill1_q;
`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (aresetn && (fill0_q != (count != 2 && !write_ptr) ||
                        fill1_q != (count != 2 && write_ptr)))
            $fatal(1, "registered skid bank enable mismatch");
`endif
    always_ff @(posedge aclk) begin
        if (fill1) begin
            data_slot1 <= s_data;
            keep_slot1 <= s_keep;
            last_slot1 <= s_last;
            route_slot1 <= s_route;
            legacy_slot1 <= s_legacy;
            generation_slot1 <= CAPTURE_METADATA ? s_generation : observed_generation;
            endpoint_slot1 <= CAPTURE_METADATA ? s_endpoint : observed_endpoint;
        end
        if (fill0) begin
            data_slot0 <= s_data;
            keep_slot0 <= s_keep;
            last_slot0 <= s_last;
            route_slot0 <= s_route;
            legacy_slot0 <= s_legacy;
            generation_slot0 <= CAPTURE_METADATA ? s_generation : observed_generation;
            endpoint_slot0 <= CAPTURE_METADATA ? s_endpoint : observed_endpoint;
        end
    end

    always_ff @(posedge aclk) begin
        observed_generation <= service_generation;
        observed_endpoint <= service_endpoint;
        slot0_mismatch <=
            (fill0 ? s_generation : generation_slot0) != service_generation ||
            (fill0 ? s_endpoint : endpoint_slot0) != service_endpoint;
        slot1_mismatch <=
            (fill1 ? s_generation : generation_slot1) != service_generation ||
            (fill1 ? s_endpoint : endpoint_slot1) != service_endpoint;
        authority_changed <= service_generation != observed_generation ||
                             service_endpoint != observed_endpoint;
        if (!aresetn || invalidate || stale) begin
            read_ptr <= 1'b0;
            write_ptr <= 1'b0;
            count <= '0;
            fill0_q <= 1'b1;
            fill1_q <= 1'b0;
            input_record_active <= 1'b0;
            completed_record_pending <= 1'b0;
        end else begin : advance
            logic write_ptr_next;
            logic [1:0] count_next;
            write_ptr_next = push ? !write_ptr : write_ptr;
            case ({push, pop})
                2'b10: count_next = count + 1'b1;
                2'b01: count_next = count - 1'b1;
                default: count_next = count;
            endcase
            fill0_q <= count_next != 2 && !write_ptr_next;
            fill1_q <= count_next != 2 && write_ptr_next;
            if (push) begin
                input_record_active <= !s_last;
                write_ptr <= !write_ptr;
            end
            if (pop)
                read_ptr <= !read_ptr;
            case ({push && s_last, pop && m_last})
                2'b10: completed_record_pending <= 1'b1;
                2'b01: completed_record_pending <= 1'b0;
                default: completed_record_pending <= completed_record_pending;
            endcase
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end
endmodule

// Registered two-entry token cut between shared blocks. Upstream ready is a
// registered local credit; downstream sees only registered payload. Payload
// banks take no reset or flush: pointers and count make them inaccessible.
// Adds one cycle of latency, sustains one token per cycle.
module qshell_token_cut #(
    parameter int W = 8
) (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic         flush,
    input  logic [W-1:0] s_data,
    input  logic         s_valid,
    output logic         s_ready,
    output logic [W-1:0] m_data,
    output logic         m_valid,
    input  logic         m_ready,
    // Stored entries, for callers that account for in-flight tokens.
    output logic [1:0]   entry_valid,
    output logic [1:0][W-1:0] entry_data
);
    logic [W-1:0] bank0, bank1;
    logic read_pointer, write_pointer;
    logic [1:0] count;
    logic push, pop;

    assign s_ready = count != 2'd2;
    assign m_valid = count != 2'd0;
    assign m_data = read_pointer ? bank1 : bank0;
    assign push = s_valid && s_ready;
    assign pop = m_valid && m_ready;
    assign entry_data[0] = bank0;
    assign entry_data[1] = bank1;
    always_comb begin
        entry_valid = '0;
        if (count == 2'd2) entry_valid = 2'b11;
        else if (count == 2'd1) entry_valid[read_pointer] = 1'b1;
    end

    always_ff @(posedge aclk) begin
        // The free bank is rewritten every cycle and becomes visible only
        // when a push advances the write pointer, so upstream valid never
        // reaches the bank enables.
        if (count != 2'd2 && !write_pointer) bank0 <= s_data;
        if (count != 2'd2 && write_pointer) bank1 <= s_data;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            read_pointer <= 1'b0;
            write_pointer <= 1'b0;
            count <= '0;
        end else begin
            if (push) write_pointer <= !write_pointer;
            if (pop) read_pointer <= !read_pointer;
            count <= count + (push ? 2'd1 : 2'd0) - (pop ? 2'd1 : 2'd0);
        end
    end
endmodule
