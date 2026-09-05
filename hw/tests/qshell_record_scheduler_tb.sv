`timescale 1ns / 1ps

module tb;
    localparam int ROUTE_SLOTS = 2;
    localparam int SERVICE_SLOTS = 2;
    localparam int QUEUE_DEPTH = 3;
    localparam int MAX_RECORD_BEATS = 3;
    localparam int QUEUE_INDEX_W = $clog2(QUEUE_DEPTH);
    localparam int QUEUE_COUNT_W = $clog2(QUEUE_DEPTH + 1);
    localparam int MEMORY_ADDRESS_W = $clog2(QUEUE_DEPTH * MAX_RECORD_BEATS);
    localparam logic [MEMORY_ADDRESS_W-1:0] RECORD_ADDRESS_STRIDE =
        MEMORY_ADDRESS_W'(MAX_RECORD_BEATS);
    localparam logic [MEMORY_ADDRESS_W-1:0] LAST_RECORD_BASE_ADDRESS =
        MEMORY_ADDRESS_W'((QUEUE_DEPTH - 1) * MAX_RECORD_BEATS);

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    logic flush;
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
    logic [63:0] simultaneous_enqueued_before;
    logic [63:0] simultaneous_dequeued_before;
    logic [ROUTE_SLOTS-1:0][31:0] simultaneous_high_water_before;
    logic [63:0] isolated_enqueued_before;
    logic [63:0] isolated_dequeued_before;
    logic [63:0] isolated_timestamp_0_before;
    logic [63:0] isolated_timestamp_1_before;
    logic [ROUTE_SLOTS-1:0] expected_head_prefetched;
    logic [ROUTE_SLOTS-1:0] expected_dequeue_record;
    logic saw_non_power_two_head_wrap = 1'b0;
    logic saw_route_local_final_retirement = 1'b0;

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
    end

    qshell_record_scheduler #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .QUEUE_DEPTH(QUEUE_DEPTH),
        .MAX_RECORD_BEATS(MAX_RECORD_BEATS)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(flush),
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

    // Model each route-local BRAM cursor and its buffered head independently.
    // A registered initial request may overlap stale retirement, whose rebase
    // has priority; continuation reads alone advance an active record.
    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : read_address_monitor
        logic [MEMORY_ADDRESS_W-1:0] expected_record_base;
        logic [MEMORY_ADDRESS_W-1:0] expected_read_address;

        always @(posedge aclk) begin
            if (!aresetn || flush) begin
                expected_record_base = '0;
                expected_read_address = '0;
                expected_head_prefetched[route] = 1'b0;
            end else begin
                if (dut.initial_prefetch_pending[route] &&
                    (!dut.memory_read_enable[route] ||
                     dut.memory_read_continuation[route]))
                    $fatal(1, "route %0d registered initial prefetch was not issued",
                           route);
                if (dut.memory_read_continuation[route] &&
                    !dut.memory_read_enable[route])
                    $fatal(1, "route %0d continuation advanced without a BRAM read",
                           route);
                if (dut.dequeue_record[route]) begin
                    if (expected_record_base == LAST_RECORD_BASE_ADDRESS) begin
                        expected_record_base = '0;
                        expected_read_address = '0;
                    end else begin
                        expected_record_base =
                            expected_record_base + RECORD_ADDRESS_STRIDE;
                        expected_read_address = expected_record_base;
                    end
                    expected_head_prefetched[route] = 1'b0;
                end else if (dut.memory_read_enable[route]) begin
                    expected_read_address = expected_read_address + 1'b1;
                    if (!dut.memory_read_continuation[route])
                        expected_head_prefetched[route] = 1'b1;
                end
            end
            #1;
            if (aresetn && !flush &&
                (dut.route_payload_storage[route].record_base_address !==
                     expected_record_base ||
                 dut.route_payload_storage[route].read_address !==
                     expected_read_address))
                $fatal(1, "route %0d BRAM read cursor mismatch", route);
        end
    end

    // The route-local metadata view must identify exactly the same complete
    // FIFO head as the backing slot arrays after every enqueue, replacement,
    // retirement, generation invalidation, and explicit queue-index wrap.
    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : head_metadata_monitor
        always @(posedge aclk) begin
            #1;
            if ((!aresetn || flush) &&
                (dut.head_service[route] != '0 ||
                 dut.head_generation[route] != '0 ||
                 dut.head_enqueue_cycle[route] != '0))
                $fatal(1, "route %0d head metadata survived reset/flush", route);
            if (aresetn && !flush && route_occupancy[route] != 0 &&
                (dut.head_service[route] !==
                     dut.queue_service[route][dut.queue_head[route]] ||
                 dut.head_generation[route] !==
                     dut.queue_generation[route][dut.queue_head[route]] ||
                 dut.head_enqueue_cycle[route] !==
                     dut.queue_enqueue_cycle[route][dut.queue_head[route]]))
                $fatal(1, "route %0d registered head metadata diverged", route);
        end
    end

    always_comb begin
        expected_dequeue_record = dut.stale_head;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            if (m_tvalid[service] && m_tready[service] && m_tlast[service])
                expected_dequeue_record |=
                    dut.output_route_read_owner[service];
        end
    end

    // A shared final-beat handshake retires exactly the route named by the
    // coherent registered owner. Stale-generation retirement may independently
    // drain other routes on the same edge.
    always @(posedge aclk) begin
        if (aresetn && !flush) begin
            if (dut.dequeue_record !== expected_dequeue_record)
                $fatal(1, "route-local retirement diverged from accepted output");
            if (|(dut.dequeue_record & ~dut.stale_head))
                saw_route_local_final_retirement = 1'b1;
        end
        if (aresetn && !flush && dut.dequeue_record[0] &&
            dut.queue_head[0] == QUEUE_INDEX_W'(QUEUE_DEPTH - 1)) begin
            #1;
            if (dut.queue_head[0] != 0)
                $fatal(1, "non-power-of-two queue head did not wrap explicitly");
            saw_non_power_two_head_wrap = 1'b1;
        end
    end

    // Selection must prefetch the first beat without adding a read cycle. A
    // successful non-final transfer must likewise prefetch its successor for
    // the immediately following cycle; stalls may hold but add no bubble.
    for (genvar service = 0; service < SERVICE_SLOTS; service++) begin : ii_monitor
        logic first_beat_due;
        logic continuation_due;

        always @(posedge aclk) begin
            first_beat_due = aresetn && !flush &&
                !dut.output_active[service] && service_shared[service] &&
                service_available[service] &&
                dut.candidate_valid[service];
            continuation_due = aresetn && !flush && m_tvalid[service] &&
                m_tready[service] && !m_tlast[service];
            if (first_beat_due &&
                !expected_head_prefetched[dut.candidate_route[service]] &&
                !(dut.memory_read_enable[dut.candidate_route[service]] &&
                  !dut.memory_read_continuation[
                      dut.candidate_route[service]]))
                $fatal(1, "service %0d selected a route without its first beat",
                       service);
            if (continuation_due && dut.output_active[service] &&
                (!dut.memory_read_enable[dut.output_route[service]] ||
                 !dut.memory_read_continuation[dut.output_route[service]]))
                $fatal(1, "service %0d continuation prefetch missed owner route",
                       service);
            #1;
            if (first_beat_due &&
                (!dut.output_active[service] || !m_tvalid[service]))
                $fatal(1, "service %0d added a first-beat read cycle", service);
            if (continuation_due && !m_tvalid[service])
                $fatal(1, "service %0d lost one-beat-per-cycle output", service);
            if ((!aresetn || flush) &&
                dut.output_route_read_owner[service] != '0)
                $fatal(1, "service %0d route-read owner survived reset/flush",
                       service);
            if (aresetn && !flush && dut.output_active[service] &&
                (!$onehot(dut.output_route_read_owner[service]) ||
                 !dut.output_route_read_owner[service]
                     [dut.output_route[service]]))
                $fatal(1, "service %0d route-read owner is incoherent", service);
            if (aresetn && !flush && !dut.output_active[service] &&
                dut.output_route_read_owner[service] != '0)
                $fatal(1, "service %0d inactive route-read owner is nonzero",
                       service);
        end
    end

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
                $fatal(1, "service %0d record %h beat %0d mismatch",
                       service, tag, beat);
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

    task automatic receive_record_unstalled(
        input int service,
        input logic [31:0] tag,
        input int beats
    );
        time previous_transfer;
        previous_transfer = 0;
        while (!m_tvalid[service]) @(negedge aclk);
        m_tready[service] = 1'b1;
        for (int beat = 0; beat < beats; beat++) begin
            #1;
            if (!m_tvalid[service] ||
                m_tdata[service] !== beat_data(tag, beat) ||
                m_tlast[service] != (beat + 1 == beats))
                $fatal(1, "service %0d unstalled record %h beat %0d mismatch",
                       service, tag, beat);
            @(posedge aclk);
            if (previous_transfer != 0 && $time != previous_transfer + 10)
                $fatal(1, "service %0d inserted a continuation bubble", service);
            previous_transfer = $time;
            #1;
            if (beat + 1 < beats && !m_tvalid[service])
                $fatal(1, "service %0d dropped valid between accepted beats",
                       service);
            @(negedge aclk);
        end
        m_tready[service] = 1'b0;
    endtask

    task automatic drain_counter_events;
        // Datapath state commits on its handshake edge. Observable route and
        // service counters consume that edge's registered event one cycle later.
        @(posedge aclk);
        #1;
    endtask

    initial begin
        flush = 1'b0;
        route_enabled = '1;
        route_queue_limit[0] = 2;
        route_queue_limit[1] = 32'hffff_ffff;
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

        // High-water telemetry observes each committed occupancy on the next
        // edge. An immediately stale record therefore retires without hiding
        // the one-record peak, while flush clears both datapath and telemetry.
        send_record(0, 0, 32'h9000, 1);
        if (route_occupancy[0] != 1 || route_high_water_occupancy[0] != 0)
            $fatal(1, "high-water telemetry was not delayed from occupancy");
        service_generation[0] = 32'd2;
        #1;
        if (!dut.stale_head[0])
            $fatal(1, "immediate high-water test did not stale the queued head");
        @(posedge aclk);
        #1;
        if (route_occupancy[0] != 0 ||
            route_high_water_occupancy[0] != 1)
            $fatal(1, "immediate dequeue hid the registered occupancy peak");
        @(negedge aclk);
        flush = 1'b1;
        @(posedge aclk);
        #1;
        if (route_occupancy != '0 || route_high_water_occupancy != '0 ||
            route_enqueued_records != '0 || route_dequeued_records != '0 ||
            service_invalidated_records != '0 || dut.output_active != '0 ||
            dut.output_route_read_owner != '0)
            $fatal(1, "flush did not clear scheduler state and telemetry");
        @(negedge aclk);
        flush = 1'b0;
        service_generation[0] = 32'd1;

        // Fill two route-local queues while the shared service is stalled.
        send_record(0, 0, 32'ha0, 1);
        send_record(0, 0, 32'ha1, 2);
        send_record(1, 0, 32'hb0, 1);
        send_record(1, 0, 32'hb1, 3);
        drain_counter_events();
        if (route_occupancy[0] != 2 || route_occupancy[1] != 2 ||
            route_high_water_occupancy[0] != 2 ||
            route_high_water_occupancy[1] != 2 ||
            route_enqueued_records[0] != 2 || route_enqueued_records[1] != 2 ||
            dut.installed_queue_limit[0] != 2 ||
            dut.installed_queue_limit[1] != QUEUE_COUNT_W'(QUEUE_DEPTH))
            $fatal(1, "queue telemetry or clamped installed limit mismatch");
        if (!expected_head_prefetched[1] ||
            dut.output_route_read_owner[0][1])
            $fatal(1, "unselected route did not prefetch independently of arbitration");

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
        drain_counter_events();
        if (route_backpressure_cycles[0] != 3)
            $fatal(1, "route backpressure telemetry mismatch");

        // Record round robin preserves order within each route.
        receive_record(0, 32'ha0, 1, 2);
        receive_record(0, 32'hb0, 1, 0);
        receive_record(0, 32'ha1, 2, 0);
        receive_record(0, 32'hb1, 3, 0);
        drain_counter_events();
        if (route_occupancy != '0 || route_dequeued_records[0] != 2 ||
            route_dequeued_records[1] != 2 ||
            route_high_water_occupancy[0] != 2 ||
            route_high_water_occupancy[1] != 2)
            $fatal(1, "shared queue dequeue telemetry mismatch");

        // A one-beat enqueue can commit on the same edge that the same route
        // retires its prior record. The replacement timestamp write is local
        // to exactly one route and queue slot.
        send_record(0, 0, 32'h9100, 1);
        while (!m_tvalid[0]) @(negedge aclk);
        simultaneous_enqueued_before = route_enqueued_records[0];
        simultaneous_dequeued_before = route_dequeued_records[0];
        simultaneous_high_water_before = route_high_water_occupancy;
        isolated_enqueued_before = route_enqueued_records[1];
        isolated_dequeued_before = route_dequeued_records[1];
        isolated_timestamp_0_before = dut.queue_enqueue_cycle[1][0];
        isolated_timestamp_1_before = dut.queue_enqueue_cycle[1][1];
        s_route_slot = 0;
        s_service_slot = 0;
        s_service_generation = 32'd1;
        s_tdata = beat_data(32'h9101, 0);
        s_tkeep = 64'hffff;
        s_tlast = 1'b1;
        s_tvalid = 1'b1;
        m_tready[0] = 1'b1;
        #1;
        if (!s_tready || m_tdata[0] !== beat_data(32'h9100, 0) ||
            !m_tlast[0] || dut.enqueue_commit_enable[1] != '0 ||
            !$onehot(dut.enqueue_commit_enable[0]))
            $fatal(1, "simultaneous enqueue/retire did not select one local slot");
        @(posedge aclk);
        #1;
        if (route_occupancy[0] != 1 ||
            route_high_water_occupancy != simultaneous_high_water_before ||
            route_enqueued_records[0] != simultaneous_enqueued_before ||
            route_dequeued_records[0] != simultaneous_dequeued_before ||
            route_enqueued_records[1] != isolated_enqueued_before ||
            route_dequeued_records[1] != isolated_dequeued_before ||
            dut.queue_enqueue_cycle[1][0] != isolated_timestamp_0_before ||
            dut.queue_enqueue_cycle[1][1] != isolated_timestamp_1_before)
            $fatal(1, "simultaneous datapath state or route isolation mismatch");
        @(negedge aclk);
        s_tvalid = 1'b0;
        s_tlast = 1'b0;
        m_tready[0] = 1'b0;
        drain_counter_events();
        if (route_enqueued_records[0] != simultaneous_enqueued_before + 1 ||
            route_dequeued_records[0] != simultaneous_dequeued_before + 1 ||
            route_high_water_occupancy != simultaneous_high_water_before ||
            route_enqueued_records[1] != isolated_enqueued_before ||
            route_dequeued_records[1] != isolated_dequeued_before)
            $fatal(1, "simultaneous registered telemetry mismatch");
        receive_record(0, 32'h9101, 1, 0);
        drain_counter_events();
        if (route_occupancy[0] != 0 ||
            route_enqueued_records[0] != simultaneous_enqueued_before + 1 ||
            route_dequeued_records[0] != simultaneous_dequeued_before + 2 ||
            route_enqueued_records[1] != isolated_enqueued_before ||
            route_dequeued_records[1] != isolated_dequeued_before)
            $fatal(1, "simultaneous replacement record did not drain in order");

        // Quiescing an available service retains a complete queued record;
        // reopening the same generation releases it without invalidation.
        send_record(0, 0, 32'h9200, 1);
        while (!m_tvalid[0]) @(negedge aclk);
        if (!dut.output_active[0] ||
            !dut.output_route_read_owner[0][0])
            $fatal(1, "quiesce setup did not select the queued route");
        service_available[0] = 1'b0;
        repeat (3) @(posedge aclk);
        #1;
        if (route_occupancy[0] != 1 || m_tvalid[0] ||
            service_invalidated_records[0] != 0 || !dut.output_active[0] ||
            !dut.output_route_read_owner[0][0])
            $fatal(1, "quiesce did not retain queued lifecycle state");
        @(negedge aclk);
        service_available[0] = 1'b1;
        receive_record(0, 32'h9200, 1, 0);
        if (route_occupancy[0] != 0 || service_invalidated_records[0] != 0)
            $fatal(1, "quiesced record did not resume under its generation");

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
        repeat (3) @(posedge aclk);
        if (route_occupancy != '0 || service_invalidated_records[0] != 2)
            $fatal(1, "multi-route service invalidation telemetry mismatch");

        // An exclusive service bypasses complete-record queue storage.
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
        while (!m_tvalid[1]) @(negedge aclk);
        if (!dut.output_active[1] ||
            !dut.output_route_read_owner[1][1])
            $fatal(1, "invalidation setup did not select the queued route");
        service_generation[1] = 32'd2;
        m_tready[1] = 1'b1;
        #1;
        if (m_tvalid[1] || !dut.dequeue_record[1] ||
            !dut.memory_read_continuation[1])
            $fatal(1, "stale active head did not fail closed before safe read");
        @(posedge aclk);
        #1;
        m_tready[1] = 1'b0;
        if (dut.output_active[1] || dut.output_route_read_owner[1] != '0)
            $fatal(1, "generation invalidation retained route-read ownership");
        repeat (2) @(posedge aclk);
        if (route_occupancy[1] != 0 || m_tvalid[1] ||
            service_request_records[0] != 10 ||
            service_request_records[1] != 3 ||
            service_output_beats[0] != 11 || service_output_beats[1] != 3 ||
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
        s_service_generation = 32'd2;
        send_record(0, 0, 32'hf3, MAX_RECORD_BEATS);
        receive_record_unstalled(0, 32'hf3, MAX_RECORD_BEATS);
        drain_counter_events();
        if (route_occupancy[0] != 0)
            $fatal(1, "unstalled record did not retire atomically");

        // Disabled routes and zero installed limits fail closed.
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
        if (route_queue_latency_minimum[1] != 0)
            $fatal(1, "exclusive bypass did not contribute zero queue latency");
        force dut.route_queue_latency_samples[1] = 64'hffff_ffff_ffff_ffff;
        force dut.route_queue_latency_total[1] = 64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.route_queue_latency_samples[1];
        release dut.route_queue_latency_total[1];
        service_shared[1] = 1'b0;
        service_generation[1] = 32'd3;
        s_service_generation = 32'd3;
        m_tready[1] = 1'b1;
        send_record(1, 1, 32'hf2, 1);
        if (route_queue_latency_samples[1] != 64'hffff_ffff_ffff_ffff ||
            route_queue_latency_total[1] != 64'hffff_ffff_ffff_ffff)
            $fatal(1, "queue latency summary did not saturate");

        if (!saw_non_power_two_head_wrap)
            $fatal(1, "non-power-of-two queue wrap was not exercised");
        if (!saw_route_local_final_retirement)
            $fatal(1, "route-local final retirement was not exercised");

        // Reset clears an owner while its queued record is actively selected.
        route_queue_limit[0] = 2;
        s_service_generation = 32'd2;
        send_record(0, 0, 32'hf4, 2);
        while (!m_tvalid[0]) @(negedge aclk);
        if (!dut.output_active[0] ||
            !dut.output_route_read_owner[0][0])
            $fatal(1, "reset setup did not select the queued route");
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
            route_queue_latency_total != '0 || m_tvalid != '0 ||
            dut.head_service != '0 || dut.head_generation != '0 ||
            dut.head_enqueue_cycle != '0 ||
            dut.output_route_read_owner != '0 ||
            dut.initial_prefetch_pending != '0 ||
            dut.memory_read_continuation != '0)
            $fatal(1, "reset did not clear scheduler state or telemetry");

        $display("qshell_record_scheduler_tb: PASS");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "qshell_record_scheduler_tb timeout");
    end
endmodule
