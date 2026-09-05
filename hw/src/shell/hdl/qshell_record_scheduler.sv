`timescale 1ns / 1ps

module qshell_record_scheduler #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int ROUTE_SLOTS = 4,
    parameter int SERVICE_SLOTS = 1,
    parameter int QUEUE_DEPTH = 8,
    parameter int MAX_RECORD_BEATS = 65
) (
    input  logic                                      aclk,
    input  logic                                      aresetn,
    input  logic                                      flush,

    input  logic [ROUTE_SLOTS-1:0]                    route_enabled,
    input  logic [ROUTE_SLOTS-1:0][31:0]              route_queue_limit,
    input  logic [SERVICE_SLOTS-1:0]                  service_shared,
    input  logic [SERVICE_SLOTS-1:0]                  service_available,
    input  logic [SERVICE_SLOTS-1:0][31:0]            service_generation,
    output logic [ROUTE_SLOTS-1:0][31:0]              route_occupancy,
    output logic [ROUTE_SLOTS-1:0][31:0]              route_high_water_occupancy,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_enqueued_records,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_dequeued_records,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_backpressure_cycles,
    output logic [SERVICE_SLOTS-1:0][63:0]            service_request_records,
    output logic [SERVICE_SLOTS-1:0][63:0]            service_output_beats,
    output logic [SERVICE_SLOTS-1:0][63:0]            service_backpressure_cycles,
    output logic [SERVICE_SLOTS-1:0][63:0]            service_invalidated_records,
    input  logic [63:0]                               telemetry_cycle,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_queue_latency_samples,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_queue_latency_minimum,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_queue_latency_maximum,
    output logic [ROUTE_SLOTS-1:0][63:0]              route_queue_latency_total,

    input  logic [31:0]                               s_route_slot,
    input  logic [31:0]                               s_service_slot,
    input  logic [31:0]                               s_service_generation,
    input  logic [DATA_W-1:0]                         s_tdata,
    input  logic [KEEP_W-1:0]                         s_tkeep,
    input  logic                                      s_tlast,
    input  logic                                      s_tvalid,
    output logic                                      s_tready,

    output logic [SERVICE_SLOTS-1:0][DATA_W-1:0]      m_tdata,
    output logic [SERVICE_SLOTS-1:0][KEEP_W-1:0]      m_tkeep,
    output logic [SERVICE_SLOTS-1:0]                  m_tlast,
    output logic [SERVICE_SLOTS-1:0]                  m_tvalid,
    input  logic [SERVICE_SLOTS-1:0]                  m_tready
);
    localparam int ROUTE_INDEX_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS);
    localparam int SERVICE_INDEX_W = SERVICE_SLOTS <= 1 ? 1 : $clog2(SERVICE_SLOTS);
    localparam int QUEUE_INDEX_W = QUEUE_DEPTH <= 1 ? 1 : $clog2(QUEUE_DEPTH);
    localparam int QUEUE_COUNT_W = QUEUE_DEPTH <= 1 ? 1 : $clog2(QUEUE_DEPTH + 1);
    localparam int BEAT_INDEX_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    localparam int RECORD_BEAT_W = DATA_W + KEEP_W + 1;
    localparam int ROUTE_MEMORY_DEPTH = QUEUE_DEPTH * MAX_RECORD_BEATS;
    localparam int MEMORY_ADDRESS_W = ROUTE_MEMORY_DEPTH <= 1 ?
                                      1 : $clog2(ROUTE_MEMORY_DEPTH);
    localparam logic [ROUTE_INDEX_W-1:0] LAST_ROUTE = ROUTE_INDEX_W'(ROUTE_SLOTS - 1);
    localparam logic [QUEUE_INDEX_W-1:0] LAST_QUEUE = QUEUE_INDEX_W'(QUEUE_DEPTH - 1);
    localparam logic [MEMORY_ADDRESS_W-1:0] RECORD_ADDRESS_STRIDE =
        MEMORY_ADDRESS_W'(MAX_RECORD_BEATS);
    localparam logic [MEMORY_ADDRESS_W-1:0] LAST_RECORD_BASE_ADDRESS =
        MEMORY_ADDRESS_W'((QUEUE_DEPTH - 1) * MAX_RECORD_BEATS);
    localparam logic [QUEUE_COUNT_W-1:0] QUEUE_DEPTH_COUNT =
        QUEUE_COUNT_W'(QUEUE_DEPTH);
    localparam logic [BEAT_INDEX_W-1:0] LAST_BEAT = BEAT_INDEX_W'(MAX_RECORD_BEATS - 1);

    logic [ROUTE_SLOTS-1:0]                    memory_write_enable;
    logic [ROUTE_SLOTS-1:0][MEMORY_ADDRESS_W-1:0] memory_write_address;
    logic [RECORD_BEAT_W-1:0]                  memory_write_data;
    logic [ROUTE_SLOTS-1:0]                    memory_read_enable;
    logic [ROUTE_SLOTS-1:0]                    memory_read_continuation;
    logic [ROUTE_SLOTS-1:0][RECORD_BEAT_W-1:0] memory_read_data;
    logic [SERVICE_INDEX_W-1:0] queue_service [ROUTE_SLOTS][QUEUE_DEPTH];
    logic [31:0] queue_generation [ROUTE_SLOTS][QUEUE_DEPTH];
    logic [63:0] queue_enqueue_cycle [ROUTE_SLOTS][QUEUE_DEPTH];
    logic [ROUTE_SLOTS-1:0] head_valid;
    logic [ROUTE_SLOTS-1:0] head_valid_next;
    logic [ROUTE_SLOTS-1:0][SERVICE_INDEX_W-1:0] head_service;
    logic [ROUTE_SLOTS-1:0][31:0] head_generation;
    logic [ROUTE_SLOTS-1:0][63:0] head_enqueue_cycle;

    logic [ROUTE_SLOTS-1:0][QUEUE_INDEX_W-1:0] queue_head;
    logic [ROUTE_SLOTS-1:0][QUEUE_INDEX_W-1:0] queue_tail;
    logic [ROUTE_SLOTS-1:0][QUEUE_COUNT_W-1:0] installed_queue_limit;
    logic [ROUTE_SLOTS-1:0][QUEUE_COUNT_W-1:0] occupancy;
    logic [ROUTE_SLOTS-1:0][QUEUE_COUNT_W-1:0] occupancy_next;
    // Request each new route head through a register before it reaches the
    // BRAM enable. Arbitration may consume an already buffered first beat or
    // select a route on the same edge as this route-local synchronous read.
    (* keep = "true", dont_touch = "true" *)
    logic [ROUTE_SLOTS-1:0] initial_prefetch_pending;

    logic capture_active;
    logic drop_active;
    logic [ROUTE_INDEX_W-1:0] capture_route;
    logic [ROUTE_SLOTS-1:0] capture_route_owner;
    logic [SERVICE_INDEX_W-1:0] capture_service;
    logic [31:0] capture_generation;
    logic [BEAT_INDEX_W-1:0] capture_beat;

    logic bypass_active;
    logic [ROUTE_INDEX_W-1:0] bypass_route;
    logic [ROUTE_SLOTS-1:0] bypass_route_owner;
    logic [SERVICE_INDEX_W-1:0] bypass_service;
    logic [31:0] bypass_generation;

    logic [SERVICE_SLOTS-1:0] output_active;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_route;
    // Preserve a route one-hot and the selected head generation at the
    // service-selection edge. Binary route state then selects only the wide
    // payload; authorization, prefetch, retirement, and telemetry stay on
    // bounded route-local summaries.
    (* keep = "true", dont_touch = "true" *)
    logic [SERVICE_SLOTS-1:0][ROUTE_SLOTS-1:0] output_route_read_owner;
    (* keep = "true" *)
    logic [SERVICE_SLOTS-1:0][31:0] output_generation;
    logic [SERVICE_SLOTS-1:0][BEAT_INDEX_W-1:0] output_beat;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] round_robin_cursor;
    logic [SERVICE_SLOTS-1:0][63:0] output_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0] output_latency_sampled;
    logic [SERVICE_SLOTS-1:0] candidate_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] candidate_route;
    logic [SERVICE_SLOTS-1:0][ROUTE_SLOTS-1:0] candidate_route_owner;
    logic [SERVICE_SLOTS-1:0][31:0] candidate_generation;
    logic [SERVICE_SLOTS-1:0][63:0] candidate_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0][DATA_W+KEEP_W-1:0] selected_output_payload;
    logic [SERVICE_SLOTS-1:0] selected_output_last;
    logic [SERVICE_SLOTS-1:0] output_authorized;
    logic [ROUTE_SLOTS-1:0] input_route_select;
    logic [ROUTE_SLOTS-1:0] route_enqueue_ready;
    logic [ROUTE_SLOTS-1:0] route_enqueue_accept;
    logic [ROUTE_SLOTS-1:0][QUEUE_DEPTH-1:0] enqueue_commit_enable;
    logic [ROUTE_SLOTS-1:0] enqueue_record;
    logic [ROUTE_SLOTS-1:0][SERVICE_INDEX_W-1:0] enqueue_service;
    logic [ROUTE_SLOTS-1:0][31:0] enqueue_generation;
    logic [ROUTE_SLOTS-1:0] dequeue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_enqueue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_dequeue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0] telemetry_service_request_record;
    logic [SERVICE_SLOTS-1:0] telemetry_service_output_beat;
    logic [SERVICE_SLOTS-1:0] telemetry_service_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0][63:0] telemetry_service_invalidation_delta;
    logic [ROUTE_SLOTS-1:0] telemetry_zero_latency_sample;
    logic [SERVICE_SLOTS-1:0][ROUTE_SLOTS-1:0] telemetry_output_latency_owner;
    logic [SERVICE_SLOTS-1:0][63:0] telemetry_output_latency_value;
    logic [ROUTE_SLOTS-1:0] counter_enqueue_record;
    logic [ROUTE_SLOTS-1:0] counter_dequeue_record;
    logic [ROUTE_SLOTS-1:0] counter_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0] counter_service_request_record;
    logic [SERVICE_SLOTS-1:0] counter_service_output_beat;
    logic [SERVICE_SLOTS-1:0] counter_service_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0][63:0] counter_service_invalidation_delta;
    logic [ROUTE_SLOTS-1:0] counter_zero_latency_sample;
    logic [SERVICE_SLOTS-1:0][ROUTE_SLOTS-1:0] counter_output_latency_owner;
    logic [SERVICE_SLOTS-1:0][63:0] counter_output_latency_value;
    logic [ROUTE_SLOTS-1:0] counter_latency_sample;
    logic [ROUTE_SLOTS-1:0][63:0] counter_latency_value;
    logic [ROUTE_SLOTS-1:0] stale_head;

    logic input_route_valid;
    logic input_route_enabled;
    logic input_service_valid;
    logic [ROUTE_INDEX_W-1:0] input_route;
    logic [SERVICE_INDEX_W-1:0] input_service;
    logic input_shared;

    function automatic logic [MEMORY_ADDRESS_W-1:0] queue_address(
        input logic [QUEUE_INDEX_W-1:0] queue_index,
        input logic [BEAT_INDEX_W-1:0] beat_index
    );
        queue_address = MEMORY_ADDRESS_W'(
            int'(queue_index) * MAX_RECORD_BEATS + int'(beat_index));
    endfunction

    function automatic logic [QUEUE_INDEX_W-1:0] next_queue_index(
        input logic [QUEUE_INDEX_W-1:0] queue_index
    );
        if (queue_index == LAST_QUEUE)
            next_queue_index = '0;
        else
            next_queue_index = queue_index + 1'b1;
    endfunction

    function automatic logic [63:0] saturating_add(
        input logic [63:0] value,
        input logic [63:0] delta
    );
        saturating_add = delta > 64'hffff_ffff_ffff_ffff - value ?
                         64'hffff_ffff_ffff_ffff : value + delta;
    endfunction

    task automatic record_queue_latency(
        input logic [ROUTE_INDEX_W-1:0] route,
        input logic [63:0] latency
    );
        begin
            if (route_queue_latency_samples[route] == 0 ||
                latency < route_queue_latency_minimum[route])
                route_queue_latency_minimum[route] <= latency;
            if (route_queue_latency_samples[route] == 0 ||
                latency > route_queue_latency_maximum[route])
                route_queue_latency_maximum[route] <= latency;
            route_queue_latency_samples[route] <= saturating_add(
                route_queue_latency_samples[route], 64'd1);
            route_queue_latency_total[route] <= saturating_add(
                route_queue_latency_total[route], latency);
        end
    endtask

    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : route_payload_storage
        (* ram_style = "block" *)
        logic [RECORD_BEAT_W-1:0] memory [0:ROUTE_MEMORY_DEPTH-1];
        logic [MEMORY_ADDRESS_W-1:0] record_base_address;
        logic [MEMORY_ADDRESS_W-1:0] read_address;

        // Keep the BRAM address route-local and sequential. A registered
        // initial prefetch or an accepted continuation advances the cursor;
        // retiring any head atomically rebases both cursors to the next slot.
        always_ff @(posedge aclk) begin
            if (!aresetn || flush) begin
                record_base_address <= '0;
                read_address <= '0;
            end else if (dequeue_record[route]) begin
                if (record_base_address == LAST_RECORD_BASE_ADDRESS) begin
                    record_base_address <= '0;
                    read_address <= '0;
                end else begin
                    record_base_address <=
                        record_base_address + RECORD_ADDRESS_STRIDE;
                    read_address <=
                        record_base_address + RECORD_ADDRESS_STRIDE;
                end
            end else if (memory_read_enable[route]) begin
                read_address <= read_address + 1'b1;
            end
        end

        always_ff @(posedge aclk) begin
            if (memory_write_enable[route])
                memory[memory_write_address[route]] <= memory_write_data;
            if (memory_read_enable[route])
                memory_read_data[route] <= memory[read_address];
        end

`ifndef SYNTHESIS
        always_ff @(posedge aclk) begin
            if (aresetn && !flush && record_base_address !=
                queue_address(queue_head[route], '0))
                $fatal(1, "scheduler record base address diverged from queue head");
            // A pending initial read may safely overlap stale-head retirement:
            // dequeue priority rebases the cursor and the old BRAM result is
            // ignored while the next head receives a fresh registered request.
        end
`endif
    end

    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : route_enqueue_timestamp
        for (genvar slot = 0; slot < QUEUE_DEPTH; slot++) begin : queue_slot
            always_ff @(posedge aclk) begin
                if (enqueue_commit_enable[route][slot])
                    queue_enqueue_cycle[route][slot] <= telemetry_cycle;
            end
        end
    end

    always_comb begin : input_metadata
        input_route_valid = s_route_slot < ROUTE_SLOTS;
        input_service_valid = s_service_slot < SERVICE_SLOTS;
        input_route = s_route_slot[ROUTE_INDEX_W-1:0];
        input_service = s_service_slot[SERVICE_INDEX_W-1:0];
        input_shared = input_service_valid && service_shared[input_service];
    end

    always_comb begin : route_admission
        installed_queue_limit = '0;
        input_route_select = '0;
        route_enqueue_ready = '0;
        route_enqueue_accept = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (route_queue_limit[route] >= 32'(QUEUE_DEPTH))
                installed_queue_limit[route] = QUEUE_DEPTH_COUNT;
            else
                installed_queue_limit[route] =
                    QUEUE_COUNT_W'(route_queue_limit[route]);
            input_route_select[route] = input_route_valid &&
                input_route == ROUTE_INDEX_W'(route);
            route_enqueue_ready[route] = route_enabled[route] &&
                installed_queue_limit[route] != 0 &&
                occupancy[route] < installed_queue_limit[route];
            route_enqueue_accept[route] = s_tvalid &&
                input_route_select[route] && route_enqueue_ready[route] &&
                input_service_valid && input_shared &&
                service_available[input_service] &&
                s_service_generation == service_generation[input_service];
        end
        input_route_enabled = |(input_route_select & route_enabled);
    end

    always_comb begin : select_candidates
        candidate_valid = '0;
        candidate_route = '0;
        candidate_route_owner = '0;
        candidate_generation = '0;
        candidate_enqueue_cycle = '0;
        stale_head = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (head_valid[route] &&
                head_generation[route] !=
                    service_generation[head_service[route]])
                stale_head[route] = 1'b1;
        end
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            for (int offset = 1; offset <= ROUTE_SLOTS; offset++) begin
                int route;
                route = int'(round_robin_cursor[service]) + offset;
                if (route >= ROUTE_SLOTS)
                    route = route - ROUTE_SLOTS;
                if (!candidate_valid[service] && head_valid[route] &&
                    !stale_head[route] &&
                    head_service[route] == SERVICE_INDEX_W'(service)) begin
                    candidate_valid[service] = 1'b1;
                    candidate_route[service] = route[ROUTE_INDEX_W-1:0];
                    candidate_route_owner[service][route] = 1'b1;
                    candidate_generation[service] = head_generation[route];
                    candidate_enqueue_cycle[service] =
                        head_enqueue_cycle[route];
                end
            end
        end
    end

    // Keep the wide payload mux separate from the small route-local control
    // reduction. Payload is don't-care while invalid, so generation and
    // availability never become payload-wide zeroing selects.
    always_comb begin : selected_output
        selected_output_payload = '0;
        selected_output_last = '0;
        output_authorized = '0;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            selected_output_payload[service] =
                memory_read_data[output_route[service]][DATA_W+KEEP_W-1:0];
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                if (output_route_read_owner[service][route])
                    selected_output_last[service] =
                        memory_read_data[route][RECORD_BEAT_W-1];
            end
            output_authorized[service] = output_active[service] &&
                service_available[service] &&
                output_generation[service] == service_generation[service];
        end
    end

    always_comb begin : stream_outputs
        s_tready = 1'b0;
        m_tdata = '0;
        m_tkeep = '0;
        m_tlast = selected_output_last;
        m_tvalid = output_authorized;
        route_occupancy = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++)
            route_occupancy[route] = 32'(occupancy[route]);

        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            m_tdata[service] = selected_output_payload[service][DATA_W-1:0];
            m_tkeep[service] =
                selected_output_payload[service][DATA_W +: KEEP_W];
        end

        if (capture_active || drop_active) begin
            s_tready = 1'b1;
        end else if (bypass_active) begin
            m_tdata[bypass_service] = s_tdata;
            m_tkeep[bypass_service] = s_tkeep;
            m_tlast[bypass_service] = s_tlast;
            m_tvalid[bypass_service] = s_tvalid &&
                                       service_available[bypass_service] &&
                                       bypass_generation ==
                                           service_generation[bypass_service];
            s_tready = m_tready[bypass_service] &&
                       service_available[bypass_service] &&
                       bypass_generation == service_generation[bypass_service];
        end else if (input_route_valid && input_service_valid &&
                     input_route_enabled && service_available[input_service]) begin
            if (s_service_generation != service_generation[input_service]) begin
                s_tready = 1'b1;
            end else if (input_shared) begin
                s_tready = |(input_route_select & route_enqueue_ready);
            end else if (!output_active[input_service]) begin
                m_tdata[input_service] = s_tdata;
                m_tkeep[input_service] = s_tkeep;
                m_tlast[input_service] = s_tlast;
                m_tvalid[input_service] = s_tvalid;
                s_tready = m_tready[input_service];
            end
        end
    end

    always_comb begin : memory_controls
        memory_write_enable = '0;
        memory_write_address = '0;
        memory_write_data = {s_tlast, s_tkeep, s_tdata};
        memory_read_enable = initial_prefetch_pending;
        memory_read_continuation = '0;

        // Each BRAM bank sees only its own tail and the current record beat.
        // Admission/occupancy controls select the local write enable but never
        // mux or zero the address bus shared by every payload bank.
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            memory_write_address[route] = queue_address(
                queue_tail[route], capture_beat);
        end
        if (s_tvalid && s_tready && !drop_active) begin
            if (capture_active) begin
                memory_write_enable = capture_route_owner;
            end else if (!bypass_active && input_route_valid &&
                         input_service_valid && input_shared &&
                         s_service_generation ==
                             service_generation[input_service]) begin
                memory_write_enable = route_enqueue_accept;
            end
        end

        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            if (output_active[service]) begin
                for (int route = 0; route < ROUTE_SLOTS; route++) begin
                    if (output_route_read_owner[service][route]) begin
                        // Generation invalidation may permit one harmless stale
                        // read on its retirement edge. No stale data can become
                        // valid, and dequeue priority rebases the local cursor.
                        memory_read_enable[route] =
                            service_available[service] &&
                            m_tready[service] &&
                            !memory_read_data[route][RECORD_BEAT_W-1];
                        memory_read_continuation[route] =
                            memory_read_enable[route];
                    end
                end
            end
        end
    end

    always_comb begin : enqueue_commits
        enqueue_commit_enable = '0;
        enqueue_record = '0;
        enqueue_service = '0;
        enqueue_generation = '0;
        if (s_tlast && !drop_active) begin
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                if ((capture_active && s_tvalid &&
                     capture_route_owner[route]) ||
                    (!capture_active && !bypass_active &&
                     route_enqueue_accept[route])) begin
                    for (int slot = 0; slot < QUEUE_DEPTH; slot++) begin
                        if (queue_tail[route] == QUEUE_INDEX_W'(slot))
                            enqueue_commit_enable[route][slot] = 1'b1;
                    end
                    if (capture_active) begin
                        enqueue_service[route] = capture_service;
                        enqueue_generation[route] = capture_generation;
                    end else begin
                        enqueue_service[route] = input_service;
                        enqueue_generation[route] = s_service_generation;
                    end
                end
                enqueue_record[route] = |enqueue_commit_enable[route];
            end
        end
    end

    always_comb begin : occupancy_transition
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            occupancy_next[route] = occupancy[route] +
                QUEUE_COUNT_W'(enqueue_record[route]) -
                QUEUE_COUNT_W'(dequeue_record[route]);
            head_valid_next[route] = occupancy_next[route] != 0;
        end
    end

    always_comb begin : occupancy_events
        dequeue_record = stale_head;
        telemetry_enqueue_record = '0;
        telemetry_dequeue_record = stale_head;
        telemetry_backpressure_cycle = '0;
        telemetry_service_request_record = '0;
        telemetry_service_output_beat = '0;
        telemetry_service_backpressure_cycle = '0;
        telemetry_service_invalidation_delta = '0;
        telemetry_zero_latency_sample = '0;
        telemetry_output_latency_owner = '0;
        telemetry_output_latency_value = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (stale_head[route])
                telemetry_service_invalidation_delta[head_service[route]] =
                    telemetry_service_invalidation_delta[head_service[route]] +
                    1'b1;
        end
        if (bypass_active &&
            bypass_generation != service_generation[bypass_service])
            telemetry_service_invalidation_delta[bypass_service] =
                telemetry_service_invalidation_delta[bypass_service] + 1'b1;
        if (s_tvalid && !s_tready) begin
            if (capture_active)
                telemetry_backpressure_cycle |= capture_route_owner;
            else if (bypass_active)
                telemetry_backpressure_cycle |= bypass_route_owner;
            else if (input_route_valid)
                telemetry_backpressure_cycle |= input_route_select;
        end
        if (s_tvalid && s_tready && s_tlast && !drop_active) begin
            if (capture_active) begin
                telemetry_service_request_record[capture_service] = 1'b1;
            end else if (bypass_active) begin
                telemetry_enqueue_record |= bypass_route_owner;
                telemetry_dequeue_record |= bypass_route_owner;
                telemetry_service_request_record[bypass_service] = 1'b1;
                telemetry_zero_latency_sample |= bypass_route_owner;
            end else if (input_route_valid && input_service_valid &&
                         s_service_generation == service_generation[input_service]) begin
                telemetry_service_request_record[input_service] = 1'b1;
                if (!input_shared) begin
                    telemetry_enqueue_record |= input_route_select;
                    telemetry_dequeue_record |= input_route_select;
                    telemetry_zero_latency_sample |= input_route_select;
                end
            end
        end
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            telemetry_service_output_beat[service] =
                m_tvalid[service] && m_tready[service];
            telemetry_service_backpressure_cycle[service] =
                m_tvalid[service] && !m_tready[service];
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                // Attribute an accepted final beat through the registered
                // route-local owner and selected generation. The wide payload
                // mux and binary route never enter route retirement controls.
                if (output_route_read_owner[service][route] &&
                    output_authorized[service] && m_tready[service] &&
                    memory_read_data[route][RECORD_BEAT_W-1]) begin
                    dequeue_record[route] = 1'b1;
                    telemetry_dequeue_record[route] = 1'b1;
                end
                // Queue latency is sampled from the same coherent owner, then
                // crosses the ordinary telemetry register before wide banks.
                if (output_route_read_owner[service][route] &&
                    m_tvalid[service] && m_tready[service] &&
                    !output_latency_sampled[service] &&
                    telemetry_cycle != 64'hffff_ffff_ffff_ffff &&
                    output_enqueue_cycle[service] !=
                        64'hffff_ffff_ffff_ffff) begin
                    telemetry_output_latency_owner[service][route] = 1'b1;
                    telemetry_output_latency_value[service] =
                        telemetry_cycle - output_enqueue_cycle[service];
                end
            end
        end
        telemetry_enqueue_record |= enqueue_record;
        telemetry_dequeue_record |= dequeue_record;
    end

    // A service retains one latency value and a bounded route owner. Resolve
    // that registered summary locally before the fixed-index counter banks;
    // do not replicate timestamp datapaths across all payload routes.
    always_comb begin : select_counter_latency_events
        counter_latency_sample = counter_zero_latency_sample;
        counter_latency_value = '0;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                if (counter_output_latency_owner[service][route]) begin
                    counter_latency_sample[route] = 1'b1;
                    counter_latency_value[route] =
                        counter_output_latency_value[service];
                end
            end
        end
    end

    always_ff @(posedge aclk) begin : scheduler_state
        if (!aresetn || flush) begin
            queue_head <= '0;
            queue_tail <= '0;
            occupancy <= '0;
            head_valid <= '0;
            head_service <= '0;
            head_generation <= '0;
            head_enqueue_cycle <= '0;
            initial_prefetch_pending <= '0;
            route_high_water_occupancy <= '0;
            route_enqueued_records <= '0;
            route_dequeued_records <= '0;
            route_backpressure_cycles <= '0;
            service_request_records <= '0;
            service_output_beats <= '0;
            service_backpressure_cycles <= '0;
            service_invalidated_records <= '0;
            route_queue_latency_samples <= '0;
            route_queue_latency_minimum <= '0;
            route_queue_latency_maximum <= '0;
            route_queue_latency_total <= '0;
            counter_enqueue_record <= '0;
            counter_dequeue_record <= '0;
            counter_backpressure_cycle <= '0;
            counter_service_request_record <= '0;
            counter_service_output_beat <= '0;
            counter_service_backpressure_cycle <= '0;
            counter_service_invalidation_delta <= '0;
            counter_zero_latency_sample <= '0;
            counter_output_latency_owner <= '0;
            counter_output_latency_value <= '0;
            capture_active <= 1'b0;
            drop_active <= 1'b0;
            capture_route <= '0;
            capture_route_owner <= '0;
            capture_service <= '0;
            capture_generation <= '0;
            capture_beat <= '0;
            bypass_active <= 1'b0;
            bypass_route <= '0;
            bypass_route_owner <= '0;
            bypass_service <= '0;
            bypass_generation <= '0;
            output_active <= '0;
            output_route <= '0;
            output_route_read_owner <= '0;
            output_generation <= '0;
            output_beat <= '0;
            output_enqueue_cycle <= '0;
            output_latency_sampled <= '0;
            for (int service = 0; service < SERVICE_SLOTS; service++)
                round_robin_cursor[service] <= LAST_ROUTE;
        end else begin
            // Telemetry crosses one register before the wide counters so
            // scheduler output selection cannot enter their carry enables.
            counter_enqueue_record <= telemetry_enqueue_record;
            counter_dequeue_record <= telemetry_dequeue_record;
            counter_backpressure_cycle <= telemetry_backpressure_cycle;
            counter_service_request_record <= telemetry_service_request_record;
            counter_service_output_beat <= telemetry_service_output_beat;
            counter_service_backpressure_cycle <=
                telemetry_service_backpressure_cycle;
            counter_service_invalidation_delta <=
                telemetry_service_invalidation_delta;
            counter_zero_latency_sample <= telemetry_zero_latency_sample;
            counter_output_latency_owner <= telemetry_output_latency_owner;
            counter_output_latency_value <= telemetry_output_latency_value;

            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                occupancy[route] <= occupancy_next[route];
                head_valid[route] <= head_valid_next[route];
                if (dequeue_record[route] && head_valid_next[route]) begin
                    if (occupancy[route] == QUEUE_COUNT_W'(1) &&
                        enqueue_record[route]) begin
                        head_service[route] <= enqueue_service[route];
                        head_generation[route] <= enqueue_generation[route];
                        head_enqueue_cycle[route] <= telemetry_cycle;
                    end else begin
                        head_service[route] <= queue_service[route][
                            next_queue_index(queue_head[route])];
                        head_generation[route] <= queue_generation[route][
                            next_queue_index(queue_head[route])];
                        head_enqueue_cycle[route] <= queue_enqueue_cycle[route][
                            next_queue_index(queue_head[route])];
                    end
                end else if (!head_valid[route] && enqueue_record[route]) begin
                    head_service[route] <= enqueue_service[route];
                    head_generation[route] <= enqueue_generation[route];
                    head_enqueue_cycle[route] <= telemetry_cycle;
                end
                if (dequeue_record[route])
                    initial_prefetch_pending[route] <= head_valid_next[route];
                else if (initial_prefetch_pending[route] &&
                         memory_read_enable[route] &&
                         !memory_read_continuation[route])
                    initial_prefetch_pending[route] <= 1'b0;
                else if (!head_valid[route] && head_valid_next[route])
                    initial_prefetch_pending[route] <= 1'b1;
                // Observe every committed occupancy before replacing it, so
                // a following dequeue cannot hide the preceding cycle's peak.
                if (32'(occupancy[route]) >
                    route_high_water_occupancy[route])
                    route_high_water_occupancy[route] <=
                        32'(occupancy[route]);
                if (counter_enqueue_record[route] &&
                    !(&route_enqueued_records[route]))
                    route_enqueued_records[route] <=
                        route_enqueued_records[route] + 1'b1;
                if (counter_dequeue_record[route] &&
                    !(&route_dequeued_records[route]))
                    route_dequeued_records[route] <=
                        route_dequeued_records[route] + 1'b1;
                if (counter_backpressure_cycle[route] &&
                    !(&route_backpressure_cycles[route]))
                    route_backpressure_cycles[route] <=
                        route_backpressure_cycles[route] + 1'b1;
                if (counter_latency_sample[route])
                    record_queue_latency(
                        ROUTE_INDEX_W'(route), counter_latency_value[route]);
                if (dequeue_record[route])
                    queue_head[route] <= next_queue_index(queue_head[route]);
                if (enqueue_record[route])
                    queue_tail[route] <= next_queue_index(queue_tail[route]);
            end

            if (bypass_active &&
                bypass_generation != service_generation[bypass_service]) begin
                bypass_active <= 1'b0;
                bypass_route_owner <= '0;
            end

            if (s_tvalid && s_tready) begin
                if (drop_active) begin
                    if (s_tlast)
                        drop_active <= 1'b0;
                end else if (capture_active) begin
                    if (s_tlast) begin
                        capture_active <= 1'b0;
                        capture_route_owner <= '0;
                        capture_beat <= '0;
                    end else begin
                        capture_beat <= capture_beat + 1'b1;
                    end
                end else if (bypass_active) begin
                    if (s_tlast) begin
                        bypass_active <= 1'b0;
                        bypass_route_owner <= '0;
                        round_robin_cursor[bypass_service] <= bypass_route;
                    end
                end else if (s_service_generation !=
                             service_generation[input_service]) begin
                    if (!s_tlast)
                        drop_active <= 1'b1;
                end else if (input_shared) begin
                    queue_service[input_route][queue_tail[input_route]] <= input_service;
                    queue_generation[input_route][queue_tail[input_route]] <=
                        s_service_generation;
                    if (!s_tlast) begin
                        capture_active <= 1'b1;
                        capture_route <= input_route;
                        capture_route_owner <= input_route_select;
                        capture_service <= input_service;
                        capture_generation <= s_service_generation;
                        capture_beat <= 1;
                    end
                end else if (!s_tlast) begin
                    bypass_active <= 1'b1;
                    bypass_route <= input_route;
                    bypass_route_owner <= input_route_select;
                    bypass_service <= input_service;
                    bypass_generation <= s_service_generation;
                end else begin
                    round_robin_cursor[input_service] <= input_route;
                end
            end

            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                if (counter_service_request_record[service])
                    service_request_records[service] <= saturating_add(
                        service_request_records[service], 64'd1);
                if (counter_service_output_beat[service])
                    service_output_beats[service] <= saturating_add(
                        service_output_beats[service], 64'd1);
                if (counter_service_backpressure_cycle[service])
                    service_backpressure_cycles[service] <= saturating_add(
                        service_backpressure_cycles[service], 64'd1);
                if (counter_service_invalidation_delta[service] != 0)
                    service_invalidated_records[service] <= saturating_add(
                        service_invalidated_records[service],
                        counter_service_invalidation_delta[service]);
                if (output_active[service]) begin
                    if (output_generation[service] !=
                        service_generation[service]) begin
                        output_active[service] <= 1'b0;
                        output_route_read_owner[service] <= '0;
                        output_beat[service] <= '0;
                        output_latency_sampled[service] <= 1'b0;
                    end else if (m_tvalid[service] && m_tready[service]) begin
                        if (!output_latency_sampled[service])
                            output_latency_sampled[service] <= 1'b1;
                        if (m_tlast[service]) begin
                            output_active[service] <= 1'b0;
                            output_route_read_owner[service] <= '0;
                            output_beat[service] <= '0;
                            output_latency_sampled[service] <= 1'b0;
                            round_robin_cursor[service] <= output_route[service];
                        end else begin
                            output_beat[service] <= output_beat[service] + 1'b1;
                        end
                    end
                end else if (service_shared[service] &&
                             service_available[service] &&
                             candidate_valid[service]) begin
                    output_active[service] <= 1'b1;
                    output_route[service] <= candidate_route[service];
                    output_route_read_owner[service] <=
                        candidate_route_owner[service];
                    output_generation[service] <= candidate_generation[service];
                    output_beat[service] <= '0;
                    output_enqueue_cycle[service] <=
                        candidate_enqueue_cycle[service];
                    output_latency_sampled[service] <= 1'b0;
                end
            end
        end
    end

    initial begin
        if (DATA_W < 8 || DATA_W % 8 != 0)
            $fatal(1, "DATA_W must be a positive byte multiple");
        if (KEEP_W != DATA_W / 8)
            $fatal(1, "KEEP_W must match DATA_W");
        if (ROUTE_SLOTS < 1 || SERVICE_SLOTS < 1)
            $fatal(1, "scheduler slot counts must be positive");
        if (QUEUE_DEPTH < 1 || MAX_RECORD_BEATS < 1)
            $fatal(1, "scheduler storage bounds must be positive");
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && capture_active && s_tvalid && s_tready &&
            !s_tlast && capture_beat == LAST_BEAT)
            $fatal(1, "record exceeds scheduler beat capacity");
        if (aresetn && bypass_active && s_tvalid && s_tready &&
            (s_route_slot != 32'(bypass_route) ||
             s_service_slot != 32'(bypass_service)))
            $fatal(1, "bypass metadata changed within a record");
        if (aresetn && !flush) begin
            if (capture_active &&
                (!$onehot(capture_route_owner) ||
                 !capture_route_owner[capture_route]))
                $fatal(1, "scheduler capture route owner diverged");
            if (!capture_active && capture_route_owner != '0)
                $fatal(1, "inactive scheduler retained capture route owner");
            if (bypass_active &&
                (!$onehot(bypass_route_owner) ||
                 !bypass_route_owner[bypass_route]))
                $fatal(1, "scheduler bypass route owner diverged");
            if (!bypass_active && bypass_route_owner != '0)
                $fatal(1, "inactive scheduler retained bypass route owner");
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                if (head_valid[route] != (occupancy[route] != 0))
                    $fatal(1, "scheduler route head validity diverged");
            end
            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                if (candidate_valid[service] &&
                    (!$onehot(candidate_route_owner[service]) ||
                     !candidate_route_owner[service]
                         [candidate_route[service]]))
                    $fatal(1, "scheduler candidate route owner diverged");
                if (!candidate_valid[service] &&
                    candidate_route_owner[service] != '0)
                    $fatal(1, "invalid scheduler candidate retained an owner");
                if (output_active[service] &&
                    (!$onehot(output_route_read_owner[service]) ||
                     !output_route_read_owner[service]
                         [output_route[service]] ||
                     output_generation[service] !=
                         head_generation[output_route[service]]))
                    $fatal(1, "scheduler selected output metadata diverged");
                if (!output_active[service] &&
                    output_route_read_owner[service] != '0)
                    $fatal(1, "inactive scheduler retained route-read owner");
                for (int route = 0; route < ROUTE_SLOTS; route++) begin
                    if (initial_prefetch_pending[route] &&
                        output_route_read_owner[service][route])
                        $fatal(1, "scheduler initial and continuation reads overlap");
                end
            end
        end
    end
`endif
endmodule
