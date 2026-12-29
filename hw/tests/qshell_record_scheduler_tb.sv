`timescale 1ns / 1ps

module tb;
    localparam int ROUTE_SLOTS = 2;
    localparam int SERVICE_SLOTS = 2;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    logic [ROUTE_SLOTS-1:0] route_enabled;
    logic [ROUTE_SLOTS-1:0][31:0] route_queue_limit;
    logic [SERVICE_SLOTS-1:0] service_shared;
    logic [SERVICE_SLOTS-1:0] service_available;
    logic [SERVICE_SLOTS-1:0][31:0] service_generation;
    logic [ROUTE_SLOTS-1:0][31:0] route_occupancy;
    logic [ROUTE_SLOTS-1:0][31:0] route_high_water_occupancy;
    logic [ROUTE_SLOTS-1:0][63:0] route_enqueued_records;
    logic [ROUTE_SLOTS-1:0][63:0] route_dequeued_records;
    logic [ROUTE_SLOTS-1:0][63:0] route_backpressure_cycles;
    logic [SERVICE_SLOTS-1:0][63:0] service_request_records;
    logic [SERVICE_SLOTS-1:0][63:0] service_output_beats;
    logic [SERVICE_SLOTS-1:0][63:0] service_backpressure_cycles;
    logic [SERVICE_SLOTS-1:0][63:0] service_invalidated_records;
    logic [63:0] telemetry_cycle;
    logic [ROUTE_SLOTS-1:0][63:0] route_queue_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] route_queue_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] route_queue_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] route_queue_latency_total;
    logic [31:0] s_route_slot;
    logic [31:0] s_service_slot;
    logic [31:0] s_service_generation;
    logic [511:0] s_tdata;
    logic [63:0] s_tkeep;
    logic s_tlast;
    logic s_tvalid;
    logic s_tready;
    logic [SERVICE_SLOTS-1:0][511:0] m_tdata;
    logic [SERVICE_SLOTS-1:0][63:0] m_tkeep;
    logic [SERVICE_SLOTS-1:0] m_tlast;
    logic [SERVICE_SLOTS-1:0] m_tvalid;
    logic [SERVICE_SLOTS-1:0] m_tready;
    logic calibrating = 0;
    logic [1:0] calibration_seen = 0;
    logic [63:0] calibration_input[2], calibration_output[2];
    always @(posedge aclk) begin
        if (calibrating) begin
            if (s_tvalid && s_tready && s_tlast)
                calibration_input[s_tdata[0]] = telemetry_cycle;
            if (m_tvalid[0] && m_tready[0] && m_tlast[0]) begin
                if (calibration_seen[m_tdata[0][0]])
                    $fatal(1, "duplicate calibrated scheduler record");
                calibration_output[m_tdata[0][0]] = telemetry_cycle;
                calibration_seen[m_tdata[0][0]] = 1;
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
    end

    qshell_record_scheduler #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .QUEUE_DEPTH(2),
        .MAX_RECORD_BEATS(3)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(1'b0),
        .route_enabled(route_enabled),
        .route_queue_limit(route_queue_limit),
        .service_shared(service_shared),
        .service_available(service_available),
        .service_generation(service_generation),
        .route_occupancy(route_occupancy),
        .route_high_water_occupancy(route_high_water_occupancy),
        .route_enqueued_records(route_enqueued_records),
        .route_dequeued_records(route_dequeued_records),
        .route_backpressure_cycles(route_backpressure_cycles),
        .service_request_records(service_request_records),
        .service_output_beats(service_output_beats),
        .service_backpressure_cycles(service_backpressure_cycles),
        .service_invalidated_records(service_invalidated_records),
        .telemetry_cycle(telemetry_cycle),
        .route_queue_latency_samples(route_queue_latency_samples),
        .route_queue_latency_minimum(route_queue_latency_minimum),
        .route_queue_latency_maximum(route_queue_latency_maximum),
        .route_queue_latency_total(route_queue_latency_total),
        .s_route_slot(s_route_slot),
        .s_service_slot(s_service_slot),
        .s_service_generation(s_service_generation),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tlast(s_tlast),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready)
    );

    function automatic logic [511:0] beat_data(input logic [31:0] tag,
                                                input int beat);
        logic [511:0] value;
        begin
            value = '0;
            value[31:0] = tag;
            value[63:32] = beat;
            value[127:64] = {tag, tag};
            value[383:256] = {4{32'(beat)}};
            value[511:384] = {4{tag}};
            beat_data = value;
        end
    endfunction

    task automatic send_record(input int route,
                               input int service,
                               input logic [31:0] tag,
                               input int beats);
        for (int beat = 0; beat < beats; beat++) begin
            @(negedge aclk);
            s_route_slot = route;
            s_service_slot = service;
            s_tdata = beat_data(tag, beat);
            s_tkeep = beat + 1 == beats ? 64'h0000_0000_0000_ffff : '1;
            s_tlast = beat + 1 == beats;
            s_tvalid = 1'b1;
            #1;
            for (int wait_cycles = 0; !s_tready; wait_cycles++) begin
                if (wait_cycles == 20)
                    $fatal(1, "input stalled route=%0d service=%0d tag=%h beat=%0d occupancy=%0d",
                           route, service, tag, beat, route_occupancy[route]);
                @(negedge aclk);
                #1;
            end
            @(posedge aclk);
        end
        @(negedge aclk);
        s_tvalid = 1'b0;
        s_tlast = 1'b0;
    endtask

    task automatic receive_record(input int service,
                                  input logic [31:0] tag,
                                  input int beats,
                                  input int stall_cycles);
        logic [511:0] held_data;
        logic [63:0] held_keep;
        logic held_last;
        for (int beat = 0; beat < beats; beat++) begin
            while (!m_tvalid[service]) @(negedge aclk);
            if (m_tdata[service] !== beat_data(tag, beat))
                $fatal(1, "service %0d record %h beat %0d mismatch: got %h",
                       service, tag, beat, m_tdata[service][31:0]);
            if (m_tlast[service] != (beat + 1 == beats))
                $fatal(1, "service %0d last mismatch", service);
            if (beat == 0 && stall_cycles != 0) begin
                held_data = m_tdata[service];
                held_keep = m_tkeep[service];
                held_last = m_tlast[service];
                repeat (stall_cycles) begin
                    @(posedge aclk);
                    #1;
                    if (!m_tvalid[service] || m_tdata[service] !== held_data ||
                        m_tkeep[service] !== held_keep ||
                        m_tlast[service] !== held_last)
                        $fatal(1, "service %0d output changed under backpressure",
                               service);
                end
            end
            @(negedge aclk);
            m_tready[service] = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            m_tready[service] = 1'b0;
            #1;
        end
    endtask

    initial begin
        route_enabled = '1;
        route_queue_limit[0] = 2;
        route_queue_limit[1] = 2;
        service_shared = '1;
        service_available = '1;
        service_generation = {SERVICE_SLOTS{32'd1}};
        s_route_slot = '0;
        s_service_generation = 32'd1;
        s_service_slot = '0;
        s_tdata = '0;
        s_tkeep = '0;
        s_tlast = 1'b0;
        s_tvalid = 1'b0;
        m_tready = '0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        // Fill two route-local queues while the shared service is stalled.
        send_record(0, 0, 32'ha0, 1);
        send_record(0, 0, 32'ha1, 2);
        send_record(1, 0, 32'hb0, 1);
        send_record(1, 0, 32'hb1, 3);
        for (int timeout = 0;
             route_occupancy[0] != 2 || route_occupancy[1] != 2 ||
             route_high_water_occupancy[0] != 2 ||
             route_high_water_occupancy[1] != 2 ||
             route_enqueued_records[0] != 2 ||
             route_enqueued_records[1] != 2; timeout++) begin
            if (timeout > 12)
                $fatal(1, "queue telemetry did not reach installed limits");
            @(posedge aclk);
            #1;
        end

        // A third route-0 record is backpressured before its first beat.
        @(negedge aclk);
        s_route_slot = 0;
        s_service_slot = 0;
        s_tdata = beat_data(32'ha2, 0);
        s_tkeep = 64'hffff;
        s_tlast = 1'b1;
        s_tvalid = 1'b1;
        repeat (3) begin
            @(posedge aclk);
            #1;
            if (s_tready)
                $fatal(1, "full route queue accepted another record");
        end
        @(negedge aclk);
        s_tvalid = 1'b0;
        @(posedge aclk);
        #1;
        if (route_backpressure_cycles[0] != 3)
            $fatal(1, "route backpressure telemetry mismatch");

        // Record round robin preserves order within each route.
        receive_record(0, 32'ha0, 1, 2);
        receive_record(0, 32'hb0, 1, 0);
        receive_record(0, 32'ha1, 2, 0);
        receive_record(0, 32'hb1, 3, 0);
        @(posedge aclk);
        #1;
        if (route_occupancy != '0 || route_dequeued_records[0] != 2 ||
            route_dequeued_records[1] != 2)
            $fatal(1, "shared queue dequeue telemetry mismatch");

        // Independent service arbiters may make progress concurrently.
        send_record(0, 0, 32'hc0, 1);
        send_record(1, 1, 32'hd0, 1);
        fork
            receive_record(0, 32'hc0, 1, 1);
            receive_record(1, 32'hd0, 1, 1);
        join

        // Every stale route head is attributed when one service generation
        // invalidates multiple queued records on the same shell edge.
        send_record(0, 0, 32'hc1, 1);
        send_record(1, 0, 32'hc2, 1);
        service_generation[0] = 32'd2;
        for (int timeout = 0;
             route_occupancy != '0 ||
             service_invalidated_records[0] != 2; timeout++) begin
            if (timeout > 12)
                $fatal(1, "multi-route service invalidation telemetry mismatch");
            @(posedge aclk);
        end

        // Exclusive service traffic passes straight to the registered output
        // queue and releases its capacity once delivered.
        service_shared[1] = 1'b0;
        fork
            send_record(1, 1, 32'he0, 2);
            receive_record(1, 32'he0, 2, 2);
        join
        if (route_occupancy[1] != 0)
            $fatal(1, "exclusive bypass consumed queue capacity");

        // A service-generation change discards queued work instead of
        // releasing it to the replacement service.
        service_shared[1] = 1'b1;
        send_record(1, 1, 32'hf0, 2);
        service_generation[1] = 32'd2;
        for (int timeout = 0;
             route_occupancy[1] != 0 ||
             service_invalidated_records[1] != 1; timeout++) begin
            if (timeout > 12)
                $fatal(1, "service invalidation did not retire");
            @(posedge aclk);
        end
        if (m_tvalid[1] ||
            service_request_records[0] != 7 ||
            service_request_records[1] != 3 ||
            service_output_beats[0] != 8 || service_output_beats[1] != 3 ||
            service_backpressure_cycles[0] == 0 ||
            service_backpressure_cycles[1] == 0 ||
            service_invalidated_records[0] != 2 ||
            service_invalidated_records[1] != 1)
            $fatal(1, "service traffic telemetry mismatch");
        force dut.service_invalidated_records[1] = 64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.service_invalidated_records[1];
        s_service_generation = 32'd2;
        send_record(1, 1, 32'hf1, 1);
        service_generation[1] = 32'd3;
        repeat (3) @(posedge aclk);
        if (service_invalidated_records[1] != 64'hffff_ffff_ffff_ffff)
            $fatal(1, "service invalidation telemetry did not saturate");
        s_service_generation = 32'd1;

        // Two services may hold completed records from the same route. If
        // both external consumers retire them on one edge, route occupancy
        // must decrement by two rather than collapsing the events to one bit.
        service_generation[0] = 32'd4;
        service_generation[1] = 32'd4;
        s_service_generation = 32'd4;
        route_queue_limit[0] = 2;
        send_record(0, 0, 32'hfa, 1);
        send_record(0, 1, 32'hfb, 1);
        for (int timeout = 0;
             !m_tvalid[0] || !m_tvalid[1] ||
             dut.buffered_occupancy[0] != 2; timeout++) begin
            if (timeout > 20)
                $fatal(1, "same-route records did not reach both output queues");
            @(posedge aclk);
            #1;
        end
        if (m_tdata[0] !== beat_data(32'hfa, 0) ||
            m_tdata[1] !== beat_data(32'hfb, 0))
            $fatal(1, "same-route buffered records changed ordering");
        @(negedge aclk);
        m_tready = '1;
        @(posedge aclk);
        @(negedge aclk);
        m_tready = '0;
        for (int timeout = 0; route_occupancy[0] != 0; timeout++) begin
            if (timeout > 8)
                $fatal(1, "simultaneous buffered completions leaked occupancy");
            @(posedge aclk);
            #1;
        end

        // A wide installed limit must clamp, not truncate to the local
        // count width. Physical capacity still includes stalled output records.
        @(negedge aclk);
        route_queue_limit[0] = 32'h8000_0000;
        send_record(0, 0, 32'hfc, 1);
        send_record(0, 0, 32'hfd, 1);
        repeat (12) @(posedge aclk);
        @(negedge aclk);
        s_route_slot = 0;
        s_service_slot = 0;
        s_tvalid = 1'b1;
        s_tlast = 1'b1;
        #1;
        if (s_tready || route_occupancy[0] != 2)
            $fatal(1, "wide installed limit bypassed physical capacity");
        s_tvalid = 1'b0;
        receive_record(0, 32'hfc, 1, 0);
        receive_record(0, 32'hfd, 1, 0);

        // Disabled routes and zero installed limits fail closed.
        service_generation[0] = 32'd2;
        route_enabled[0] = 1'b0;
        @(negedge aclk);
        s_route_slot = 0;
        s_service_slot = 0;
        s_tvalid = 1'b1;
        s_tlast = 1'b1;
        #1;
        if (s_tready)
            $fatal(1, "disabled route became ready");
        s_tvalid = 1'b0;
        route_enabled[0] = 1'b1;
        route_queue_limit[0] = 0;
        s_service_generation = 32'd2;
        // Admission limits are registered in the scheduler.
        @(posedge aclk);
        #1;
        s_tvalid = 1'b1;
        if (s_tready)
            $fatal(1, "zero route limit became ready");
        force dut.route_backpressure_cycles[0] = 64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.route_backpressure_cycles[0];
        @(posedge aclk);
        if (route_backpressure_cycles[0] != 64'hffff_ffff_ffff_ffff)
            $fatal(1, "route backpressure telemetry did not saturate");
        s_tvalid = 1'b0;

        if (route_queue_latency_samples[0] == 0 ||
            route_queue_latency_samples[1] == 0 ||
            route_queue_latency_minimum[0] > route_queue_latency_maximum[0] ||
            route_queue_latency_minimum[1] > route_queue_latency_maximum[1])
            $fatal(1, "queue latency summaries are inconsistent");
        if (route_queue_latency_samples[1] == 0)
            $fatal(1, "exclusive traffic did not contribute queue latency");
        @(negedge aclk);
        aresetn = 1'b0;
        // Latency statistics register reset/clear once (one more cycle).
        repeat (3) @(posedge aclk);
        if (route_occupancy != '0 || route_high_water_occupancy != '0 ||
            route_enqueued_records != '0 || route_dequeued_records != '0 ||
            route_backpressure_cycles != '0 ||
            service_request_records != '0 || service_output_beats != '0 ||
            service_backpressure_cycles != '0 ||
            service_invalidated_records != '0 ||
            route_queue_latency_samples != '0 ||
            route_queue_latency_minimum != '0 ||
            route_queue_latency_maximum != '0 ||
            route_queue_latency_total != '0 || m_tvalid != '0)
            $fatal(1, "reset did not clear scheduler state or telemetry");

        for (int shared = 0; shared < 2; shared++) begin
            @(negedge aclk);
            aresetn = 0; calibrating = 0; calibration_seen = 0;
            s_tvalid = 0; m_tready = 0;
            repeat (2) @(negedge aclk);
            route_enabled = '1; route_queue_limit = {32'd2, 32'd2};
            service_available = '1; service_generation = {32'd1, 32'd1};
            s_service_generation = 1;
            service_shared = shared ? '1 : '0;
            aresetn = 1; calibrating = 1; m_tready = '1;
            send_record(0, 0, 32'h900, 1);
            send_record(0, 0, 32'h901, 1);
            while (calibration_seen != 2'b11) @(negedge aclk);
            $display("SCHEDULER_LATENCY shared=%0d startup=%0d single_record_interval=%0d",
                shared, calibration_output[0] - calibration_input[0],
                calibration_output[1] - calibration_output[0]);
            // The output queue's input stage adds one cycle to startup and,
            // through the one-completed-record rule, to the single-beat
            // record interval.
            if (calibration_output[0] - calibration_input[0] > (shared ? 7 : 2) ||
                calibration_output[1] - calibration_output[0] > (shared ? 5 : 3))
                $fatal(1, "scheduler exceeded measured admission startup/gap bound");
            calibrating = 0;
        end
        $display("qshell_record_scheduler_tb: PASS");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "qshell_record_scheduler_tb timeout");
    end
endmodule
