`timescale 1ns / 1ps

module qshell_pauli_frame_commit #(
    parameter int MAX_RECORD_BEATS = 3,
    // Keep residual syndromes per context and hand them to slot inputs.
    parameter bit RESIDUAL_FORWARDING = 1'b0,
    parameter int RESIDUAL_PORTS = 1,
    localparam int CONTEXT_SLOTS = 4,
    localparam int RESIDUAL_WORDS = 4,
    localparam int RESIDUAL_INDEX_W = 9,
    localparam int SLOT_W = $clog2(CONTEXT_SLOTS)
) (
    input logic aclk,
    input logic aresetn,
    input logic flush,

    qshell_frame_config.responder frame_config,
    input logic release_check_ready,
    input logic release_permitted,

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
    input logic [31:0] s_return_route_slot,
    input logic [63:0] s_input_complete_cycle,
    output logic return_presented_valid,
    output logic [31:0] return_presented_route_slot,
    output logic [63:0] return_presented_input_cycle,

    output logic error_valid,
    input logic error_ready,
    output logic [15:0] error_code,
    output logic [31:0] error_context_id,
    output logic [63:0] committed_records,
    output logic [63:0] rejected_records,
    output logic idle,

    // Residual-syndrome store views and claims, one per slot input
    // (see qshell_residual_syndrome_store).
    input logic [RESIDUAL_PORTS-1:0][31:0] residual_view_context_id,
    output logic [RESIDUAL_PORTS-1:0] residual_view_enabled,
    output logic [RESIDUAL_PORTS-1:0][SLOT_W-1:0] residual_view_slot,
    output logic [RESIDUAL_PORTS-1:0][1:0] residual_view_state,
    input logic [RESIDUAL_PORTS-1:0][31:0] residual_view_window_round,
    output logic [RESIDUAL_PORTS-1:0] residual_view_ready,
    output logic [RESIDUAL_PORTS-1:0][2:0] residual_view_count,
    output logic [RESIDUAL_PORTS-1:0][RESIDUAL_WORDS*RESIDUAL_INDEX_W-1:0]
        residual_view_indices,
    output logic [RESIDUAL_PORTS-1:0][RESIDUAL_WORDS*64-1:0] residual_view_masks,
    input logic [RESIDUAL_PORTS-1:0] residual_claim_valid,
    input logic [RESIDUAL_PORTS-1:0][SLOT_W-1:0] residual_claim_slot,
    input logic [RESIDUAL_PORTS-1:0][1:0] residual_claim_state,
    input logic [RESIDUAL_PORTS-1:0][31:0] residual_claim_round,
    output logic [RESIDUAL_PORTS-1:0] residual_claim_granted,
    // Window commits that stored residual syndromes for the next window.
    output logic residual_commit_valid
);
    `include "qshell_abi_generated.svh"

    localparam int BEAT_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    typedef enum logic [3:0] {
        ST_IDLE, ST_BYPASS, ST_CAPTURE, ST_VALIDATE, ST_RESIDUAL,
        ST_UPDATE, ST_WAIT, ST_OUTPUT, ST_ERROR
    } state_t;
    state_t state;

    logic [511:0] beat_data[MAX_RECORD_BEATS];
    logic [63:0] beat_keep[MAX_RECORD_BEATS];
    logic beat_last[MAX_RECORD_BEATS];
    logic [BEAT_W-1:0] capture_index;
    logic [BEAT_W-1:0] output_index;
    logic [31:0] record_context_id;
    logic [31:0] record_round_id;
    logic record_end_of_round;
    logic [31:0] record_return_route_slot;
    logic [63:0] record_input_complete_cycle;
    logic return_presentation_recorded;
    logic [31:0] expected_payload_bytes;
    logic [1151:0] payload_data;

    logic store_update_valid;
    logic store_update_ready;
    logic store_update_response_valid;
    logic [2:0] store_update_result;
    logic [15:0] store_update_slot;
    logic [2:0] parsed_entry_count;
    logic [127:0] parsed_word_indices;
    logic [255:0] parsed_x_masks;
    logic [255:0] parsed_z_masks;
    logic payload_valid;
    logic [2:0] parsed_residual_count;
    logic [RESIDUAL_WORDS*RESIDUAL_INDEX_W-1:0] parsed_residual_indices;
    logic [RESIDUAL_WORDS*64-1:0] parsed_residual_masks;
    logic residual_payload_valid;
    logic count_length_valid;
    // Registered in ST_VALIDATE so that residual validation and the commit
    // decision are separate cycles.
    logic checked_length_valid;
    logic checked_residual_valid;
    logic [2:0] checked_residual_count;
    logic [RESIDUAL_WORDS*RESIDUAL_INDEX_W-1:0] checked_residual_indices;
    logic [RESIDUAL_WORDS*64-1:0] checked_residual_masks;
    logic residual_lookup_enabled;
    logic [1:0] residual_lookup_state;
    logic [31:0] residual_lookup_round;
    // Registered in ST_VALIDATE: this record commits the window the context
    // awaits.
    logic window_commit;
    logic store_idle;
    logic [63:0] store_committed_records;
    logic [63:0] store_rejected_records;
    logic [63:0] adapter_rejected_records;
    logic frame_store_ready;
    logic release_request;

    function automatic logic [63:0] saturating_add(
        input logic [63:0] left,
        input logic [63:0] right
    );
        saturating_add = right > (~left) ? 64'hffffffffffffffff : left + right;
    endfunction

    always_comb begin : parse_payload
        logic [15:0] count;
        logic [15:0] residual_count;
        logic [7:0] frame_length;
        logic [7:0] residual_length;
        count = payload_data[32 +: 16];
        residual_count = payload_data[48 +: 16];
        parsed_entry_count = count[2:0];
        parsed_residual_count = residual_count[2:0];
        parsed_word_indices = '0;
        parsed_x_masks = '0;
        parsed_z_masks = '0;
        parsed_residual_indices = '0;
        parsed_residual_masks = '0;
        // The schema admits one length per (count, residual_count) pair.
        // Explicit per-count lengths keep 20*count and 12*residual_count
        // from inferring unpipelined DSP multipliers, and the header length
        // is compared once against their small sum.
        case (count[2:0])
            3'd0: frame_length = 8;
            3'd1: frame_length = 28;
            3'd2: frame_length = 48;
            3'd3: frame_length = 68;
            default: frame_length = 88;
        endcase
        case (residual_count[2:0])
            3'd0: residual_length = 0;
            3'd1: residual_length = 12;
            3'd2: residual_length = 24;
            3'd3: residual_length = 36;
            default: residual_length = 48;
        endcase
        count_length_valid = count <= 4 && residual_count <= RESIDUAL_WORDS &&
            expected_payload_bytes == 32'(frame_length + residual_length);
        for (int entry = 0; entry < 4; entry++) begin
            if (entry < count) begin
                parsed_word_indices[entry*32 +: 32] =
                    payload_data[(8 + entry*20)*8 +: 32];
                parsed_x_masks[entry*64 +: 64] =
                    payload_data[(12 + entry*20)*8 +: 64];
                parsed_z_masks[entry*64 +: 64] =
                    payload_data[(20 + entry*20)*8 +: 64];
            end
        end
        residual_payload_valid = residual_count == 0 ||
            (RESIDUAL_FORWARDING && residual_count <= RESIDUAL_WORDS &&
             record_end_of_round);
        for (int entry = 0; entry < RESIDUAL_WORDS; entry++) begin
            logic [31:0] index;
            logic [31:0] previous;
            logic [63:0] mask;
            index = '0;
            previous = '0;
            mask = '0;
            // Residual entries follow the frame entries; only lengths that
            // pass count_length_valid matter, so select on count alone.
            for (int base = 0; base <= 4; base++) begin
                if (count[2:0] == 3'(base)) begin
                    index = payload_data[(8 + base*20 + entry*12)*8 +: 32];
                    mask = payload_data[(12 + base*20 + entry*12)*8 +: 64];
                    if (entry != 0)
                        previous = payload_data[
                            (8 + base*20 + (entry-1)*12)*8 +: 32];
                end
            end
            if (entry < residual_count) begin
                parsed_residual_indices[entry*RESIDUAL_INDEX_W +: RESIDUAL_INDEX_W] =
                    index[RESIDUAL_INDEX_W-1:0];
                parsed_residual_masks[entry*64 +: 64] = mask;
                // The previous index is itself range-checked, so the order
                // check needs only the in-range bits.
                if (index[31:RESIDUAL_INDEX_W] != 0 || mask == 0 ||
                    (entry != 0 && index[RESIDUAL_INDEX_W-1:0] <=
                                   previous[RESIDUAL_INDEX_W-1:0]))
                    residual_payload_valid = 1'b0;
            end
        end
        payload_valid = count_length_valid && residual_payload_valid;
    end

    assign release_request = frame_config.op == 3'd4;
    // Management waits while a record is between residual validation and
    // its frame commit, so the residual state it was checked against holds.
    logic management_fenced;
    assign management_fenced = RESIDUAL_FORWARDING &&
        (state == ST_VALIDATE || state == ST_RESIDUAL ||
         state == ST_UPDATE || state == ST_WAIT);
    assign frame_config.ready = frame_store_ready && !management_fenced &&
                                (!release_request || release_check_ready);

    qshell_pauli_frame_store #(
        .RESIDUAL_FORWARDING(RESIDUAL_FORWARDING)
    ) inst_store (
        .aclk(aclk), .aresetn(aresetn), .flush(flush),
        .mgmt_valid(frame_config.valid && !management_fenced &&
                    (!release_request || release_check_ready)),
        .mgmt_ready(frame_store_ready),
        .mgmt_op(frame_config.op), .mgmt_context_id(frame_config.context_id),
        .mgmt_frame_generation(frame_config.frame_generation),
        .mgmt_qubit_count(frame_config.qubit_count),
        .mgmt_word_index(frame_config.word_index),
        .mgmt_residual_forwarding(frame_config.residual_forwarding),
        .release_permitted(release_permitted),
        .mgmt_response_valid(frame_config.response_valid),
        .mgmt_response_ready(frame_config.response_ready),
        .mgmt_result(frame_config.result),
        .mgmt_physical_slot(frame_config.physical_slot),
        .mgmt_read_qubit_count(frame_config.read_qubit_count),
        .mgmt_read_generation(frame_config.read_generation),
        .mgmt_read_x(frame_config.read_x), .mgmt_read_z(frame_config.read_z),
        .update_valid(store_update_valid), .update_ready(store_update_ready),
        .update_context_id(record_context_id),
        .update_frame_generation(payload_data[0 +: 32]),
        .update_entry_count(parsed_entry_count),
        .update_word_indices(parsed_word_indices), .update_x_masks(parsed_x_masks),
        .update_z_masks(parsed_z_masks),
        .update_response_valid(store_update_response_valid),
        .update_response_ready(state == ST_WAIT),
        .update_result(store_update_result),
        .update_physical_slot(store_update_slot),
        .committed_records(store_committed_records),
        .rejected_records(store_rejected_records), .idle(store_idle)
    );

    assign store_update_valid = state == ST_UPDATE;

    if (RESIDUAL_FORWARDING) begin : residual
        // Completed management on physical frame slots.
        logic [2:0] management_op;
        logic [31:0] management_context_id;
        logic management_forwarding;
        logic management_done;
        always_ff @(posedge aclk) begin
            if (frame_config.valid && frame_config.ready) begin
                management_op <= frame_config.op;
                management_context_id <= frame_config.context_id;
                management_forwarding <= frame_config.residual_forwarding;
            end
        end
        assign management_done = frame_config.response_valid &&
            frame_config.response_ready && frame_config.result == 0;

        qshell_residual_syndrome_store #(
            .CONTEXT_SLOTS(CONTEXT_SLOTS),
            .WORDS(RESIDUAL_WORDS),
            .INDEX_W(RESIDUAL_INDEX_W),
            .PORTS(RESIDUAL_PORTS)
        ) inst_residual_store (
            .aclk(aclk), .aresetn(aresetn), .flush(flush),
            .bind_valid(management_done && management_op == 3'd0),
            .bind_slot(SLOT_W'(frame_config.physical_slot)),
            .bind_context_id(management_context_id),
            .bind_enabled(management_forwarding),
            .open_valid(management_done && management_op == 3'd3),
            .open_slot(SLOT_W'(frame_config.physical_slot)),
            .unbind_valid(management_done && management_op == 3'd4),
            .unbind_slot(SLOT_W'(frame_config.physical_slot)),
            .lookup_context_id(record_context_id),
            .lookup_enabled(residual_lookup_enabled),
            .lookup_state(residual_lookup_state),
            .lookup_round(residual_lookup_round),
            .commit_valid(residual_commit_valid),
            .commit_context_id(record_context_id),
            .commit_round(record_round_id),
            .commit_count(checked_residual_count),
            .commit_indices(checked_residual_indices),
            .commit_masks(checked_residual_masks),
            .view_context_id(residual_view_context_id),
            .view_enabled(residual_view_enabled),
            .view_slot(residual_view_slot),
            .view_state(residual_view_state),
            .view_window_round(residual_view_window_round),
            .view_ready(residual_view_ready),
            .view_count(residual_view_count),
            .view_indices(residual_view_indices),
            .view_masks(residual_view_masks),
            .claim_valid(residual_claim_valid),
            .claim_slot(residual_claim_slot),
            .claim_state(residual_claim_state),
            .claim_round(residual_claim_round),
            .claim_granted(residual_claim_granted)
        );
        assign residual_commit_valid = state == ST_WAIT && window_commit &&
            store_update_response_valid && store_update_result == 0;
    end else begin : no_residual
        assign residual_lookup_enabled = 1'b0;
        assign residual_lookup_state = '0;
        assign residual_lookup_round = '0;
        assign residual_view_enabled = '0;
        assign residual_view_slot = '0;
        assign residual_view_state = '0;
        assign residual_view_ready = '0;
        assign residual_view_count = '0;
        assign residual_view_indices = '0;
        assign residual_view_masks = '0;
        assign residual_claim_granted = '0;
        assign residual_commit_valid = 1'b0;
    end
    assign committed_records = store_committed_records;
    assign rejected_records = saturating_add(store_rejected_records,
                                             adapter_rejected_records);
    assign idle = state == ST_IDLE && store_idle && !error_valid;

    always_comb begin
        s_tready = 1'b0;
        m_tdata = '0;
        m_tkeep = '0;
        m_tlast = 1'b0;
        m_tvalid = 1'b0;
        return_presented_valid = 1'b0;
        return_presented_route_slot = record_return_route_slot;
        return_presented_input_cycle = record_input_complete_cycle;
        if (state == ST_IDLE && s_tvalid &&
            s_tdata[QSHELL_SCHEMA_ID_LSB +: 32] != QSHELL_SCHEMA_PAULI_FRAME_XOR &&
            !return_presentation_recorded) begin
            return_presented_valid = 1'b1;
            return_presented_route_slot = s_return_route_slot;
            return_presented_input_cycle = s_input_complete_cycle;
        end else if (state == ST_OUTPUT && output_index == 0 &&
                     !return_presentation_recorded) begin
            return_presented_valid = 1'b1;
        end
        case (state)
            ST_IDLE: begin
                if (s_tdata[QSHELL_SCHEMA_ID_LSB +: 32] ==
                    QSHELL_SCHEMA_PAULI_FRAME_XOR)
                    s_tready = store_idle;
                else begin
                    s_tready = m_tready;
                    m_tdata = s_tdata;
                    m_tkeep = s_tkeep;
                    m_tlast = s_tlast;
                    m_tvalid = s_tvalid;
                end
            end
            ST_BYPASS: begin
                s_tready = m_tready;
                m_tdata = s_tdata;
                m_tkeep = s_tkeep;
                m_tlast = s_tlast;
                m_tvalid = s_tvalid;
            end
            ST_CAPTURE: s_tready = 1'b1;
            ST_OUTPUT: begin
                m_tdata = beat_data[output_index];
                m_tkeep = beat_keep[output_index];
                m_tlast = beat_last[output_index];
                m_tvalid = 1'b1;
            end
            default: begin end
        endcase
    end

    // Validation results of the captured record, read only in the states
    // after ST_VALIDATE.
    always_ff @(posedge aclk) begin
        if (state == ST_VALIDATE) begin
            checked_length_valid <= count_length_valid;
            checked_residual_valid <= residual_payload_valid;
            checked_residual_count <= parsed_residual_count;
            checked_residual_indices <= parsed_residual_indices;
            checked_residual_masks <= parsed_residual_masks;
        end
    end

    // Captured payload is read only after the complete record has been
    // captured. Its enables depend on the capture state and input valid,
    // never on reset or flush.
    always_ff @(posedge aclk) begin
        if (state == ST_IDLE) begin
            beat_data[0] <= s_tdata;
            beat_keep[0] <= s_tkeep;
            payload_data[0 +: 128] <= s_tdata[384 +: 128];
        end else if (state == ST_CAPTURE && s_tvalid) begin
            beat_data[capture_index] <= s_tdata;
            beat_keep[capture_index] <= s_tkeep;
            payload_data[128 + (32'(capture_index)-1)*512 +: 512] <= s_tdata;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            state <= ST_IDLE;
            capture_index <= '0;
            output_index <= '0;
            record_context_id <= '0;
            record_return_route_slot <= '0;
            record_input_complete_cycle <= '0;
            return_presentation_recorded <= 1'b0;
            expected_payload_bytes <= '0;
            // Payload is inaccessible until the complete-record state is
            // reached; avoid a reset on the wide capture bank.
            error_valid <= 1'b0;
            error_code <= '0;
            error_context_id <= '0;
            adapter_rejected_records <= '0;
        end else if (flush) begin
            state <= ST_IDLE;
            error_valid <= 1'b0;
            return_presentation_recorded <= 1'b0;
            adapter_rejected_records <= '0;
        end else begin
            if (return_presented_valid)
                return_presentation_recorded <= 1'b1;
            case (state)
                ST_IDLE: begin
                    if (s_tvalid && s_tready) begin
                        if (s_tdata[QSHELL_SCHEMA_ID_LSB +: 32] !=
                            QSHELL_SCHEMA_PAULI_FRAME_XOR) begin
                            if (s_tlast)
                                return_presentation_recorded <= 1'b0;
                            else
                                state <= ST_BYPASS;
                        end else begin
                            beat_last[0] <= s_tlast;
                            record_context_id <=
                                s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
                            record_round_id <=
                                s_tdata[QSHELL_ROUND_ID_LSB +: 32];
                            record_end_of_round <=
                                (s_tdata[QSHELL_FLAGS_LSB +: 16] &
                                 QSHELL_FLAG_END_OF_ROUND) != 0;
                            record_return_route_slot <= s_return_route_slot;
                            record_input_complete_cycle <= s_input_complete_cycle;
                            return_presentation_recorded <= 1'b0;
                            error_context_id <=
                                s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
                            expected_payload_bytes <=
                                s_tdata[QSHELL_PAYLOAD_BYTES_LSB +: 32];
                            if (s_tlast) begin
                                state <= ST_VALIDATE;
                            end else begin
                                capture_index <= 1;
                                state <= ST_CAPTURE;
                            end
                        end
                    end
                end
                ST_BYPASS: begin
                    if (s_tvalid && s_tready && s_tlast) begin
                        return_presentation_recorded <= 1'b0;
                        state <= ST_IDLE;
                    end
                end
                ST_CAPTURE: begin
                    if (s_tvalid && s_tready) begin
                        beat_last[capture_index] <= s_tlast;
                        if (s_tlast) begin
                            state <= ST_VALIDATE;
                        end else if (32'(capture_index) == MAX_RECORD_BEATS-1) begin
                            error_valid <= 1'b1;
                            error_code <= QSHELL_ERROR_INVALID_LENGTH;
                            adapter_rejected_records <=
                                &adapter_rejected_records ? adapter_rejected_records :
                                adapter_rejected_records + 1'b1;
                            state <= ST_ERROR;
                        end else begin
                            capture_index <= capture_index + 1'b1;
                        end
                    end
                end
                ST_VALIDATE: begin
                    // The store's state for this context is registered here
                    // and is stable until the commit: a claim never targets
                    // an AWAITING context and management is fenced.
                    window_commit <= residual_lookup_enabled &&
                        record_end_of_round &&
                        residual_lookup_state == 2'd1 &&
                        residual_lookup_round == record_round_id;
                    // With forwarding, the payload checks are registered
                    // here and decided in ST_RESIDUAL.
                    if (RESIDUAL_FORWARDING) begin
                        state <= ST_RESIDUAL;
                    end else if (payload_valid) begin
                        state <= ST_UPDATE;
                    end else begin
                        error_valid <= 1'b1;
                        error_code <= QSHELL_ERROR_MALFORMED_RECORD;
                        adapter_rejected_records <=
                            &adapter_rejected_records ? adapter_rejected_records :
                            adapter_rejected_records + 1'b1;
                        state <= ST_ERROR;
                    end
                end
                ST_RESIDUAL: begin
                    // Residual words are accepted only as the commit of the
                    // window the context awaits.
                    if (checked_length_valid && checked_residual_valid &&
                        (checked_residual_count == 0 || window_commit)) begin
                        state <= ST_UPDATE;
                    end else begin
                        error_valid <= 1'b1;
                        error_code <= QSHELL_ERROR_MALFORMED_RECORD;
                        adapter_rejected_records <=
                            &adapter_rejected_records ? adapter_rejected_records :
                            adapter_rejected_records + 1'b1;
                        state <= ST_ERROR;
                    end
                end
                ST_UPDATE: begin
                    if (store_update_valid && store_update_ready)
                        state <= ST_WAIT;
                end
                ST_WAIT: begin
                    if (store_update_response_valid) begin
                        if (store_update_result == 0) begin
                            output_index <= '0;
                            state <= ST_OUTPUT;
                        end else begin
                            error_valid <= 1'b1;
                            case (store_update_result)
                                3'd2: error_code <= QSHELL_ERROR_CONTEXT_MISMATCH;
                                3'd3: error_code <= QSHELL_ERROR_STALE_CORRECTION;
                                3'd4: error_code <= QSHELL_ERROR_INVALID_LENGTH;
                                default: error_code <= QSHELL_ERROR_MALFORMED_RECORD;
                            endcase
                            state <= ST_ERROR;
                        end
                    end
                end
                ST_OUTPUT: begin
                    if (m_tvalid && m_tready) begin
                        if (beat_last[output_index]) begin
                            return_presentation_recorded <= 1'b0;
                            state <= ST_IDLE;
                        end else begin
                            output_index <= output_index + 1'b1;
                        end
                    end
                end
                ST_ERROR: begin
                    if (error_valid && error_ready) begin
                        error_valid <= 1'b0;
                        state <= ST_IDLE;
                    end
                end
                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
