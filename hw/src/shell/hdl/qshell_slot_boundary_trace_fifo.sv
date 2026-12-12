`timescale 1ns / 1ps

// Lightweight, in-order slot trace backend. Request starts are queued per slot;
// correction TLAST consumes only that slot's FIFO head. There is no global CAM.
module qshell_slot_boundary_trace_fifo #(
    parameter int SLOT_COUNT = 1,
    parameter int CAPACITY = 16,
    parameter int SLOT_BITS = (SLOT_COUNT <= 1) ? 1 : $clog2(SLOT_COUNT),
    parameter int INDEX_BITS = (CAPACITY <= 1) ? 1 : $clog2(CAPACITY)
) (
    input logic aclk,
    input logic aresetn,
    input logic [SLOT_COUNT-1:0] request_accept,
    input logic [SLOT_COUNT-1:0] request_last,
    input logic [SLOT_COUNT-1:0][511:0] request_data,
    input logic [SLOT_COUNT-1:0][63:0] request_keep,
    input logic [SLOT_COUNT-1:0] correction_accept,
    input logic [SLOT_COUNT-1:0] correction_last_accept,
    input logic [SLOT_COUNT-1:0][511:0] correction_data,
    input logic [SLOT_COUNT-1:0][63:0] correction_keep,
    input logic [SLOT_COUNT-1:0][31:0] endpoint_id,
    input logic [SLOT_COUNT-1:0][31:0] owner_generation,
    input logic [63:0] telemetry_cycle,
    input logic clear,
    input logic arm,
    input logic freeze,
    input logic read_request,
    input logic [INDEX_BITS-1:0] read_index,
    output logic enabled,
    output logic frozen,
    output logic [31:0] epoch,
    output logic [INDEX_BITS:0] count,
    output logic overflow,
    output logic invalid,
    output logic read_valid,
    output logic [415:0] read_record
);
    localparam int FIFO_COUNT_BITS = (CAPACITY <= 1) ? 1 : $clog2(CAPACITY + 1);

    logic [INDEX_BITS-1:0] fifo_write [SLOT_COUNT];
    logic [INDEX_BITS-1:0] fifo_read [SLOT_COUNT];
    logic [FIFO_COUNT_BITS-1:0] fifo_count [SLOT_COUNT];
    (* ram_style = "distributed" *) logic [63:0] fifo_start [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_endpoint [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_generation [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_context [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_round [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_schema [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_capability [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_version [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [31:0] fifo_sequence [SLOT_COUNT][CAPACITY];
    (* ram_style = "distributed" *) logic [415:0] records [CAPACITY];
    // One observer-only accepted-beat stage. Payload storage is intentionally
    // unreset; valid bits own it and retain the original handshake cycle.
    logic [SLOT_COUNT-1:0] event_request_valid;
    logic [SLOT_COUNT-1:0] event_request_last;
    logic [SLOT_COUNT-1:0][383:0] event_request_data;
    logic [SLOT_COUNT-1:0][47:0] event_request_keep;
    logic [SLOT_COUNT-1:0] event_correction_valid;
    logic [SLOT_COUNT-1:0] event_correction_last;
    logic [SLOT_COUNT-1:0][383:0] event_correction_data;
    logic [SLOT_COUNT-1:0][63:0] event_correction_keep;
    logic [SLOT_COUNT-1:0][SLOT_BITS-1:0] event_slot;
    logic [SLOT_COUNT-1:0][31:0] event_endpoint;
    logic [SLOT_COUNT-1:0][31:0] event_generation;
    logic [63:0] event_cycle;
    logic [SLOT_COUNT-1:0] request_active;
    logic [SLOT_COUNT-1:0] correction_active;
    logic [SLOT_COUNT-1:0] correction_header_valid;
    logic [SLOT_COUNT-1:0] correction_matches_head;
    logic [SLOT_COUNT-1:0][31:0] correction_context;
    logic [SLOT_COUNT-1:0][31:0] correction_round;
    logic [SLOT_COUNT-1:0][31:0] correction_capability;
    logic [SLOT_COUNT-1:0][31:0] correction_version;
    logic [SLOT_COUNT-1:0][31:0] correction_sequence;
    logic [SLOT_COUNT-1:0][31:0] correction_endpoint;
    logic [SLOT_COUNT-1:0][31:0] correction_generation;
    logic [SLOT_COUNT-1:0][31:0] correction_remaining;

    function automatic logic [63:0] payload_keep(input logic [6:0] bytes);
        logic [63:0] result;
        begin
            result = '0;
            for (int i = 0; i < 64; i++)
                if (i < bytes) result[i] = 1'b1;
            return result;
        end
    endfunction

    // This backend only pairs one END_OF_ROUND request record with the next
    // in-order correction per slot. Other request flags fail closed here.
    function automatic logic request_first_frame_valid(
        input logic [383:0] data,
        input logic [47:0] keep
    );
        request_first_frame_valid = data[31:0] == 32'h3248_5351 &&
            data[39:32] == 8'd2 && data[79:64] == 16'd48 &&
            data[95:80] == 16'd0 && !(| (data[63:48] & 16'hfffe)) &&
            data[63:48] == 16'h0001 && data[47:40] == 8'd1 &&
            keep == 48'hffff_ffff_ffff;
    endfunction

    function automatic logic correction_first_frame_valid(
        input logic [383:0] data,
        input logic [63:0] keep,
        input logic last
    );
        logic [31:0] bytes;
        begin
            bytes = data[127:96];
            correction_first_frame_valid =
                data[31:0] == 32'h3248_5351 && data[39:32] == 8'd2 &&
                data[79:64] == 16'd48 && data[95:80] == 16'd0 &&
                !(| (data[63:48] & 16'hfffc)) && data[47:40] == 8'd2 &&
                keep[47:0] == 48'hffff_ffff_ffff &&
                ((bytes <= 16 && keep == payload_keep(7'(48 + bytes)) && last) ||
                 (bytes > 16 && keep == 64'hffff_ffff_ffff_ffff && !last));
        end
    endfunction

    function automatic logic correction_continuation_valid(
        input logic [31:0] remaining,
        input logic [63:0] keep,
        input logic last
    );
        logic [6:0] beat_bytes;
        begin
            beat_bytes = remaining > 64 ? 7'd64 : 7'(remaining);
            correction_continuation_valid = remaining != 0 &&
                keep == payload_keep(beat_bytes) && (last == (remaining <= 64));
        end
    endfunction

    always_ff @(posedge aclk) begin : fifo_trace_state
        logic [31:0] completed_this_cycle;
        logic [31:0] context_id;
        logic [31:0] round_id;
        logic [31:0] capability_id;
        logic [31:0] route_version;
        logic [31:0] sequence_id;
        logic request_push;
        logic correction_first;
        logic correction_complete;
        logic request_header_valid;
        logic response_header_valid;
        logic response_matches_head;
        logic response_matches_new;
        logic pair_from_new;
        logic pair_valid;
        logic [31:0] response_context_id;
        logic [31:0] response_round_id;
        logic [31:0] response_capability_id;
        logic [31:0] response_version_id;
        logic [31:0] response_sequence_id;
        logic [31:0] response_owner_endpoint;
        logic [31:0] response_owner_generation;
        logic [INDEX_BITS-1:0] head_index;
        logic [63:0] pair_start;
        logic [31:0] pair_endpoint;
        logic [31:0] pair_generation;
        logic [31:0] pair_context;
        logic [31:0] pair_round;
        logic [31:0] pair_schema;
        logic [31:0] pair_capability;
        logic [31:0] pair_version;
        logic [31:0] pair_sequence;
        logic do_push;
        logic do_pop;
        logic captured_owner_valid;
        if (!aresetn) begin
            enabled <= 1'b0;
            frozen <= 1'b0;
            epoch <= '0;
            count <= '0;
            overflow <= 1'b0;
            invalid <= 1'b0;
            read_valid <= 1'b0;
            event_request_valid <= '0;
            event_correction_valid <= '0;
            request_active <= '0;
            correction_active <= '0;
            correction_header_valid <= '0;
            correction_matches_head <= '0;
            for (int slot = 0; slot < SLOT_COUNT; slot++) begin
                fifo_write[slot] <= '0;
                fifo_read[slot] <= '0;
                fifo_count[slot] <= '0;
            end
        end else begin
            read_valid <= 1'b0;
            if (read_request && frozen && {1'b0, read_index} < count) begin
                read_record <= records[read_index];
                read_valid <= 1'b1;
            end
            if (clear) begin
                enabled <= 1'b0;
                frozen <= freeze;
                count <= '0;
                overflow <= 1'b0;
                invalid <= epoch == 32'hffff_ffff;
                event_request_valid <= '0;
                event_correction_valid <= '0;
                if (freeze && (|request_accept || |correction_accept ||
                    |event_request_valid || |event_correction_valid ||
                    |request_active || |correction_active)) invalid <= 1'b1;
                if (epoch != 32'hffff_ffff) epoch <= epoch + 1'b1;
                request_active <= '0;
                correction_active <= '0;
                correction_header_valid <= '0;
                correction_matches_head <= '0;
                for (int slot = 0; slot < SLOT_COUNT; slot++) begin
                    fifo_write[slot] <= '0;
                    fifo_read[slot] <= '0;
                    fifo_count[slot] <= '0;
                    if (freeze && fifo_count[slot] != 0) invalid <= 1'b1;
                end
            end else begin
                if (arm && !frozen) enabled <= 1'b1;
                if (freeze) begin
                    enabled <= 1'b0;
                    frozen <= 1'b1;
                end
                completed_this_cycle = 0;
                if (freeze) begin
                    if (|request_accept || |correction_accept ||
                        |event_request_valid || |event_correction_valid ||
                        |request_active || |correction_active) invalid <= 1'b1;
                    event_request_valid <= '0;
                    event_correction_valid <= '0;
                    for (int slot = 0; slot < SLOT_COUNT; slot++)
                        if (fifo_count[slot] != 0) invalid <= 1'b1;
                end else if (enabled && !frozen) begin
                    for (int slot = 0; slot < SLOT_COUNT; slot++) begin
                        request_push = 1'b0;
                        captured_owner_valid =
                            event_endpoint[slot] == endpoint_id[slot] &&
                            event_generation[slot] == owner_generation[slot];
                        if ((event_request_valid[slot] || event_correction_valid[slot]) &&
                            !captured_owner_valid) invalid <= 1'b1;
                        correction_first = event_correction_valid[slot] &&
                            !correction_active[slot];
                        correction_complete = event_correction_valid[slot] &&
                            event_correction_last[slot];
                        request_header_valid = 1'b0;
                        if (event_request_valid[slot] && captured_owner_valid) begin
                            if (request_active[slot]) begin
                                if (event_request_last[slot]) request_active[slot] <= 1'b0;
                            end else begin
                                request_active[slot] <= !event_request_last[slot];
                                request_header_valid = request_first_frame_valid(
                                    event_request_data[slot], event_request_keep[slot]);
                                if (!request_header_valid) begin
                                    invalid <= 1'b1;
                                end else begin
                                    request_push = 1'b1;
                                end
                            end
                        end

                        response_header_valid = 1'b0;
                        response_matches_head = 1'b0;
                        response_matches_new = 1'b0;
                        pair_from_new = 1'b0;
                        pair_valid = 1'b0;
                        pair_start = '0;
                        pair_endpoint = '0;
                        pair_generation = '0;
                        pair_context = '0;
                        pair_round = '0;
                        pair_schema = '0;
                        pair_capability = '0;
                        pair_version = '0;
                        pair_sequence = '0;
                        response_context_id = '0;
                        response_round_id = '0;
                        response_capability_id = '0;
                        response_version_id = '0;
                        response_sequence_id = '0;
                        response_owner_endpoint = '0;
                        response_owner_generation = '0;
                        head_index = fifo_read[slot];

                        if (event_correction_valid[slot] && captured_owner_valid) begin
                            if (correction_first) begin
                                response_header_valid = correction_first_frame_valid(
                                    event_correction_data[slot], event_correction_keep[slot],
                                    event_correction_last[slot]);
                                response_context_id = event_correction_data[slot][16*8 +: 32];
                                response_round_id = event_correction_data[slot][20*8 +: 32];
                                response_capability_id = event_correction_data[slot][36*8 +: 32];
                                response_version_id = event_correction_data[slot][40*8 +: 32];
                                response_sequence_id = event_correction_data[slot][44*8 +: 32];
                                response_owner_endpoint = event_endpoint[slot];
                                response_owner_generation = event_generation[slot];
                                if (!response_header_valid) invalid <= 1'b1;
                                if (fifo_count[slot] != 0) begin
                                    response_matches_head = response_header_valid &&
                                        fifo_context[slot][head_index] == response_context_id &&
                                        fifo_round[slot][head_index] == response_round_id &&
                                        fifo_endpoint[slot][head_index] == event_endpoint[slot] &&
                                        fifo_generation[slot][head_index] == event_generation[slot] &&
                                        fifo_capability[slot][head_index] == response_capability_id &&
                                        fifo_version[slot][head_index] == response_version_id &&
                                        fifo_sequence[slot][head_index] == response_sequence_id;
                                end else if (request_push) begin
                                    response_matches_new = response_header_valid &&
                                        event_request_data[slot][16*8 +: 32] == response_context_id &&
                                        event_request_data[slot][20*8 +: 32] == response_round_id &&
                                        event_request_data[slot][36*8 +: 32] == response_capability_id &&
                                        event_request_data[slot][40*8 +: 32] == response_version_id &&
                                        event_request_data[slot][44*8 +: 32] == response_sequence_id;
                                    pair_from_new = response_matches_new;
                                end
                                correction_header_valid[slot] <= response_header_valid;
                                correction_matches_head[slot] <=
                                    response_matches_head || response_matches_new;
                                correction_context[slot] <= response_context_id;
                                correction_round[slot] <= response_round_id;
                                correction_capability[slot] <= response_capability_id;
                                correction_version[slot] <= response_version_id;
                                correction_sequence[slot] <= response_sequence_id;
                                correction_endpoint[slot] <= response_owner_endpoint;
                                correction_generation[slot] <= response_owner_generation;
                                correction_remaining[slot] <=
                                    event_correction_data[slot][127:96] > 16 ?
                                    event_correction_data[slot][127:96] - 16 : 0;
                                correction_active[slot] <= !event_correction_last[slot];
                            end else begin
                                response_header_valid = correction_header_valid[slot] &&
                                    correction_continuation_valid(correction_remaining[slot],
                                        event_correction_keep[slot], event_correction_last[slot]);
                                response_context_id = correction_context[slot];
                                response_round_id = correction_round[slot];
                                response_capability_id = correction_capability[slot];
                                response_version_id = correction_version[slot];
                                response_sequence_id = correction_sequence[slot];
                                response_owner_endpoint = correction_endpoint[slot];
                                response_owner_generation = correction_generation[slot];
                                if (!response_header_valid) invalid <= 1'b1;
                                correction_header_valid[slot] <= response_header_valid;
                                correction_remaining[slot] <= correction_remaining[slot] > 64 ?
                                    correction_remaining[slot] - 64 : 0;
                                if (event_correction_last[slot]) correction_active[slot] <= 1'b0;
                            end
                        end

                        if (correction_complete) begin
                            if (correction_first) begin
                                pair_valid = response_header_valid &&
                                    (response_matches_head || response_matches_new);
                                pair_from_new = response_matches_new && fifo_count[slot] == 0;
                                if (pair_from_new) begin
                                    pair_start = event_cycle;
                                    pair_endpoint = event_endpoint[slot];
                                    pair_generation = event_generation[slot];
                                    pair_context = event_request_data[slot][16*8 +: 32];
                                    pair_round = event_request_data[slot][20*8 +: 32];
                                    pair_schema = event_request_data[slot][24*8 +: 32];
                                    pair_capability = event_request_data[slot][36*8 +: 32];
                                    pair_version = event_request_data[slot][40*8 +: 32];
                                    pair_sequence = event_request_data[slot][44*8 +: 32];
                                end else if (fifo_count[slot] != 0) begin
                                    pair_valid = pair_valid &&
                                        fifo_context[slot][head_index] == response_context_id &&
                                        fifo_round[slot][head_index] == response_round_id &&
                                        fifo_endpoint[slot][head_index] == response_owner_endpoint &&
                                        fifo_generation[slot][head_index] == response_owner_generation &&
                                        fifo_capability[slot][head_index] == response_capability_id &&
                                        fifo_version[slot][head_index] == response_version_id &&
                                        fifo_sequence[slot][head_index] == response_sequence_id;
                                    pair_start = fifo_start[slot][head_index];
                                    pair_endpoint = fifo_endpoint[slot][head_index];
                                    pair_generation = fifo_generation[slot][head_index];
                                    pair_context = fifo_context[slot][head_index];
                                    pair_round = fifo_round[slot][head_index];
                                    pair_schema = fifo_schema[slot][head_index];
                                    pair_capability = fifo_capability[slot][head_index];
                                    pair_version = fifo_version[slot][head_index];
                                    pair_sequence = fifo_sequence[slot][head_index];
                                end
                            end else begin
                                pair_valid = response_header_valid && correction_matches_head[slot] &&
                                    response_owner_endpoint == event_endpoint[slot] &&
                                    response_owner_generation == event_generation[slot];
                                if (fifo_count[slot] != 0) begin
                                    pair_valid = pair_valid &&
                                        fifo_context[slot][head_index] == response_context_id &&
                                        fifo_round[slot][head_index] == response_round_id &&
                                        fifo_endpoint[slot][head_index] == response_owner_endpoint &&
                                        fifo_generation[slot][head_index] == response_owner_generation &&
                                        fifo_capability[slot][head_index] == response_capability_id &&
                                        fifo_version[slot][head_index] == response_version_id &&
                                        fifo_sequence[slot][head_index] == response_sequence_id;
                                    pair_start = fifo_start[slot][head_index];
                                    pair_endpoint = fifo_endpoint[slot][head_index];
                                    pair_generation = fifo_generation[slot][head_index];
                                    pair_context = fifo_context[slot][head_index];
                                    pair_round = fifo_round[slot][head_index];
                                    pair_schema = fifo_schema[slot][head_index];
                                    pair_capability = fifo_capability[slot][head_index];
                                    pair_version = fifo_version[slot][head_index];
                                    pair_sequence = fifo_sequence[slot][head_index];
                                end
                            end
                            if (!pair_valid) begin
                                invalid <= 1'b1;
                            end else begin
                                if (int'(count) + completed_this_cycle >= CAPACITY) begin
                                    invalid <= 1'b1;
                                    overflow <= 1'b1;
                                end else begin
                                    records[int'(count) + completed_this_cycle] <= {
                                        event_cycle, pair_start, pair_sequence,
                                        pair_generation, pair_version, pair_capability,
                                        pair_schema, pair_round, pair_context,
                                        pair_endpoint, 32'(event_slot[slot])
                                    };
                                    completed_this_cycle++;
                                end
                                if (!pair_from_new && fifo_count[slot] != 0) begin
                                    fifo_read[slot] <= (fifo_read[slot] == INDEX_BITS'(CAPACITY - 1)) ?
                                        '0 : fifo_read[slot] + 1'b1;
                                    fifo_count[slot] <= fifo_count[slot] - 1'b1;
                                end
                            end
                            correction_active[slot] <= 1'b0;
                        end

                        do_push = request_push && !(correction_complete && pair_valid &&
                            pair_from_new && fifo_count[slot] == 0);
                        do_pop = correction_complete && pair_valid && !pair_from_new &&
                            fifo_count[slot] != 0;
                        if (do_push) begin
                            if (fifo_count[slot] == FIFO_COUNT_BITS'(CAPACITY) && !do_pop) begin
                                invalid <= 1'b1;
                                overflow <= 1'b1;
                            end else begin
                                fifo_start[slot][fifo_write[slot]] <= event_cycle;
                                fifo_endpoint[slot][fifo_write[slot]] <= event_endpoint[slot];
                                fifo_generation[slot][fifo_write[slot]] <= event_generation[slot];
                                fifo_context[slot][fifo_write[slot]] <= event_request_data[slot][16*8 +: 32];
                                fifo_round[slot][fifo_write[slot]] <= event_request_data[slot][20*8 +: 32];
                                fifo_schema[slot][fifo_write[slot]] <= event_request_data[slot][24*8 +: 32];
                                fifo_capability[slot][fifo_write[slot]] <= event_request_data[slot][36*8 +: 32];
                                fifo_version[slot][fifo_write[slot]] <= event_request_data[slot][40*8 +: 32];
                                fifo_sequence[slot][fifo_write[slot]] <= event_request_data[slot][44*8 +: 32];
                                fifo_write[slot] <= (fifo_write[slot] == INDEX_BITS'(CAPACITY - 1)) ?
                                    '0 : fifo_write[slot] + 1'b1;
                                if (do_pop)
                                    fifo_count[slot] <= fifo_count[slot];
                                else
                                    fifo_count[slot] <= fifo_count[slot] + 1'b1;
                            end
                        end

                        if (fifo_count[slot] != 0 &&
                            (fifo_endpoint[slot][head_index] != endpoint_id[slot] ||
                             fifo_generation[slot][head_index] != owner_generation[slot]))
                            invalid <= 1'b1;
                        if (correction_active[slot] &&
                            (correction_endpoint[slot] != endpoint_id[slot] ||
                             correction_generation[slot] != owner_generation[slot]))
                            invalid <= 1'b1;
                    end
                    if (completed_this_cycle != 0)
                        count <= (INDEX_BITS+1)'(int'(count) + completed_this_cycle);
                end
            end
            if (enabled && !frozen && !clear && !freeze) begin
                event_request_valid <= request_accept;
                event_correction_valid <= correction_accept;
                if (|request_accept || |correction_accept) begin
                    event_endpoint <= endpoint_id;
                    event_generation <= owner_generation;
                    event_cycle <= telemetry_cycle;
                    for (int slot = 0; slot < SLOT_COUNT; slot++) begin
                        if (request_accept[slot]) begin
                            event_slot[slot] <= SLOT_BITS'(slot);
                            event_request_last[slot] <= request_last[slot];
                            event_request_data[slot] <= request_data[slot][383:0];
                            event_request_keep[slot] <= request_keep[slot][47:0];
                        end
                        if (correction_accept[slot]) begin
                            event_slot[slot] <= SLOT_BITS'(slot);
                            event_correction_last[slot] <= correction_last_accept[slot];
                            event_correction_data[slot] <= correction_data[slot][383:0];
                            event_correction_keep[slot] <= correction_keep[slot];
                        end
                    end
                end
            end else begin
                event_request_valid <= '0;
                event_correction_valid <= '0;
            end
        end
    end
endmodule
