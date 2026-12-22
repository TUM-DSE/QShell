`timescale 1ns / 1ps

// Physical slot boundary. The shared service and every slot are connected by
// a fixed-latency, credit-controlled link:
//
//   request: shared cut -> qshell_slot_request_tx -> RELAY_STAGES registers
//            -> qshell_slot_edge request FIFO -> slot
//   return:  slot -> qshell_slot_edge register -> RELAY_STAGES registers
//            -> qshell_slot_return_rx FIFO -> shared raw framing
//
// No ready signal crosses the link. Both ends see the same invalidation in the
// same cycle because each end registers it from the same source. Beats or
// acknowledgements that were already inside the relay when invalidation
// occurred arrive within RELAY_STAGES cycles afterwards and are discarded, so
// the relay registers themselves need neither reset nor invalidation.
//
// The edge is placed next to its slot; the relay registers are left to the
// placer between the two ends.

package qshell_slot_link_pkg;
    // Registered host ingress cut in front of the dispatcher.
    function automatic int host_ingress_added_cycles();
        return 1;
    endfunction
    // Registered host egress cut after the frame stage / passthrough return.
    function automatic int host_egress_added_cycles();
        return 1;
    endfunction
    // Registered dispatch token between dispatcher and scheduler.
    function automatic int dispatch_token_added_cycles();
        return 1;
    endfunction
    // Scheduler output-queue input stage (route memory and application
    // boundary are separate placement hops).
    function automatic int output_queue_added_cycles();
        return 1;
    endfunction
    // Request: relay stages plus the edge FIFO output register.
    function automatic int request_added_cycles(input int relay_stages);
        return relay_stages + 1;
    endfunction
    // Return: edge register, relay stages and the shared receive FIFO.
    function automatic int return_added_cycles(input int relay_stages);
        return relay_stages + 2;
    endfunction
    // Credits cover one full round trip so the link sustains one beat per cycle.
    function automatic int request_depth(input int relay_stages);
        return 2 * relay_stages + 3;
    endfunction
    function automatic int return_depth(input int relay_stages);
        return 2 * relay_stages + 4;
    endfunction
endpackage

// Plain register pipeline. Placement is free; no reset is needed (see above).
module qshell_slot_pipe #(
    parameter int WIDTH = 1,
    parameter int STAGES = 1
) (
    input logic aclk,
    input logic [WIDTH-1:0] d,
    output logic [WIDTH-1:0] q
);
    if (STAGES == 0) begin : passthrough
        assign q = d;
    end else begin : registers
        // One hierarchy level per stage so placement can pin each stage
        // along the lane (stage[k] is the k-th register from the input).
        logic [STAGES:0][WIDTH-1:0] lane;
        assign lane[0] = d;
        for (genvar index = 0; index < STAGES; index++) begin : stage
            (* shreg_extract = "no" *) logic [WIDTH-1:0] q_reg;
            always_ff @(posedge aclk) q_reg <= lane[index];
            assign lane[index + 1] = q_reg;
        end
        assign q = lane[STAGES];
    end
endmodule

// Shared side of the request link. Forwards cut output while credit is
// available and keeps every forwarded beat in the per-route accounting until
// the edge acknowledges physical delivery to the slot.
module qshell_slot_request_tx #(
    parameter int RELAY_STAGES = 1,
    parameter int DEPTH = 2 * RELAY_STAGES + 3,
    parameter int ROUTE_SLOTS = 4,
    parameter int ROUTE_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS),
    parameter int COUNT_W = $clog2(DEPTH + 1)
) (
    input logic aclk,
    input logic aresetn,
    // Same-cycle copy of the edge's invalidation (cut flush or reset).
    input logic invalidate,
    input logic s_valid,
    output logic s_ready,
    input logic s_last,
    input logic [ROUTE_W-1:0] s_route,
    input logic s_legacy,
    output logic send,
    input logic ack_valid,
    input logic ack_last,
    input logic [ROUTE_W-1:0] ack_route,
    input logic ack_legacy,
    // The slot held off a presented beat in the edge (telemetry).
    input logic ack_stall,
    output logic stall_event,
    output logic [ROUTE_SLOTS-1:0] busy_routes,
    output logic [ROUTE_SLOTS-1:0][COUNT_W-1:0] complete_records,
    output logic legacy_busy
);
    localparam int WINDOW_W = $clog2(RELAY_STAGES + 2);
    logic [COUNT_W-1:0] credits;
    logic [ROUTE_SLOTS-1:0][COUNT_W-1:0] route_beats, route_terminals;
    logic [COUNT_W-1:0] legacy_beats;
    logic [WINDOW_W-1:0] ignore_window;
    logic ack;

    assign s_ready = credits != 0;
    assign send = s_valid && s_ready;
    // Acknowledgements of deliveries before an invalidation arrive within
    // RELAY_STAGES + 1 cycles of it (the edge observes an authority change
    // one cycle after the shared cut); the corresponding beats are already
    // gone.
    assign ack = ack_valid && ignore_window == 0;
    assign stall_event = ack_stall && ignore_window == 0;
`ifndef SYNTHESIS
    // An acknowledgement that outlived the ignore window would return a
    // credit for a beat that the invalidation already reclaimed.
    always_ff @(posedge aclk)
        if (aresetn && !invalidate && ack && !send && credits == COUNT_W'(DEPTH))
            $fatal(1, "request link acknowledgement outlived its invalidation");
`endif

    // Per-route accounting updates from registered send/ack events so the
    // route-decoded counters do not sit behind the upstream valid/route
    // cone. A send in flight to the counters is added back for the outputs
    // (no undercount); a pending ack only delays the decrement (conservative).
    logic send_q, send_last_q, send_legacy_q, ack_q, ack_last_q, ack_legacy_q;
    logic [ROUTE_W-1:0] send_route_q, ack_route_q;

    always_comb begin
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            busy_routes[route] = route_beats[route] != 0 ||
                (send_q && !send_legacy_q && send_route_q == ROUTE_W'(route));
            complete_records[route] = route_terminals[route] +
                COUNT_W'(send_q && !send_legacy_q && send_last_q &&
                         send_route_q == ROUTE_W'(route));
        end
        legacy_busy = legacy_beats != 0 || (send_q && send_legacy_q);
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || invalidate) begin
            credits <= COUNT_W'(DEPTH);
            route_beats <= '0;
            route_terminals <= '0;
            legacy_beats <= '0;
            ignore_window <= WINDOW_W'(RELAY_STAGES + 1);
            send_q <= 1'b0;
            ack_q <= 1'b0;
        end else begin
            if (ignore_window != 0)
                ignore_window <= ignore_window - 1'b1;
            credits <= credits - COUNT_W'(send) + COUNT_W'(ack);
            send_q <= send;
            ack_q <= ack;
            legacy_beats <= legacy_beats + COUNT_W'(send_q && send_legacy_q) -
                            COUNT_W'(ack_q && ack_legacy_q);
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                route_beats[route] <= route_beats[route] +
                    COUNT_W'(send_q && !send_legacy_q &&
                             send_route_q == ROUTE_W'(route)) -
                    COUNT_W'(ack_q && !ack_legacy_q &&
                             ack_route_q == ROUTE_W'(route));
                route_terminals[route] <= route_terminals[route] +
                    COUNT_W'(send_q && !send_legacy_q && send_last_q &&
                             send_route_q == ROUTE_W'(route)) -
                    COUNT_W'(ack_q && !ack_legacy_q && ack_last_q &&
                             ack_route_q == ROUTE_W'(route));
            end
        end
    end

    always_ff @(posedge aclk) begin
        send_last_q <= s_last;
        send_legacy_q <= s_legacy;
        send_route_q <= s_route;
        ack_last_q <= ack_last;
        ack_legacy_q <= ack_legacy;
        ack_route_q <= ack_route;
    end
endmodule

// Shared side of the return link: receive FIFO whose occupancy is bounded by
// the edge's credits. Its output is the slot's raw stream for the shared
// framing, drain and capture logic.
module qshell_slot_return_rx #(
    parameter int RELAY_STAGES = 1,
    parameter int DEPTH = 2 * RELAY_STAGES + 4,
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input logic aclk,
    input logic aresetn,
    input logic s_valid,
    input logic [DATA_W-1:0] s_data,
    input logic [KEEP_W-1:0] s_keep,
    input logic s_last,
    input logic [31:0] s_generation,
    input logic [31:0] s_endpoint,
    output logic m_valid,
    input logic m_ready,
    output logic [DATA_W-1:0] m_data,
    output logic [KEEP_W-1:0] m_keep,
    output logic m_last,
    output logic [31:0] m_generation,
    output logic [31:0] m_endpoint,
    output logic empty,
    output logic credit
);
    localparam int PTR_W = DEPTH <= 1 ? 1 : $clog2(DEPTH);
    localparam int WINDOW_W = $clog2(RELAY_STAGES + 3);
    localparam int ENTRY_W = DATA_W + KEEP_W + 1 + 64;
    (* ram_style = "registers" *) logic [ENTRY_W-1:0] entries [DEPTH];
    logic [PTR_W-1:0] read_ptr, write_ptr;
    logic [PTR_W:0] count;
    logic [WINDOW_W-1:0] drop_window;
    logic push, pop;

    assign empty = count == 0;
    assign m_valid = !empty && aresetn;
    assign {m_data, m_keep, m_last, m_generation, m_endpoint} = entries[read_ptr];
    // Beats sent before a reset arrive within RELAY_STAGES + 1 cycles of it.
    assign push = s_valid && aresetn && drop_window == 0;
    assign pop = m_valid && m_ready;

    function automatic logic [PTR_W-1:0] next_ptr(input logic [PTR_W-1:0] ptr);
        return ptr == PTR_W'(DEPTH - 1) ? '0 : ptr + 1'b1;
    endfunction

    // The free entry at the write pointer is rewritten every cycle; a push
    // only advances the pointer. Credits guarantee it is free whenever a
    // beat can arrive, and reset never reaches the payload enables.
    // Per-entry write enables are registered from the next pointer and
    // count, one-hot, and replicated.
    (* max_fanout = 32 *) logic [DEPTH-1:0] fill_q;
    function automatic logic [DEPTH-1:0] fill_vector(
        input logic [PTR_W-1:0] ptr,
        input logic [PTR_W:0] occupancy
    );
        fill_vector = '0;
        if (occupancy != (PTR_W + 1)'(DEPTH))
            fill_vector[ptr] = 1'b1;
    endfunction
`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (aresetn && fill_q != fill_vector(write_ptr, count))
            $fatal(1, "registered return entry enable mismatch");
`endif
    always_ff @(posedge aclk)
        for (int entry = 0; entry < DEPTH; entry++)
            if (fill_q[entry])
                entries[entry] <= {s_data, s_keep, s_last, s_generation, s_endpoint};

    always_ff @(posedge aclk) begin
        credit <= pop;
        if (!aresetn) begin
            read_ptr <= '0;
            write_ptr <= '0;
            count <= '0;
            fill_q <= fill_vector('0, '0);
            drop_window <= WINDOW_W'(RELAY_STAGES + 1);
            credit <= 1'b0;
        end else begin
            if (drop_window != 0)
                drop_window <= drop_window - 1'b1;
            if (push)
                write_ptr <= next_ptr(write_ptr);
            if (pop)
                read_ptr <= next_ptr(read_ptr);
            count <= count + (PTR_W + 1)'(push) - (PTR_W + 1)'(pop);
            fill_q <= fill_vector(push ? next_ptr(write_ptr) : write_ptr,
                                  count + (PTR_W + 1)'(push) - (PTR_W + 1)'(pop));
        end
    end
endmodule

// Slot side of both links. Every control input is registered here from the
// same source as its shared-side copy, so both ends change in the same cycle.
module qshell_slot_edge #(
    parameter int RELAY_STAGES = 1,
    parameter int REQUEST_DEPTH = 2 * RELAY_STAGES + 3,
    parameter int RETURN_DEPTH = 2 * RELAY_STAGES + 4,
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int ROUTE_SLOTS = 4,
    parameter int ROUTE_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS)
) (
    input logic aclk,
    // Sources of the local registered controls.
    input logic reset_source_n,
    input logic decouple_source,
    input logic flush_source,
    input logic [31:0] service_generation,
    input logic [31:0] service_endpoint,
    // Request link input and slot output.
    input logic req_valid,
    input logic [DATA_W-1:0] req_data,
    input logic [KEEP_W-1:0] req_keep,
    input logic req_last,
    input logic [ROUTE_W-1:0] req_route,
    input logic req_legacy,
    output logic m_valid,
    input logic m_ready,
    output logic [DATA_W-1:0] m_data,
    output logic [KEEP_W-1:0] m_keep,
    output logic m_last,
    output logic ack_valid,
    output logic ack_last,
    output logic [ROUTE_W-1:0] ack_route,
    output logic ack_legacy,
    output logic ack_stall,
    // Slot input and return link output.
    input logic s_valid,
    output logic s_ready,
    input logic [DATA_W-1:0] s_data,
    input logic [KEEP_W-1:0] s_keep,
    input logic s_last,
    output logic ret_valid,
    output logic [DATA_W-1:0] ret_data,
    output logic [KEEP_W-1:0] ret_keep,
    output logic ret_last,
    output logic [31:0] ret_generation,
    output logic [31:0] ret_endpoint,
    input logic ret_credit
);
    // The entry write enable is registered: a one-hot write position that is
    // set only while the FIFO will not be full, computed from next-state
    // pointer and count, replicated per REQ_CHUNK-bit slice (b2-v50:
    // req_count → req_entries CE L2, −1.8 ns on fanout). A spare entry
    // instead overflowed the slot-edge pblock (b2-v52).
    localparam int REQ_SLOTS = REQUEST_DEPTH;
    localparam int REQ_PTR_W = REQ_SLOTS <= 1 ? 1 : $clog2(REQ_SLOTS);
    localparam int REQ_CHUNK = 64;
    localparam int REQ_ENTRY_W = DATA_W + KEEP_W + 1 + ROUTE_W + 1;
    localparam int REQ_WINDOW_W = $clog2(RELAY_STAGES + 2);
    localparam int RET_COUNT_W = $clog2(RETURN_DEPTH + 1);
    localparam int RET_WINDOW_W = $clog2(RELAY_STAGES + 3);

    // These registers have the same inputs as copies on the shared side.
    // Without DONT_TOUCH, synthesis merges them, and shared logic then reads
    // a register placed next to the slot (or the edge reads one placed with
    // the shared logic), which re-creates the long hop the link removes.
    (* dont_touch = "true" *) logic reset_n, decoupled, flushing;
    (* dont_touch = "true" *) logic [31:0] observed_generation, observed_endpoint;
    // previous_* only feed the simulation check of the registered
    // invalidate; synthesis removes them.
    logic [31:0] previous_generation, previous_endpoint;
    always_ff @(posedge aclk) begin
        reset_n <= reset_source_n;
        decoupled <= decouple_source;
        flushing <= flush_source;
        observed_generation <= service_generation;
        observed_endpoint <= service_endpoint;
        previous_generation <= observed_generation;
        previous_endpoint <= observed_endpoint;
    end

    // Request FIFO. Invalidation matches the shared request cut: reset,
    // decouple, epoch flush or a change of the slot's generation/endpoint.
    // Registered one cycle early from the values that load reset_n,
    // decoupled, flushing and observed_*, so it equals the direct
    // expression every cycle while keeping the 32-bit compares off m_valid
    // and the request write enables (A72 e542y124re: observed_generation →
    // wrapper slice CE, 6 levels; b3-v74: decouple_q → req_write_onehot).
    (* dont_touch = "true" *) logic invalidate = 1'b1;
    always_ff @(posedge aclk)
        invalidate <= !reset_source_n || decouple_source || flush_source ||
                      service_generation != observed_generation ||
                      service_endpoint != observed_endpoint;
`ifndef SYNTHESIS
    logic invalidate_checked = 1'b0;
    always_ff @(posedge aclk) invalidate_checked <= 1'b1;
    always_ff @(posedge aclk)
        if (invalidate_checked && invalidate != (!reset_n || decoupled || flushing ||
                observed_generation != previous_generation ||
                observed_endpoint != previous_endpoint))
            $fatal(1, "registered slot-link invalidate diverged");
`endif

    localparam int REQ_CHUNKS = (REQ_ENTRY_W + REQ_CHUNK - 1) / REQ_CHUNK;
    (* ram_style = "registers" *) logic [REQ_ENTRY_W-1:0] req_entries [REQ_SLOTS];
    (* dont_touch = "true" *) logic [REQ_CHUNKS-1:0][REQ_SLOTS-1:0] req_write_onehot;
    logic [REQ_PTR_W-1:0] req_write_ptr_next;
    logic [REQ_PTR_W:0] req_count_next;
    logic [REQ_PTR_W-1:0] req_read_ptr, req_write_ptr;
    logic [REQ_PTR_W:0] req_count;
    logic [REQ_WINDOW_W-1:0] req_drop_window;
    logic req_push, req_pop;
    logic head_route_legacy, head_last;
    logic [ROUTE_W-1:0] head_route;

    function automatic logic [REQ_PTR_W-1:0] req_next(input logic [REQ_PTR_W-1:0] ptr);
        return ptr == REQ_PTR_W'(REQ_SLOTS - 1) ? '0 : ptr + 1'b1;
    endfunction

    assign {m_data, m_keep, head_last, head_route, head_route_legacy} = req_entries[req_read_ptr];
    assign m_last = head_last;
    assign m_valid = req_count != 0 && !invalidate;
    assign req_pop = m_valid && m_ready;
    // Beats forwarded before an invalidation arrive within RELAY_STAGES
    // cycles of it and are destroyed with the rest of the buffered request.
    assign req_push = req_valid && !invalidate && req_drop_window == 0;

    assign req_write_ptr_next = invalidate ? '0 :
        req_push ? req_next(req_write_ptr) : req_write_ptr;
    assign req_count_next = invalidate ? '0 :
        req_count + (REQ_PTR_W + 1)'(req_push) - (REQ_PTR_W + 1)'(req_pop);

    for (genvar chunk = 0; chunk < REQ_CHUNKS; chunk++) begin : req_write_chunks
        localparam int LO = chunk * REQ_CHUNK;
        localparam int W = REQ_ENTRY_W - LO < REQ_CHUNK ? REQ_ENTRY_W - LO : REQ_CHUNK;
        always_ff @(posedge aclk) begin
            for (int entry = 0; entry < REQ_SLOTS; entry++)
                req_write_onehot[chunk][entry] <=
                    req_write_ptr_next == REQ_PTR_W'(entry) &&
                    req_count_next != (REQ_PTR_W + 1)'(REQUEST_DEPTH);
            for (int entry = 0; entry < REQ_SLOTS; entry++)
                if (req_write_onehot[chunk][entry])
                    req_entries[entry][LO +: W] <=
                        W'({req_data, req_keep, req_last, req_route, req_legacy} >> LO);
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (reset_n && req_write_onehot[0] !=
            (req_count == (REQ_PTR_W + 1)'(REQUEST_DEPTH) ? '0 :
             REQ_SLOTS'(1) << req_write_ptr))
            $fatal(1, "request write position copy diverged");
`endif

    always_ff @(posedge aclk) begin
        ack_valid <= req_pop;
        ack_stall <= m_valid && !m_ready;
        ack_last <= head_last;
        ack_route <= head_route;
        ack_legacy <= head_route_legacy;
        if (invalidate) begin
            req_read_ptr <= '0;
            req_write_ptr <= '0;
            req_count <= '0;
            req_drop_window <= REQ_WINDOW_W'(RELAY_STAGES);
            ack_valid <= 1'b0;
            ack_stall <= 1'b0;
        end else begin
            if (req_drop_window != 0)
                req_drop_window <= req_drop_window - 1'b1;
            if (req_push)
                req_write_ptr <= req_next(req_write_ptr);
            if (req_pop)
                req_read_ptr <= req_next(req_read_ptr);
            req_count <= req_count + (REQ_PTR_W + 1)'(req_push) - (REQ_PTR_W + 1)'(req_pop);
        end
    end

    // Return register. The slot sees a local credit, never shared state.
    // Generation and endpoint are captured from the local copies with the
    // packet's first beat; continuation beats inherit them. A stamp can only
    // be older than the live value, never newer, so a delayed beat from a
    // previous image is still attributed to that image.
    logic [RET_COUNT_W-1:0] ret_credits;
    logic [RET_WINDOW_W-1:0] ret_credit_window;
    logic ret_packet_open;
    logic [31:0] ret_packet_generation, ret_packet_endpoint;
    logic ret_accept;
    assign s_ready = reset_n && ret_credits != 0;
    assign ret_accept = s_valid && s_ready;

    always_ff @(posedge aclk) begin
        ret_valid <= ret_accept;
        ret_data <= s_data;
        ret_keep <= s_keep;
        ret_last <= s_last;
        ret_generation <= ret_packet_open ? ret_packet_generation : observed_generation;
        ret_endpoint <= ret_packet_open ? ret_packet_endpoint : observed_endpoint;
        // Load while no packet is open, independent of accept: the value
        // is read only while a packet is open, and the load in the first
        // beat's cycle is the one it keeps. Keeps the slot's valid (behind
        // the decouple gate, b2-v46 L3) off these 64 enables.
        if (!ret_packet_open) begin
            ret_packet_generation <= observed_generation;
            ret_packet_endpoint <= observed_endpoint;
        end
        if (!reset_n) begin
            ret_valid <= 1'b0;
            ret_packet_open <= 1'b0;
            ret_credits <= RET_COUNT_W'(RETURN_DEPTH);
            // Credits for pops before the reset arrive within
            // RELAY_STAGES + 1 cycles of it.
            ret_credit_window <= RET_WINDOW_W'(RELAY_STAGES + 1);
        end else begin
            if (ret_credit_window != 0)
                ret_credit_window <= ret_credit_window - 1'b1;
            if (ret_accept)
                ret_packet_open <= !s_last;
            ret_credits <= ret_credits - RET_COUNT_W'(ret_accept) +
                           RET_COUNT_W'(ret_credit && ret_credit_window == 0);
        end
    end
endmodule
