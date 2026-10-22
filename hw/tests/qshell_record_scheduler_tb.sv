`timescale 1ns / 1ps

module tb #(parameter int TEST_QUEUE_DEPTH = 2);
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
    logic [SERVICE_SLOTS-1:0][31:0] previous_service_generation;
    logic [SERVICE_SLOTS-1:0] service_generation_changed;
    always_ff @(posedge aclk) previous_service_generation <= service_generation;
    for (genvar service = 0; service < SERVICE_SLOTS; service++) begin
        assign service_generation_changed[service] =
            service_generation[service] != previous_service_generation[service];
    end
    logic [ROUTE_SLOTS-1:0][31:0] route_occupancy;
    logic [ROUTE_SLOTS-1:0] route_idle;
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
    logic passthrough_enable;
    logic passthrough_flush;
    logic [511:0] passthrough_tdata;
    logic [63:0] passthrough_tkeep;
    logic passthrough_tlast;
    logic passthrough_tvalid;
    logic passthrough_tready;
    logic [SERVICE_SLOTS-1:0] output_queue_idle;
    integer passthrough_accepted;
    integer passthrough_delivered;
    integer passthrough_cycles;
    logic passthrough_did_push;
    logic passthrough_did_pop;

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
    end

    qshell_record_scheduler #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .QUEUE_DEPTH(TEST_QUEUE_DEPTH),
        .MAX_RECORD_BEATS(3)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(1'b0),
        .route_enabled(route_enabled),
        .route_queue_limit(route_queue_limit),
        .service_shared(service_shared),
        .service_available(service_available),
        .delivery_available(service_available),
        .service_generation(service_generation),
        .service_generation_changed(service_generation_changed),
        .route_occupancy(route_occupancy),
        .route_idle(route_idle),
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
        .continuation_ready(),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .passthrough_enable(passthrough_enable),
        .passthrough_flush(passthrough_flush),
        .passthrough_generation(service_generation[0]),
        .passthrough_tdata(passthrough_tdata),
        .passthrough_tkeep(passthrough_tkeep),
        .passthrough_tlast(passthrough_tlast),
        .passthrough_tvalid(passthrough_tvalid),
        .passthrough_tready(passthrough_tready),
        .output_queue_idle(output_queue_idle)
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
        passthrough_enable = 1'b0;
        passthrough_flush = 1'b0;
        passthrough_tdata = '0;
        passthrough_tkeep = '0;
        passthrough_tlast = 1'b0;
        passthrough_tvalid = 1'b0;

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

        // Exclusive service traffic also crosses complete-record storage so
        // no combinational payload path reaches the application boundary.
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
        for (int record = 0; record < TEST_QUEUE_DEPTH; record++)
            send_record(0, 0, 32'hfc + 32'(record), 1);
        repeat (12) @(posedge aclk);
        @(negedge aclk);
        s_route_slot = 0;
        s_service_slot = 0;
        s_tvalid = 1'b1;
        s_tlast = 1'b1;
        #1;
        if (s_tready || route_occupancy[0] != 32'(TEST_QUEUE_DEPTH))
            $fatal(1, "wide installed limit bypassed physical capacity");
        s_tvalid = 1'b0;
        for (int record = 0; record < TEST_QUEUE_DEPTH; record++)
            receive_record(0, 32'hfc + 32'(record), 1, 0);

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
        repeat (2) @(posedge aclk);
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

        // Passthrough uses the same per-service registered output frontier,
        // but must not alter scheduler route/service accounting. Exercise
        // multi-beat records, record boundaries, and one-beat/cycle throughput.
        @(negedge aclk);
        aresetn = 1'b1;
        passthrough_enable = 1'b1;
        passthrough_flush = 1'b0;
        passthrough_tvalid = 1'b0;
        passthrough_tdata = '0;
        passthrough_tkeep = '0;
        passthrough_tlast = 1'b0;
        m_tready = '0;
        m_tready[0] = 1'b1;
        passthrough_accepted = 0;
        passthrough_delivered = 0;
        passthrough_cycles = 0;
        while (passthrough_delivered < 32 && passthrough_cycles < 48) begin
            passthrough_tvalid = passthrough_accepted < 32;
            passthrough_tdata = 512'(64'hd00d_0000 + passthrough_accepted);
            passthrough_tkeep =
                64'hffff_ffff_ffff_fffe ^ 64'(passthrough_accepted);
            passthrough_tlast = (passthrough_accepted % 4) == 3;
            #1;
            passthrough_did_push = passthrough_tvalid && passthrough_tready;
            passthrough_did_pop = m_tvalid[0] && m_tready[0];
            if (passthrough_did_pop &&
                (m_tdata[0] !== 512'(64'hd00d_0000 + passthrough_delivered) ||
                 m_tkeep[0] !==
                    (64'hffff_ffff_ffff_fffe ^ 64'(passthrough_delivered)) ||
                 m_tlast[0] !== ((passthrough_delivered % 4) == 3)))
                $fatal(1, "passthrough output queue reordered or corrupted a beat");
            @(posedge aclk);
            if (passthrough_did_push) passthrough_accepted++;
            if (passthrough_did_pop) passthrough_delivered++;
            passthrough_cycles++;
            @(negedge aclk);
            if (passthrough_delivered > 1 && passthrough_delivered < 32 &&
                !m_tvalid[0])
                $fatal(1, "passthrough output queue inserted a steady-state bubble");
        end
        passthrough_tvalid = 1'b0;
        passthrough_enable = 1'b0;
        m_tready = '0;
        if (passthrough_accepted != 32 || passthrough_delivered != 32 ||
            passthrough_cycles >= 48 || output_queue_idle != '1)
            $fatal(1, "passthrough output queue failed capacity/throughput/drain");
        if (route_occupancy != '0 || route_enqueued_records != '0 ||
            route_dequeued_records != '0 || service_request_records != '0 ||
            service_output_beats != '0 || route_queue_latency_samples != '0)
            $fatal(1, "passthrough traffic polluted scheduler accounting");

        // Resident passthrough entries are invalidated by a service-generation
        // transition, and a reset while occupied cannot leak them after restart.
        @(negedge aclk);
        passthrough_enable = 1'b1;
        passthrough_tvalid = 1'b0;
        m_tready = '0;
        for (int beat = 0; beat < 2; beat++) begin
            passthrough_tdata = 512'(64'hca11_0000 + beat);
            passthrough_tkeep = 64'hffff;
            passthrough_tlast = (beat == 1);
            passthrough_tvalid = 1'b1;
            do @(posedge aclk); while (!passthrough_tready);
            @(negedge aclk);
        end
        passthrough_tvalid = 1'b0;
        if (output_queue_idle[0])
            $fatal(1, "passthrough invalidation fixture did not occupy output queue");
        service_generation[0] = 32'd3;
        repeat (3) @(posedge aclk);
        #1;
        if (!output_queue_idle[0] || m_tvalid[0])
            $fatal(1, "service-generation change leaked resident passthrough data gen=%h idle=%b valid=%b",
                   service_generation[0], output_queue_idle, m_tvalid);

        @(negedge aclk);
        passthrough_tdata = 512'hbead;
        passthrough_tkeep = 64'hf0;
        passthrough_tlast = 1'b1;
        passthrough_tvalid = 1'b1;
        do @(posedge aclk); while (!passthrough_tready);
        @(negedge aclk);
        passthrough_tvalid = 1'b0;
        if (output_queue_idle[0])
            $fatal(1, "reset invalidation fixture did not occupy output queue");
        passthrough_enable = 1'b0;
        aresetn = 1'b0;
        repeat (2) @(posedge aclk);
        #1;
        if (!output_queue_idle[0] || m_tvalid[0])
            $fatal(1, "reset did not clear a resident passthrough entry");
        @(negedge aclk);
        aresetn = 1'b1;
        repeat (2) @(posedge aclk);
        #1;
        if (m_tvalid[0])
            $fatal(1, "passthrough entry survived reset release");

        // Keep a scheduled multi-beat record active while the bypass source is
        // valid. A temporary service pause creates an internal scheduler-valid
        // bubble while its output queue has room; the scheduler source must
        // retain record ownership until TLAST, then bypass may follow in order.
        begin : serialize_overlapping_sources
            integer delivered;
            integer accepted_bypass;
            integer cycles;
            logic did_push;
            logic did_pop;
            route_enabled = '1;
            route_queue_limit[0] = 2;
            route_queue_limit[1] = 2;
            service_shared = '1;
            service_available = '1;
            service_generation = {SERVICE_SLOTS{32'd1}};
            s_service_generation = 32'd1;
            passthrough_enable = 1'b0;
            passthrough_tvalid = 1'b0;
            m_tready = '0;
            send_record(0, 0, 32'hf200, 3);
            while (!m_tvalid[0]) @(negedge aclk);
            if (output_queue_idle[0])
                $fatal(1, "scheduled output queue should be occupied before pause");
            passthrough_enable = 1'b1;
            passthrough_tdata = 512'hbadd;
            passthrough_tkeep = 64'h55aa;
            passthrough_tlast = 1'b1;
            passthrough_tvalid = 1'b1;
            service_available[0] = 1'b0;
            m_tready[0] = 1'b1;
            #1;
            if (m_tvalid[0] || output_queue_idle[0] ||
                (m_tvalid[0] && m_tready[0]))
                $fatal(1, "same-cycle pause transferred or discarded the occupied output record");
            if (passthrough_tready)
                $fatal(1, "bypass source preempted an active scheduler record");
            repeat (2) begin
                @(posedge aclk);
                #1;
                if (passthrough_tready)
                    $fatal(1, "bypass source entered during scheduler-valid bubble");
            end
            @(negedge aclk);
            service_available[0] = 1'b1;
            m_tready[0] = 1'b1;
            delivered = 0;
            accepted_bypass = 0;
            cycles = 0;
            while (delivered < 4 && cycles < 24) begin
                #1;
                did_push = passthrough_tvalid && passthrough_tready;
                did_pop = m_tvalid[0] && m_tready[0];
                if (did_pop && delivered < 3 &&
                    (m_tdata[0] !== beat_data(32'hf200, delivered) ||
                     m_tkeep[0] !== (delivered == 2 ? 64'hffff : 64'hffff_ffff_ffff_ffff) ||
                     m_tlast[0] !== (delivered == 2)))
                    $fatal(1, "scheduler record/bypass order mismatch beat=%0d data=%h expected=%h keep=%h last=%0b",
                           delivered, m_tdata[0][31:0],
                           32'(32'hf200 + delivered),
                           m_tkeep[0], m_tlast[0]);
                if (did_pop && delivered == 3 &&
                    (m_tdata[0] !== 512'hbadd || m_tkeep[0] !== 64'h55aa ||
                     !m_tlast[0]))
                    $fatal(1, "bypass did not follow the complete scheduler record data=%h keep=%h last=%0b",
                           m_tdata[0][31:0], m_tkeep[0], m_tlast[0]);
                @(posedge aclk);
                if (did_push) accepted_bypass++;
                if (did_pop) delivered++;
                cycles++;
                @(negedge aclk);
                if (did_push) passthrough_tvalid = 1'b0;
            end
            repeat (3) @(posedge aclk);
            if (delivered != 4 || accepted_bypass != 1 ||
                route_occupancy != '0 || route_enqueued_records[0] != 1 ||
                route_dequeued_records[0] != 1 ||
                service_request_records[0] != 1 ||
                service_output_beats[0] != 3 || output_queue_idle != '1)
                $fatal(1, "mixed-source accounting mismatch delivered=%0d bypass=%0d cycles=%0d occupancy=%p enq=%p deq=%p requests=%p beats=%p idle=%b",
                       delivered, accepted_bypass, cycles, route_occupancy,
                       route_enqueued_records, route_dequeued_records,
                       service_request_records, service_output_beats,
                       output_queue_idle);
            passthrough_enable = 1'b0;
            m_tready = '0;
        end

        // Sweep reconfiguration across scheduling boundaries. A paused old
        // service must not retain a claim on a route whose stale head retires
        // and is replaced by a record belonging to another service.
        for (int pause_delay = 0; pause_delay < 8; pause_delay++) begin
            @(negedge aclk);
            aresetn = 1'b0;
            m_tready = '0;
            s_tvalid = 1'b0;
            passthrough_enable = 1'b0;
            service_available = '1;
            service_shared = '1;
            service_generation[0] = 32'd1;
            service_generation[1] = 32'd2;
            route_queue_limit = '{default:32'd2};
            @(negedge aclk);
            aresetn = 1'b1;
            s_service_generation = 32'd1;
            send_record(0, 0, 32'hf300 + 32'(pause_delay * 16), 3);
            repeat (pause_delay) @(negedge aclk);
            service_available[0] = 1'b0;
            service_generation[0] = 32'd2;
            repeat (6) @(negedge aclk);
            s_service_generation = 32'd2;
            send_record(0, 1, 32'hf400 + 32'(pause_delay * 16), 3);
            // Fill the new service's output boundary while its record remains
            // stalled, then restore the replaced service with the same epoch
            // number. Epoch equality must not grant ownership of another slot.
            repeat (6) @(negedge aclk);
            service_available[0] = 1'b1;
            m_tready[0] = 1'b1;
            fork
                receive_record(1, 32'hf400 + 32'(pause_delay * 16), 3, 2);
                begin
                    repeat (40) begin
                        @(posedge aclk);
                        if (m_tvalid[0])
                            $fatal(1, "reconfigured service stole another service's route delay=%0d", pause_delay);
                    end
                end
            join
            if (route_occupancy != '0)
                $fatal(1, "reconfigured route failed to drain delay=%0d", pause_delay);
        end

        // A just-accepted one-beat record consumes capacity immediately,
        // including the cycle before its registered enqueue is committed.
        @(negedge aclk);
        aresetn = 1'b0;
        m_tready = '0;
        s_tvalid = 1'b0;
        service_available = '1;
        service_generation = '{default:32'd1};
        route_queue_limit = '{default:32'd1};
        @(negedge aclk);
        aresetn = 1'b1;
        s_route_slot = 0;
        s_service_slot = 0;
        s_service_generation = 1;
        s_tdata = beat_data(32'hf500, 0);
        s_tkeep = 64'hffff;
        s_tlast = 1'b1;
        s_tvalid = 1'b1;
        #1;
        if (!s_tready) $fatal(1, "empty route refused first record");
        @(posedge aclk);
        @(negedge aclk);
        s_tdata = beat_data(32'hf501, 0);
        #1;
        if (s_tready || route_occupancy[0] != 1 ||
            route_high_water_occupancy[0] != 1)
            $fatal(1, "pending enqueue accounting mismatch ready=%b occupancy=%0d high_water=%0d", s_tready, route_occupancy[0], route_high_water_occupancy[0]);
        repeat (3) begin
            @(posedge aclk);
            if (s_tready)
                $fatal(1, "back-to-back input exceeded the route limit");
        end
        @(negedge aclk);
        if (route_high_water_occupancy[0] != 1)
            $fatal(1, "pending enqueue was double-counted in high-water occupancy");
        s_tvalid = 1'b0;
        receive_record(0, 32'hf500, 1, 0);

        // Output-queue authorization relies on the scheduler rejecting both
        // stale and speculative future generations before queue admission.
        for (int shared_mode = 0; shared_mode < 2; shared_mode++) begin
            @(negedge aclk);
            aresetn = 0;
            s_tvalid = 0;
            passthrough_enable = 0;
            passthrough_tvalid = 0;
            m_tready = '0;
            route_enabled = '1;
            service_available = '1;
            service_shared = {SERVICE_SLOTS{1'(shared_mode)}};
            service_generation = '{default:32'd5};
            route_queue_limit = '{default:32'd2};
            repeat (2) @(negedge aclk);
            aresetn = 1;
            for (int attempt = 0; attempt < 2; attempt++) begin
                s_service_generation = attempt == 0 ? 32'd4 : 32'd6;
                send_record(0, 0, 32'hf600 + 32'(attempt), 1);
                repeat (8) begin
                    @(negedge aclk);
                    if (m_tvalid != '0 || route_occupancy != '0 ||
                        output_queue_idle != '1)
                        $fatal(1, "non-current generation entered output ownership mode=%0d", shared_mode);
                end
            end
            s_service_generation = 5;
            send_record(0, 0, 32'hf602, 1);
            receive_record(0, 32'hf602, 1, 0);
        end

        // Slot 1 is record-only: a passthrough-specific flush must not clear
        // its occupied output boundary.
        @(negedge aclk);
        route_queue_limit[0] = 2;
        service_available[1] = 1'b1;
        service_shared[1] = 1'b1;
        service_generation[1] = 32'd5;
        s_service_generation = 32'd5;
        m_tready[1] = 1'b0;
        send_record(0, 1, 32'hf700, 1);
        for (int timeout = 0; !m_tvalid[1]; timeout++) begin
            if (timeout > 20)
                $fatal(1, "record-only service did not reach output queue");
            @(negedge aclk);
        end
        if (m_tdata[1] !== beat_data(32'hf700, 0))
            $fatal(1, "record-only output data mismatch before passthrough flush");
        // A retained output record owns the route even after transient
        // admission/accounting events have drained.
        repeat (3) begin
            @(negedge aclk);
            if (!m_tvalid[1] || route_idle[0] || route_occupancy[0] == 0)
                $fatal(1, "stalled output record was reported idle");
        end
        @(negedge aclk);
        passthrough_flush = 1'b1;
        @(posedge aclk);
        #1;
        if (!m_tvalid[1] || m_tdata[1] !== beat_data(32'hf700, 0))
            $fatal(1, "passthrough flush affected record-only queue");
        @(negedge aclk);
        passthrough_flush = 1'b0;
        receive_record(1, 32'hf700, 1, 0);

        $display("qshell_record_scheduler_tb: PASS");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "qshell_record_scheduler_tb timeout");
    end
endmodule
