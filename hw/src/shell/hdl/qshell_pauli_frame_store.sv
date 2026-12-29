`timescale 1ns / 1ps

module qshell_pauli_frame_store #(
    parameter int CONTEXT_SLOTS = 4,
    parameter int WORDS_PER_CONTEXT = 4,
    parameter int MAX_UPDATE_ENTRIES = 4,
    // Contexts may request residual-syndrome forwarding only if the shell
    // implements it.
    parameter bit RESIDUAL_FORWARDING = 1'b0
) (
    input logic aclk,
    input logic aresetn,
    input logic flush,

    input logic mgmt_valid,
    output logic mgmt_ready,
    input logic [2:0] mgmt_op,
    input logic [31:0] mgmt_context_id,
    input logic [31:0] mgmt_frame_generation,
    input logic [15:0] mgmt_qubit_count,
    input logic [15:0] mgmt_word_index,
    input logic mgmt_residual_forwarding,
    input logic release_permitted,
    output logic mgmt_response_valid,
    input logic mgmt_response_ready,
    output logic [2:0] mgmt_result,
    output logic [15:0] mgmt_physical_slot,
    output logic [15:0] mgmt_read_qubit_count,
    output logic [31:0] mgmt_read_generation,
    output logic [63:0] mgmt_read_x,
    output logic [63:0] mgmt_read_z,

    input logic update_valid,
    output logic update_ready,
    input logic [31:0] update_context_id,
    input logic [31:0] update_frame_generation,
    input logic [2:0] update_entry_count,
    input logic [MAX_UPDATE_ENTRIES*32-1:0] update_word_indices,
    input logic [MAX_UPDATE_ENTRIES*64-1:0] update_x_masks,
    input logic [MAX_UPDATE_ENTRIES*64-1:0] update_z_masks,
    output logic update_response_valid,
    input logic update_response_ready,
    output logic [2:0] update_result,
    output logic [15:0] update_physical_slot,
    output logic [63:0] committed_records,
    output logic [63:0] rejected_records,
    output logic idle
);
    localparam logic [2:0] OP_INITIALIZE = 3'd0;
    localparam logic [2:0] OP_READ_CONTEXT = 3'd1;
    localparam logic [2:0] OP_READ_WORD = 3'd2;
    localparam logic [2:0] OP_CLEAR = 3'd3;
    localparam logic [2:0] OP_RELEASE = 3'd4;

    localparam logic [2:0] RESULT_SUCCESS = 3'd0;
    localparam logic [2:0] RESULT_INVALID = 3'd1;
    localparam logic [2:0] RESULT_NOT_FOUND = 3'd2;
    localparam logic [2:0] RESULT_STALE = 3'd3;
    localparam logic [2:0] RESULT_RANGE = 3'd4;
    localparam logic [2:0] RESULT_CONFLICT = 3'd5;

    localparam int SLOT_W = CONTEXT_SLOTS <= 1 ? 1 : $clog2(CONTEXT_SLOTS);
    localparam int WORD_W = WORDS_PER_CONTEXT <= 1 ?
                            1 : $clog2(WORDS_PER_CONTEXT);

    logic context_valid[CONTEXT_SLOTS];
    logic [31:0] context_id[CONTEXT_SLOTS];
    logic [15:0] qubit_count[CONTEXT_SLOTS];
    logic [31:0] frame_generation[CONTEXT_SLOTS];
    logic [63:0] frame_x[CONTEXT_SLOTS][WORDS_PER_CONTEXT];
    logic [63:0] frame_z[CONTEXT_SLOTS][WORDS_PER_CONTEXT];

    typedef enum logic [2:0] {
        UPDATE_IDLE,
        UPDATE_LOOKUP,
        UPDATE_VALIDATE_CONTEXT,
        UPDATE_CHECK_ENTRY,
        UPDATE_COMMIT_SELECT,
        UPDATE_COMMIT_WRITE
    } update_phase_t;

    update_phase_t update_phase;

    typedef enum logic [2:0] {
        MGMT_IDLE,
        MGMT_LOOKUP,
        MGMT_SELECT,
        MGMT_EXECUTE,
        MGMT_SCRUB
    } mgmt_phase_t;

    mgmt_phase_t mgmt_phase;
    logic [2:0] pending_mgmt_op;
    logic [31:0] pending_mgmt_context_id;
    logic [31:0] pending_mgmt_frame_generation;
    logic [15:0] pending_mgmt_qubit_count;
    logic [15:0] pending_mgmt_word_index;
    logic pending_mgmt_residual_forwarding;
    logic pending_release_permitted;
    logic checked_mgmt_match_valid;
    logic [SLOT_W-1:0] checked_mgmt_match_slot;
    logic checked_mgmt_free_valid;
    logic [SLOT_W-1:0] checked_mgmt_free_slot;
    logic mgmt_match_valid;
    logic [SLOT_W-1:0] mgmt_match_slot;
    logic [31:0] sel_match_generation;
    logic [15:0] sel_match_qubit_count;
    logic sel_match_stale;
    logic sel_match_out_of_range;
    logic [63:0] sel_match_x;
    logic [63:0] sel_match_z;
    logic [31:0] sel_free_next_generation;
    logic mgmt_free_valid;
    logic [SLOT_W-1:0] mgmt_free_slot;
    logic [SLOT_W-1:0] mgmt_scrub_slot;
    logic [WORD_W-1:0] mgmt_scrub_word;
    logic mgmt_scrub_initialize;

    logic [31:0] pending_update_context_id;
    logic [31:0] pending_update_frame_generation;
    logic [2:0] pending_update_entry_count;
    logic [MAX_UPDATE_ENTRIES*32-1:0] pending_update_word_indices;
    logic [MAX_UPDATE_ENTRIES*64-1:0] pending_update_x_masks;
    logic [MAX_UPDATE_ENTRIES*64-1:0] pending_update_z_masks;

    logic [SLOT_W-1:0] update_lookup_slot;
    logic lookup_context_valid;
    logic [31:0] lookup_context_id;
    logic [31:0] lookup_frame_generation;
    logic [15:0] lookup_qubit_count;
    logic [2:0] update_check_entry;
    logic [31:0] check_word_index;
    logic [63:0] check_x_mask, check_z_mask;
    logic [31:0] update_previous_word;
    logic [31:0] update_word_count;
    logic [5:0] update_final_word_bits;
    logic [SLOT_W-1:0] commit_slot;
    logic [2:0] commit_entry_index;
    logic [WORD_W-1:0] selected_commit_word;
    logic [63:0] selected_commit_x_mask;
    logic [63:0] selected_commit_z_mask;
    logic [WORD_W-1:0] commit_command_word;
    logic [63:0] commit_command_x_mask;
    logic [63:0] commit_command_z_mask;

    function automatic logic [63:0] saturating_increment(
        input logic [63:0] value
    );
        saturating_increment = &value ? value : value + 1'b1;
    endfunction

    always_comb begin : lookup_management_context
        checked_mgmt_match_valid = 1'b0;
        checked_mgmt_match_slot = '0;
        checked_mgmt_free_valid = 1'b0;
        checked_mgmt_free_slot = '0;
        for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
            if (!checked_mgmt_match_valid && context_valid[slot] &&
                context_id[slot] == pending_mgmt_context_id) begin
                checked_mgmt_match_valid = 1'b1;
                checked_mgmt_match_slot = SLOT_W'(slot);
            end
            if (!checked_mgmt_free_valid && !context_valid[slot] &&
                frame_generation[slot] != 32'hffff_ffff) begin
                checked_mgmt_free_valid = 1'b1;
                checked_mgmt_free_slot = SLOT_W'(slot);
            end
        end
    end

    always_comb begin : select_commit_entry
        selected_commit_word = WORD_W'(pending_update_word_indices[
            commit_entry_index*32 +: 32]);
        selected_commit_x_mask = pending_update_x_masks[
            commit_entry_index*64 +: 64];
        selected_commit_z_mask = pending_update_z_masks[
            commit_entry_index*64 +: 64];
    end

    assign mgmt_ready = mgmt_phase == MGMT_IDLE &&
                        update_phase == UPDATE_IDLE &&
                        !mgmt_response_valid && !update_response_valid;
    assign update_ready = mgmt_phase == MGMT_IDLE &&
                          update_phase == UPDATE_IDLE && !mgmt_valid &&
                          !mgmt_response_valid && !update_response_valid;
    assign idle = mgmt_phase == MGMT_IDLE && update_phase == UPDATE_IDLE &&
                  !mgmt_response_valid && !update_response_valid;

    // Frame words have no reset and are written outside the reset-gated
    // state block, so their enables depend only on the registered phases and
    // selectors (b2-v49/v51: frame_reset copy → frame_x/z R/CE L2 across
    // every frame word). A write in the cycle reset asserts only touches a
    // context that reset invalidates; contexts are scrubbed before reuse.
    always_ff @(posedge aclk) begin : frame_words
        for (int frame_slot = 0; frame_slot < CONTEXT_SLOTS; frame_slot++)
            for (int frame_word = 0; frame_word < WORDS_PER_CONTEXT; frame_word++)
                // Same priority as before: a commit write wins over a scrub.
                if (update_phase == UPDATE_COMMIT_WRITE &&
                    SLOT_W'(frame_slot) == commit_slot &&
                    WORD_W'(frame_word) == commit_command_word) begin
                    frame_x[frame_slot][frame_word] <= frame_x[frame_slot][frame_word] ^
                        commit_command_x_mask;
                    frame_z[frame_slot][frame_word] <= frame_z[frame_slot][frame_word] ^
                        commit_command_z_mask;
                end else if (mgmt_phase == MGMT_SCRUB &&
                             SLOT_W'(frame_slot) == mgmt_scrub_slot &&
                             WORD_W'(frame_word) == mgmt_scrub_word) begin
                    frame_x[frame_slot][frame_word] <= '0;
                    frame_z[frame_slot][frame_word] <= '0;
                end
    end

    // Update payload loads every idle cycle, outside the reset-gated block:
    // it is read only after update_phase leaves UPDATE_IDLE, which happens
    // in the handshake cycle (b3-v68: reset → pending_update_x/z_masks R).
    always_ff @(posedge aclk) begin : update_payload
        if (update_phase == UPDATE_IDLE) begin
            pending_update_word_indices <= update_word_indices;
            pending_update_x_masks <= update_x_masks;
            pending_update_z_masks <= update_z_masks;
        end
    end

    always_ff @(posedge aclk) begin : update_state
        if (!aresetn) begin
            mgmt_response_valid <= 1'b0;
            mgmt_result <= RESULT_SUCCESS;
            mgmt_physical_slot <= '0;
            mgmt_read_qubit_count <= '0;
            mgmt_read_generation <= '0;
            mgmt_read_x <= '0;
            mgmt_read_z <= '0;
            update_response_valid <= 1'b0;
            update_result <= RESULT_SUCCESS;
            update_physical_slot <= '0;
            update_phase <= UPDATE_IDLE;
            mgmt_phase <= MGMT_IDLE;
            mgmt_match_valid <= 1'b0;
            mgmt_free_valid <= 1'b0;
            mgmt_scrub_word <= '0;
            mgmt_scrub_initialize <= 1'b0;
            // MGMT_IDLE invalidates captured request and lookup payload.
            pending_update_context_id <= '0;
            pending_update_frame_generation <= '0;
            pending_update_entry_count <= '0;
            // UPDATE_IDLE invalidates pending and commit payload banks. They
            // are populated before check/commit and need no global reset.
            update_lookup_slot <= '0;
            update_check_entry <= '0;
            commit_entry_index <= '0;
            committed_records <= '0;
            rejected_records <= '0;
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                context_valid[slot] <= 1'b0;
                context_id[slot] <= '0;
                qubit_count[slot] <= '0;
                frame_generation[slot] <= '0;
                // Invalid contexts make stale frame payload inaccessible.
                // Initialization clears the selected slot before reuse.
            end
        end else if (flush) begin
            mgmt_response_valid <= 1'b0;
            update_response_valid <= 1'b0;
            update_phase <= UPDATE_IDLE;
            mgmt_phase <= MGMT_IDLE;
            mgmt_match_valid <= 1'b0;
            mgmt_free_valid <= 1'b0;
            mgmt_scrub_word <= '0;
            mgmt_scrub_initialize <= 1'b0;
            update_lookup_slot <= '0;
            update_check_entry <= '0;
            commit_entry_index <= '0;
            committed_records <= '0;
            rejected_records <= '0;
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                context_valid[slot] <= 1'b0;
                context_id[slot] <= '0;
                qubit_count[slot] <= '0;
                frame_generation[slot] <= '0;
            end
        end else begin
            if (mgmt_response_valid && mgmt_response_ready)
                mgmt_response_valid <= 1'b0;
            if (update_response_valid && update_response_ready)
                update_response_valid <= 1'b0;

            if (mgmt_valid && mgmt_ready) begin
                // Management is slow-path. Capture first so command decoding
                // cannot traverse context matching into frame state in one
                // cycle; register the lookup on the following cycle and only
                // then execute the selected-slot operation.
                pending_mgmt_op <= mgmt_op;
                pending_mgmt_context_id <= mgmt_context_id;
                pending_mgmt_frame_generation <= mgmt_frame_generation;
                pending_mgmt_qubit_count <= mgmt_qubit_count;
                pending_mgmt_word_index <= mgmt_word_index;
                pending_mgmt_residual_forwarding <= mgmt_residual_forwarding;
                pending_release_permitted <= release_permitted;
                mgmt_phase <= MGMT_LOOKUP;
            end else if (mgmt_phase == MGMT_LOOKUP) begin
                mgmt_match_valid <= checked_mgmt_match_valid;
                mgmt_match_slot <= checked_mgmt_match_slot;
                mgmt_free_valid <= checked_mgmt_free_valid;
                mgmt_free_slot <= checked_mgmt_free_slot;
                mgmt_phase <= MGMT_SELECT;
            end else if (mgmt_phase == MGMT_SELECT) begin
                // Register the selected slot's state and the comparisons on
                // it. Frame updates are fenced while management is busy, so
                // these equal the live values in MGMT_EXECUTE.
                sel_match_generation <= frame_generation[mgmt_match_slot];
                sel_match_qubit_count <= qubit_count[mgmt_match_slot];
                sel_match_stale <= pending_mgmt_frame_generation == 0 ||
                    pending_mgmt_frame_generation != frame_generation[mgmt_match_slot];
                sel_match_out_of_range <= 32'(pending_mgmt_word_index) >=
                    (32'(qubit_count[mgmt_match_slot]) + 63) / 64;
                sel_match_x <= frame_x[mgmt_match_slot]
                    [pending_mgmt_word_index[WORD_W-1:0]];
                sel_match_z <= frame_z[mgmt_match_slot]
                    [pending_mgmt_word_index[WORD_W-1:0]];
                sel_free_next_generation <= frame_generation[mgmt_free_slot] == 0 ?
                    1 : frame_generation[mgmt_free_slot] + 1'b1;
                mgmt_phase <= MGMT_EXECUTE;
            end else if (mgmt_phase == MGMT_EXECUTE) begin
                mgmt_response_valid <= 1'b1;
                mgmt_result <= RESULT_SUCCESS;
                mgmt_physical_slot <= '0;
                mgmt_read_qubit_count <= '0;
                mgmt_read_generation <= '0;
                mgmt_read_x <= '0;
                mgmt_read_z <= '0;
                mgmt_phase <= MGMT_IDLE;
                case (pending_mgmt_op)
                    OP_INITIALIZE: begin
                        if (pending_mgmt_context_id == 0 ||
                            pending_mgmt_qubit_count == 0 ||
                            32'(pending_mgmt_qubit_count) >
                                WORDS_PER_CONTEXT * 64 ||
                            (pending_mgmt_residual_forwarding &&
                             !RESIDUAL_FORWARDING)) begin
                            mgmt_result <= RESULT_INVALID;
                        end else if (mgmt_match_valid || !mgmt_free_valid) begin
                            mgmt_result <= RESULT_CONFLICT;
                        end else begin
                            // Publish validity only after one word is scrubbed
                            // per cycle. This bounds frame-state clear fanout.
                            context_id[mgmt_free_slot] <= pending_mgmt_context_id;
                            qubit_count[mgmt_free_slot] <= pending_mgmt_qubit_count;
                            frame_generation[mgmt_free_slot] <=
                                sel_free_next_generation;
                            mgmt_physical_slot <= 16'(mgmt_free_slot);
                            mgmt_read_qubit_count <= pending_mgmt_qubit_count;
                            mgmt_read_generation <= sel_free_next_generation;
                            mgmt_response_valid <= 1'b0;
                            mgmt_scrub_slot <= mgmt_free_slot;
                            mgmt_scrub_word <= '0;
                            mgmt_scrub_initialize <= 1'b1;
                            mgmt_phase <= MGMT_SCRUB;
                        end
                    end
                    OP_READ_CONTEXT: begin
                        if (!mgmt_match_valid) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else begin
                            mgmt_physical_slot <= 16'(mgmt_match_slot);
                            mgmt_read_qubit_count <= sel_match_qubit_count;
                            mgmt_read_generation <= sel_match_generation;
                        end
                    end
                    OP_READ_WORD: begin
                        if (!mgmt_match_valid) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else if (sel_match_stale) begin
                            mgmt_result <= RESULT_STALE;
                        end else if (sel_match_out_of_range) begin
                            mgmt_result <= RESULT_RANGE;
                        end else begin
                            mgmt_physical_slot <= 16'(mgmt_match_slot);
                            mgmt_read_qubit_count <= sel_match_qubit_count;
                            mgmt_read_generation <= sel_match_generation;
                            mgmt_read_x <= sel_match_x;
                            mgmt_read_z <= sel_match_z;
                        end
                    end
                    OP_CLEAR, OP_RELEASE: begin
                        if (!mgmt_match_valid) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else if (sel_match_stale) begin
                            mgmt_result <= RESULT_STALE;
                        end else if (pending_mgmt_op == OP_RELEASE &&
                                     !pending_release_permitted) begin
                            mgmt_result <= RESULT_CONFLICT;
                        end else begin
                            mgmt_physical_slot <= 16'(mgmt_match_slot);
                            mgmt_read_qubit_count <= sel_match_qubit_count;
                            mgmt_read_generation <= sel_match_generation;
                            mgmt_response_valid <= 1'b0;
                            mgmt_scrub_slot <= mgmt_match_slot;
                            mgmt_scrub_word <= '0;
                            mgmt_scrub_initialize <= 1'b0;
                            mgmt_phase <= MGMT_SCRUB;
                            if (pending_mgmt_op == OP_RELEASE) begin
                                context_valid[mgmt_match_slot] <= 1'b0;
                                context_id[mgmt_match_slot] <= '0;
                                qubit_count[mgmt_match_slot] <= '0;
                            end
                        end
                    end
                    default: mgmt_result <= RESULT_INVALID;
                endcase
            end else if (mgmt_phase == MGMT_SCRUB) begin
                if (mgmt_scrub_word == WORD_W'(WORDS_PER_CONTEXT - 1)) begin
                    if (mgmt_scrub_initialize)
                        context_valid[mgmt_scrub_slot] <= 1'b1;
                    mgmt_response_valid <= 1'b1;
                    mgmt_scrub_word <= '0;
                    mgmt_scrub_initialize <= 1'b0;
                    mgmt_phase <= MGMT_IDLE;
                end else begin
                    mgmt_scrub_word <= mgmt_scrub_word + 1'b1;
                end
            end else if (update_valid && update_ready) begin
                pending_update_context_id <= update_context_id;
                pending_update_frame_generation <= update_frame_generation;
                pending_update_entry_count <= update_entry_count;
                update_lookup_slot <= '0;
                update_phase <= UPDATE_LOOKUP;
            end else if (update_phase == UPDATE_LOOKUP) begin
                // Isolate indexed context selection from comparison and
                // validation control. Management remains excluded throughout
                // the lookup, so these fields describe one stable context.
                lookup_context_valid <= context_valid[update_lookup_slot];
                lookup_context_id <= context_id[update_lookup_slot];
                lookup_frame_generation <= frame_generation[update_lookup_slot];
                lookup_qubit_count <= qubit_count[update_lookup_slot];
                update_phase <= UPDATE_VALIDATE_CONTEXT;
            end else if (update_phase == UPDATE_VALIDATE_CONTEXT) begin
                if (lookup_context_valid &&
                    lookup_context_id == pending_update_context_id) begin
                    if (pending_update_frame_generation == 0 ||
                        pending_update_frame_generation !=
                            lookup_frame_generation) begin
                        update_response_valid <= 1'b1;
                        update_result <= RESULT_STALE;
                        update_physical_slot <= 16'(update_lookup_slot);
                        rejected_records <=
                            saturating_increment(rejected_records);
                        update_phase <= UPDATE_IDLE;
                    end else if (32'(pending_update_entry_count) >
                                     MAX_UPDATE_ENTRIES) begin
                        update_response_valid <= 1'b1;
                        update_result <= RESULT_INVALID;
                        update_physical_slot <= 16'(update_lookup_slot);
                        rejected_records <=
                            saturating_increment(rejected_records);
                        update_phase <= UPDATE_IDLE;
                    end else if (pending_update_entry_count == 0) begin
                        // An empty update closes a window that commits no
                        // frame change; it changes no frame word.
                        update_response_valid <= 1'b1;
                        update_result <= RESULT_SUCCESS;
                        update_physical_slot <= 16'(update_lookup_slot);
                        committed_records <=
                            saturating_increment(committed_records);
                        update_phase <= UPDATE_IDLE;
                    end else begin
                        commit_slot <= update_lookup_slot;
                        update_word_count <=
                            (32'(lookup_qubit_count) + 63) >> 6;
                        update_final_word_bits <= lookup_qubit_count[5:0];
                        update_check_entry <= '0;
                        check_word_index <= pending_update_word_indices[0 +: 32];
                        check_x_mask <= pending_update_x_masks[0 +: 64];
                        check_z_mask <= pending_update_z_masks[0 +: 64];
                        update_previous_word <= '0;
                        update_phase <= UPDATE_CHECK_ENTRY;
                    end
                end else if (update_lookup_slot ==
                             SLOT_W'(CONTEXT_SLOTS - 1)) begin
                    update_response_valid <= 1'b1;
                    update_result <= RESULT_NOT_FOUND;
                    update_physical_slot <= '0;
                    rejected_records <= saturating_increment(rejected_records);
                    update_phase <= UPDATE_IDLE;
                end else begin
                    update_lookup_slot <= update_lookup_slot + 1'b1;
                    update_phase <= UPDATE_LOOKUP;
                end
            end else if (update_phase == UPDATE_CHECK_ENTRY) begin
                logic [31:0] word_index;
                logic [63:0] x_mask;
                logic [63:0] z_mask;
                logic [63:0] valid_mask;
                logic entry_valid;

                // The checked entry's fields were selected into registers
                // when this entry became current.
                word_index = check_word_index;
                x_mask = check_x_mask;
                z_mask = check_z_mask;
                valid_mask = {64{1'b1}};
                if (update_final_word_bits != 0 &&
                    word_index == update_word_count - 1'b1)
                    valid_mask = {64{1'b1}} >>
                        (7'd64 - update_final_word_bits);
                entry_valid = word_index < update_word_count &&
                    (update_check_entry == 0 ||
                     word_index > update_previous_word) &&
                    (x_mask != 0 || z_mask != 0) &&
                    !(|(x_mask & ~valid_mask)) &&
                    !(|(z_mask & ~valid_mask));

                if (!entry_valid) begin
                    update_response_valid <= 1'b1;
                    update_result <= RESULT_RANGE;
                    update_physical_slot <= 16'(commit_slot);
                    rejected_records <= saturating_increment(rejected_records);
                    update_phase <= UPDATE_IDLE;
                end else if (update_check_entry + 1'b1 ==
                             pending_update_entry_count) begin
                    commit_entry_index <= '0;
                    update_phase <= UPDATE_COMMIT_SELECT;
                end else begin
                    update_previous_word <= word_index;
                    update_check_entry <= update_check_entry + 1'b1;
                    check_word_index <= pending_update_word_indices[
                        (update_check_entry + 1'b1)*32 +: 32];
                    check_x_mask <= pending_update_x_masks[
                        (update_check_entry + 1'b1)*64 +: 64];
                    check_z_mask <= pending_update_z_masks[
                        (update_check_entry + 1'b1)*64 +: 64];
                end
            end else if (update_phase == UPDATE_COMMIT_SELECT) begin
                // Register the complete selected write command before frame
                // state.  Dynamic compact-entry selection is not allowed to
                // reach frame-word clock enables directly.
                commit_command_word <= selected_commit_word;
                commit_command_x_mask <= selected_commit_x_mask;
                commit_command_z_mask <= selected_commit_z_mask;
                update_phase <= UPDATE_COMMIT_WRITE;
            end else if (update_phase == UPDATE_COMMIT_WRITE) begin
                if (commit_entry_index + 1'b1 ==
                    pending_update_entry_count) begin
                    update_response_valid <= 1'b1;
                    update_result <= RESULT_SUCCESS;
                    update_physical_slot <= 16'(commit_slot);
                    committed_records <= saturating_increment(committed_records);
                    commit_entry_index <= '0;
                    update_phase <= UPDATE_IDLE;
                end else begin
                    commit_entry_index <= commit_entry_index + 1'b1;
                    update_phase <= UPDATE_COMMIT_SELECT;
                end
            end
        end
    end
endmodule
