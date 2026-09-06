`timescale 1ns / 1ps

module qshell_pauli_frame_commit #(
    parameter int MAX_RECORD_BEATS = 3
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
    output logic idle
);
    `include "qshell_abi_generated.svh"

    localparam int PAULI_FRAME_RECORD_BEATS = 3;
    localparam int BEAT_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    typedef enum logic [2:0] {
        ST_IDLE, ST_BYPASS, ST_CAPTURE, ST_VALIDATE,
        ST_UPDATE, ST_WAIT, ST_OUTPUT, ST_ERROR
    } state_t;
    state_t state;

    logic [511:0] beat_data[MAX_RECORD_BEATS];
    logic [63:0] beat_keep[MAX_RECORD_BEATS];
    logic beat_last[MAX_RECORD_BEATS];
    logic [BEAT_W-1:0] capture_index;
    logic [BEAT_W-1:0] output_index;
    logic [31:0] record_context_id;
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
        logic count_length_valid;
        count = payload_data[32 +: 16];
        parsed_entry_count = count[2:0];
        parsed_word_indices = '0;
        parsed_x_masks = '0;
        parsed_z_masks = '0;
        // The schema admits only four fixed payload lengths. An explicit
        // decode avoids inferring an unpipelined DSP multiplier for 20*count.
        case (count)
            16'd1: count_length_valid = expected_payload_bytes == 28;
            16'd2: count_length_valid = expected_payload_bytes == 48;
            16'd3: count_length_valid = expected_payload_bytes == 68;
            16'd4: count_length_valid = expected_payload_bytes == 88;
            default: count_length_valid = 1'b0;
        endcase
        payload_valid = count_length_valid && payload_data[48 +: 16] == 0;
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
    end

    assign release_request = frame_config.op == 3'd4;
    assign frame_config.ready = frame_store_ready &&
                                (!release_request || release_check_ready);

    qshell_pauli_frame_store inst_store (
        .aclk(aclk), .aresetn(aresetn), .flush(flush),
        .mgmt_valid(frame_config.valid &&
                    (!release_request || release_check_ready)),
        .mgmt_ready(frame_store_ready),
        .mgmt_op(frame_config.op), .mgmt_context_id(frame_config.context_id),
        .mgmt_frame_generation(frame_config.frame_generation),
        .mgmt_qubit_count(frame_config.qubit_count),
        .mgmt_word_index(frame_config.word_index),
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
                            beat_data[0] <= s_tdata;
                            beat_keep[0] <= s_tkeep;
                            beat_last[0] <= s_tlast;
                            record_context_id <=
                                s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
                            record_return_route_slot <= s_return_route_slot;
                            record_input_complete_cycle <= s_input_complete_cycle;
                            return_presentation_recorded <= 1'b0;
                            error_context_id <=
                                s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
                            expected_payload_bytes <=
                                s_tdata[QSHELL_PAYLOAD_BYTES_LSB +: 32];
                            payload_data[0 +: 128] <= s_tdata[384 +: 128];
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
                        beat_data[capture_index] <= s_tdata;
                        beat_keep[capture_index] <= s_tkeep;
                        beat_last[capture_index] <= s_tlast;
                        case (capture_index)
                            BEAT_W'(1): payload_data[128 +: 512] <= s_tdata;
                            BEAT_W'(2): payload_data[640 +: 512] <= s_tdata;
                            default: begin end
                        endcase
                        if (s_tlast) begin
                            state <= ST_VALIDATE;
                        end else if (32'(capture_index) == PAULI_FRAME_RECORD_BEATS-1 ||
                                     32'(capture_index) == MAX_RECORD_BEATS-1) begin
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
                    if (payload_valid) begin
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
    initial begin
        if (MAX_RECORD_BEATS < PAULI_FRAME_RECORD_BEATS)
            $fatal(1, "MAX_RECORD_BEATS must cover the Pauli-frame record payload");
    end
endmodule
