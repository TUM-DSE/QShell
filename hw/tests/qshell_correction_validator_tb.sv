`timescale 1ns / 1ps

module tb;
    `include "qshell_abi_generated.svh"

    localparam logic [2:0] CFG_INSTALL = 3'd0;
    localparam logic [2:0] CFG_STAGE = 3'd1;
    localparam logic [2:0] CFG_REMOVE = 3'd2;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #2 aclk = ~aclk;

    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();

    logic service_state_valid;
    logic [31:0] service_endpoint_id;
    logic service_available;
    logic service_quarantined;
    logic [31:0] service_generation;
    logic quiesced;

    logic [511:0] syndrome_s_data;
    logic [63:0] syndrome_s_keep;
    logic syndrome_s_last;
    logic syndrome_s_valid;
    logic syndrome_s_ready;
    logic [511:0] syndrome_m_data;
    logic [63:0] syndrome_m_keep;
    logic syndrome_m_last;
    logic syndrome_m_valid;
    logic syndrome_m_ready;
    logic syndrome_error_valid;
    logic [15:0] syndrome_error_code;
    logic [31:0] syndrome_error_capability;
    logic [63:0] syndrome_error_observed;
    logic [63:0] syndrome_error_expected;
    logic [63:0] ingress_accepted;
    logic [63:0] ingress_rejected;
    logic [63:0] route_commits;
    logic [63:0] telemetry_cycle;
    logic [1:0][63:0] dispatch_latency_samples;
    logic [1:0][63:0] dispatch_latency_minimum;
    logic [1:0][63:0] dispatch_latency_maximum;
    logic [1:0][63:0] dispatch_latency_total;

    logic correction_flush;
    logic [511:0] correction_s_data;
    logic [63:0] correction_s_keep;
    logic correction_s_last;
    logic correction_s_valid;
    logic correction_s_ready;
    logic [511:0] correction_m_data;
    logic [63:0] correction_m_keep;
    logic correction_m_last;
    logic correction_m_valid;
    logic [31:0] correction_return_route_slot;
    logic [63:0] correction_input_complete_cycle;
    logic correction_m_valid_d;
    always_ff @(posedge aclk) begin
        if (!aresetn)
            correction_m_valid_d <= 1'b0;
        else
            correction_m_valid_d <= correction_m_valid;
    end
    logic correction_m_ready;
    logic correction_error_valid;
    logic correction_error_ready;
    logic [15:0] correction_error_code;
    logic [31:0] correction_error_capability;
    logic [63:0] correction_error_observed;
    logic [63:0] correction_error_expected;
    logic [63:0] corrections_accepted;
    logic [63:0] corrections_rejected;
    logic rejection_snapshot_capture;
    logic rejection_snapshot_busy;
    logic rejection_snapshot_done;
    logic [6:0] rejection_snapshot_read_index;
    logic [63:0] rejection_snapshot_read_data;
    logic [QSHELL_ERROR_CODE_COUNT-1:0][63:0] correction_rejection_reasons;
    logic [1:0][63:0] route_return_latency_samples;
    logic [1:0][63:0] route_return_latency_minimum;
    logic [1:0][63:0] route_return_latency_maximum;
    logic [1:0][63:0] route_return_latency_total;
    logic [0:0][63:0] service_round_trip_latency_samples;
    logic [0:0][63:0] service_round_trip_latency_minimum;
    logic [0:0][63:0] service_round_trip_latency_maximum;
    logic [0:0][63:0] service_round_trip_latency_total;
    logic round_trip_event_valid;
    logic [31:0] round_trip_event_route_slot;
    logic [31:0] round_trip_event_route_version;
    logic [31:0] round_trip_event_service_generation;
    logic [63:0] round_trip_event_latency;
    logic [1:0] route_health_event_valid;
    logic [1:0][31:0] route_health_event_route_version;
    logic [1:0][31:0] route_health_event_service_generation;
    logic [1:0][63:0] route_health_event_observed_cycles;
    logic [1:0][63:0] route_health_event_threshold_cycles;
    logic [1:0][63:0] route_health_event_cycle;
    logic [31:0] round_trip_event_count;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            telemetry_cycle <= '0;
            round_trip_event_count <= '0;
        end else begin
            telemetry_cycle <= telemetry_cycle + 1'b1;
            if (round_trip_event_valid) begin
                round_trip_event_count <= round_trip_event_count + 1'b1;
                if (round_trip_event_route_slot > 1 ||
                    round_trip_event_service_generation != 1 ||
                    round_trip_event_latency == 0)
                    $fatal(1, "round-trip threshold event metadata mismatch");
            end
        end
    end

    qshell_route_dispatcher #(
        .ROUTE_SLOTS(2),
        .MAX_RECORD_BEATS(13),
        .OWNERSHIP_SLOTS_PER_ROUTE(4)
    ) inst_dispatcher (
        .aclk(aclk),
        .aresetn(aresetn),
        .route_config(route_config),
        .correction_ownership(correction_ownership),
        .service_state_valid(service_state_valid),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(service_generation),
        .service_scheduler_configured(1'b0),
        .service_scheduler_shared(1'b0),
        .service_scheduler_max_streams(32'd1),
        .service_scheduler_max_records(32'd1),
        .service_scheduler_max_record_beats(32'd1),
        .route_occupancy('0),
        .scheduler_route_enabled(),
        .scheduler_route_queue_limit(),
        .telemetry_route_capability_id(),
        .telemetry_route_overflow_attempts(),
        .telemetry_cycle(telemetry_cycle),
        .telemetry_dispatch_latency_samples(dispatch_latency_samples),
        .telemetry_dispatch_latency_minimum(dispatch_latency_minimum),
        .telemetry_dispatch_latency_maximum(dispatch_latency_maximum),
        .telemetry_dispatch_latency_total(dispatch_latency_total),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency),
        .route_health_event_valid(route_health_event_valid),
        .route_health_event_route_version(route_health_event_route_version),
        .route_health_event_service_generation(
            route_health_event_service_generation),
        .route_health_event_observed_cycles(route_health_event_observed_cycles),
        .route_health_event_threshold_cycles(route_health_event_threshold_cycles),
        .route_health_event_cycle(route_health_event_cycle),
        .quiesced(quiesced),
        .configuration_safe(1'b1),
        .s_tdata(syndrome_s_data),
        .s_tkeep(syndrome_s_keep),
        .s_tkeep_bytes('0),
        .s_tkeep_contiguous(1'b0),
        .s_tlast(syndrome_s_last),
        .s_tvalid(syndrome_s_valid),
        .s_tready(syndrome_s_ready),
        .ingress_drain_active(),
        .ingress_packet_active(),
        .configuration_reserved(),
        .m_tdata(syndrome_m_data),
        .m_tkeep(syndrome_m_keep),
        .m_tlast(syndrome_m_last),
        .m_tvalid(syndrome_m_valid),
        .m_tready(syndrome_m_ready),
        .m_service_slot(),
        .m_service_generation(),
        .m_route_slot(),
        .error_valid(syndrome_error_valid),
        .error_ready(1'b1),
        .error_code(syndrome_error_code),
        .error_capability_id(syndrome_error_capability),
        .error_observed(syndrome_error_observed),
        .error_expected(syndrome_error_expected),
        .ingress_accepted(ingress_accepted),
        .ingress_rejected(ingress_rejected),
        .rejection_snapshot_capture(1'b0),
        .rejection_snapshot_busy(),
        .rejection_snapshot_done(),
        .rejection_snapshot_read_index('0),
        .rejection_snapshot_read_data(),
        .route_installs(),
        .route_commits(route_commits),
        .route_removals(),
        .threshold_crossings(),
        .route_change_reason_commits()
    );

    qshell_correction_router #(
        .MAX_RECORD_BEATS(13),
        .ROUTE_SLOTS(2),
        .SERVICE_SLOTS(1)
    ) inst_validator (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(correction_flush),
        .correction_ownership(correction_ownership),
        .physical_producer_endpoint_id(service_endpoint_id),
        .service_generation(service_generation),
        .telemetry_cycle(telemetry_cycle),
        .s_tdata(correction_s_data),
        .s_tkeep(correction_s_keep),
        .s_tlast(correction_s_last),
        .s_tvalid(correction_s_valid),
        .s_tready(correction_s_ready),
        .m_tdata(correction_m_data),
        .m_tkeep(correction_m_keep),
        .m_tlast(correction_m_last),
        .m_tvalid(correction_m_valid),
        .m_tready(correction_m_ready),
        .m_return_route_slot(correction_return_route_slot),
        .m_input_complete_cycle(correction_input_complete_cycle),
        .return_drain_active(),
        .return_presented_valid(correction_m_valid && !correction_m_valid_d),
        .return_presented_route_slot(correction_return_route_slot),
        .return_presented_input_cycle(correction_input_complete_cycle),
        .error_valid(correction_error_valid),
        .error_ready(correction_error_ready),
        .error_code(correction_error_code),
        .error_capability_id(correction_error_capability),
        .error_observed(correction_error_observed),
        .error_expected(correction_error_expected),
        .corrections_accepted(corrections_accepted),
        .corrections_rejected(corrections_rejected),
        .rejection_snapshot_capture(rejection_snapshot_capture),
        .rejection_snapshot_busy(rejection_snapshot_busy),
        .rejection_snapshot_done(rejection_snapshot_done),
        .rejection_snapshot_read_index(rejection_snapshot_read_index),
        .rejection_snapshot_read_data(rejection_snapshot_read_data),
        .route_return_latency_samples(route_return_latency_samples),
        .route_return_latency_minimum(route_return_latency_minimum),
        .route_return_latency_maximum(route_return_latency_maximum),
        .route_return_latency_total(route_return_latency_total),
        .service_round_trip_latency_samples(service_round_trip_latency_samples),
        .service_round_trip_latency_minimum(service_round_trip_latency_minimum),
        .service_round_trip_latency_maximum(service_round_trip_latency_maximum),
        .service_round_trip_latency_total(service_round_trip_latency_total),
        .round_trip_event_valid(round_trip_event_valid),
        .round_trip_event_route_slot(round_trip_event_route_slot),
        .round_trip_event_route_version(round_trip_event_route_version),
        .round_trip_event_service_generation(
            round_trip_event_service_generation),
        .round_trip_event_latency(round_trip_event_latency)
    );

    function automatic logic [63:0] keep_for_bytes(input int count);
        if (count >= 64)
            keep_for_bytes = '1;
        else if (count <= 0)
            keep_for_bytes = '0;
        else
            keep_for_bytes = (64'h1 << count) - 1'b1;
    endfunction

    function automatic logic [511:0] make_first_beat(
        input logic [7:0] record_class,
        input logic [31:0] capability,
        input logic [31:0] context_id,
        input logic [31:0] source_endpoint,
        input logic [31:0] destination_endpoint,
        input logic [31:0] schema_id,
        input logic [31:0] round_id,
        input logic [31:0] route_version,
        input logic [31:0] sequence_id,
        input logic [15:0] flags,
        input logic [31:0] payload_bytes
    );
        logic [511:0] value;
        begin
            value = '0;
            value[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            value[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            value[QSHELL_RECORD_CLASS_LSB +: 8] = record_class;
            value[QSHELL_FLAGS_LSB +: 16] = flags;
            value[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            value[QSHELL_PAYLOAD_BYTES_LSB +: 32] = payload_bytes;
            value[QSHELL_CONTEXT_ID_LSB +: 32] = context_id;
            value[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            value[QSHELL_SCHEMA_ID_LSB +: 32] = schema_id;
            value[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
            value[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] =
                destination_endpoint;
            value[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
            value[QSHELL_ROUTE_VERSION_LSB +: 32] = route_version;
            value[QSHELL_RECORD_SEQUENCE_LSB +: 32] = sequence_id;
            make_first_beat = value;
        end
    endfunction

    task automatic clear_config;
        begin
            route_config.op = '0;
            route_config.capability_id = '0;
            route_config.context_id = '0;
            route_config.source_endpoint_id = '0;
            route_config.decoder_endpoint_id = '0;
            route_config.correction_endpoint_id = '0;
            route_config.syndrome_schema_id = '0;
            route_config.correction_schema_id = '0;
            route_config.initial_round_id = '0;
            route_config.initial_route_version = '0;
            route_config.output_window_rounds = '0;
            route_config.queue_limit_records = '0;
        end
    endtask

    task automatic transact_config(
        input logic [3:0] operation,
        input logic [15:0] expected_result
    );
        begin
            @(negedge aclk);
            route_config.op = operation;
            route_config.valid = 1'b1;
            while (!route_config.ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            route_config.valid = 1'b0;
            while (!route_config.response_valid) @(negedge aclk);
            if (route_config.result !== expected_result)
                $fatal(1, "configuration result mismatch: %0d != %0d", route_config.result, expected_result);
            route_config.response_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            route_config.response_ready = 1'b0;
        end
    endtask

    task automatic install_route;
        begin
            clear_config();
            route_config.capability_id = 32'h100;
            route_config.context_id = 32'h10;
            route_config.source_endpoint_id = 32'h20;
            route_config.decoder_endpoint_id = 32'h30;
            route_config.correction_endpoint_id = 32'h50;
            route_config.syndrome_schema_id = 32'h10001;
            route_config.correction_schema_id = 32'h10002;
            route_config.initial_round_id = 32'd5;
            route_config.initial_route_version = 32'd7;
            route_config.output_window_rounds = 32'd4;
            route_config.queue_limit_records = 32'd8;
            transact_config(CFG_INSTALL, 16'd4);
            route_config.output_window_rounds = 32'd1;
            transact_config(CFG_INSTALL, 16'd0);
            clear_config();
            route_config.capability_id = 32'h100;
            route_config.decoder_endpoint_id = 32'h30;
            transact_config(CFG_STAGE, 16'd0);
        end
    endtask

    task automatic send_sized_syndrome(
        input logic [31:0] capability_id,
        input logic [31:0] context_id,
        input logic [31:0] round_id,
        input logic [31:0] expected_version,
        input int payload_bytes,
        input logic insert_bubble
    );
        logic [511:0] beat_data;
        logic [511:0] expected_data;
        int remaining;
        int beat_count;
        int beat_bytes;
        begin
            beat_count = 1 + (payload_bytes > 16 ?
                              (payload_bytes - 16 + 63) / 64 : 0);
            beat_data = make_first_beat(
                QSHELL_CLASS_SYNDROME, capability_id, context_id, 32'h20, 0,
                32'h10001, round_id, 0, 0, QSHELL_FLAG_END_OF_ROUND,
                payload_bytes);
            beat_data[384 +: 32] = 32'h4433_2211;
            expected_data = beat_data;
            expected_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
            expected_data[QSHELL_ROUTE_VERSION_LSB +: 32] = expected_version;
            remaining = payload_bytes;
            for (int beat = 0; beat < beat_count; beat++) begin
                if (beat == 0 || insert_bubble) @(negedge aclk);
                syndrome_s_data = beat_data;
                syndrome_s_keep = beat == 0 ?
                    (beat_count == 1 ? keep_for_bytes(48 + payload_bytes) :
                     64'hffff_ffff_ffff_ffff) :
                    keep_for_bytes(remaining >= 64 ? 64 : remaining);
                syndrome_s_last = beat == beat_count - 1;
                syndrome_s_valid = 1'b1;
                if (beat > 0 && !insert_bubble && !syndrome_s_ready)
                    $fatal(1, "dispatcher stalled a sustained continuation beat");
                while (!syndrome_s_ready) @(negedge aclk);
                @(posedge aclk);
                @(negedge aclk);
                if (beat == 0)
                    remaining -= 16;
                else
                    remaining -= remaining >= 64 ? 64 : remaining;
                beat_data = 512'(beat + 1);
                if (insert_bubble && beat < beat_count - 1)
                    syndrome_s_valid = 1'b0;
            end
            syndrome_s_valid = 1'b0;
            syndrome_m_ready = 1'b1;
            for (int beat = 0; beat < beat_count; beat++) begin
                while (!syndrome_m_valid) @(negedge aclk);
                if (beat == 0) begin
                    if (syndrome_m_data !== expected_data ||
                        syndrome_m_keep !== keep_for_bytes(
                            beat_count == 1 ? 48 + payload_bytes : 64))
                        $fatal(1, "sized syndrome first beat changed");
                end else begin
                    beat_bytes = payload_bytes - 16 - ((beat - 1) * 64);
                    if (beat_bytes > 64) beat_bytes = 64;
                    if (syndrome_m_data !== 512'(beat) ||
                        syndrome_m_keep !== keep_for_bytes(beat_bytes))
                        $fatal(1, "sized syndrome payload beat %0d changed", beat);
                end
                if (syndrome_m_last !== (beat == beat_count - 1))
                    $fatal(1, "sized syndrome last mismatch at beat %0d", beat);
                @(posedge aclk);
                @(negedge aclk);
            end
            syndrome_m_ready = 1'b0;
        end
    endtask

    task automatic send_syndrome_eor(
        input logic [31:0] round_id,
        input logic [31:0] expected_version
    );
        send_route_syndrome_eor(32'h100, 32'h10, round_id, expected_version);
    endtask

    task automatic send_route_syndrome_eor(
        input logic [31:0] capability_id,
        input logic [31:0] context_id,
        input logic [31:0] round_id,
        input logic [31:0] expected_version
    );
        logic [511:0] value;
        logic [511:0] expected;
        begin
            value = make_first_beat(QSHELL_CLASS_SYNDROME, capability_id,
                                    context_id, 32'h20, 0, 32'h10001,
                                    round_id, 0, 0,
                                    QSHELL_FLAG_END_OF_ROUND, 4);
            value[384 +: 32] = 32'h4433_2211;
            expected = value;
            expected[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
            expected[QSHELL_ROUTE_VERSION_LSB +: 32] = expected_version;
            @(negedge aclk);
            syndrome_s_data = value;
            syndrome_s_keep = keep_for_bytes(52);
            syndrome_s_last = 1'b1;
            syndrome_s_valid = 1'b1;
            while (!syndrome_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            syndrome_s_valid = 1'b0;
            while (!syndrome_m_valid) @(negedge aclk);
            if (syndrome_m_data !== expected || !syndrome_m_last)
                $fatal(1, "syndrome forwarding mismatch");
            syndrome_m_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            syndrome_m_ready = 1'b0;
        end
    endtask

    task automatic capture_rejection_reasons;
        begin
            repeat (2) @(posedge aclk);
            @(negedge aclk);
            rejection_snapshot_capture = 1'b1;
            @(negedge aclk);
            rejection_snapshot_capture = 1'b0;
            while (!rejection_snapshot_done) @(negedge aclk);
            for (int code = 0; code < QSHELL_ERROR_CODE_COUNT; code++) begin
                rejection_snapshot_read_index = code[6:0];
                @(posedge aclk);
                @(negedge aclk);
                correction_rejection_reasons[code] =
                    rejection_snapshot_read_data;
            end
        end
    endtask

    task automatic send_correction_first(input logic [511:0] value);
        begin
            @(negedge aclk);
            correction_s_data = value;
            correction_s_keep = keep_for_bytes(52);
            correction_s_last = 1'b1;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;
        end
    endtask

    task automatic expect_correction_error(input logic [15:0] expected_code);
        begin
            while (!correction_error_valid) @(negedge aclk);
            if (correction_error_code !== expected_code ||
                correction_error_capability !== 32'h100)
                $fatal(1, "correction error mismatch: %0d", correction_error_code);
            repeat (2) begin
                @(posedge aclk);
                if (!correction_error_valid)
                    $fatal(1, "correction error was not held");
            end
            @(negedge aclk);
            correction_error_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            correction_error_ready = 1'b0;
        end
    endtask

    task automatic send_multibeat_correction(input logic [511:0] first);
        logic [511:0] continuation;
        begin
            continuation = 512'h8877_6655_4433_2211;
            @(negedge aclk);
            correction_s_data = first;
            correction_s_keep = '1;
            correction_s_last = 1'b0;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;
            repeat (3) begin
                @(posedge aclk);
                if (correction_m_valid)
                    $fatal(1, "partial correction escaped before validation");
            end
            @(negedge aclk);
            correction_s_data = continuation;
            correction_s_keep = '1;
            correction_s_last = 1'b1;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;

            while (!correction_m_valid) @(negedge aclk);
            if (correction_m_data !== first || correction_m_keep !== '1 ||
                correction_m_last)
                $fatal(1, "first correction beat mismatch");
            correction_m_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            correction_m_ready = 1'b0;
            while (!correction_m_valid) @(negedge aclk);
            repeat (2) begin
                @(posedge aclk);
                if (!correction_m_valid ||
                    correction_m_data !== continuation ||
                    correction_m_keep !== '1 || !correction_m_last)
                    $fatal(1, "continuation changed under backpressure");
            end
            @(negedge aclk);
            correction_m_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            correction_m_ready = 1'b0;
        end
    endtask

    task automatic reject_malformed_then_drain(
        input logic [511:0] first_beat,
        input logic [15:0] expected_error
    );
        begin
            @(negedge aclk);
            correction_s_data = first_beat;
            correction_s_keep = '1;
            correction_s_last = 1'b0;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_data = 512'hfeed_0123;
            correction_s_keep = 64'hffff_ffff_ffff_fffd;
            correction_s_last = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;
            expect_correction_error(expected_error);
        end
    endtask

    task automatic flush_partial_correction(input logic [511:0] first_beat);
        begin
            @(negedge aclk);
            correction_s_data = first_beat;
            correction_s_keep = '1;
            correction_s_last = 1'b0;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;
            @(posedge aclk);
            @(negedge aclk);
            correction_flush = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            correction_flush = 1'b0;
            correction_s_data = 512'hf1a5_1234;
            correction_s_keep = keep_for_bytes(64);
            correction_s_last = 1'b1;
            correction_s_valid = 1'b1;
            while (!correction_s_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            correction_s_valid = 1'b0;
        end
    endtask

    task automatic send_sized_correction(
        input logic [31:0] round_id,
        input int payload_bytes
    );
        logic [511:0] beat_data;
        int remaining;
        int beat_count;
        int beat_bytes;
        logic [63:0] first_input_cycle;
        logic [63:0] last_input_cycle;
        logic [63:0] first_output_cycle;
        logic [63:0] last_output_cycle;
        begin
            beat_count = 1 + (payload_bytes > 16 ?
                              (payload_bytes - 16 + 63) / 64 : 0);
            beat_data = make_first_beat(
                QSHELL_CLASS_CORRECTION, 32'h200, 32'h11, 32'h30, 32'h50,
                32'h10002, round_id, 3, 0, QSHELL_FLAG_END_OF_ROUND,
                payload_bytes);
            remaining = payload_bytes;
            for (int beat = 0; beat < beat_count; beat++) begin
                if (beat == 0) @(negedge aclk);
                correction_s_data = beat_data;
                correction_s_keep = beat == 0 ?
                    (beat_count == 1 ? keep_for_bytes(48 + payload_bytes) :
                     64'hffff_ffff_ffff_ffff) :
                    keep_for_bytes(remaining >= 64 ? 64 : remaining);
                correction_s_last = beat == beat_count - 1;
                correction_s_valid = 1'b1;
                if (beat > 0 && !correction_s_ready)
                    $fatal(1, "continuation beat stalled before handshake");
                while (!correction_s_ready) @(negedge aclk);
                @(posedge aclk);
                if (beat == 0)
                    first_input_cycle = telemetry_cycle;
                last_input_cycle = telemetry_cycle;
                @(negedge aclk);
                if (beat == beat_count - 1)
                    correction_s_valid = 1'b0;
                if (beat == 0)
                    remaining -= 16;
                else
                    remaining -= remaining >= 64 ? 64 : remaining;
                beat_data = 512'(beat + 1);
            end
            correction_m_ready = 1'b1;
            for (int beat = 0; beat < beat_count; beat++) begin
                while (!correction_m_valid) @(negedge aclk);
                @(posedge aclk);
                if (beat == 0)
                    first_output_cycle = telemetry_cycle;
                last_output_cycle = telemetry_cycle;
                beat_bytes = beat == 0 ?
                    (beat_count == 1 ? 48 + payload_bytes : 64) :
                    payload_bytes - 16 - ((beat - 1) * 64);
                if (beat_bytes > 64) beat_bytes = 64;
                if (correction_m_data !== (beat == 0 ?
                                           make_first_beat(
                                               QSHELL_CLASS_CORRECTION,
                                               32'h200, 32'h11, 32'h30,
                                               32'h50, 32'h10002, round_id, 3,
                                               0, QSHELL_FLAG_END_OF_ROUND,
                                               payload_bytes) : 512'(beat)) ||
                    correction_m_keep !== keep_for_bytes(beat_bytes) ||
                    correction_m_last !== (beat == beat_count - 1))
                    $fatal(1, "sized correction output mismatch at beat %0d", beat);
                @(negedge aclk);
            end
            correction_m_ready = 1'b0;
            if (corrections_accepted == 0 || last_input_cycle < first_input_cycle ||
                last_output_cycle < first_output_cycle)
                $fatal(1, "sized correction cycle accounting failed");
            $display("correction payload=%0d beats=%0d ingress-first->egress-last=%0d ingress-first->last-input=%0d last-input->first-egress=%0d first-egress->last-egress=%0d (validator-only; no loopback subtraction)",
                     payload_bytes, beat_count,
                     last_output_cycle - first_input_cycle,
                     last_input_cycle - first_input_cycle,
                     first_output_cycle - last_input_cycle,
                     last_output_cycle - first_output_cycle);
        end
    endtask

    task automatic expect_correction_output(input logic [511:0] expected);
        begin
            while (!correction_m_valid) @(negedge aclk);
            repeat (3) begin
                @(posedge aclk);
                if (!correction_m_valid || correction_m_data !== expected ||
                    correction_m_keep !== keep_for_bytes(52) ||
                    !correction_m_last)
                    $fatal(1, "correction output changed under backpressure");
            end
            @(negedge aclk);
            correction_m_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            correction_m_ready = 1'b0;
        end
    endtask

    function automatic logic [511:0] correction(
        input logic [31:0] round_id,
        input logic [31:0] version,
        input logic [31:0] sequence_id
    );
        correction = make_first_beat(
            QSHELL_CLASS_CORRECTION, 32'h100, 32'h10,
            32'h30, 32'h50, 32'h10002, round_id, version,
            sequence_id, QSHELL_FLAG_END_OF_ROUND, 4);
    endfunction

    initial begin : tests
        logic [511:0] value;
        logic [511:0] malformed_first;
        logic [63:0] reason_sum;
        logic [31:0] sweep_round;

        route_config.valid = 1'b0;
        route_config.response_ready = 1'b0;
        clear_config();
        service_state_valid = 1'b1;
        service_endpoint_id = 32'h30;
        service_available = 1'b1;
        service_quarantined = 1'b0;
        service_generation = 32'd1;
        quiesced = 1'b0;
        syndrome_s_data = '0;
        syndrome_s_keep = '0;
        syndrome_s_last = 1'b0;
        syndrome_s_valid = 1'b0;
        syndrome_m_ready = 1'b0;
        correction_flush = 1'b0;
        correction_s_data = '0;
        correction_s_keep = '0;
        correction_s_last = 1'b0;
        correction_s_valid = 1'b0;
        correction_m_ready = 1'b0;
        correction_error_ready = 1'b0;
        rejection_snapshot_capture = 1'b0;
        rejection_snapshot_read_index = '0;
        correction_rejection_reasons = '0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        install_route();
        send_syndrome_eor(32'd5, 32'd7);

        value = correction(5, 8, 0);
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CORRECTION_VERSION_MISMATCH);

        value = correction(5, 7, 0);
        value[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h11;
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CONTEXT_MISMATCH);

        value = correction(5, 7, 0);
        value[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h31;
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH);

        value = correction(5, 7, 0);
        value[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h51;
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CORRECTION_DESTINATION_MISMATCH);

        value = correction(5, 7, 0);
        value[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10003;
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CORRECTION_SCHEMA_MISMATCH);

        value = correction(5, 7, 1);
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_SEQUENCE_MISMATCH);

        service_generation = 32'd2;
        value = correction(5, 7, 0);
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_SERVICE_UNAVAILABLE);
        service_generation = 32'd1;

        malformed_first = make_first_beat(
            QSHELL_CLASS_CORRECTION, 32'h100, 32'h10,
            32'h30, 32'h50, 32'h10002, 5, 7, 0,
            QSHELL_FLAG_END_OF_ROUND, 80);
        @(negedge aclk);
        correction_s_data = malformed_first;
        correction_s_keep = '1;
        correction_s_last = 1'b0;
        correction_s_valid = 1'b1;
        while (!correction_s_ready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        correction_s_data = 512'h1234;
        correction_s_keep = 64'hffff_ffff_ffff_fffd;
        correction_s_last = 1'b1;
        while (!correction_s_ready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        correction_s_valid = 1'b0;
        expect_correction_error(QSHELL_ERROR_INVALID_KEEP);

        value = correction(5, 7, 0);
        value[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd80;
        send_multibeat_correction(value);

        value = correction(5, 7, 1);
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_CORRECTION_DUPLICATE);

        send_syndrome_eor(32'd6, 32'd8);
        send_syndrome_eor(32'd7, 32'd8);
        clear_config();
        route_config.capability_id = 32'h100;
        transact_config(CFG_REMOVE, 16'd0);
        if (!correction_ownership.validation_active)
            $fatal(1, "route removal discarded retained ownership");

        value = correction(5, 7, 1);
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_STALE_CORRECTION);

        value = correction(6, 8, 0);
        send_correction_first(value);
        expect_correction_output(value);

        value = correction(6, 8, 1);
        value[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
        send_correction_first(value);
        expect_correction_error(QSHELL_ERROR_UNKNOWN_RECORD_CLASS);

        value = correction(6, 8, 1);
        value[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hdead;
        send_correction_first(value);
        while (!correction_error_valid) @(negedge aclk);
        if (correction_error_code !== QSHELL_ERROR_UNKNOWN_CAPABILITY ||
            correction_error_capability !== 32'hdead)
            $fatal(1, "unknown capability error mismatch");
        correction_error_ready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        correction_error_ready = 1'b0;
        capture_rejection_reasons();
        reason_sum = 0;
        for (int code = 0; code < QSHELL_ERROR_CODE_COUNT; code++)
            reason_sum += correction_rejection_reasons[code];
        if (reason_sum != corrections_rejected ||
            correction_rejection_reasons[QSHELL_ERROR_STALE_CORRECTION] == 0 ||
            correction_rejection_reasons[
                QSHELL_ERROR_CORRECTION_PRODUCER_MISMATCH] == 0)
            $fatal(1, "correction rejection reason accounting mismatch");
        if (corrections_accepted != 2 || corrections_rejected != 12 ||
            ingress_accepted != 3 || ingress_rejected != 0 ||
            route_commits != 1)
            $fatal(1, "counter mismatch");
        if (route_return_latency_samples[0] != 2 ||
            route_return_latency_minimum[0] == 0 ||
            route_return_latency_minimum[0] >
                route_return_latency_maximum[0] ||
            route_return_latency_total[0] <
                route_return_latency_maximum[0] ||
            route_return_latency_samples[1] != 0)
            $fatal(1, "return latency summary mismatch");
        if (round_trip_event_count != 2)
            $fatal(1, "accepted correction EOR event count mismatch");
        if (service_round_trip_latency_samples[0] != 2 ||
            service_round_trip_latency_minimum[0] == 0 ||
            service_round_trip_latency_minimum[0] >
                service_round_trip_latency_maximum[0] ||
            service_round_trip_latency_total[0] <
                service_round_trip_latency_maximum[0])
            $fatal(1, "service round-trip latency summary mismatch");

        // Return latency must not depend on where a round sits in the
        // retained-ownership ring: answer 20 consecutive rounds immediately,
        // wrapping the ring several times, and require identical samples.
        begin
            logic [63:0] before_total;
            logic [63:0] sample;
            logic [63:0] first_sample;
            clear_config();
            route_config.capability_id = 32'h200;
            route_config.context_id = 32'h11;
            route_config.source_endpoint_id = 32'h20;
            route_config.decoder_endpoint_id = 32'h30;
            route_config.correction_endpoint_id = 32'h50;
            route_config.syndrome_schema_id = 32'h10001;
            route_config.correction_schema_id = 32'h10002;
            route_config.initial_round_id = 32'd100;
            route_config.initial_route_version = 32'd3;
            route_config.output_window_rounds = 32'd3;
            route_config.queue_limit_records = 32'd8;
            transact_config(CFG_INSTALL, 16'd0);
            for (int i = 0; i < 20; i++) begin
                before_total = route_return_latency_total[0] +
                               route_return_latency_total[1];
                send_route_syndrome_eor(32'h200, 32'h11, 32'd100 + 32'(i), 32'd3);
                value = make_first_beat(
                    QSHELL_CLASS_CORRECTION, 32'h200, 32'h11, 32'h30, 32'h50,
                    32'h10002, 32'd100 + 32'(i), 32'd3, 0,
                    QSHELL_FLAG_END_OF_ROUND, 4);
                send_correction_first(value);
                expect_correction_output(value);
                repeat (2) @(negedge aclk);
                sample = route_return_latency_total[0] +
                         route_return_latency_total[1] - before_total;
                if (i == 0)
                    first_sample = sample;
                else if (sample != first_sample)
                    $fatal(1, "return latency depends on round: round %0d took %0d cycles, round 0 took %0d",
                           i, sample, first_sample);
            end
            // Abandon an outstanding lookup for capability100, then issue a
            // different route/round immediately after its malformed tail.
            // The provider must observe query_valid low before the new query.
            send_route_syndrome_eor(32'h200, 32'h11, 32'd120, 32'd3);
            value = correction(5, 7, 0);
            value[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 80;
            reject_malformed_then_drain(value, QSHELL_ERROR_INVALID_KEEP);
            send_sized_correction(32'd120, 17);
            send_route_syndrome_eor(32'h200, 32'h11, 32'd121, 32'd3);
            send_route_syndrome_eor(32'h200, 32'h11, 32'd122, 32'd3);
            malformed_first = make_first_beat(
                QSHELL_CLASS_CORRECTION, 32'h200, 32'h11, 32'h30, 32'h50,
                32'h10002, 32'd121, 3, 0, QSHELL_FLAG_END_OF_ROUND, 80);
            flush_partial_correction(malformed_first);
            send_sized_correction(32'd122, 17);
            // Prove flush did not accept/close the older round121 owner.
            send_sized_correction(32'd121, 17);
            sweep_round = 123;
            send_sized_syndrome(32'h200, 32'h11, sweep_round, 3, 0, 1'b0);
            send_sized_correction(sweep_round, 0);
            sweep_round++;
            send_sized_syndrome(32'h200, 32'h11, sweep_round, 3, 16, 1'b0);
            send_sized_correction(sweep_round, 16);
            sweep_round++;
            for (int beats = 2; beats <= 13; beats++) begin
                int minimum_payload;
                minimum_payload = 16 + 64 * (beats - 2) + 1;
                send_sized_syndrome(32'h200, 32'h11, sweep_round, 3,
                                    minimum_payload, 1'b0);
                send_sized_correction(sweep_round, minimum_payload);
                sweep_round++;
                send_sized_syndrome(32'h200, 32'h11, sweep_round, 3,
                                    minimum_payload + 63, 1'b1);
                send_sized_correction(sweep_round, minimum_payload + 63);
                sweep_round++;
            end
            send_sized_syndrome(32'h200, 32'h11, sweep_round, 3, 731, 1'b0);
            send_sized_correction(sweep_round, 731);
        end

        // Revoke a producer after validation but before ownership commit.
        // A pre-revocation decision must not close ownership or expose payload.
        sweep_round++;
        send_sized_syndrome(32'h200, 32'h11, sweep_round, 3, 0, 1'b0);
        value = make_first_beat(QSHELL_CLASS_CORRECTION, 32'h200, 32'h11,
            32'h30, 32'h50, 32'h10002, sweep_round, 3, 0,
            QSHELL_FLAG_END_OF_ROUND, 4);
        force correction_ownership.accept_ready = 1'b0;
        send_correction_first(value);
        while (!correction_ownership.accept_valid) @(negedge aclk);
        service_generation = 2;
        #1;
        if (correction_ownership.accept_valid || correction_m_valid)
            $fatal(1, "revoked producer reached trusted commit");
        while (!correction_error_valid) @(negedge aclk);
        if (correction_error_code != QSHELL_ERROR_SERVICE_UNAVAILABLE ||
            correction_error_capability != 32'h200 || correction_m_valid)
            $fatal(1, "commit-time revocation did not reject atomically");
        correction_error_ready = 1;
        @(posedge aclk);
        @(negedge aclk);
        correction_error_ready = 0;
        release correction_ownership.accept_ready;
        service_generation = 1;
        send_correction_first(value);
        expect_correction_output(value);

        $display("qshell_correction_validator_tb: PASS");
        $finish;
    end

    initial begin
        #400000;
        $fatal(1, "timeout");
    end
endmodule
