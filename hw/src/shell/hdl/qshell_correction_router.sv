`timescale 1ns / 1ps

// Complete correction records are framed and attributed to retained round
// ownership before any beat becomes visible at the trusted return endpoint.
module qshell_correction_router #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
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
    output logic [63:0]       corrections_accepted,
    output logic [63:0]       corrections_rejected,
    output logic [ERROR_CODE_COUNT-1:0][63:0] correction_rejection_reasons,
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

    typedef enum logic [2:0] {
        ST_IDLE,
        ST_CAPTURE,
        ST_DISCARD,
        ST_LOOKUP,
        ST_VALIDATE,
        ST_PREFETCH,
        ST_OUTPUT
    } state_t;
    state_t state;
    assign idle = state == ST_IDLE;

    localparam int STORED_BEAT_W = 1 + 64 + 512;
    logic memory_write_enable;
    logic [BEAT_INDEX_W-1:0] memory_write_address;
    logic [STORED_BEAT_W-1:0] memory_write_data;
    logic memory_write_command_valid;
    logic [BEAT_INDEX_W-1:0] memory_write_command_address;
    logic [STORED_BEAT_W-1:0] memory_write_command_data;
    logic incoming_memory_write_valid;
    logic [BEAT_INDEX_W-1:0] incoming_memory_write_address;
    logic [STORED_BEAT_W-1:0] incoming_memory_write_data;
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
    wire [STORED_BEAT_W-1:0] output_beat = memory_read_data;
    logic [BEAT_INDEX_W-1:0] capture_index;
    logic [BEAT_COUNT_W-1:0] record_beats;
    logic [BEAT_INDEX_W-1:0] output_index;
    logic [31:0] remaining_payload;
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

    logic [15:0] semantic_error_code;
    logic [31:0] semantic_observed;
    logic [31:0] semantic_expected;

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

    logic rejection_event_valid;
    logic [15:0] rejection_event_code;
    logic route_latency_event_valid;
    logic [ROUTE_INDEX_W-1:0] route_latency_event_slot;
    logic [63:0] route_latency_event_value;
    logic service_latency_event_valid;
    logic [SERVICE_INDEX_W-1:0] service_latency_event_slot;
    logic [63:0] service_latency_event_value;

    assign parser_data = (state == ST_LOOKUP || state == ST_VALIDATE) ?
                         captured_first_beat[511:0] : s_tdata;
    assign parser_keep = (state == ST_LOOKUP || state == ST_VALIDATE) ?
                         captured_first_beat[575:512] : s_tkeep;
    assign parser_last = (state == ST_LOOKUP || state == ST_VALIDATE) ?
                         captured_first_beat[576] : s_tlast;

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
        .INDEX_W(16),
        .COUNTER_W(64)
    ) inst_rejection_counters (
        .aclk(aclk),
        .aresetn(aresetn),
        .clear(flush),
        .event_valid(rejection_event_valid),
        .event_index(rejection_event_code),
        .counters(correction_rejection_reasons)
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

    function automatic int low_valid_bytes(input logic [63:0] keep_value);
        int count;
        logic found_zero;
        begin
            count = 0;
            found_zero = 1'b0;
            low_valid_bytes = 0;
            for (int lane = 0; lane < 64; lane++) begin
                if (keep_value[lane]) begin
                    if (found_zero)
                        low_valid_bytes = -1;
                    else
                        count++;
                end else begin
                    found_zero = 1'b1;
                end
            end
            if (low_valid_bytes != -1)
                low_valid_bytes = count;
        end
    endfunction

    task automatic reject_record(
        input logic [15:0] code,
        input logic [31:0] capability,
        input logic [31:0] observed,
        input logic [31:0] expected,
        input logic ended
    );
        begin
            error_valid <= 1'b1;
            error_code <= code;
            error_capability_id <= capability;
            error_observed <= {32'd0, observed};
            error_expected <= {32'd0, expected};
            corrections_rejected <= saturating_increment(corrections_rejected);
            rejection_event_valid <= int'(code) < ERROR_CODE_COUNT;
            rejection_event_code <= code;
            capture_index <= '0;
            remaining_payload <= '0;
            state <= ended ? ST_IDLE : ST_DISCARD;
        end
    endtask

    always_comb begin
        correction_ownership.query_valid = state == ST_LOOKUP;
        correction_ownership.query_capability_id = first_route_capability_id;
        correction_ownership.query_round_id = first_round_id;
        correction_ownership.validator_idle = state == ST_IDLE &&
                                              !s_tvalid && !error_valid;

        semantic_error_code = '0;
        semantic_observed = '0;
        semantic_expected = '0;
        if (first_record_class != QSHELL_CLASS_CORRECTION) begin
            semantic_error_code = QSHELL_ERROR_UNKNOWN_RECORD_CLASS;
            semantic_observed = {24'd0, first_record_class};
            semantic_expected = {24'd0, QSHELL_CLASS_CORRECTION};
        end else if (!lookup_route_found) begin
            semantic_error_code = QSHELL_ERROR_UNKNOWN_CAPABILITY;
            semantic_observed = first_route_capability_id;
        end else if (!lookup_owner_found) begin
            semantic_error_code = QSHELL_ERROR_STALE_CORRECTION;
            semantic_observed = first_round_id;
            semantic_expected = first_route_version;
        end else if (first_route_version != lookup_route_version) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_VERSION_MISMATCH;
            semantic_observed = first_route_version;
            semantic_expected = lookup_route_version;
        end else if (lookup_correction_closed) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_DUPLICATE;
            semantic_observed = first_record_sequence;
            semantic_expected = lookup_expected_sequence;
        end else if (first_context_id != lookup_context_id) begin
            semantic_error_code = QSHELL_ERROR_CONTEXT_MISMATCH;
            semantic_observed = first_context_id;
            semantic_expected = lookup_context_id;
        end else if (first_source_endpoint_id != physical_producer_endpoint_id) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH;
            semantic_observed = first_source_endpoint_id;
            semantic_expected = physical_producer_endpoint_id;
        end else if (first_source_endpoint_id != lookup_producer_endpoint_id) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH;
            semantic_observed = first_source_endpoint_id;
            semantic_expected = lookup_producer_endpoint_id;
        end else if (lookup_service_generation != service_generation) begin
            semantic_error_code = QSHELL_ERROR_SERVICE_UNAVAILABLE;
            semantic_observed = service_generation;
            semantic_expected = lookup_service_generation;
        end else if (first_destination_endpoint_id != lookup_destination_endpoint_id) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_DESTINATION_MISMATCH;
            semantic_observed = first_destination_endpoint_id;
            semantic_expected = lookup_destination_endpoint_id;
        end else if (first_schema_id != lookup_correction_schema_id) begin
            semantic_error_code = QSHELL_ERROR_CORRECTION_SCHEMA_MISMATCH;
            semantic_observed = first_schema_id;
            semantic_expected = lookup_correction_schema_id;
        end else if (first_record_sequence != lookup_expected_sequence) begin
            semantic_error_code = QSHELL_ERROR_SEQUENCE_MISMATCH;
            semantic_observed = first_record_sequence;
            semantic_expected = lookup_expected_sequence;
        end

        correction_ownership.accept_valid = state == ST_VALIDATE &&
                                            semantic_error_code == 0 &&
                                            !error_valid;
        correction_ownership.accept_route_slot = lookup_route_slot;
        correction_ownership.accept_owner_slot = lookup_owner_slot;
        correction_ownership.accept_end_of_round =
            (first_flags & QSHELL_FLAG_END_OF_ROUND) != 0;
    end

    always_comb begin
        s_tready = state != ST_LOOKUP && state != ST_VALIDATE &&
                   state != ST_OUTPUT && (!error_valid || error_ready);
        m_tvalid = state == ST_OUTPUT;
        m_tdata = output_beat[511:0];
        m_tkeep = output_beat[575:512];
        m_tlast = output_beat[576];
        m_return_route_slot = return_latency_route;
        m_input_complete_cycle = correction_input_complete_cycle;
    end

    // Stream validation terminates at a local command register.  The inferred
    // BRAM write pins therefore depend only on registered command fields, not
    // on upstream ready, keep decoding, parser results, or ownership state.
    always_comb begin : incoming_record_write
        int valid_bytes;
        incoming_memory_write_valid = 1'b0;
        incoming_memory_write_address = '0;
        incoming_memory_write_data = {s_tlast, s_tkeep, s_tdata};
        valid_bytes = low_valid_bytes(s_tkeep);

        if (s_tvalid && s_tready) begin
            if (state == ST_IDLE && first_valid &&
                first_payload_bytes <= MAX_PAYLOAD_BYTES) begin
                incoming_memory_write_valid = 1'b1;
            end else if (state == ST_CAPTURE && valid_bytes > 0 &&
                         ((remaining_payload <= 64 &&
                           valid_bytes == remaining_payload && s_tlast) ||
                          (remaining_payload > 64 && valid_bytes == 64 &&
                           !s_tlast))) begin
                incoming_memory_write_valid = 1'b1;
                incoming_memory_write_address = capture_index;
            end
        end
    end

    always_ff @(posedge aclk) begin : register_memory_write_command
        if (!aresetn || flush) begin
            memory_write_command_valid <= 1'b0;
            memory_write_command_address <= '0;
            memory_write_command_data <= '0;
        end else begin
            memory_write_command_valid <= incoming_memory_write_valid;
            if (incoming_memory_write_valid) begin
                memory_write_command_address <= incoming_memory_write_address;
                memory_write_command_data <= incoming_memory_write_data;
            end
        end
    end

    always_comb begin : record_memory_control
        memory_write_enable = memory_write_command_valid;
        memory_write_address = memory_write_command_address;
        memory_write_data = memory_write_command_data;
        memory_read_enable = 1'b0;
        memory_read_address = '0;

        if (aresetn && !flush && state == ST_PREFETCH) begin
            memory_read_enable = 1'b1;
            memory_read_address = output_index;
        end else if (aresetn && !flush && m_tvalid && m_tready &&
                     BEAT_COUNT_W'(output_index) + 1'b1 != record_beats) begin
            memory_read_enable = 1'b1;
            memory_read_address = output_index + 1'b1;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            state <= ST_IDLE;
            capture_index <= '0;
            record_beats <= '0;
            output_index <= '0;
            remaining_payload <= '0;
            captured_first_beat <= '0;
            correction_input_complete_cycle <= '0;
            return_latency_route <= '0;
            error_valid <= 1'b0;
            error_code <= '0;
            error_capability_id <= '0;
            error_observed <= '0;
            error_expected <= '0;
            corrections_accepted <= '0;
            corrections_rejected <= '0;
            lookup_route_found <= 1'b0;
            lookup_owner_found <= 1'b0;
            lookup_route_slot <= '0;
            lookup_owner_slot <= '0;
            lookup_context_id <= '0;
            lookup_producer_endpoint_id <= '0;
            lookup_destination_endpoint_id <= '0;
            lookup_correction_schema_id <= '0;
            lookup_route_version <= '0;
            lookup_service_generation <= '0;
            lookup_service_slot <= '0;
            lookup_request_start_cycle <= '0;
            lookup_expected_sequence <= '0;
            lookup_correction_closed <= 1'b0;
            rejection_event_valid <= 1'b0;
            rejection_event_code <= '0;
            route_latency_event_valid <= 1'b0;
            route_latency_event_slot <= '0;
            route_latency_event_value <= '0;
            service_latency_event_valid <= 1'b0;
            service_latency_event_slot <= '0;
            service_latency_event_value <= '0;
            round_trip_event_valid <= 1'b0;
            round_trip_event_route_slot <= '0;
            round_trip_event_route_version <= '0;
            round_trip_event_service_generation <= '0;
            round_trip_event_latency <= '0;
        end else begin
            rejection_event_valid <= 1'b0;
            route_latency_event_valid <= 1'b0;
            service_latency_event_valid <= 1'b0;
            round_trip_event_valid <= 1'b0;

            if (return_presented_valid &&
                return_presented_route_slot < ROUTE_SLOTS &&
                telemetry_cycle != 64'hffff_ffff_ffff_ffff &&
                return_presented_input_cycle != 64'hffff_ffff_ffff_ffff) begin
                route_latency_event_valid <= 1'b1;
                route_latency_event_slot <=
                    return_presented_route_slot[ROUTE_INDEX_W-1:0];
                route_latency_event_value <=
                    telemetry_cycle - return_presented_input_cycle;
            end

            if (state == ST_LOOKUP && correction_ownership.response_valid) begin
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
                state <= ST_VALIDATE;
            end

            if (error_valid && error_ready)
                error_valid <= 1'b0;

            if (s_tvalid && s_tready) begin : consume_stream
                int valid_bytes;
                valid_bytes = low_valid_bytes(s_tkeep);
                case (state)
                    ST_IDLE: begin
                        if (!first_valid) begin
                            reject_record(first_error_code,
                                          first_route_capability_id, 0, 0,
                                          s_tlast);
                        end else if (first_payload_bytes > MAX_PAYLOAD_BYTES) begin
                            reject_record(QSHELL_ERROR_INVALID_LENGTH,
                                          first_route_capability_id,
                                          first_payload_bytes,
                                          MAX_PAYLOAD_BYTES, s_tlast);
                        end else begin
                                captured_first_beat <= {s_tlast, s_tkeep, s_tdata};
                            capture_index <= 1;
                            if (first_record_complete) begin
                                record_beats <= 1;
                                correction_input_complete_cycle <= telemetry_cycle;
                                state <= ST_LOOKUP;
                            end else begin
                                remaining_payload <= first_remaining_payload;
                                state <= ST_CAPTURE;
                            end
                        end
                    end

                    ST_CAPTURE: begin
                        if (valid_bytes <= 0) begin
                            reject_record(QSHELL_ERROR_INVALID_KEEP,
                                          captured_first_beat[
                                              QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                                          valid_bytes, remaining_payload,
                                          s_tlast);
                        end else if (remaining_payload <= 64) begin
                            if (valid_bytes != remaining_payload) begin
                                reject_record(QSHELL_ERROR_INVALID_LENGTH,
                                              captured_first_beat[
                                                  QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                                              valid_bytes, remaining_payload,
                                              s_tlast);
                            end else if (!s_tlast) begin
                                reject_record(QSHELL_ERROR_UNEXPECTED_LAST,
                                              captured_first_beat[
                                                  QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                                              0, 1, 1'b0);
                            end else begin
                                record_beats <=
                                    BEAT_COUNT_W'(capture_index) + 1'b1;
                                remaining_payload <= '0;
                                correction_input_complete_cycle <= telemetry_cycle;
                                state <= ST_LOOKUP;
                            end
                        end else if (valid_bytes != 64) begin
                            reject_record(QSHELL_ERROR_INVALID_KEEP,
                                          captured_first_beat[
                                              QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                                          valid_bytes, 64, s_tlast);
                        end else if (s_tlast) begin
                            reject_record(QSHELL_ERROR_UNEXPECTED_LAST,
                                          captured_first_beat[
                                              QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                                          1, 0, 1'b1);
                        end else begin
                            capture_index <= capture_index + 1'b1;
                            remaining_payload <= remaining_payload - 64;
                        end
                    end

                    ST_DISCARD: begin
                        if (s_tlast)
                            state <= ST_IDLE;
                    end

                    default: begin end
                endcase
            end

            if (state == ST_VALIDATE) begin
                if (semantic_error_code != 0) begin
                    reject_record(semantic_error_code,
                                  first_route_capability_id,
                                  semantic_observed,
                                  semantic_expected, 1'b1);
                end else if (correction_ownership.accept_valid &&
                             correction_ownership.accept_ready) begin
                    corrections_accepted <= saturating_increment(corrections_accepted);
                    return_latency_route <= lookup_route_slot;
                    if (correction_ownership.accept_end_of_round &&
                        lookup_service_slot < SERVICE_SLOTS &&
                        telemetry_cycle != 64'hffff_ffff_ffff_ffff &&
                        lookup_request_start_cycle !=
                            64'hffff_ffff_ffff_ffff) begin
                        service_latency_event_valid <= 1'b1;
                        service_latency_event_slot <=
                            lookup_service_slot[SERVICE_INDEX_W-1:0];
                        service_latency_event_value <=
                            telemetry_cycle - lookup_request_start_cycle;
                        round_trip_event_valid <= 1'b1;
                        round_trip_event_route_slot <= lookup_route_slot;
                        round_trip_event_route_version <= lookup_route_version;
                        round_trip_event_service_generation <=
                            lookup_service_generation;
                        round_trip_event_latency <=
                            telemetry_cycle - lookup_request_start_cycle;
                    end
                    output_index <= '0;
                    state <= ST_PREFETCH;
                end
            end

            if (state == ST_PREFETCH) begin
                state <= ST_OUTPUT;
            end

            if (m_tvalid && m_tready) begin
                if (BEAT_COUNT_W'(output_index) + 1'b1 ==
                    record_beats) begin
                    output_index <= '0;
                    capture_index <= '0;
                    record_beats <= '0;
                    state <= ST_IDLE;
                end else begin
                    output_index <= output_index + 1'b1;
                end
            end
        end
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
    always_ff @(posedge aclk) begin
        if (aresetn && m_tvalid && !m_tready) begin
            assert ($stable(m_tdata));
            assert ($stable(m_tkeep));
            assert ($stable(m_tlast));
        end
        if (aresetn && m_tvalid)
            assert (!s_tready);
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
