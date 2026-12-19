`timescale 1ns / 1ps

module tb;
    `include "qshell_abi_generated.svh"

    localparam logic [3:0] CFG_INSTALL = 4'd0;
    localparam logic [3:0] CFG_STAGE = 4'd1;
    localparam logic [3:0] CFG_REMOVE = 4'd2;
    localparam logic [3:0] CFG_READ = 4'd3;
    localparam logic [3:0] CFG_RESET = 4'd4;
    localparam logic [3:0] CFG_CONFIGURE_THRESHOLD = 4'd5;
    localparam logic [3:0] CFG_READ_THRESHOLD = 4'd6;
    localparam logic [3:0] CFG_READ_BINDING = 4'd12;
    localparam logic [3:0] CFG_CLEAR_HEALTH_EVENT = 4'd7;
    localparam logic [3:0] CFG_FENCE = 4'd13;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #2 aclk = ~aclk;

    logic cfg_valid;
    logic cfg_ready;
    logic [3:0] cfg_op;
    logic [31:0] cfg_capability_id;
    logic [31:0] cfg_context_id;
    logic [31:0] cfg_source_endpoint_id;
    logic [31:0] cfg_decoder_endpoint_id;
    logic [31:0] cfg_correction_endpoint_id;
    logic [31:0] cfg_syndrome_schema_id;
    logic [31:0] cfg_correction_schema_id;
    logic [31:0] cfg_initial_round_id;
    logic [31:0] cfg_initial_route_version;
    logic [31:0] cfg_output_window_rounds;
    logic [31:0] cfg_queue_limit_records;
    logic cfg_threshold_enabled;
    logic [63:0] cfg_maximum_round_trip_cycles;
    logic cfg_response_valid;
    logic cfg_response_ready;
    logic [15:0] cfg_result;
    logic [31:0] cfg_read_context_id;
    logic [31:0] cfg_read_source_endpoint_id;
    logic [31:0] cfg_read_decoder_endpoint_id;
    logic [31:0] cfg_read_correction_endpoint_id;
    logic [31:0] cfg_read_syndrome_schema_id;
    logic [31:0] cfg_read_correction_schema_id;
    logic [31:0] cfg_read_expected_round_id;
    logic [31:0] cfg_read_active_route_version;
    logic [31:0] cfg_read_output_window_rounds;
    logic [31:0] cfg_read_queue_limit_records;
    logic cfg_read_pending_valid;
    logic [31:0] cfg_read_pending_endpoint_id;
    logic cfg_read_threshold_enabled;
    logic [63:0] cfg_read_maximum_round_trip_cycles;

    logic service_state_valid;
    logic [31:0] service_endpoint_id;
    logic service_available;
    logic service_quarantined;
    logic [31:0] service_generation;
    logic service_scheduler_configured;
    logic service_scheduler_shared;
    logic [31:0] service_scheduler_max_streams;
    logic [31:0] service_scheduler_max_records;
    logic [31:0] service_scheduler_max_record_beats;
    logic [3:0][31:0] route_occupancy;
    logic [3:0] scheduler_route_idle;
    logic retirement_safe;
    logic release_context_valid;
    logic [31:0] release_context_id;
    logic release_context_ready;
    logic release_context_permitted;
    logic [3:0] scheduler_route_enabled;
    logic [3:0][31:0] scheduler_route_queue_limit;
    logic [3:0][31:0] telemetry_route_capability_id;
    logic [3:0][63:0] telemetry_route_overflow_attempts;
    logic [63:0] telemetry_cycle;
    logic [3:0][63:0] telemetry_dispatch_latency_samples;
    logic [3:0][63:0] telemetry_dispatch_latency_minimum;
    logic [3:0][63:0] telemetry_dispatch_latency_maximum;
    logic [3:0][63:0] telemetry_dispatch_latency_total;
    logic round_trip_event_valid;
    logic [31:0] round_trip_event_route_slot;
    logic [31:0] round_trip_event_route_version;
    logic [31:0] round_trip_event_service_generation;
    logic [63:0] round_trip_event_latency;
    logic [3:0] route_health_event_valid;
    logic [3:0][31:0] route_health_event_route_version;
    logic [3:0][31:0] route_health_event_service_generation;
    logic [3:0][63:0] route_health_event_observed_cycles;
    logic [3:0][63:0] route_health_event_threshold_cycles;
    logic [3:0][63:0] route_health_event_cycle;
    logic quiesced;
    logic configuration_safe;
    logic injected_query_valid;
    logic [31:0] injected_query_capability_id;
    logic [31:0] injected_query_round_id;
    logic injected_accept_valid;
    logic [31:0] injected_accept_route_slot;
    logic [31:0] injected_accept_owner_slot;
    logic injected_accept_end_of_round;
    logic [31:0] queried_expected_sequence;
    logic injected_validator_idle;

    logic [511:0] s_tdata;
    logic [63:0] s_tkeep;
    logic s_tlast;
    logic s_tvalid;
    logic s_tready;
    logic ingress_drain_active;
    logic ingress_packet_active;
    logic configuration_reserved;
    logic [511:0] m_tdata;
    logic [63:0] m_tkeep;
    logic m_tlast;
    logic m_tvalid;
    logic m_tready;
    logic [31:0] m_service_slot;
    logic [31:0] m_service_generation;
    logic [31:0] m_route_slot;

    logic error_valid;
    logic error_ready;
    logic [15:0] error_code;
    logic [31:0] error_capability_id;
    logic [63:0] error_observed;
    logic [63:0] error_expected;
    logic [63:0] ingress_accepted;
    logic [63:0] ingress_rejected;
    logic rejection_snapshot_capture;
    logic rejection_snapshot_busy;
    logic rejection_snapshot_done;
    logic [6:0] rejection_snapshot_read_index;
    logic [63:0] rejection_snapshot_read_data;
    logic [QSHELL_ERROR_CODE_COUNT-1:0][63:0] ingress_rejection_reasons;
    logic [63:0] route_installs;
    logic [63:0] route_commits;
    logic [63:0] route_removals;
    logic [63:0] threshold_crossings;
    logic [6:0][63:0] route_change_reason_commits;

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
    end

    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();
    assign route_config.valid = cfg_valid;
    assign cfg_ready = route_config.ready;
    assign route_config.op = cfg_op;
    assign route_config.capability_id = cfg_capability_id;
    assign route_config.context_id = cfg_context_id;
    assign route_config.source_endpoint_id = cfg_source_endpoint_id;
    assign route_config.decoder_endpoint_id = cfg_decoder_endpoint_id;
    assign route_config.correction_endpoint_id = cfg_correction_endpoint_id;
    assign route_config.syndrome_schema_id = cfg_syndrome_schema_id;
    assign route_config.correction_schema_id = cfg_correction_schema_id;
    assign route_config.initial_round_id = cfg_initial_round_id;
    assign route_config.initial_route_version = cfg_initial_route_version;
    assign route_config.output_window_rounds = cfg_output_window_rounds;
    assign route_config.queue_limit_records = cfg_queue_limit_records;
    assign route_config.threshold_enabled = cfg_threshold_enabled;
    assign route_config.maximum_round_trip_cycles =
        cfg_maximum_round_trip_cycles;
    assign cfg_response_valid = route_config.response_valid;
    assign route_config.response_ready = cfg_response_ready;
    assign cfg_result = route_config.result;
    assign cfg_read_context_id = route_config.read_context_id;
    assign cfg_read_source_endpoint_id = route_config.read_source_endpoint_id;
    assign cfg_read_decoder_endpoint_id = route_config.read_decoder_endpoint_id;
    assign cfg_read_correction_endpoint_id = route_config.read_correction_endpoint_id;
    assign cfg_read_syndrome_schema_id = route_config.read_syndrome_schema_id;
    assign cfg_read_correction_schema_id = route_config.read_correction_schema_id;
    assign cfg_read_expected_round_id = route_config.read_expected_round_id;
    assign cfg_read_active_route_version = route_config.read_active_route_version;
    assign cfg_read_output_window_rounds = route_config.read_output_window_rounds;
    assign cfg_read_queue_limit_records = route_config.read_queue_limit_records;
    assign cfg_read_pending_valid = route_config.read_pending_valid;
    assign cfg_read_pending_endpoint_id = route_config.read_pending_endpoint_id;
    assign cfg_read_threshold_enabled = route_config.read_threshold_enabled;
    assign cfg_read_maximum_round_trip_cycles =
        route_config.read_maximum_round_trip_cycles;
    assign correction_ownership.query_valid = injected_query_valid;
    assign correction_ownership.query_capability_id =
        injected_query_capability_id;
    assign correction_ownership.query_round_id = injected_query_round_id;
    assign correction_ownership.accept_valid = injected_accept_valid;
    assign correction_ownership.accept_offered = injected_accept_valid;
    assign correction_ownership.accept_route_slot = injected_accept_route_slot;
    assign correction_ownership.accept_owner_slot = injected_accept_owner_slot;
    assign correction_ownership.accept_end_of_round =
        injected_accept_end_of_round;
    assign correction_ownership.validator_idle = injected_validator_idle;

    // Keep summary input is unused (KEEP_SUMMARY_INPUT = 0).
    logic [6:0] s_tkeep_bytes = '0;
    logic s_tkeep_contiguous = 1'b0;

    qshell_route_dispatcher #(
        .ROUTE_SLOTS(4),
        .MAX_RECORD_BEATS(4)
    ) dut (.*);

    function automatic logic [63:0] keep_for_bytes(input int count);
        if (count >= 64)
            keep_for_bytes = '1;
        else if (count <= 0)
            keep_for_bytes = '0;
        else
            keep_for_bytes = (64'h1 << count) - 1'b1;
    endfunction

    function automatic logic [511:0] make_first_beat(
        input logic [31:0] capability,
        input logic [31:0] context_value,
        input logic [31:0] source,
        input logic [31:0] destination,
        input logic [31:0] schema,
        input logic [31:0] round,
        input logic [31:0] version,
        input logic [31:0] sequence_value,
        input logic [15:0] flags_value,
        input logic [31:0] payload_bytes
    );
        logic [511:0] value;
        begin
            value = '0;
            value[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            value[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            value[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            value[QSHELL_FLAGS_LSB +: 16] = flags_value;
            value[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            value[QSHELL_PAYLOAD_BYTES_LSB +: 32] = payload_bytes;
            value[QSHELL_CONTEXT_ID_LSB +: 32] = context_value;
            value[QSHELL_ROUND_ID_LSB +: 32] = round;
            value[QSHELL_SCHEMA_ID_LSB +: 32] = schema;
            value[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source;
            value[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = destination;
            value[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
            value[QSHELL_ROUTE_VERSION_LSB +: 32] = version;
            value[QSHELL_RECORD_SEQUENCE_LSB +: 32] = sequence_value;
            for (int lane = 48; lane < 64; lane++)
                value[lane * 8 +: 8] = lane[7:0];
            make_first_beat = value;
        end
    endfunction

    task automatic clear_config_fields;
        begin
            cfg_capability_id = '0;
            cfg_context_id = '0;
            cfg_source_endpoint_id = '0;
            cfg_decoder_endpoint_id = '0;
            cfg_correction_endpoint_id = '0;
            cfg_syndrome_schema_id = '0;
            cfg_correction_schema_id = '0;
            cfg_initial_round_id = '0;
            cfg_initial_route_version = '0;
            cfg_output_window_rounds = '0;
            cfg_queue_limit_records = '0;
            cfg_threshold_enabled = 1'b0;
            cfg_maximum_round_trip_cycles = '0;
        end
    endtask

    task automatic transact_config(
        input logic [3:0] operation,
        input logic [15:0] expected_result
    );
        begin
            @(negedge aclk);
            cfg_op = operation;
            cfg_valid = 1'b1;
            while (!cfg_ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            cfg_valid = 1'b0;
            while (!cfg_response_valid) @(negedge aclk);
            if (cfg_result !== expected_result)
                $fatal(1, "configuration result mismatch: op=%0d capability=%0h got %0d expected %0d",
                       operation, cfg_capability_id, cfg_result, expected_result);
            repeat (2) begin
                @(posedge aclk);
                if (!cfg_response_valid)
                    $fatal(1, "configuration response was not held");
            end
            @(negedge aclk);
            cfg_response_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            cfg_response_ready = 1'b0;
        end
    endtask

    task automatic send_round_trip_event(
        input logic [31:0] route_slot,
        input logic [31:0] route_version,
        input logic [31:0] generation,
        input logic [63:0] latency
    );
        begin
            @(negedge aclk);
            round_trip_event_route_slot = route_slot;
            round_trip_event_route_version = route_version;
            round_trip_event_service_generation = generation;
            round_trip_event_latency = latency;
            round_trip_event_valid = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            round_trip_event_valid = 1'b0;
            // The dispatcher registers the event once before applying it.
            @(posedge aclk);
            @(negedge aclk);
        end
    endtask

    task automatic install_route(
        input logic [31:0] capability,
        input logic [31:0] context_value,
        input logic [31:0] source,
        input logic [31:0] decoder,
        input logic [31:0] initial_round,
        input logic [31:0] initial_version
    );
        begin
            clear_config_fields();
            cfg_capability_id = capability;
            cfg_context_id = context_value;
            cfg_source_endpoint_id = source;
            cfg_decoder_endpoint_id = decoder;
            cfg_correction_endpoint_id = 32'h50;
            cfg_syndrome_schema_id = 32'h7f010001;
            cfg_correction_schema_id = 32'h7f010002;
            cfg_initial_round_id = initial_round;
            cfg_initial_route_version = initial_version;
            cfg_output_window_rounds = 2;
            cfg_queue_limit_records = 8;
            transact_config(CFG_INSTALL, 16'd0);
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
                ingress_rejection_reasons[code] = rejection_snapshot_read_data;
            end
        end
    endtask

    task automatic check_release(
        input logic [31:0] context_value,
        input logic expected_permitted
    );
        begin
            @(negedge aclk);
            release_context_id = context_value;
            release_context_valid = 1'b1;
            while (!release_context_ready) @(negedge aclk);
            if (release_context_permitted !== expected_permitted)
                $fatal(1, "release result mismatch for context %0h", context_value);
            @(negedge aclk);
            release_context_valid = 1'b0;
            while (release_context_ready) @(negedge aclk);
        end
    endtask

    task automatic send_beat(
        input logic [511:0] data,
        input logic [63:0] keep,
        input logic last
    );
        begin
            @(negedge aclk);
            s_tdata = data;
            s_tkeep = keep;
            s_tlast = last;
            s_tvalid = 1'b1;
            while (!s_tready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            s_tvalid = 1'b0;
        end
    endtask

    task automatic receive_beat(
        input logic [511:0] expected_data,
        input logic [63:0] expected_keep,
        input logic expected_last,
        input int stall_cycles
    );
        begin
            while (!m_tvalid) @(negedge aclk);
            repeat (stall_cycles) begin
                @(posedge aclk);
                if (!m_tvalid || m_tdata !== expected_data ||
                    m_tkeep !== expected_keep || m_tlast !== expected_last)
                    $fatal(1, "output changed under backpressure");
            end
            @(negedge aclk);
            m_tready = 1'b1;
            if (m_tdata !== expected_data || m_tkeep !== expected_keep ||
                m_tlast !== expected_last)
                $fatal(1, "forwarded beat mismatch");
            @(posedge aclk);
            @(negedge aclk);
            m_tready = 1'b0;
        end
    endtask

    task automatic expect_error(
        input logic [15:0] expected_code,
        input logic [31:0] expected_capability
    );
        begin
            while (!error_valid) @(negedge aclk);
            if (error_code !== expected_code ||
                error_capability_id !== expected_capability)
                $fatal(1, "error mismatch: code=%0d capability=%h",
                       error_code, error_capability_id);
            repeat (2) begin
                @(posedge aclk);
                if (!error_valid)
                    $fatal(1, "error event was not held");
            end
            @(negedge aclk);
            error_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            error_ready = 1'b0;
        end
    endtask

    task automatic expect_error_pulse(
        input logic [15:0] expected_code,
        input logic [31:0] expected_capability
    );
        int timeout;
        begin
            timeout = 0;
            while (!error_valid && timeout < 128) begin
                @(negedge aclk);
                timeout++;
            end
            if (!error_valid || error_code !== expected_code ||
                error_capability_id !== expected_capability)
                $fatal(1, "rejection diagnostic mismatch: code=%0d capability=%h",
                       error_code, error_capability_id);
            @(posedge aclk);
            @(negedge aclk);
            if (error_valid)
                $fatal(1, "ready rejection diagnostic was not drained");
        end
    endtask

    task automatic transact_reset_bounded(input int maximum_cycles);
        int timeout;
        begin
            if (cfg_response_valid) begin
                @(negedge aclk);
                cfg_response_ready = 1'b1;
                @(posedge aclk);
                @(negedge aclk);
                cfg_response_ready = 1'b0;
            end
            clear_config_fields();
            @(negedge aclk);
            cfg_op = CFG_RESET;
            cfg_valid = 1'b1;
            #1;
            timeout = 0;
            while (!cfg_ready && timeout < maximum_cycles) begin
                @(negedge aclk);
                timeout++;
            end
            if (!cfg_ready)
                $fatal(1, "CFG_RESET remained blocked after %0d cycles",
                       maximum_cycles);
            @(posedge aclk);
            @(negedge aclk);
            cfg_valid = 1'b0;
            timeout = 0;
            while (!cfg_response_valid && timeout < maximum_cycles) begin
                @(negedge aclk);
                timeout++;
            end
            if (!cfg_response_valid || cfg_result != 0)
                $fatal(1, "CFG_RESET did not complete successfully");
            cfg_response_ready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            cfg_response_ready = 1'b0;
        end
    endtask

    task automatic send_single_record(
        input logic [31:0] capability,
        input logic [31:0] context_value,
        input logic [31:0] source,
        input logic [31:0] destination,
        input logic [31:0] round,
        input logic [31:0] version,
        input logic [31:0] sequence_value,
        input logic [15:0] flags_value,
        output logic [511:0] first
    );
        begin
            first = make_first_beat(capability, context_value, source, destination,
                                    32'h7f010001,
                                    round, version, sequence_value, flags_value, 4);
            first[48 * 8 +: 32] = 32'h4433_2211;
            send_beat(first, keep_for_bytes(52), 1'b1);
        end
    endtask

    initial begin : tests
        logic [511:0] first;
        logic [511:0] expected_first;
        logic [511:0] continuation;
        logic [63:0] reason_sum;

        cfg_valid = 1'b0;
        cfg_response_ready = 1'b0;
        clear_config_fields();
        service_state_valid = 1'b1;
        service_endpoint_id = 32'h30;
        service_available = 1'b1;
        service_quarantined = 1'b0;
        service_generation = 32'd1;
        service_scheduler_configured = 1'b1;
        service_scheduler_shared = 1'b1;
        service_scheduler_max_streams = 32'd4;
        service_scheduler_max_records = 32'd8;
        service_scheduler_max_record_beats = 32'd4;
        route_occupancy = '0;
        scheduler_route_idle = '1;
        retirement_safe = 1'b1;
        release_context_valid = 1'b0;
        release_context_id = '0;
        rejection_snapshot_capture = 1'b0;
        rejection_snapshot_read_index = '0;
        ingress_rejection_reasons = '0;
        quiesced = 1'b0;
        configuration_safe = 1'b1;
        injected_query_valid = 1'b0;
        injected_query_capability_id = '0;
        injected_query_round_id = '0;
        injected_accept_valid = 1'b0;
        injected_accept_route_slot = '0;
        injected_accept_owner_slot = '0;
        injected_accept_end_of_round = 1'b0;
        queried_expected_sequence = '0;
        injected_validator_idle = 1'b1;
        round_trip_event_valid = 1'b0;
        round_trip_event_route_slot = '0;
        round_trip_event_route_version = '0;
        round_trip_event_service_generation = '0;
        round_trip_event_latency = '0;
        s_tdata = '0;
        s_tkeep = '0;
        s_tlast = 1'b0;
        s_tvalid = 1'b0;
        m_tready = 1'b0;
        error_ready = 1'b0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        install_route(32'h100, 32'h10, 32'h20, 32'h30, 32'd5, 32'd7);
        install_route(32'h200, 32'h11, 32'h21, 32'h30, 32'd0, 32'd2);
        // Installed service and physical limits reject excess routes/depth.
        clear_config_fields();
        cfg_capability_id = 32'h300;
        cfg_context_id = 32'h12;
        cfg_source_endpoint_id = 32'h22;
        cfg_decoder_endpoint_id = 32'h30;
        cfg_correction_endpoint_id = 32'h50;
        cfg_syndrome_schema_id = 32'h7f010001;
        cfg_correction_schema_id = 32'h7f010002;
        cfg_initial_route_version = 1;
        cfg_queue_limit_records = 9;
        transact_config(CFG_INSTALL, 16'd6);
        service_scheduler_max_streams = 32'd2;
        cfg_queue_limit_records = 8;
        transact_config(CFG_INSTALL, 16'd6);
        service_scheduler_max_streams = 32'd4;

        clear_config_fields();
        cfg_capability_id = 32'h100;
        cfg_source_endpoint_id = 32'h20;
        cfg_decoder_endpoint_id = 32'h30;
        cfg_correction_endpoint_id = 32'h50;
        cfg_syndrome_schema_id = 32'h7f010001;
        cfg_correction_schema_id = 32'h7f010002;
        cfg_initial_route_version = 1;
        cfg_queue_limit_records = 1;
        transact_config(CFG_INSTALL, 16'd6);

        // A full installed queue rejects before consuming route sequence state.
        route_occupancy[0] = 32'd8;
        send_single_record(32'h100, 32'h10, 32'h20, 0, 5, 0, 0, 0, first);
        expect_error(QSHELL_ERROR_QUEUE_OVERFLOW, 32'h100);
        if (telemetry_route_capability_id[0] != 32'h100 ||
            telemetry_route_overflow_attempts[0] != 1)
            $fatal(1, "route overflow telemetry mismatch");
        force dut.telemetry_route_overflow_attempts[0] =
            64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.telemetry_route_overflow_attempts[0];
        send_single_record(32'h100, 32'h10, 32'h20, 0, 5, 0, 0, 0, first);
        expect_error(QSHELL_ERROR_QUEUE_OVERFLOW, 32'h100);
        if (telemetry_route_overflow_attempts[0] != 64'hffff_ffff_ffff_ffff)
            $fatal(1, "route overflow telemetry did not saturate");
        route_occupancy[0] = 32'd0;

        // The installed timing-model beat bound is enforced before capture.
        first = make_first_beat(32'h100, 32'h10, 32'h20, 0,
                                32'h7f010001,
                                5, 0, 0, 0, 80);
        continuation = 512'h8877_6655_4433_2211;
        service_scheduler_max_record_beats = 32'd1;
        send_beat(first, '1, 1'b0);
        expect_error(QSHELL_ERROR_INVALID_LENGTH, 32'h100);
        send_beat(continuation, '1, 1'b1);
        service_scheduler_max_record_beats = 32'd4;

        // A complete two-beat record is retained until framing is validated.
        send_beat(first, '1, 1'b0);
        repeat (3) begin
            @(posedge aclk);
            if (m_tvalid)
                $fatal(1, "partial record escaped before validation");
        end
        send_beat(continuation, '1, 1'b1);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        receive_beat(expected_first, '1, 1'b0, 3);
        receive_beat(continuation, '1, 1'b1, 1);

        // Rejected records do not consume the expected sequence number.
        send_single_record(32'h100, 32'h10, 32'h99, 0, 5, 0, 1, 0, first);
        expect_error(QSHELL_ERROR_SOURCE_MISMATCH, 32'h100);
        if (m_tvalid)
            $fatal(1, "unauthorized record reached the decoder");

        // A pending owner is visible only after an accepted end marker.
        clear_config_fields();
        cfg_capability_id = 32'h100;
        cfg_decoder_endpoint_id = 32'h40;
        transact_config(CFG_STAGE, 16'd6);
        clear_config_fields();
        cfg_capability_id = 32'h100;
        cfg_decoder_endpoint_id = 32'h30;
        transact_config(CFG_STAGE, 16'd0);
        send_single_record(32'h100, 32'h10, 32'h20, 0, 5, 0, 1,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);

        // Query a real retained owner, then race its authorized acceptance
        // against a configuration request. The config must wait for accept.
        @(negedge aclk);
        injected_query_valid = 1'b1;
        injected_query_capability_id = 32'h100;
        injected_query_round_id = 32'd5;
        while (!correction_ownership.response_valid) @(negedge aclk);
        if (!correction_ownership.route_found ||
            !correction_ownership.owner_found)
            $fatal(1, "correction ownership query did not find the retained owner");
        if (correction_ownership.correction_closed)
            $fatal(1, "newly published correction owner was already closed");
        queried_expected_sequence = correction_ownership.expected_sequence;
        injected_accept_route_slot = correction_ownership.route_slot;
        injected_accept_owner_slot = correction_ownership.owner_slot;
        @(negedge aclk);
        injected_query_valid = 1'b0;
        fork
            begin
                clear_config_fields();
                cfg_capability_id = 32'h100;
                transact_config(CFG_READ, 16'd0);
            end
            begin
                int accept_timeout;
                wait (route_config.valid);
                injected_accept_valid = 1'b1;
                injected_accept_end_of_round = 1'b1;
                #1;
                if (!correction_ownership.accept_ready || route_config.ready)
                    $fatal(1, "config grant bypassed an authorized correction acceptance");
                accept_timeout = 0;
                while (!(injected_accept_valid &&
                         correction_ownership.accept_ready) &&
                       accept_timeout < 32) begin
                    @(negedge aclk);
                    #1;
                    if (route_config.valid && route_config.ready)
                        $fatal(1, "configuration handshook before correction acceptance");
                    accept_timeout++;
                end
                if (!(injected_accept_valid &&
                      correction_ownership.accept_ready))
                    $fatal(1, "authorized correction accept handshake timed out");
                @(posedge aclk);
                @(negedge aclk);
                injected_accept_valid = 1'b0;
                injected_accept_end_of_round = 1'b0;
            end
        join

        // The authorized accept must have advanced and closed the queried owner.
        @(negedge aclk);
        injected_query_valid = 1'b1;
        injected_query_capability_id = 32'h100;
        injected_query_round_id = 32'd5;
        while (!correction_ownership.response_valid) @(negedge aclk);
        if (!correction_ownership.route_found ||
            !correction_ownership.owner_found ||
            !correction_ownership.correction_closed ||
            correction_ownership.expected_sequence !=
                queried_expected_sequence + 1'b1)
            $fatal(1, "authorized correction acceptance did not update its owner");
        @(negedge aclk);
        injected_query_valid = 1'b0;

        // READ_BINDING keeps its ingress/partial-record bypass, but its
        // acceptance ready must still be registered away from validator state.
        injected_validator_idle = 1'b0;
        fork
            begin
                clear_config_fields();
                cfg_capability_id = 32'h100;
                transact_config(CFG_READ_BINDING, 16'd0);
            end
            begin
                wait (route_config.valid);
                if (route_config.ready)
                    $fatal(1, "READ_BINDING ready bypassed registered validator state");
                injected_validator_idle = 1'b1;
                do @(negedge aclk);
                while (!(route_config.valid && route_config.ready));
                @(posedge aclk);
            end
        join

        clear_config_fields();
        cfg_capability_id = 32'h100;
        transact_config(CFG_READ, 16'd0);
        if (cfg_read_decoder_endpoint_id != 32'h30 ||
            cfg_read_active_route_version != 32'd8 ||
            cfg_read_expected_round_id != 32'd6 ||
            cfg_read_pending_valid)
            $fatal(1, "pending route did not commit atomically");

        send_single_record(32'h100, 32'h10, 32'h20, 0, 6, 0, 0, 0, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd8;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 2);

        // Malformed continuations are discarded as a unit and recovery starts
        // only after the malformed record's final beat.
        first = make_first_beat(32'h200, 32'h11, 32'h21, 0,
                                32'h7f010001,
                                0, 0, 0, 0, 80);
        send_beat(first, '1, 1'b0);
        send_beat(continuation, 64'hffff_ffff_ffff_fffd, 1'b1);
        expect_error(QSHELL_ERROR_INVALID_KEEP, 32'h200);
        if (m_tvalid)
            $fatal(1, "malformed record reached the decoder");

        send_single_record(32'h200, 32'h11, 32'h21, 0, 0, 0, 0, 0, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd2;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);

        send_single_record(32'h200, 32'h11, 32'h21, 0, 0, 9, 1, 0, first);
        expect_error(QSHELL_ERROR_INGRESS_ROUTE_VERSION_NONZERO, 32'h200);

        // An open round cannot be removed.
        clear_config_fields();
        cfg_capability_id = 32'h200;
        transact_config(CFG_REMOVE, 16'd6);
        send_single_record(32'h200, 32'h11, 32'h21, 0, 0, 0, 1,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd2;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);
        clear_config_fields();
        cfg_capability_id = 32'h200;
        transact_config(CFG_REMOVE, 16'd0);
        scheduler_route_idle[1] = 1'b0;
        transact_config(CFG_FENCE, 16'd6);
        scheduler_route_idle[1] = 1'b1;
        transact_config(CFG_FENCE, 16'd6);
        check_release(32'h11, 1'b0);
        check_release(32'hfeed, 1'b1);
        service_generation = service_generation + 1'b1;
        transact_config(CFG_FENCE, 16'd0);
        service_generation = service_generation - 1'b1;
        if (!correction_ownership.validation_active)
            $fatal(1, "fencing a route reopened legacy pass-through");
        send_single_record(32'h200, 32'h11, 32'h21, 0, 1, 0, 0, 0, first);
        expect_error(QSHELL_ERROR_UNKNOWN_CAPABILITY, 32'h200);

        quiesced = 1'b1;
        send_single_record(32'h100, 32'h10, 32'h20, 0, 6, 0, 1, 0, first);
        expect_error(QSHELL_ERROR_ROUTE_DISABLED, 32'h100);
        quiesced = 1'b0;

        capture_rejection_reasons();
        reason_sum = 0;
        for (int code = 0; code < QSHELL_ERROR_CODE_COUNT; code++)
            reason_sum += ingress_rejection_reasons[code];
        if (reason_sum != ingress_rejected)
            $fatal(1, "ingress reason sum did not match rejected total");
        reason_sum = 0;
        for (int reason = 1;
             reason < QSHELL_ROUTE_CHANGE_REASON_COUNT; reason++)
            reason_sum += route_change_reason_commits[reason];
        if (reason_sum != route_commits)
            $fatal(1, "route-change reason sum did not match commit total");
        if (ingress_rejection_reasons[QSHELL_ERROR_ROUTE_DISABLED] == 0 ||
            ingress_rejection_reasons[
                QSHELL_ERROR_INGRESS_ROUTE_VERSION_NONZERO] == 0)
            $fatal(1, "expected ingress rejection reason was not counted");
        if (telemetry_dispatch_latency_samples[0] +
                telemetry_dispatch_latency_samples[1] +
                telemetry_dispatch_latency_samples[2] +
                telemetry_dispatch_latency_samples[3] != ingress_accepted)
            $fatal(1, "dispatch latency sample count mismatch");
        for (int route = 0; route < 4; route++) begin
            if (telemetry_dispatch_latency_samples[route] != 0 &&
                (telemetry_dispatch_latency_minimum[route] == 0 ||
                 telemetry_dispatch_latency_minimum[route] >
                    telemetry_dispatch_latency_maximum[route] ||
                 telemetry_dispatch_latency_total[route] <
                    telemetry_dispatch_latency_maximum[route]))
                $fatal(1, "dispatch latency summary mismatch for route %0d", route);
        end

        clear_config_fields();
        transact_reset_bounded(32);
        clear_config_fields();
        cfg_capability_id = 32'h100;
        transact_config(CFG_READ, 16'd5);

        capture_rejection_reasons();
        if (ingress_accepted != 64'd0 || ingress_rejected != 64'd0 ||
            route_commits != 64'd0 || route_installs != 64'd0 ||
            route_removals != 64'd0 || threshold_crossings != 64'd0 ||
            route_change_reason_commits != '0 ||
            ingress_rejection_reasons != '0 ||
            telemetry_route_overflow_attempts != '0 ||
            telemetry_dispatch_latency_samples != '0 ||
            telemetry_dispatch_latency_minimum != '0 ||
            telemetry_dispatch_latency_maximum != '0 ||
            telemetry_dispatch_latency_total != '0)
            $fatal(1, "epoch reset counter mismatch: accepted=%0d rejected=%0d commits=%0d",
                   ingress_accepted, ingress_rejected, route_commits);

        // Explicit exclusive policy admits exactly one route.
        service_scheduler_shared = 1'b0;
        service_scheduler_max_streams = 32'd1;
        install_route(32'h400, 32'h14, 32'h24, 32'h30, 32'd0, 32'd1);
        clear_config_fields();
        cfg_capability_id = 32'h500;
        cfg_context_id = 32'h15;
        cfg_source_endpoint_id = 32'h25;
        cfg_decoder_endpoint_id = 32'h30;
        cfg_correction_endpoint_id = 32'h50;
        cfg_syndrome_schema_id = 32'h7f010001;
        cfg_correction_schema_id = 32'h7f010002;
        cfg_initial_route_version = 1;
        cfg_queue_limit_records = 8;
        transact_config(CFG_INSTALL, 16'd6);

        // A preinstalled route threshold latches only the first over-limit
        // completion from the active route owner.
        clear_config_fields();
        cfg_capability_id = 32'h400;
        cfg_threshold_enabled = 1'b1;
        cfg_maximum_round_trip_cycles = 64'd10;
        transact_config(CFG_CONFIGURE_THRESHOLD, 16'd0);
        clear_config_fields();
        cfg_capability_id = 32'h400;
        transact_config(CFG_READ_THRESHOLD, 16'd0);
        if (!cfg_read_threshold_enabled ||
            cfg_read_maximum_round_trip_cycles != 64'd10)
            $fatal(1, "route threshold readback mismatch");

        send_round_trip_event(0, 1, 1, 10);
        send_round_trip_event(0, 2, 1, 11);
        send_round_trip_event(0, 1, 2, 11);
        if (route_health_event_valid[0])
            $fatal(1, "equal or stale-owner latency triggered health event");
        send_round_trip_event(0, 1, 1, 11);
        if (!route_health_event_valid[0] ||
            route_health_event_route_version[0] != 1 ||
            route_health_event_service_generation[0] != 1 ||
            route_health_event_observed_cycles[0] != 11 ||
            route_health_event_threshold_cycles[0] != 10 ||
            route_health_event_cycle[0] == 0)
            $fatal(1, "active-owner threshold crossing was not attributed");
        clear_config_fields();
        cfg_capability_id = 32'h400;
        cfg_threshold_enabled = 1'b1;
        cfg_maximum_round_trip_cycles = 64'd10;
        transact_config(CFG_CONFIGURE_THRESHOLD, 16'd0);
        if (!route_health_event_valid[0])
            $fatal(1, "idempotent threshold update cleared sticky event");
        send_round_trip_event(0, 1, 1, 99);
        if (route_health_event_observed_cycles[0] != 11)
            $fatal(1, "sticky health event provenance was overwritten");

        clear_config_fields();
        cfg_capability_id = 32'h400;
        transact_config(CFG_CLEAR_HEALTH_EVENT, 16'd0);
        if (route_health_event_valid[0] ||
            route_health_event_observed_cycles[0] != 0)
            $fatal(1, "health event clear failed");

        send_single_record(32'h400, 32'h14, 32'h24, 0, 0, 0, 0, 0, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);
        clear_config_fields();
        cfg_capability_id = 32'h400;
        cfg_threshold_enabled = 1'b1;
        cfg_maximum_round_trip_cycles = 64'd12;
        transact_config(CFG_CONFIGURE_THRESHOLD, 16'd6);
        send_single_record(32'h400, 32'h14, 32'h24, 0, 0, 0, 1,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);
        clear_config_fields();
        cfg_capability_id = 32'h400;
        cfg_threshold_enabled = 1'b1;
        cfg_maximum_round_trip_cycles = 64'd12;
        transact_config(CFG_CONFIGURE_THRESHOLD, 16'd6);
        if (route_installs != 1 || route_commits != 0 || route_removals != 0 ||
            threshold_crossings != 2)
            $fatal(1, "route/control event counter mismatch");

        // The resident service drains rejection diagnostics internally. Both
        // rejected ingress forms must leave the following valid record usable.
        error_ready = 1'b1;
        $display("repro: nonzero route-version rejection, then valid round 1");
        send_single_record(32'h400, 32'h14, 32'h24, 0, 1, 9, 0, 0, first);
        expect_error_pulse(QSHELL_ERROR_INGRESS_ROUTE_VERSION_NONZERO,
                           32'h400);
        send_single_record(32'h400, 32'h14, 32'h24, 0, 1, 0, 0,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);

        // The declared 80-byte payload consumes the next packed record as its
        // continuation, yielding INVALID_LENGTH; it must not poison round 2.
        $display("repro: packed-record INVALID_LENGTH rejection, then valid round 2");
        first = make_first_beat(32'h400, 32'h14, 32'h24, 0,
                                32'h7f010001, 2, 0, 0, 0, 80);
        send_beat(first, '1, 1'b0);
        continuation = make_first_beat(32'h400, 32'h14, 32'h24, 0,
                                       32'h7f010001, 2, 0, 0,
                                       QSHELL_FLAG_END_OF_ROUND, 4);
        continuation[48 * 8 +: 32] = 32'h4433_2211;
        send_beat(continuation, keep_for_bytes(52), 1'b1);
        expect_error_pulse(QSHELL_ERROR_INVALID_LENGTH, 32'h400);
        send_single_record(32'h400, 32'h14, 32'h24, 0, 2, 0, 0,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);

        // An invalid non-final continuation leaves the packet parser in DISCARD.
        // Epoch reset must preempt that partial receive; its eventual tail is
        // discarded, not reinterpreted as a new record.
        first = make_first_beat(32'h400, 32'h14, 32'h24, 0,
                                32'h7f010001, 3, 0, 0, 0, 80);
        send_beat(first, '1, 1'b0);
        send_beat(continuation, 64'hffff_ffff_ffff_fffd, 1'b0);
        expect_error_pulse(QSHELL_ERROR_INVALID_KEEP, 32'h400);
        transact_reset_bounded(32);
        send_beat(continuation, '1, 1'b1);
        if (m_tvalid)
            $fatal(1, "reset discard tail escaped to the decoder");

        // A genuine dispatcher output stalled by its downstream ready must be
        // cancellable by epoch reset, independently of downstream readiness.
        install_route(32'h400, 32'h14, 32'h24, 32'h30, 0, 1);
        send_single_record(32'h400, 32'h14, 32'h24, 0, 0, 0, 0,
                           QSHELL_FLAG_END_OF_ROUND, first);
        begin
            int timeout;
            timeout = 0;
            while (!m_tvalid && timeout < 128) begin
                @(negedge aclk);
                timeout++;
            end
            if (!m_tvalid)
                $fatal(1, "accepted record never reached stalled output");
        end
        repeat (3) begin
            @(posedge aclk);
            if (!m_tvalid || m_tready)
                $fatal(1, "stalled output did not retain its real beat");
        end
        transact_reset_bounded(32);
        if (m_tvalid)
            $fatal(1, "epoch reset did not cancel stalled output");
        install_route(32'h400, 32'h14, 32'h24, 32'h30, 0, 1);
        send_single_record(32'h400, 32'h14, 32'h24, 0, 0, 0, 0,
                           QSHELL_FLAG_END_OF_ROUND, first);
        expected_first = first;
        expected_first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
        expected_first[QSHELL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        receive_beat(expected_first, keep_for_bytes(52), 1'b1, 0);

        $display("qshell_route_dispatcher_tb: PASS");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "qshell_route_dispatcher_tb timeout");
    end
endmodule
