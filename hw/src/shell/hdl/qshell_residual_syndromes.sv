`timescale 1ns / 1ps

// Residual syndromes between consecutive decoding windows of one stream.
//
// A window that commits a correction edge crossing its commit boundary leaves
// a residual syndrome on the far side of that boundary, i.e. at the start of
// the stream's next window. The decoder returns these as 64-bit XOR words in
// the layout of its own next-window request; the shell keeps them per frame
// context and XORs them into the next window's first syndrome record.
//
// Per context the store is in one of three states:
//   OPEN      no window outstanding; the next first record passes unchanged.
//   AWAITING  window `round` was forwarded and has not committed; the first
//             record of any later window is held at the slot input.
//   READY     window `round - 1` committed; its residual words apply to the
//             first record of window `round`.
module qshell_residual_syndrome_store #(
    parameter int CONTEXT_SLOTS = 4,
    parameter int WORDS = 4,
    parameter int INDEX_W = 9,
    parameter int PORTS = 1,
    localparam int SLOT_W = CONTEXT_SLOTS <= 1 ? 1 : $clog2(CONTEXT_SLOTS)
) (
    input logic aclk,
    input logic aresetn,
    input logic flush,

    // Completed frame management on physical frame slots.
    input logic bind_valid,
    input logic [SLOT_W-1:0] bind_slot,
    input logic [31:0] bind_context_id,
    input logic bind_enabled,
    input logic open_valid,
    input logic [SLOT_W-1:0] open_slot,
    input logic unbind_valid,
    input logic [SLOT_W-1:0] unbind_slot,

    // Commit-side view of one context.
    input logic [31:0] lookup_context_id,
    output logic lookup_enabled,
    output logic [1:0] lookup_state,
    output logic [31:0] lookup_round,

    // A committed window `commit_round`: its residual words become READY for
    // window `commit_round + 1` if the context still awaits that window.
    input logic commit_valid,
    input logic [31:0] commit_context_id,
    input logic [31:0] commit_round,
    input logic [2:0] commit_count,
    input logic [WORDS*INDEX_W-1:0] commit_indices,
    input logic [WORDS*64-1:0] commit_masks,

    // Slot-input views and claims. A view looks up the entry of
    // view_context_id; view_ready says that its residual words apply to
    // window view_window_round. A claim moves an OPEN or READY context to
    // AWAITING(claim_round); it is granted only if the context is still in
    // the state the claimant observed and no other port claims it. The
    // claimant observes the view one cycle before it claims; the store
    // grants the claim only if no write reached that entry in between, so
    // the grant does not compare the entry's fields again. A management
    // operation on the claimed entry in the claim's own cycle takes effect
    // after the claim.
    input logic [PORTS-1:0][31:0] view_context_id,
    input logic [PORTS-1:0][31:0] view_window_round,
    output logic [PORTS-1:0] view_enabled,
    output logic [PORTS-1:0][SLOT_W-1:0] view_slot,
    output logic [PORTS-1:0][1:0] view_state,
    output logic [PORTS-1:0] view_ready,
    output logic [PORTS-1:0][2:0] view_count,
    output logic [PORTS-1:0][WORDS*INDEX_W-1:0] view_indices,
    output logic [PORTS-1:0][WORDS*64-1:0] view_masks,
    input logic [PORTS-1:0] claim_valid,
    input logic [PORTS-1:0][SLOT_W-1:0] claim_slot,
    input logic [PORTS-1:0][1:0] claim_state,
    input logic [PORTS-1:0][31:0] claim_round,
    output logic [PORTS-1:0] claim_granted
);
    localparam logic [1:0] OPEN = 2'd0;
    localparam logic [1:0] AWAITING = 2'd1;
    localparam logic [1:0] READY = 2'd2;

    logic bound[CONTEXT_SLOTS];
    logic enabled[CONTEXT_SLOTS];
    logic [31:0] context_id[CONTEXT_SLOTS];
    logic [1:0] state[CONTEXT_SLOTS];
    logic [31:0] round[CONTEXT_SLOTS];
    logic [2:0] count[CONTEXT_SLOTS];
    logic [WORDS*INDEX_W-1:0] indices[CONTEXT_SLOTS];
    logic [WORDS*64-1:0] masks[CONTEXT_SLOTS];
    // The entry was written at the last clock edge.
    logic written[CONTEXT_SLOTS];
    logic commit_match[CONTEXT_SLOTS];

    always_comb begin
        for (int slot = 0; slot < CONTEXT_SLOTS; slot++)
            commit_match[slot] = commit_valid && bound[slot] && enabled[slot] &&
                context_id[slot] == commit_context_id &&
                state[slot] == AWAITING && round[slot] == commit_round;
    end

    always_comb begin
        lookup_enabled = 1'b0;
        lookup_state = OPEN;
        lookup_round = '0;
        for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
            if (bound[slot] && context_id[slot] == lookup_context_id) begin
                lookup_enabled = enabled[slot];
                lookup_state = state[slot];
                lookup_round = round[slot];
            end
        end
    end

    always_comb begin
        for (int port = 0; port < PORTS; port++) begin
            view_enabled[port] = 1'b0;
            view_slot[port] = '0;
            view_state[port] = OPEN;
            view_ready[port] = 1'b0;
            view_count[port] = '0;
            view_indices[port] = '0;
            view_masks[port] = '0;
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                // The context and round comparisons of every entry run in
                // parallel; only their results are selected.
                if (bound[slot] && context_id[slot] == view_context_id[port]) begin
                    view_enabled[port] = enabled[slot];
                    view_slot[port] = SLOT_W'(slot);
                    view_state[port] = state[slot];
                    view_ready[port] = enabled[slot] && state[slot] == READY &&
                        round[slot] == view_window_round[port];
                    view_count[port] = count[slot];
                    view_indices[port] = indices[slot];
                    view_masks[port] = masks[slot];
                end
            end
        end
    end

    always_comb begin
        for (int port = 0; port < PORTS; port++) begin
            logic taken;
            taken = 1'b0;
            for (int other = 0; other < port; other++)
                if (claim_valid[other] && claim_slot[other] == claim_slot[port])
                    taken = 1'b1;
            claim_granted[port] = claim_valid[port] && !taken &&
                !written[claim_slot[port]] && claim_state[port] != AWAITING;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++)
                written[slot] <= 1'b1;
        end else begin
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                logic write;
                write = commit_match[slot] ||
                    (bind_valid && bind_slot == SLOT_W'(slot)) ||
                    (open_valid && open_slot == SLOT_W'(slot)) ||
                    (unbind_valid && unbind_slot == SLOT_W'(slot));
                for (int port = 0; port < PORTS; port++)
                    if (claim_granted[port] && claim_slot[port] == SLOT_W'(slot))
                        write = 1'b1;
                written[slot] <= write;
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                bound[slot] <= 1'b0;
                enabled[slot] <= 1'b0;
                context_id[slot] <= '0;
                state[slot] <= OPEN;
                round[slot] <= '0;
                count[slot] <= '0;
            end
        end else begin
            for (int port = 0; port < PORTS; port++) begin
                if (claim_granted[port]) begin
                    state[claim_slot[port]] <= AWAITING;
                    round[claim_slot[port]] <= claim_round[port];
                    count[claim_slot[port]] <= '0;
                end
            end
            // A commit only targets an AWAITING context, which no claim can
            // be granted for, so the two never write the same entry.
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                if (commit_match[slot]) begin
                    state[slot] <= READY;
                    round[slot] <= commit_round + 1'b1;
                    count[slot] <= commit_count;
                    indices[slot] <= commit_indices;
                    masks[slot] <= commit_masks;
                end
            end
            if (bind_valid) begin
                bound[bind_slot] <= 1'b1;
                enabled[bind_slot] <= bind_enabled;
                context_id[bind_slot] <= bind_context_id;
                state[bind_slot] <= OPEN;
                count[bind_slot] <= '0;
            end
            if (open_valid) begin
                state[open_slot] <= OPEN;
                count[open_slot] <= '0;
            end
            if (unbind_valid) begin
                bound[unbind_slot] <= 1'b0;
                enabled[unbind_slot] <= 1'b0;
                context_id[unbind_slot] <= '0;
                state[unbind_slot] <= OPEN;
                count[unbind_slot] <= '0;
            end
        end
    end
endmodule

// Slot-input stage. The first record (sequence zero) of a syndrome window is
// looked up in the residual store one cycle after it reaches the stage head;
// all other records and beats pass without delay. A window whose predecessor
// has not committed waits here, behind the scheduler's slot output queue, so
// it stays in the scheduler's accounting while held.
module qshell_residual_syndrome_apply #(
    parameter int CONTEXT_SLOTS = 4,
    parameter int WORDS = 4,
    parameter int INDEX_W = 9,
    localparam int SLOT_W = CONTEXT_SLOTS <= 1 ? 1 : $clog2(CONTEXT_SLOTS)
) (
    input logic aclk,
    input logic aresetn,
    // Discards the stage's record state together with the slot's request
    // path (decouple, epoch flush, or service-generation change).
    input logic invalidate,

    input logic [511:0] s_tdata,
    input logic [63:0] s_tkeep,
    input logic s_tlast,
    input logic s_tvalid,
    output logic s_tready,
    output logic [511:0] m_tdata,
    output logic [63:0] m_tkeep,
    output logic m_tlast,
    output logic m_tvalid,
    input logic m_tready,

    output logic [31:0] view_context_id,
    output logic [31:0] view_window_round,
    input logic view_enabled,
    input logic [SLOT_W-1:0] view_slot,
    input logic [1:0] view_state,
    input logic view_ready,
    input logic [2:0] view_count,
    input logic [WORDS*INDEX_W-1:0] view_indices,
    input logic [WORDS*64-1:0] view_masks,
    output logic claim_valid,
    output logic [SLOT_W-1:0] claim_slot,
    output logic [1:0] claim_state,
    output logic [31:0] claim_round,
    input logic claim_granted,

    // A window is waiting for its predecessor's commit.
    output logic held,
    // Residual words were applied to the record now leaving the stage.
    output logic applied
);
    `include "qshell_abi_generated.svh"

    localparam logic [1:0] OPEN = 2'd0;
    localparam logic [1:0] AWAITING = 2'd1;
    localparam logic [1:0] READY = 2'd2;
    // Payload word w sits at record byte 48 + 8w.
    localparam int HEADER_WORDS = QSHELL_HEADER_BYTES / 8;
    localparam int BEAT_W = INDEX_W - 2;

    typedef enum logic [1:0] {ST_FIRST, ST_DECIDE, ST_STREAM} state_t;
    state_t state;

    logic window_start;
    assign window_start =
        s_tdata[QSHELL_RECORD_CLASS_LSB +: 8] == QSHELL_CLASS_SYNDROME &&
        s_tdata[QSHELL_RECORD_SEQUENCE_LSB +: 32] == 0;
    assign view_context_id = s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
    assign view_window_round = s_tdata[QSHELL_ROUND_ID_LSB +: 32];

    // Snapshot of the head window's store entry.
    logic seen_enabled;
    logic [SLOT_W-1:0] seen_slot;
    logic [1:0] seen_state;
    logic [31:0] window_round;
    logic word_valid[WORDS];
    logic [BEAT_W-1:0] word_beat[WORDS];
    logic [2:0] word_lane[WORDS];
    logic [63:0] word_mask[WORDS];
    logic [BEAT_W-1:0] beat;

    logic [511:0] beat_mask;
    always_comb begin
        beat_mask = '0;
        for (int word = 0; word < WORDS; word++)
            for (int lane = 0; lane < 8; lane++)
                if (word_valid[word] && word_beat[word] == beat &&
                    word_lane[word] == 3'(lane))
                    beat_mask[lane*64 +: 64] = beat_mask[lane*64 +: 64] ^
                                              word_mask[word];
    end

    // Decision for the snapshotted window.
    logic needs_claim, proceed;
    always_comb begin
        needs_claim = seen_enabled && seen_state != AWAITING;
        claim_valid = state == ST_DECIDE && s_tvalid && needs_claim;
        claim_slot = seen_slot;
        claim_state = seen_state;
        claim_round = window_round;
        proceed = state == ST_DECIDE && s_tvalid &&
                  (!seen_enabled || (needs_claim && claim_granted));
        held = state == ST_DECIDE && s_tvalid && seen_enabled &&
               seen_state == AWAITING;
    end

    always_comb begin
        // The first beat of a record leaving from ST_FIRST is not a window
        // start, and the snapshot then belongs to an earlier record.
        m_tdata = state == ST_FIRST ? s_tdata : s_tdata ^ beat_mask;
        m_tkeep = s_tkeep;
        m_tlast = s_tlast;
        m_tvalid = 1'b0;
        s_tready = 1'b0;
        case (state)
            ST_FIRST: begin
                // Records that do not open a window pass without delay.
                m_tvalid = s_tvalid && !window_start;
                s_tready = m_tready && !window_start;
            end
            ST_DECIDE: begin
                m_tvalid = proceed;
                s_tready = proceed && m_tready;
            end
            ST_STREAM: begin
                m_tvalid = s_tvalid;
                s_tready = m_tready;
            end
            default: begin end
        endcase
    end

    logic any_word_valid;
    always_comb begin
        any_word_valid = 1'b0;
        for (int word = 0; word < WORDS; word++)
            any_word_valid |= word_valid[word];
    end
    assign applied = m_tvalid && m_tready && beat == 0 && any_word_valid;

    always_ff @(posedge aclk) begin
        if (state == ST_FIRST) begin
            seen_enabled <= view_enabled;
            seen_slot <= view_slot;
            seen_state <= view_state;
            window_round <= s_tdata[QSHELL_ROUND_ID_LSB +: 32];
            for (int word = 0; word < WORDS; word++) begin
                logic [INDEX_W-1:0] index;
                logic [INDEX_W:0] position;
                index = view_indices[word*INDEX_W +: INDEX_W];
                position = (INDEX_W+1)'(index) + (INDEX_W+1)'(HEADER_WORDS);
                // A record that passes from ST_FIRST clears the words, so
                // its later beats are not modified.
                word_valid[word] <= window_start && view_ready &&
                                    3'(word) < view_count;
                word_beat[word] <= BEAT_W'(position >> 3);
                word_lane[word] <= position[2:0];
                word_mask[word] <= view_masks[word*64 +: 64];
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || invalidate) begin
            state <= ST_FIRST;
            beat <= '0;
        end else begin
            case (state)
                ST_FIRST: begin
                    if (s_tvalid && window_start) begin
                        state <= ST_DECIDE;
                    end else if (s_tvalid && s_tready && !s_tlast) begin
                        beat <= beat + 1'b1;
                        state <= ST_STREAM;
                    end
                end
                ST_DECIDE: begin
                    if (!proceed) begin
                        // Held, claim lost, or the head left: look again.
                        state <= ST_FIRST;
                    end else if (s_tready) begin
                        if (s_tlast) begin
                            beat <= '0;
                            state <= ST_FIRST;
                        end else begin
                            beat <= beat + 1'b1;
                            state <= ST_STREAM;
                        end
                    end else begin
                        // Claimed but not yet accepted downstream.
                        state <= ST_STREAM;
                    end
                end
                ST_STREAM: begin
                    if (s_tvalid && s_tready) begin
                        if (s_tlast) begin
                            beat <= '0;
                            state <= ST_FIRST;
                        end else begin
                            beat <= beat + 1'b1;
                        end
                    end
                end
                default: state <= ST_FIRST;
            endcase
        end
    end

endmodule
