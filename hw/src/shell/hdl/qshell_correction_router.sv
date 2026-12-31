`timescale 1ns / 1ps

// Complete correction records are framed and attributed to retained round
// ownership before any beat becomes visible at the trusted return endpoint.
module qshell_correction_router #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter bit PACKED_HOST_RETURN = 1'b0,
    parameter bit BUFFERED_PRODUCER_METADATA = 1'b0,
    parameter bit EXTERNAL_PACKET_DRAIN = 1'b0,
    parameter int MAX_RECORD_BEATS = 65,
    parameter int ROUTE_SLOTS = 4,
    parameter int SERVICE_SLOTS = 1,
    parameter int ERROR_CODE_COUNT = 66
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,

    qshell_correction_ownership.consumer correction_ownership,
    input  logic [31:0]       physical_producer_endpoint_id,
    input  logic [31:0]       service_generation,
    input  logic [31:0]       physical_producer_generation,
    input  logic              physical_producer_invalidated,
    input  logic [63:0]       telemetry_cycle,

    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,

    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready,
    output logic [31:0]       m_return_route_slot,
    output logic [63:0]       m_input_complete_cycle,
    input  logic              return_presented_valid,
    input  logic [31:0]       return_presented_route_slot,
    input  logic [63:0]       return_presented_input_cycle,

    output logic              error_valid,
    input  logic              error_ready,
    output logic [15:0]       error_code,
    output logic [31:0]       error_capability_id,
    output logic [63:0]       error_observed,
    output logic [63:0]       error_expected,
    output logic              idle,
    output logic              return_drain_active,
    output logic [63:0]       corrections_accepted,
    output logic [63:0]       corrections_rejected,
    input  logic              rejection_snapshot_capture,
    output logic              rejection_snapshot_busy,
    output logic              rejection_snapshot_done,
    input  logic [$clog2(ERROR_CODE_COUNT)-1:0] rejection_snapshot_read_index,
    output logic [63:0]       rejection_snapshot_read_data,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_samples,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_minimum,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_maximum,
    output logic [ROUTE_SLOTS-1:0][63:0] route_return_latency_total,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_samples,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_minimum,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_maximum,
    output logic [SERVICE_SLOTS-1:0][63:0] service_round_trip_latency_total,
    output logic round_trip_event_valid,
    output logic [31:0] round_trip_event_route_slot,
    output logic [31:0] round_trip_event_route_version,
    output logic [31:0] round_trip_event_service_generation,
    output logic [63:0] round_trip_event_latency
);
    `include "qshell_abi_generated.svh"

    localparam int BEAT_INDEX_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    localparam int BEAT_COUNT_W = $clog2(MAX_RECORD_BEATS + 1);
    localparam int ROUTE_INDEX_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS);
    localparam int SERVICE_INDEX_W = SERVICE_SLOTS <= 1 ? 1 : $clog2(SERVICE_SLOTS);
    localparam int MAX_PAYLOAD_BYTES = 16 + (MAX_RECORD_BEATS - 1) * 64;

    typedef enum logic [3:0] {
        ST_IDLE,
        ST_DECODE_FIRST,
        ST_CHECK_FIRST,
        ST_CAPTURE,
        ST_REJECT,
        ST_DISCARD,
        ST_ACCEPT,
        ST_OUTPUT
    } state_t;
    state_t state;

    // Header validation runs beside payload capture. It starts when the first
    // beat passes its checks and depends only on that beat and the retained
    // ownership. A record is accepted once its last beat is stored and its
    // header decision is complete. A lookup abandoned by a rejected record
    // drains before the next one starts, so a late response is never
    // attributed to a different record.
    typedef enum logic [2:0] {
        HDR_IDLE,
        HDR_QUERY,
        HDR_VALIDATE,
        HDR_DECIDE,
        HDR_DONE,
        HDR_DRAIN,
        HDR_RESTART_GAP
    } header_phase_t;
    header_phase_t header_phase;
    logic [31:0] header_query_capability_id;
    logic [31:0] header_query_round_id;
    assign idle = state == ST_IDLE;

    localparam int STORED_BEAT_W = 1 + 64 + 512;
    logic memory_write_enable;
    logic [BEAT_INDEX_W-1:0] memory_write_address;
    logic [STORED_BEAT_W-1:0] memory_write_data;
    // Preserve the validation-to-memory command boundary. Without protection,
    // synthesis folds the keep/framing tree into the wide command registers'
    // CE or reset pins and recreates the path this stage is intended to cut.
    (* keep = "true", dont_touch = "true" *) logic memory_write_command_valid;
    (* keep = "true", dont_touch = "true" *)
    logic [BEAT_INDEX_W-1:0] memory_write_command_address;
    (* keep = "true", dont_touch = "true" *)
    logic [STORED_BEAT_W-1:0] memory_write_command_data;
    logic memory_read_enable;
    logic [BEAT_INDEX_W-1:0] memory_read_address;
    logic [STORED_BEAT_W-1:0] memory_read_data;

    qshell_correction_record_memory #(
        .DEPTH(MAX_RECORD_BEATS),
        .DATA_W(STORED_BEAT_W),
        .ADDR_W(BEAT_INDEX_W)
    ) inst_record_memory (
        .clk(aclk),
        .write_enable(memory_write_enable),
        .write_address(memory_write_address),
        .write_data(memory_write_data),
        .read_enable(memory_read_enable),
        .read_address(memory_read_address),
        .read_data(memory_read_data)
    );
    logic [STORED_BEAT_W-1:0] captured_first_beat;
    logic [63:0] captured_stream_cycle;
    logic [15:0] pending_rejection_code;
    logic [31:0] pending_rejection_capability;
    logic [31:0] pending_rejection_observed;
    logic [31:0] pending_rejection_expected;
    logic pending_rejection_ended;
    wire [STORED_BEAT_W-1:0] output_beat = memory_read_data;
    logic [BEAT_COUNT_W-1:0] record_beats;
    logic [31:0] capture_remaining_payload;
    logic capture_complete;
    logic capture_framing_error_valid;
    logic [15:0] capture_framing_error_code;
    logic [31:0] capture_framing_error_observed;
    logic [31:0] capture_framing_error_expected;
    logic [BEAT_COUNT_W-1:0] capture_record_beats;
    logic [63:0] capture_last_cycle;
    logic incoming_stream_write;
    logic [BEAT_INDEX_W-1:0] incoming_stream_write_address;
    logic [STORED_BEAT_W-1:0] incoming_stream_write_data;
    logic [BEAT_INDEX_W-1:0] output_index;
    logic correction_packet_open;
    logic [63:0] correction_input_complete_cycle;
    logic [31:0] return_latency_route;

    logic [511:0] parser_data;
    logic [63:0] parser_keep;
    logic parser_last;
    logic first_valid;
    logic [15:0] first_error_code;
    logic first_record_complete;
    logic [31:0] first_remaining_payload;
    logic [31:0] first_payload_bytes;
    logic [7:0] first_record_class;
    logic [15:0] first_flags;
    logic [31:0] first_context_id;
    logic [31:0] first_round_id;
    logic [31:0] first_schema_id;
    logic [31:0] first_source_endpoint_id;
    logic [31:0] first_destination_endpoint_id;
    logic [31:0] first_route_capability_id;
    logic [31:0] first_route_version;
    logic [31:0] first_record_sequence;
    // Registered first-beat decision. The checker reads the registered
    // first beat; its results are registered once more (ST_DECODE_FIRST)
    // so the first-beat decision and the framing of the first tail beat
    // start from registers. The header lookup runs at least four cycles,
    // so the extra stage is hidden behind it.
    logic first_valid_q;
    logic [15:0] first_error_code_q;
    logic first_too_long_q;
    logic first_record_complete_q;
    logic [31:0] first_remaining_q;
    logic first_tail_final_q;
    // Tail framing is checked one cycle after the beat is accepted, from
    // registered keep/last and registered expectations: the stream cut's
    // output never reaches the framing decision in its accept cycle.
    logic tail_check_valid;
    // Keep summary of the tail beat, computed from the incoming keep and
    // registered with it. A contiguous nonzero keep is a low mask, so it
    // equals the final mask exactly when its byte count matches.
    logic tail_keep_valid_q;
    logic tail_keep_zero_q;
    logic tail_keep_full_q;
    logic [6:0] tail_valid_bytes_q;
    logic [6:0] final_keep_bytes_q;
    logic tail_last_q;
    logic tail_first_q;
    logic tail_over_q;
    logic [31:0] tail_observed_count_q;
    logic capture_tail_final;

    logic [15:0] identity_error_code;
    logic [31:0] identity_error_observed;
    logic [31:0] identity_error_expected;
    logic [15:0] producer_error_code;
    logic [31:0] producer_error_observed;
    logic [31:0] producer_error_expected;
    logic [15:0] delivery_error_code;
    logic [31:0] delivery_error_observed;
    logic [31:0] delivery_error_expected;
    logic [15:0] checked_identity_error_code;
    logic [31:0] checked_identity_error_observed;
    logic [31:0] checked_identity_error_expected;
    logic [15:0] checked_producer_error_code;
    logic [31:0] checked_producer_error_observed;
    logic [31:0] checked_producer_error_expected;
    logic [15:0] checked_delivery_error_code;
    logic [31:0] checked_delivery_error_observed;
    logic [31:0] checked_delivery_error_expected;
    logic [15:0] final_error_code;
    logic [31:0] final_error_observed;
    logic [31:0] final_error_expected;
    logic [31:0] final_accept_route_slot;
    logic [31:0] final_accept_owner_slot;
    logic final_accept_end_of_round;
    logic [15:0] decision_error_code;
    logic [31:0] decision_error_observed;
    logic [31:0] decision_error_expected;

    logic lookup_route_found;
    logic lookup_owner_found;
    logic [31:0] lookup_route_slot;
    logic [31:0] lookup_owner_slot;
    logic [31:0] lookup_context_id;
    logic [31:0] lookup_producer_endpoint_id;
    logic [31:0] lookup_destination_endpoint_id;
    logic [31:0] lookup_correction_schema_id;
    logic [31:0] lookup_route_version;
    logic [31:0] lookup_service_generation;
    logic [31:0] lookup_service_slot;
    logic [63:0] lookup_request_start_cycle;
    logic [31:0] lookup_expected_sequence;
    logic lookup_correction_closed;
    logic [31:0] captured_producer_endpoint;
    logic [31:0] captured_producer_generation;

    logic rejection_event_valid;
    logic [15:0] rejection_event_code;
    logic route_latency_event_valid;
    logic [ROUTE_INDEX_W-1:0] route_latency_event_slot;
    logic [63:0] route_latency_event_value;
    logic service_latency_event_valid;
    logic [SERVICE_INDEX_W-1:0] service_latency_event_slot;
    logic [63:0] service_latency_event_value;
    // Latency events are telemetry. Each is a two-stage pipeline: the first
    // stage registers the low 32-bit difference and its borrow together with
    // the high operands, the second finishes the high half. Payloads load
    // every cycle without an enable or reset; only the valid bits follow the
    // ownership commit handshake (or the frame-stage presentation) and the
    // reset/flush. Nothing on the record path waits for them.
    logic return_presented_stage_valid;
    logic [ROUTE_INDEX_W-1:0] return_presented_stage_slot;
    logic [63:0] return_presented_stage_input_cycle;
    logic [63:0] return_presented_stage_cycle;
    logic route_latency_low_valid;
    logic [ROUTE_INDEX_W-1:0] route_latency_low_slot;
    logic [32:0] route_latency_low;
    logic [31:0] route_latency_high_minuend, route_latency_high_subtrahend;
    logic latency_lookup_eligible;
    logic accept_latency_low_valid;
    logic [32:0] accept_latency_low;
    logic [31:0] accept_latency_high_minuend, accept_latency_high_subtrahend;
    logic [SERVICE_INDEX_W-1:0] accept_latency_service_slot;
    logic [31:0] accept_latency_route_slot;
    logic [31:0] accept_latency_route_version;
    logic [31:0] accept_latency_service_generation;

    // Parsing is intentionally confined to the registered first beat.  No
    // host-stream data or keep bit can reach ownership, telemetry, or counter
    // state in the cycle in which it is accepted.
    assign parser_data = captured_first_beat[511:0];
    assign parser_keep = captured_first_beat[575:512];
    assign parser_last = captured_first_beat[576];

    qshell_record_first_beat inst_first_beat_checker (
        .data(parser_data),
        .keep(parser_keep),
        .last(parser_last),
        .valid(first_valid),
        .error_code(first_error_code),
        .record_complete(first_record_complete),
        .remaining_payload(first_remaining_payload),
        .payload_bytes(first_payload_bytes),
        .record_class(first_record_class),
        .flags(first_flags),
        .context_id(first_context_id),
        .round_id(first_round_id),
        .schema_id(first_schema_id),
        .source_endpoint_id(first_source_endpoint_id),
        .destination_endpoint_id(first_destination_endpoint_id),
        .route_capability_id(first_route_capability_id),
        .route_version(first_route_version),
        .record_sequence(first_record_sequence)
    );

    function automatic logic [63:0] saturating_increment(
        input logic [63:0] value
    );
        saturating_increment = &value ? value : value + 1'b1;
    endfunction

    qshell_event_counter_bank #(
        .COUNTERS(ERROR_CODE_COUNT),
        .INDEX_W($clog2(ERROR_CODE_COUNT)),
        .COUNTER_W(64)
    ) inst_rejection_counters (
        .aclk(aclk),
        .aresetn(aresetn),
        .clear(flush),
        .event_valid(rejection_event_valid),
        .event_index(rejection_event_code[6:0]),
        .snapshot_capture(rejection_snapshot_capture),
        .snapshot_busy(rejection_snapshot_busy),
        .snapshot_done(rejection_snapshot_done),
        .snapshot_read_index(rejection_snapshot_read_index),
        .snapshot_read_data(rejection_snapshot_read_data)
    );

    qshell_latency_statistics #(
        .SLOTS(ROUTE_SLOTS),
        .INDEX_W(ROUTE_INDEX_W),
        .VALUE_W(64)
    ) inst_route_return_statistics (
        .aclk(aclk),
        .aresetn(aresetn),
        .clear(flush),
        .event_valid(route_latency_event_valid),
        .event_index(route_latency_event_slot),
        .event_value(route_latency_event_value),
        .samples(route_return_latency_samples),
        .minimum(route_return_latency_minimum),
        .maximum(route_return_latency_maximum),
        .total(route_return_latency_total)
    );

    qshell_latency_statistics #(
        .SLOTS(SERVICE_SLOTS),
        .INDEX_W(SERVICE_INDEX_W),
        .VALUE_W(64)
    ) inst_service_round_trip_statistics (
        .aclk(aclk),
        .aresetn(aresetn),
        .clear(flush),
        .event_valid(service_latency_event_valid),
        .event_index(service_latency_event_slot),
        .event_value(service_latency_event_value),
        .samples(service_round_trip_latency_samples),
        .minimum(service_round_trip_latency_minimum),
        .maximum(service_round_trip_latency_maximum),
        .total(service_round_trip_latency_total)
    );

    // Byte count of a contiguous keep: the position of its first zero.
    // One-hot encoding, no adder; only used for contiguous keeps.
    function automatic logic [6:0] contiguous_keep_bytes(
        input logic [63:0] keep_value
    );
        logic [5:0] position;
        begin
            position = '0;
            for (int index = 1; index < 64; index++)
                if (keep_value[index - 1] && !keep_value[index])
                    position |= 6'(index);
            contiguous_keep_bytes = keep_value[63] ? 7'd64 : {1'b0, position};
        end
    endfunction

    function automatic logic [63:0] low_byte_mask(input logic [5:0] bytes);
        // bytes == 0 stands for 64.
        low_byte_mask = bytes == 0 ? '1 : (64'd1 << bytes) - 64'd1;
    endfunction

    function automatic logic keep_is_contiguous(input logic [63:0] keep_value);
        keep_is_contiguous =
            !(|(keep_value[63:1] & ~keep_value[62:0]));
    endfunction

    task automatic queue_rejection(
        input logic [15:0] code,
        input logic [31:0] capability,
        input logic [31:0] observed,
        input logic [31:0] expected,
        input logic ended
    );
        begin
            pending_rejection_code <= code;
            pending_rejection_capability <= capability;
            pending_rejection_observed <= observed;
            pending_rejection_expected <= expected;
            pending_rejection_ended <= ended;
            state <= ST_REJECT;
        end
    endtask

    always_comb begin
        correction_ownership.query_valid = header_phase == HDR_QUERY ||
                                           header_phase == HDR_DRAIN;
        correction_ownership.query_capability_id =
            header_query_capability_id;
        correction_ownership.query_round_id = header_query_round_id;
        correction_ownership.validator_idle = state == ST_IDLE &&
                                              !s_tvalid && !error_valid;

        identity_error_code = '0;
        identity_error_observed = '0;
        identity_error_expected = '0;
        if (first_record_class != QSHELL_CLASS_CORRECTION) begin
            identity_error_code = QSHELL_ERROR_UNKNOWN_RECORD_CLASS;
            identity_error_observed = {24'd0, first_record_class};
            identity_error_expected = {24'd0, QSHELL_CLASS_CORRECTION};
        end else if (!lookup_route_found) begin
            identity_error_code = QSHELL_ERROR_UNKNOWN_CAPABILITY;
            identity_error_observed = first_route_capability_id;
        end else if (!lookup_owner_found) begin
            identity_error_code = QSHELL_ERROR_STALE_CORRECTION;
            identity_error_observed = first_round_id;
            identity_error_expected = first_route_version;
        end else if (first_route_version != lookup_route_version) begin
            identity_error_code = QSHELL_ERROR_CORRECTION_VERSION_MISMATCH;
            identity_error_observed = first_route_version;
            identity_error_expected = lookup_route_version;
        end else if (lookup_correction_closed) begin
            identity_error_code = QSHELL_ERROR_CORRECTION_DUPLICATE;
            identity_error_observed = first_record_sequence;
            identity_error_expected = lookup_expected_sequence;
        end

        producer_error_code = '0;
        producer_error_observed = '0;
        producer_error_expected = '0;
        if (first_context_id != lookup_context_id) begin
            producer_error_code = QSHELL_ERROR_CONTEXT_MISMATCH;
            producer_error_observed = first_context_id;
            producer_error_expected = lookup_context_id;
        end else if (first_source_endpoint_id != captured_producer_endpoint) begin
            producer_error_code = QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH;
            producer_error_observed = first_source_endpoint_id;
            producer_error_expected = captured_producer_endpoint;
        end else if (first_source_endpoint_id != lookup_producer_endpoint_id) begin
            producer_error_code = QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH;
            producer_error_observed = first_source_endpoint_id;
            producer_error_expected = lookup_producer_endpoint_id;
        end else if (lookup_service_generation != captured_producer_generation) begin
            producer_error_code = QSHELL_ERROR_SERVICE_UNAVAILABLE;
            producer_error_observed = captured_producer_generation;
            producer_error_expected = lookup_service_generation;
        end

        delivery_error_code = '0;
        delivery_error_observed = '0;
        delivery_error_expected = '0;
        if (first_destination_endpoint_id != lookup_destination_endpoint_id) begin
            delivery_error_code = QSHELL_ERROR_CORRECTION_DESTINATION_MISMATCH;
            delivery_error_observed = first_destination_endpoint_id;
            delivery_error_expected = lookup_destination_endpoint_id;
        end else if (first_schema_id != lookup_correction_schema_id) begin
            delivery_error_code = QSHELL_ERROR_CORRECTION_SCHEMA_MISMATCH;
            delivery_error_observed = first_schema_id;
            delivery_error_expected = lookup_correction_schema_id;
        end else if (first_record_sequence != lookup_expected_sequence) begin
            delivery_error_code = QSHELL_ERROR_SEQUENCE_MISMATCH;
            delivery_error_observed = first_record_sequence;
            delivery_error_expected = lookup_expected_sequence;
        end

        decision_error_code = checked_identity_error_code != 0 ?
                              checked_identity_error_code :
                              checked_producer_error_code != 0 ?
                              checked_producer_error_code :
                              checked_delivery_error_code;
        decision_error_observed = checked_identity_error_code != 0 ?
                                  checked_identity_error_observed :
                                  checked_producer_error_code != 0 ?
                                  checked_producer_error_observed :
                                  checked_delivery_error_observed;
        decision_error_expected = checked_identity_error_code != 0 ?
                                  checked_identity_error_expected :
                                  checked_producer_error_code != 0 ?
                                  checked_producer_error_expected :
                                  checked_delivery_error_expected;

        correction_ownership.accept_valid = aresetn && !flush && state == ST_ACCEPT &&
                                            capture_complete &&
                                            !capture_framing_error_valid &&
                                            header_phase == HDR_DONE &&
                                            final_error_code == 0 &&
                                            captured_producer_generation == service_generation &&
                                            !(BUFFERED_PRODUCER_METADATA && physical_producer_invalidated) &&
                                            !error_valid;
        correction_ownership.accept_offered = state == ST_ACCEPT;
        correction_ownership.accept_route_slot = final_accept_route_slot;
        correction_ownership.accept_owner_slot = final_accept_owner_slot;
        correction_ownership.accept_end_of_round = final_accept_end_of_round;
        return_drain_active = !correction_ownership.validation_active &&
                              correction_packet_open;
    end

    always_comb begin
        s_tready = ((state == ST_IDLE && header_phase == HDR_IDLE) ||
                    state == ST_DISCARD ||
                    (state != ST_REJECT && correction_packet_open)) &&
                   aresetn && (!EXTERNAL_PACKET_DRAIN || !flush) &&
                   (!error_valid || error_ready);
        m_tvalid = aresetn && !flush && state == ST_OUTPUT;
        m_tdata = output_beat[511:0];
        m_tkeep = PACKED_HOST_RETURN ? {KEEP_W{1'b1}} : output_beat[575:512];
        m_tlast = output_beat[576];
        m_return_route_slot = return_latency_route;
        m_input_complete_cycle = correction_input_complete_cycle;
    end

    function automatic logic [DATA_W-1:0] zero_invalid_tail_bytes(
        input logic [DATA_W-1:0] data,
        input logic [KEEP_W-1:0] keep
    );
        logic [DATA_W-1:0] result;
        begin
            result = '0;
            for (int byte_index = 0; byte_index < KEEP_W; byte_index++) begin
                if (keep[byte_index])
                    result[byte_index*8 +: 8] = data[byte_index*8 +: 8];
            end
            zero_invalid_tail_bytes = result;
        end
    endfunction

    always_comb begin : incoming_stream_write_command
        incoming_stream_write = s_tvalid && s_tready && state != ST_DISCARD &&
            (state == ST_IDLE ||
             capture_record_beats < BEAT_COUNT_W'(MAX_RECORD_BEATS));
        incoming_stream_write_address = state == ST_IDLE ? '0 :
            BEAT_INDEX_W'(capture_record_beats);
        incoming_stream_write_data = {s_tlast, s_tkeep, s_tdata};
        if (PACKED_HOST_RETURN && s_tlast) begin
            incoming_stream_write_data[DATA_W-1:0] =
                zero_invalid_tail_bytes(s_tdata, s_tkeep);
            incoming_stream_write_data[DATA_W +: KEEP_W] = '1;
        end
    end

    // Every accepted beat terminates at a registered command boundary. Keep
    // framing/ownership logic off the inferred RAM write pins.
    always_ff @(posedge aclk) begin : register_memory_write_command
        if (!aresetn || flush) begin
            memory_write_command_valid <= 1'b0;
        end else begin
            memory_write_command_valid <= incoming_stream_write;
        end
    end
    // Command payload is only used with its valid bit; no reset or flush.
    always_ff @(posedge aclk) begin
        memory_write_command_address <= incoming_stream_write_address;
        memory_write_command_data <= incoming_stream_write_data;
    end

    always_comb begin : record_memory_control
        memory_write_enable = memory_write_command_valid;
        memory_write_address = memory_write_command_address;
        memory_write_data = memory_write_command_data;
        memory_read_enable = 1'b0;
        memory_read_address = '0;

        if (aresetn && !flush && state == ST_ACCEPT) begin
            // Every stored beat precedes acceptance; read the first beat
            // while the header decision completes.
            memory_read_enable = 1'b1;
            memory_read_address = output_index;
        end else if (aresetn && !flush && m_tvalid && m_tready &&
                     BEAT_COUNT_W'(output_index) + 1'b1 != record_beats) begin
            memory_read_enable = 1'b1;
            memory_read_address = output_index + 1'b1;
        end
    end

    // Reset and flush are applied last and only to control state;
    // payload registers (query keys, lookup results, captured error and
    // rejection details, completion cycles) are only read with their
    // valid state and take neither, so no reset or flush net reaches
    // their enables.
    always_ff @(posedge aclk) begin
        if (s_tvalid && s_tready)
            correction_packet_open <= !s_tlast;
        rejection_event_valid <= 1'b0;
        accept_latency_low_valid <= 1'b0;
        return_presented_stage_valid <= return_presented_valid &&
            return_presented_route_slot < ROUTE_SLOTS &&
            telemetry_cycle != 64'hffff_ffff_ffff_ffff &&
            return_presented_input_cycle != 64'hffff_ffff_ffff_ffff;
        route_latency_low_valid <= return_presented_stage_valid;
        route_latency_event_valid <= route_latency_low_valid;
        service_latency_event_valid <= accept_latency_low_valid;
        round_trip_event_valid <= accept_latency_low_valid;

        if (header_phase == HDR_DRAIN &&
            correction_ownership.response_valid) begin
            // Hold query_valid low for a full cycle so the provider can
            // retire this response before accepting another first beat.
            header_phase <= HDR_RESTART_GAP;
        end else if (header_phase == HDR_RESTART_GAP) begin
            header_phase <= HDR_IDLE;
        end

        if (header_phase == HDR_QUERY &&
            correction_ownership.response_valid) begin
            lookup_route_found <= correction_ownership.route_found;
            lookup_owner_found <= correction_ownership.owner_found;
            lookup_route_slot <= correction_ownership.route_slot;
            lookup_owner_slot <= correction_ownership.owner_slot;
            lookup_context_id <= correction_ownership.context_id;
            lookup_producer_endpoint_id <=
                correction_ownership.producer_endpoint_id;
            lookup_destination_endpoint_id <=
                correction_ownership.destination_endpoint_id;
            lookup_correction_schema_id <=
                correction_ownership.correction_schema_id;
            lookup_route_version <= correction_ownership.route_version;
            lookup_service_generation <=
                correction_ownership.service_generation;
            lookup_service_slot <= correction_ownership.service_slot;
            lookup_request_start_cycle <=
                correction_ownership.request_start_cycle;
            lookup_expected_sequence <=
                correction_ownership.expected_sequence;
            lookup_correction_closed <=
                correction_ownership.correction_closed;
            header_phase <= HDR_VALIDATE;
        end

        if (error_valid && error_ready)
            error_valid <= 1'b0;

        // Delayed tail framing check (the beat was accepted last cycle).
        // Same rules and error details as checking the beat in its accept
        // cycle; only the first error of a record is kept.
        if (tail_check_valid && !capture_framing_error_valid) begin : check_tail
            logic [31:0] remaining_before;
            logic tail_final;
            logic keep_valid;
            logic [6:0] valid_bytes;
            remaining_before = tail_first_q ? first_remaining_q :
                                              capture_remaining_payload;
            tail_final = tail_first_q ? first_tail_final_q : capture_tail_final;
            keep_valid = tail_keep_valid_q;
            valid_bytes = tail_valid_bytes_q;
            if (tail_over_q) begin
                capture_framing_error_valid <= 1'b1;
                capture_framing_error_code <= QSHELL_ERROR_INVALID_LENGTH;
                capture_framing_error_observed <= tail_observed_count_q;
                capture_framing_error_expected <= MAX_RECORD_BEATS;
            end else if (!keep_valid || tail_keep_zero_q) begin
                capture_framing_error_valid <= 1'b1;
                capture_framing_error_code <= QSHELL_ERROR_INVALID_KEEP;
                capture_framing_error_observed <= keep_valid ?
                    32'(valid_bytes) : 32'hffff_ffff;
                capture_framing_error_expected <= remaining_before;
            end else if (tail_final) begin
                // A final beat of 1..64 bytes: its keep must be exactly
                // the low mask of the remaining payload.
                if (valid_bytes != final_keep_bytes_q) begin
                    capture_framing_error_valid <= 1'b1;
                    capture_framing_error_code <= QSHELL_ERROR_INVALID_LENGTH;
                    capture_framing_error_observed <= 32'(valid_bytes);
                    capture_framing_error_expected <= remaining_before;
                end else if (!tail_last_q) begin
                    capture_framing_error_valid <= 1'b1;
                    capture_framing_error_code <= QSHELL_ERROR_UNEXPECTED_LAST;
                    capture_framing_error_expected <= 1;
                end else begin
                    capture_remaining_payload <= '0;
                end
            end else if (!tail_keep_full_q) begin
                capture_framing_error_valid <= 1'b1;
                capture_framing_error_code <= QSHELL_ERROR_INVALID_KEEP;
                capture_framing_error_observed <= 32'(valid_bytes);
                capture_framing_error_expected <= 64;
            end else if (tail_last_q) begin
                capture_framing_error_valid <= 1'b1;
                capture_framing_error_code <= QSHELL_ERROR_UNEXPECTED_LAST;
                capture_framing_error_observed <= 1;
            end else begin
                capture_remaining_payload <= remaining_before - 64;
                capture_tail_final <= remaining_before <= 128;
            end
        end

        if (state == ST_DECODE_FIRST)
            state <= ST_CHECK_FIRST;

        if (s_tvalid && s_tready) begin : consume_stream
            if (state == ST_IDLE) begin
                capture_complete <= s_tlast;
                capture_framing_error_valid <= 1'b0;
                capture_framing_error_code <= '0;
                capture_framing_error_observed <= '0;
                capture_framing_error_expected <= '0;
                capture_record_beats <= 1;
                capture_last_cycle <= telemetry_cycle;
            end else if (state != ST_DISCARD) begin : capture_tail
                if (capture_record_beats < BEAT_COUNT_W'(MAX_RECORD_BEATS))
                    capture_record_beats <= capture_record_beats + 1'b1;
                if (s_tlast) begin
                    capture_complete <= 1'b1;
                    capture_last_cycle <= telemetry_cycle;
                    correction_input_complete_cycle <= telemetry_cycle;
                end
            end
            case (state)
                ST_IDLE: begin
                    captured_first_beat <= {s_tlast, s_tkeep, s_tdata};
                    captured_producer_endpoint <= physical_producer_endpoint_id;
                    captured_producer_generation <= BUFFERED_PRODUCER_METADATA ?
                        physical_producer_generation : service_generation;
                    captured_stream_cycle <= telemetry_cycle;
                    header_query_capability_id <=
                        s_tdata[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32];
                    header_query_round_id <=
                        s_tdata[QSHELL_ROUND_ID_LSB +: 32];
                    header_phase <= HDR_QUERY;
                    state <= ST_DECODE_FIRST;
                end
                ST_CAPTURE: begin end
                ST_DISCARD: begin
                    if (s_tlast)
                        state <= ST_IDLE;
                end
                default: begin end
            endcase
        end

        if (state == ST_CHECK_FIRST) begin
            if (!first_valid_q) begin
                queue_rejection(first_error_code_q,
                                first_route_capability_id, 0, 0,
                                captured_first_beat[576]);
            end else if (first_too_long_q) begin
                queue_rejection(QSHELL_ERROR_INVALID_LENGTH,
                                first_route_capability_id,
                                first_payload_bytes,
                                MAX_PAYLOAD_BYTES,
                                captured_first_beat[576]);
            end else begin
                if (first_record_complete_q) begin
                    record_beats <= 1;
                    correction_input_complete_cycle <= captured_stream_cycle;
                    state <= ST_ACCEPT;
                end else begin
                    state <= ST_CAPTURE;
                end
            end
        end


        if (state == ST_REJECT) begin
            error_valid <= 1'b1;
            error_code <= pending_rejection_code;
            error_capability_id <= pending_rejection_capability;
            error_observed <= {32'd0, pending_rejection_observed};
            error_expected <= {32'd0, pending_rejection_expected};
            corrections_rejected <= saturating_increment(corrections_rejected);
            rejection_event_valid <=
                int'(pending_rejection_code) < ERROR_CODE_COUNT;
            rejection_event_code <= pending_rejection_code;
            state <= (pending_rejection_ended || !correction_packet_open) ?
                     ST_IDLE : ST_DISCARD;
        end

        if (header_phase == HDR_VALIDATE) begin
            checked_identity_error_code <= identity_error_code;
            checked_identity_error_observed <= identity_error_observed;
            checked_identity_error_expected <= identity_error_expected;
            checked_producer_error_code <= producer_error_code;
            checked_producer_error_observed <= producer_error_observed;
            checked_producer_error_expected <= producer_error_expected;
            checked_delivery_error_code <= delivery_error_code;
            checked_delivery_error_observed <= delivery_error_observed;
            checked_delivery_error_expected <= delivery_error_expected;
            header_phase <= HDR_DECIDE;
        end

        if (header_phase == HDR_DECIDE) begin
            final_error_code <= decision_error_code;
            final_error_observed <= decision_error_observed;
            final_error_expected <= decision_error_expected;
            final_accept_route_slot <= lookup_route_slot;
            final_accept_owner_slot <= lookup_owner_slot;
            final_accept_end_of_round <=
                (first_flags & QSHELL_FLAG_END_OF_ROUND) != 0;
            header_phase <= HDR_DONE;
        end

        if (state == ST_CAPTURE && capture_framing_error_valid) begin
            queue_rejection(capture_framing_error_code,
                            captured_first_beat[
                                QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                            capture_framing_error_observed,
                            capture_framing_error_expected,
                            !correction_packet_open);
        end else if (state == ST_CAPTURE && capture_complete) begin
            record_beats <= capture_record_beats;
            correction_input_complete_cycle <= capture_last_cycle;
            state <= ST_ACCEPT;
        end

        // The last beat's framing is checked one cycle after it was
        // accepted, which can be the first ST_ACCEPT cycle; the framing
        // error keeps its priority over the header decision.
        if (state == ST_ACCEPT && capture_framing_error_valid) begin
            queue_rejection(capture_framing_error_code,
                            captured_first_beat[
                                QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                            capture_framing_error_observed,
                            capture_framing_error_expected,
                            !correction_packet_open);
        end else if (state == ST_ACCEPT && header_phase == HDR_DONE) begin
            if (final_error_code != 0) begin
                queue_rejection(final_error_code,
                                first_route_capability_id,
                                final_error_observed,
                                final_error_expected, 1'b1);
            end else if (captured_producer_generation != service_generation ||
                         (BUFFERED_PRODUCER_METADATA && physical_producer_invalidated)) begin
                // Authority can change while a complete record waits for
                // ownership commit. Never publish a pre-change decision.
                queue_rejection(QSHELL_ERROR_SERVICE_UNAVAILABLE,
                                first_route_capability_id,
                                service_generation,
                                captured_producer_generation, 1'b1);
            end else if (correction_ownership.accept_valid &&
                         correction_ownership.accept_ready) begin
                corrections_accepted <= saturating_increment(corrections_accepted);
                return_latency_route <= lookup_route_slot;
                // The eligibility register is computed from the
                // lookup registers, which are stable in ST_ACCEPT.
                accept_latency_low_valid <=
                    correction_ownership.accept_end_of_round &&
                    latency_lookup_eligible &&
                    telemetry_cycle != 64'hffff_ffff_ffff_ffff;
                output_index <= '0;
                header_phase <= HDR_IDLE;
                state <= ST_OUTPUT;
            end
        end

        if (m_tvalid && m_tready) begin
            if (BEAT_COUNT_W'(output_index) + 1'b1 ==
                record_beats) begin
                output_index <= '0;
                record_beats <= '0;
                state <= ST_IDLE;
            end else begin
                output_index <= output_index + 1'b1;
            end
        end

        // A rejected record abandons its header decision. An outstanding
        // lookup keeps its request asserted until the response retires.
        if (state == ST_REJECT) begin
            if ((header_phase == HDR_QUERY || header_phase == HDR_DRAIN) &&
                !correction_ownership.response_valid)
                header_phase <= HDR_DRAIN;
            else
                header_phase <= HDR_IDLE;
        end

        if (!aresetn || flush) begin
            // With registered upstream buffers, flush may have destroyed an
            // already acknowledged terminal. Physical suffix draining is then
            // owned outside this parser, not inferred from parser packet_open.
            correction_packet_open <= aresetn && flush && !EXTERNAL_PACKET_DRAIN &&
                (s_tvalid && s_tready ? !s_tlast : correction_packet_open);
            state <= aresetn && flush && !EXTERNAL_PACKET_DRAIN &&
                (s_tvalid && s_tready ? !s_tlast : correction_packet_open) ?
                ST_DISCARD : ST_IDLE;
            record_beats <= '0;
            output_index <= '0;
            capture_complete <= 1'b0;
            capture_framing_error_valid <= 1'b0;
            capture_record_beats <= '0;
            error_valid <= 1'b0;
            corrections_accepted <= '0;
            corrections_rejected <= '0;
            lookup_route_found <= 1'b0;
            lookup_owner_found <= 1'b0;
            lookup_correction_closed <= 1'b0;
            checked_identity_error_code <= '0;
            checked_producer_error_code <= '0;
            checked_delivery_error_code <= '0;
            rejection_event_valid <= 1'b0;
            route_latency_event_valid <= 1'b0;
            service_latency_event_valid <= 1'b0;
            round_trip_event_valid <= 1'b0;
            return_presented_stage_valid <= 1'b0;
            route_latency_low_valid <= 1'b0;
            accept_latency_low_valid <= 1'b0;
        end
        if (!aresetn) begin
            header_phase <= HDR_IDLE;
        end else if (flush) begin
            header_phase <= !EXTERNAL_PACKET_DRAIN &&
                            (header_phase == HDR_QUERY || header_phase == HDR_DRAIN) ?
                            HDR_DRAIN : HDR_IDLE;
        end
    end

    // First-beat decision and tail-beat framing inputs: payload registers
    // without reset or enable. The first-beat registers are read from
    // ST_CHECK_FIRST (two cycles after capture) and by the first tail
    // beat's check (at least two cycles after capture).
    always_ff @(posedge aclk) begin : framing_payload
        first_valid_q <= first_valid;
        first_error_code_q <= first_error_code;
        first_too_long_q <= first_payload_bytes > MAX_PAYLOAD_BYTES;
        first_record_complete_q <= first_record_complete;
        first_remaining_q <= first_remaining_payload;
        // Only read when the first beat is valid and not complete, i.e.
        // payload_bytes > 16 and remaining = payload_bytes - 16.
        first_tail_final_q <= first_payload_bytes <= 32'd80;
        tail_keep_valid_q <= keep_is_contiguous(s_tkeep);
        tail_keep_zero_q <= s_tkeep == '0;
        tail_keep_full_q <= &s_tkeep;
        tail_valid_bytes_q <= contiguous_keep_bytes(s_tkeep);
        final_keep_bytes_q <= 7'(6'(first_payload_bytes[5:0] - 6'd16)) == 7'd0 ?
            7'd64 : 7'(6'(first_payload_bytes[5:0] - 6'd16));
        tail_last_q <= s_tlast;
        tail_first_q <= capture_record_beats == 1;
        tail_over_q <= capture_record_beats >= BEAT_COUNT_W'(MAX_RECORD_BEATS);
        tail_observed_count_q <= 32'(capture_record_beats) + 1'b1;
    end

    always_ff @(posedge aclk) begin : tail_check_control
        if (!aresetn || flush)
            tail_check_valid <= 1'b0;
        else
            tail_check_valid <= s_tvalid && s_tready &&
                                state != ST_IDLE && state != ST_DISCARD;
    end

    // Latency event payloads: no reset, no enable.
    always_ff @(posedge aclk) begin : latency_event_payload
        latency_lookup_eligible <= lookup_service_slot < SERVICE_SLOTS &&
            lookup_request_start_cycle != 64'hffff_ffff_ffff_ffff;

        return_presented_stage_slot <=
            return_presented_route_slot[ROUTE_INDEX_W-1:0];
        return_presented_stage_input_cycle <= return_presented_input_cycle;
        return_presented_stage_cycle <= telemetry_cycle;
        route_latency_low_slot <= return_presented_stage_slot;
        route_latency_low <= {1'b0, return_presented_stage_cycle[31:0]} -
                             {1'b0, return_presented_stage_input_cycle[31:0]};
        route_latency_high_minuend <= return_presented_stage_cycle[63:32];
        route_latency_high_subtrahend <= return_presented_stage_input_cycle[63:32];
        route_latency_event_slot <= route_latency_low_slot;
        route_latency_event_value <= {
            route_latency_high_minuend - route_latency_high_subtrahend -
                32'(route_latency_low[32]),
            route_latency_low[31:0]};

        accept_latency_low <= {1'b0, telemetry_cycle[31:0]} -
                              {1'b0, lookup_request_start_cycle[31:0]};
        accept_latency_high_minuend <= telemetry_cycle[63:32];
        accept_latency_high_subtrahend <= lookup_request_start_cycle[63:32];
        accept_latency_service_slot <= lookup_service_slot[SERVICE_INDEX_W-1:0];
        accept_latency_route_slot <= lookup_route_slot;
        accept_latency_route_version <= lookup_route_version;
        accept_latency_service_generation <= lookup_service_generation;
        service_latency_event_slot <= accept_latency_service_slot;
        service_latency_event_value <= {
            accept_latency_high_minuend - accept_latency_high_subtrahend -
                32'(accept_latency_low[32]),
            accept_latency_low[31:0]};
        round_trip_event_route_slot <= accept_latency_route_slot;
        round_trip_event_route_version <= accept_latency_route_version;
        round_trip_event_service_generation <= accept_latency_service_generation;
        round_trip_event_latency <= {
            accept_latency_high_minuend - accept_latency_high_subtrahend -
                32'(accept_latency_low[32]),
            accept_latency_low[31:0]};
    end

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell correction validation requires a 512-bit stream");
        if (MAX_RECORD_BEATS < 1)
            $fatal(1, "MAX_RECORD_BEATS must be positive");
        if (ROUTE_SLOTS < 1 || SERVICE_SLOTS < 1)
            $fatal(1, "latency slot counts must be positive");
        if (ERROR_CODE_COUNT < QSHELL_ERROR_CODE_COUNT)
            $fatal(1, "error counter bank must cover generated error codes");
    end

`ifndef SYNTHESIS
    // A stalled beat is held: while valid stays high from a stalled cycle,
    // the beat is unchanged. (After an accepted beat the next one may differ
    // even if it stalls at once.)
    logic output_stalled_q;
    always_ff @(posedge aclk) begin
        output_stalled_q <= aresetn && m_tvalid && !m_tready;
        if (aresetn && output_stalled_q && m_tvalid) begin
            assert ($stable(m_tdata));
            assert ($stable(m_tkeep));
            assert ($stable(m_tlast));
        end
        if (aresetn && m_tvalid)
            assert (!s_tready);
        // Acceptance never waits on an unchecked tail beat.
        if (aresetn && !flush && state == ST_ACCEPT)
            assert (!tail_check_valid);
    end
`endif
endmodule
module qshell_correction_record_memory #(
    parameter int DEPTH = 65,
    parameter int DATA_W = 577,
    parameter int ADDR_W = $clog2(DEPTH)
) (
    input  logic              clk,
    input  logic              write_enable,
    input  logic [ADDR_W-1:0] write_address,
    input  logic [DATA_W-1:0] write_data,
    input  logic              read_enable,
    input  logic [ADDR_W-1:0] read_address,
    output logic [DATA_W-1:0] read_data
);
    (* ram_style = "block" *) logic [DATA_W-1:0] memory [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (write_enable)
            memory[write_address] <= write_data;
        if (read_enable)
            read_data <= memory[read_address];
    end
endmodule
