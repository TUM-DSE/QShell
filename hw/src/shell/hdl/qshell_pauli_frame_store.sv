`timescale 1ns / 1ps

module qshell_pauli_frame_store #(
    parameter int CONTEXT_SLOTS = 4,
    parameter int WORDS_PER_CONTEXT = 4,
    parameter int MAX_UPDATE_ENTRIES = 4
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

    typedef enum logic [1:0] {
        UPDATE_IDLE,
        UPDATE_CHECK,
        UPDATE_COMMIT
    } update_phase_t;

    update_phase_t update_phase;
    logic [31:0] pending_update_context_id;
    logic [31:0] pending_update_frame_generation;
    logic [2:0] pending_update_entry_count;
    logic [MAX_UPDATE_ENTRIES*32-1:0] pending_update_word_indices;
    logic [MAX_UPDATE_ENTRIES*64-1:0] pending_update_x_masks;
    logic [MAX_UPDATE_ENTRIES*64-1:0] pending_update_z_masks;

    logic update_acceptable;
    logic [2:0] checked_update_result;
    logic [SLOT_W-1:0] checked_update_slot;
    logic [WORDS_PER_CONTEXT*64-1:0] checked_word_x_masks;
    logic [WORDS_PER_CONTEXT*64-1:0] checked_word_z_masks;
    logic commit_acceptable;
    logic [2:0] commit_result;
    logic [SLOT_W-1:0] commit_slot;
    logic [WORDS_PER_CONTEXT*64-1:0] commit_word_x_masks;
    logic [WORDS_PER_CONTEXT*64-1:0] commit_word_z_masks;
    logic [WORD_W-1:0] commit_word_index;

    function automatic logic [63:0] saturating_increment(
        input logic [63:0] value
    );
        saturating_increment = &value ? value : value + 1'b1;
    endfunction

    always_comb begin : check_update
        int slot_match;
        int words;
        logic entries_valid;
        logic [31:0] previous_word;
        logic [31:0] word_index;
        logic [63:0] x_mask;
        logic [63:0] z_mask;
        logic [63:0] valid_mask;
        slot_match = -1;
        words = 0;
        entries_valid = 1'b1;
        previous_word = '0;
        word_index = '0;
        x_mask = '0;
        z_mask = '0;
        valid_mask = '1;
        update_acceptable = 1'b0;
        checked_update_result = RESULT_NOT_FOUND;
        checked_update_slot = '0;
        checked_word_x_masks = '0;
        checked_word_z_masks = '0;
        for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
            if (context_valid[slot] &&
                context_id[slot] == pending_update_context_id &&
                slot_match < 0)
                slot_match = slot;
        end
        if (slot_match < 0) begin
            checked_update_result = RESULT_NOT_FOUND;
        end else if (pending_update_frame_generation == 0 ||
                     pending_update_frame_generation !=
                         frame_generation[slot_match]) begin
            checked_update_result = RESULT_STALE;
        end else if (pending_update_entry_count == 0 ||
                     32'(pending_update_entry_count) > MAX_UPDATE_ENTRIES) begin
            checked_update_result = RESULT_INVALID;
        end else begin
            words = (32'(qubit_count[slot_match]) + 63) / 64;
            for (int entry = 0; entry < MAX_UPDATE_ENTRIES; entry++) begin
                if (entry < pending_update_entry_count) begin
                    word_index = pending_update_word_indices[entry*32 +: 32];
                    x_mask = pending_update_x_masks[entry*64 +: 64];
                    z_mask = pending_update_z_masks[entry*64 +: 64];
                    valid_mask = '1;
                    if (qubit_count[slot_match][5:0] != 0 &&
                        word_index + 1 == words)
                        valid_mask = (64'h1 << qubit_count[slot_match][5:0]) - 1'b1;
                    if (word_index >= words ||
                        (entry != 0 && word_index <= previous_word) ||
                        (x_mask == 0 && z_mask == 0) ||
                        |(x_mask & ~valid_mask) || |(z_mask & ~valid_mask)) begin
                        entries_valid = 1'b0;
                    end else if (word_index < WORDS_PER_CONTEXT) begin
                        checked_word_x_masks[word_index*64 +: 64] = x_mask;
                        checked_word_z_masks[word_index*64 +: 64] = z_mask;
                    end
                    previous_word = word_index;
                end
            end
            if (entries_valid) begin
                update_acceptable = 1'b1;
                checked_update_result = RESULT_SUCCESS;
                checked_update_slot = slot_match[SLOT_W-1:0];
            end else begin
                checked_update_result = RESULT_RANGE;
            end
        end
    end

    assign mgmt_ready = update_phase == UPDATE_IDLE &&
                        !mgmt_response_valid && !update_response_valid;
    assign update_ready = update_phase == UPDATE_IDLE && !mgmt_valid &&
                          !mgmt_response_valid && !update_response_valid;
    assign idle = update_phase == UPDATE_IDLE &&
                  !mgmt_response_valid && !update_response_valid;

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
            pending_update_context_id <= '0;
            pending_update_frame_generation <= '0;
            pending_update_entry_count <= '0;
            pending_update_word_indices <= '0;
            pending_update_x_masks <= '0;
            pending_update_z_masks <= '0;
            commit_acceptable <= 1'b0;
            commit_result <= RESULT_SUCCESS;
            commit_slot <= '0;
            commit_word_x_masks <= '0;
            commit_word_z_masks <= '0;
            commit_word_index <= '0;
            committed_records <= '0;
            rejected_records <= '0;
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                context_valid[slot] <= 1'b0;
                context_id[slot] <= '0;
                qubit_count[slot] <= '0;
                frame_generation[slot] <= '0;
                for (int word = 0; word < WORDS_PER_CONTEXT; word++) begin
                    frame_x[slot][word] <= '0;
                    frame_z[slot][word] <= '0;
                end
            end
        end else if (flush) begin
            mgmt_response_valid <= 1'b0;
            update_response_valid <= 1'b0;
            update_phase <= UPDATE_IDLE;
            commit_acceptable <= 1'b0;
            commit_word_index <= '0;
            committed_records <= '0;
            rejected_records <= '0;
            for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                context_valid[slot] <= 1'b0;
                context_id[slot] <= '0;
                qubit_count[slot] <= '0;
                frame_generation[slot] <= '0;
                for (int word = 0; word < WORDS_PER_CONTEXT; word++) begin
                    frame_x[slot][word] <= '0;
                    frame_z[slot][word] <= '0;
                end
            end
        end else begin
            if (mgmt_response_valid && mgmt_response_ready)
                mgmt_response_valid <= 1'b0;
            if (update_response_valid && update_response_ready)
                update_response_valid <= 1'b0;

            if (mgmt_valid && mgmt_ready) begin
                int matching_slot;
                int free_slot;
                matching_slot = -1;
                free_slot = -1;
                for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                    if (context_valid[slot] &&
                        context_id[slot] == mgmt_context_id && matching_slot < 0)
                        matching_slot = slot;
                    if (!context_valid[slot] &&
                        frame_generation[slot] != 32'hffffffff && free_slot < 0)
                        free_slot = slot;
                end
                mgmt_response_valid <= 1'b1;
                mgmt_result <= RESULT_SUCCESS;
                mgmt_physical_slot <= '0;
                mgmt_read_qubit_count <= '0;
                mgmt_read_generation <= '0;
                mgmt_read_x <= '0;
                mgmt_read_z <= '0;
                case (mgmt_op)
                    OP_INITIALIZE: begin
                        if (mgmt_context_id == 0 || mgmt_qubit_count == 0 ||
                            32'(mgmt_qubit_count) > WORDS_PER_CONTEXT * 64) begin
                            mgmt_result <= RESULT_INVALID;
                        end else if (matching_slot >= 0 || free_slot < 0) begin
                            mgmt_result <= RESULT_CONFLICT;
                        end else begin
                            context_valid[free_slot] <= 1'b1;
                            context_id[free_slot] <= mgmt_context_id;
                            qubit_count[free_slot] <= mgmt_qubit_count;
                            frame_generation[free_slot] <=
                                frame_generation[free_slot] == 0 ? 1 :
                                frame_generation[free_slot] + 1'b1;
                            mgmt_physical_slot <= 16'(free_slot);
                            mgmt_read_qubit_count <= mgmt_qubit_count;
                            mgmt_read_generation <=
                                frame_generation[free_slot] == 0 ? 1 :
                                frame_generation[free_slot] + 1'b1;
                            for (int word = 0; word < WORDS_PER_CONTEXT; word++) begin
                                frame_x[free_slot][word] <= '0;
                                frame_z[free_slot][word] <= '0;
                            end
                        end
                    end
                    OP_READ_CONTEXT: begin
                        if (matching_slot < 0) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else begin
                            mgmt_physical_slot <= 16'(matching_slot);
                            mgmt_read_qubit_count <= qubit_count[matching_slot];
                            mgmt_read_generation <= frame_generation[matching_slot];
                        end
                    end
                    OP_READ_WORD: begin
                        if (matching_slot < 0) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else if (mgmt_frame_generation == 0 ||
                                     mgmt_frame_generation !=
                                         frame_generation[matching_slot]) begin
                            mgmt_result <= RESULT_STALE;
                        end else if (32'(mgmt_word_index) >=
                                     (32'(qubit_count[matching_slot]) + 63) / 64) begin
                            mgmt_result <= RESULT_RANGE;
                        end else begin
                            mgmt_physical_slot <= 16'(matching_slot);
                            mgmt_read_qubit_count <= qubit_count[matching_slot];
                            mgmt_read_generation <= frame_generation[matching_slot];
                            mgmt_read_x <= frame_x[matching_slot]
                                [mgmt_word_index[$clog2(WORDS_PER_CONTEXT)-1:0]];
                            mgmt_read_z <= frame_z[matching_slot]
                                [mgmt_word_index[$clog2(WORDS_PER_CONTEXT)-1:0]];
                        end
                    end
                    OP_CLEAR, OP_RELEASE: begin
                        if (matching_slot < 0) begin
                            mgmt_result <= RESULT_NOT_FOUND;
                        end else if (mgmt_frame_generation == 0 ||
                                     mgmt_frame_generation !=
                                         frame_generation[matching_slot]) begin
                            mgmt_result <= RESULT_STALE;
                        end else if (mgmt_op == OP_RELEASE &&
                                     !release_permitted) begin
                            mgmt_result <= RESULT_CONFLICT;
                        end else begin
                            mgmt_physical_slot <= 16'(matching_slot);
                            mgmt_read_qubit_count <= qubit_count[matching_slot];
                            mgmt_read_generation <= frame_generation[matching_slot];
                            for (int word = 0; word < WORDS_PER_CONTEXT; word++) begin
                                frame_x[matching_slot][word] <= '0;
                                frame_z[matching_slot][word] <= '0;
                            end
                            if (mgmt_op == OP_RELEASE) begin
                                context_valid[matching_slot] <= 1'b0;
                                context_id[matching_slot] <= '0;
                                qubit_count[matching_slot] <= '0;
                            end
                        end
                    end
                    default: mgmt_result <= RESULT_INVALID;
                endcase
            end else if (update_valid && update_ready) begin
                pending_update_context_id <= update_context_id;
                pending_update_frame_generation <= update_frame_generation;
                pending_update_entry_count <= update_entry_count;
                pending_update_word_indices <= update_word_indices;
                pending_update_x_masks <= update_x_masks;
                pending_update_z_masks <= update_z_masks;
                update_phase <= UPDATE_CHECK;
            end else if (update_phase == UPDATE_CHECK) begin
                commit_acceptable <= update_acceptable;
                commit_result <= checked_update_result;
                commit_slot <= checked_update_slot;
                commit_word_x_masks <= checked_word_x_masks;
                commit_word_z_masks <= checked_word_z_masks;
                commit_word_index <= '0;
                update_phase <= UPDATE_COMMIT;
            end else if (update_phase == UPDATE_COMMIT) begin
                if (commit_acceptable) begin
                    // Apply one fixed-width word per cycle.  The registered
                    // 256-bit mask bank no longer fans out into every frame
                    // word's XOR/write-enable cone on the same edge.
                    for (int slot = 0; slot < CONTEXT_SLOTS; slot++) begin
                        for (int word = 0; word < WORDS_PER_CONTEXT; word++) begin
                            if (SLOT_W'(slot) == commit_slot &&
                                WORD_W'(word) == commit_word_index) begin
                                frame_x[slot][word] <= frame_x[slot][word] ^
                                    commit_word_x_masks[word*64 +: 64];
                                frame_z[slot][word] <= frame_z[slot][word] ^
                                    commit_word_z_masks[word*64 +: 64];
                            end
                        end
                    end
                    if (commit_word_index == WORD_W'(WORDS_PER_CONTEXT-1)) begin
                        update_response_valid <= 1'b1;
                        update_result <= commit_result;
                        update_physical_slot <= 16'(commit_slot);
                        committed_records <=
                            saturating_increment(committed_records);
                        commit_word_index <= '0;
                        update_phase <= UPDATE_IDLE;
                    end else begin
                        commit_word_index <= commit_word_index + 1'b1;
                    end
                end else begin
                    update_response_valid <= 1'b1;
                    update_result <= commit_result;
                    update_physical_slot <= 16'(commit_slot);
                    rejected_records <= saturating_increment(rejected_records);
                    commit_word_index <= '0;
                    update_phase <= UPDATE_IDLE;
                end
            end
        end
    end
endmodule
