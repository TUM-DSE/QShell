`timescale 1ns / 1ps

// Passive trace of accepted slot-boundary requests and correction TLASTs.
// Evidence is published only after an unambiguous identity-qualified match.
module qshell_slot_boundary_trace #(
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
    output logic [383:0] read_record
);
    localparam int PENDING = CAPACITY;
    logic pending_valid [PENDING];
    logic [SLOT_BITS-1:0] pending_slot [PENDING];
    logic [31:0] pending_endpoint [PENDING];
    logic [31:0] pending_generation [PENDING];
    logic [31:0] pending_context [PENDING];
    logic [31:0] pending_round [PENDING];
    logic [31:0] pending_schema [PENDING];
    logic [31:0] pending_source [PENDING];
    logic [31:0] pending_destination [PENDING];
    logic [31:0] pending_capability [PENDING];
    logic [31:0] pending_version [PENDING];
    logic [31:0] pending_sequence [PENDING];
    logic [63:0] pending_start [PENDING];
    logic [383:0] records [CAPACITY];
    integer free_index;
    integer match_index;
    integer match_count;
    integer duplicate_count;
    logic [SLOT_COUNT-1:0] request_active;
    logic [SLOT_COUNT-1:0] correction_active;
    logic [SLOT_COUNT-1:0][31:0] correction_context;
    logic [SLOT_COUNT-1:0][31:0] correction_round;
    logic [SLOT_COUNT-1:0][31:0] correction_source;
    logic [SLOT_COUNT-1:0][31:0] correction_destination;
    logic [SLOT_COUNT-1:0][31:0] correction_capability;
    logic [SLOT_COUNT-1:0][31:0] correction_version;
    logic [SLOT_COUNT-1:0][31:0] correction_sequence;
    logic [SLOT_COUNT-1:0][31:0] correction_endpoint;
    logic [SLOT_COUNT-1:0][31:0] correction_generation;
    logic [SLOT_COUNT-1:0] correction_header_valid;

    always_ff @(posedge aclk) begin : trace_state
        logic [31:0] context_id;
        logic [31:0] round_id;
        logic [31:0] schema_id;
        logic [31:0] source_id;
        logic [31:0] destination_id;
        logic [31:0] capability_id;
        logic [31:0] route_version;
        logic [31:0] sequence_id;
        logic [PENDING-1:0] allocated_this_cycle;
        integer completed_this_cycle;
        if (!aresetn) begin
            enabled <= 1'b0;
            frozen <= 1'b0;
            epoch <= '0;
            count <= '0;
            overflow <= 1'b0;
            invalid <= 1'b0;
            read_valid <= 1'b0;
            read_record <= '0;
            request_active <= '0;
            correction_active <= '0;
            correction_header_valid <= '0;
            for (int i = 0; i < PENDING; i++) pending_valid[i] <= 1'b0;
            for (int i = 0; i < CAPACITY; i++) records[i] <= '0;
        end else begin
            read_valid <= 1'b0;
            if (read_request && frozen && {1'b0, read_index} < count) begin
                read_record <= records[read_index];
                read_valid <= 1'b1;
            end
            if (clear) begin
                enabled <= 1'b0;
                frozen <= 1'b0;
                count <= '0;
                overflow <= 1'b0;
                invalid <= epoch == 32'hffff_ffff;
                if (epoch != 32'hffff_ffff)
                    epoch <= epoch + 1'b1;
                for (int i = 0; i < PENDING; i++) pending_valid[i] <= 1'b0;
                request_active <= '0;
                correction_active <= '0;
                correction_header_valid <= '0;
            end else if (arm && !frozen) begin
                enabled <= 1'b1;
            end else if (freeze) begin
                enabled <= 1'b0;
                frozen <= 1'b1;
            end

            if (freeze) begin
                if (|request_accept || |correction_accept) invalid <= 1'b1;
                for (int i = 0; i < PENDING; i++)
                    if (pending_valid[i]) invalid <= 1'b1;
            end
            if (enabled && !frozen && !clear) begin
                allocated_this_cycle = '0;
                completed_this_cycle = 0;
                for (int slot = 0; slot < SLOT_COUNT; slot++) begin
                    if (request_accept[slot] && request_active[slot] && request_last[slot])
                        request_active[slot] <= 1'b0;
                    if (request_accept[slot] && !request_active[slot]) begin
                        request_active[slot] <= !request_last[slot];
                        if (request_keep[slot][47:0] != 48'hffff_ffff_ffff ||
                            request_data[slot][31:0] != 32'h3248_5351 ||
                            request_data[slot][39:32] != 8'd2 ||
                            request_data[slot][79:64] != 16'd48 ||
                            request_data[slot][95:80] != 16'd0 ||
                            (| (request_data[slot][63:48] & 16'hfffc)) ||
                            request_data[slot][47:40] != 8'd1 ||
                            request_data[slot][32*8 +: 32] != endpoint_id[slot]) begin
                            invalid <= 1'b1;
                        end else begin
                            context_id = request_data[slot][16*8 +: 32];
                            round_id = request_data[slot][20*8 +: 32];
                            schema_id = request_data[slot][24*8 +: 32];
                            source_id = request_data[slot][28*8 +: 32];
                            destination_id = request_data[slot][32*8 +: 32];
                            capability_id = request_data[slot][36*8 +: 32];
                            route_version = request_data[slot][40*8 +: 32];
                            sequence_id = request_data[slot][44*8 +: 32];
                            free_index = -1;
                            duplicate_count = 0;
                            for (int i = 0; i < PENDING; i++) begin
                                if (!pending_valid[i] && !allocated_this_cycle[i] && free_index < 0) free_index = i;
                                if (pending_valid[i] && pending_slot[i] == SLOT_BITS'(slot) &&
                                    pending_context[i] == context_id &&
                                    pending_round[i] == round_id &&
                                    pending_capability[i] == capability_id &&
                                    pending_version[i] == route_version &&
                                    pending_sequence[i] == sequence_id)
                                    duplicate_count++;
                            end
                            if (duplicate_count != 0 || free_index < 0 || count == (INDEX_BITS+1)'(CAPACITY)) begin
                                invalid <= 1'b1;
                                if (free_index < 0 || count == (INDEX_BITS+1)'(CAPACITY)) overflow <= 1'b1;
                            end else begin
                                allocated_this_cycle[free_index] = 1'b1;
                                pending_valid[free_index] <= 1'b1;
                                pending_slot[free_index] <= SLOT_BITS'(slot);
                                pending_endpoint[free_index] <= endpoint_id[slot];
                                pending_generation[free_index] <= owner_generation[slot];
                                pending_context[free_index] <= context_id;
                                pending_round[free_index] <= round_id;
                                pending_schema[free_index] <= schema_id;
                                pending_source[free_index] <= source_id;
                                pending_destination[free_index] <= destination_id;
                                pending_capability[free_index] <= capability_id;
                                pending_version[free_index] <= route_version;
                                pending_sequence[free_index] <= sequence_id;
                                pending_start[free_index] <= telemetry_cycle;
                            end
                        end
                    end
                    if (correction_accept[slot] && !correction_active[slot]) begin
                        correction_active[slot] <= !correction_last_accept[slot];
                        correction_header_valid[slot] <=
                            correction_keep[slot][47:0] == 48'hffff_ffff_ffff &&
                            correction_data[slot][31:0] == 32'h3248_5351 &&
                            correction_data[slot][39:32] == 8'd2 &&
                            correction_data[slot][79:64] == 16'd48 &&
                            correction_data[slot][95:80] == 16'd0 &&
                            !(| (correction_data[slot][63:48] & 16'hfffc)) &&
                            correction_data[slot][47:40] == 8'd2;
                        correction_context[slot] <= correction_data[slot][16*8 +: 32];
                        correction_round[slot] <= correction_data[slot][20*8 +: 32];
                        correction_source[slot] <= correction_data[slot][28*8 +: 32];
                        correction_destination[slot] <= correction_data[slot][32*8 +: 32];
                        correction_capability[slot] <= correction_data[slot][36*8 +: 32];
                        correction_version[slot] <= correction_data[slot][40*8 +: 32];
                        correction_sequence[slot] <= correction_data[slot][44*8 +: 32];
                        correction_endpoint[slot] <= endpoint_id[slot];
                        correction_generation[slot] <= owner_generation[slot];
                    end
                    if (correction_last_accept[slot]) begin
                        correction_active[slot] <= 1'b0;
                        if ((!correction_active[slot] &&
                             (correction_keep[slot][47:0] != 48'hffff_ffff_ffff ||
                              correction_data[slot][31:0] != 32'h3248_5351 ||
                              correction_data[slot][39:32] != 8'd2 ||
                              correction_data[slot][79:64] != 16'd48 ||
                              correction_data[slot][95:80] != 16'd0 ||
                              (| (correction_data[slot][63:48] & 16'hfffc)) ||
                              correction_data[slot][47:40] != 8'd2)) ||
                            (correction_active[slot] &&
                             !correction_header_valid[slot])) begin
                            invalid <= 1'b1;
                        end else begin
                            context_id = correction_active[slot] ? correction_context[slot] : correction_data[slot][16*8 +: 32];
                            round_id = correction_active[slot] ? correction_round[slot] : correction_data[slot][20*8 +: 32];
                            source_id = correction_active[slot] ? correction_source[slot] : correction_data[slot][28*8 +: 32];
                            destination_id = correction_active[slot] ? correction_destination[slot] : correction_data[slot][32*8 +: 32];
                            capability_id = correction_active[slot] ? correction_capability[slot] : correction_data[slot][36*8 +: 32];
                            route_version = correction_active[slot] ? correction_version[slot] : correction_data[slot][40*8 +: 32];
                            sequence_id = correction_active[slot] ? correction_sequence[slot] : correction_data[slot][44*8 +: 32];
                            match_index = -1;
                            match_count = 0;
                            for (int i = 0; i < PENDING; i++) begin
                                if (pending_valid[i] && pending_slot[i] == SLOT_BITS'(slot) &&
                                    pending_context[i] == context_id &&
                                    pending_round[i] == round_id &&
                                    pending_source[i] == destination_id &&
                                    pending_destination[i] == source_id &&
                                    pending_endpoint[i] == (correction_active[slot] ? correction_endpoint[slot] : endpoint_id[slot]) &&
                                    pending_generation[i] == (correction_active[slot] ? correction_generation[slot] : owner_generation[slot]) &&
                                    pending_capability[i] == capability_id &&
                                    pending_version[i] == route_version &&
                                    pending_sequence[i] == sequence_id) begin
                                    match_index = i;
                                    match_count++;
                                end
                            end
                            if (match_count != 1) begin
                                invalid <= 1'b1;
                            end else if (int'(count) + completed_this_cycle >= CAPACITY) begin
                                invalid <= 1'b1;
                                overflow <= 1'b1;
                                pending_valid[match_index] <= 1'b0;
                            end else begin
                                records[int'(count) + completed_this_cycle] <= {
                                    telemetry_cycle,
                                    pending_start[match_index],
                                    pending_generation[match_index],
                                    pending_version[match_index],
                                    pending_capability[match_index],
                                    pending_schema[match_index],
                                    pending_round[match_index],
                                    pending_context[match_index],
                                    pending_endpoint[match_index],
                                    32'(slot)
                                };
                                completed_this_cycle++;
                                pending_valid[match_index] <= 1'b0;
                            end
                        end
                    end
                end
                if (completed_this_cycle != 0)
                    count <= (INDEX_BITS+1)'(int'(count) + completed_this_cycle);
            end
        end
    end
endmodule
