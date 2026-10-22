`timescale 1ns / 1ps

// A two-entry registered boundary prevents scheduler arbitration, latency, and
// queue state from reaching the application AXI-stream register slice.
// Enqueues are admitted for the current generation, never a speculative future
// owner. Generation mutations publish generation_changed on that same edge.
// Preserve the physical queue boundary: shared accounting must not be absorbed
// into independently placed per-service payload banks.
(* keep_hierarchy = "yes" *)
module qshell_scheduler_output_queue #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int ROUTE_W = 1,
    parameter int ROUTE_COUNT = 2 ** ROUTE_W,
    parameter bit PASSTHROUGH_QUEUE = 1'b0
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic              passthrough_flush,
    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    input  logic              s_passthrough,
    output logic              s_tready,
    output logic              record_ready,
    output logic              passthrough_ready,
    input  logic [ROUTE_W-1:0] s_route,
    input  logic [31:0]       s_generation,
    input  logic              s_first,
    input  logic [63:0]       s_enqueue_cycle,
    input  logic              service_available,
    input  logic              passthrough_enable,
    input  logic [31:0]       service_generation,
    input  logic              generation_changed,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready,
    output logic              record_complete,
    output logic              record_delivered,
    output logic              retirement_event_valid,
    output logic [ROUTE_W-1:0] retirement_event_route,
    output logic [ROUTE_COUNT-1:0] retirement_routes,
    output logic [ROUTE_W-1:0] completed_route,
    output logic              delivered_beat,
    output logic              first_delivered,
    output logic [63:0]       delivered_enqueue_cycle,
    output logic              backpressured,
    output logic              idle
);
    initial begin
        if (ROUTE_W < 1 || ROUTE_COUNT < 1 || $clog2(ROUTE_COUNT) > ROUTE_W)
            $fatal(1, "output queue route count does not fit its route identifier");
    end

    // Spell out both slots instead of using an indexed array. Vivado mapped
    // the original two-entry boundary into LUTRAM, recreating a route and
    // generation cone at the application boundary. These banks are explicit
    // flip-flop stages by construction.
    logic [DATA_W-1:0] data_slot0;
    logic [DATA_W-1:0] data_slot1;
    logic [KEEP_W-1:0] keep_slot0;
    logic [KEEP_W-1:0] keep_slot1;
    logic last_slot0;
    logic last_slot1;
    logic [ROUTE_W-1:0] route_slot0;
    logic [ROUTE_W-1:0] route_slot1;
    logic authorized_slot0;
    logic authorized_slot1;
    logic first_slot0;
    logic first_slot1;
    logic passthrough_slot0;
    logic passthrough_slot1;
    logic head_passthrough;
    logic [63:0] enqueue_cycle_slot0;
    logic [63:0] enqueue_cycle_slot1;
    logic read_pointer;
    logic write_pointer;
    logic [1:0] count;
    logic push;
    logic pop;
    logic drop;
    logic head_authorized;
    logic input_record_active;
    logic completed_record_pending;
    logic queue_flush;

    // Keep mode-specific and global invalidation composition inside this
    // preserved queue boundary; parent-level glue can otherwise span SLRs.
    assign queue_flush = flush ||
                         (PASSTHROUGH_QUEUE && passthrough_flush);

    always_comb begin
        if (read_pointer) begin
            m_tdata = data_slot1;
            m_tkeep = keep_slot1;
            m_tlast = last_slot1;
            completed_route = route_slot1;
            delivered_enqueue_cycle = enqueue_cycle_slot1;
            head_authorized = authorized_slot1 && !generation_changed;
            head_passthrough = passthrough_slot1;
        end else begin
            m_tdata = data_slot0;
            m_tkeep = keep_slot0;
            m_tlast = last_slot0;
            completed_route = route_slot0;
            delivered_enqueue_cycle = enqueue_cycle_slot0;
            head_authorized = authorized_slot0 && !generation_changed;
            head_passthrough = passthrough_slot0;
        end
        m_tvalid = count != 0 && head_authorized &&
                   (head_passthrough ? passthrough_enable : service_available);
        drop = count != 0 && !head_authorized;
        // Upstream readiness depends only on registered local capacity and
        // local invalidation. Application ready cannot reach scheduler BRAM
        // controls. A queue that was completely full incurs one refill bubble
        // after release; ordinary simultaneous push/pop remains one beat/cycle.
        record_ready = count != 2 &&
                       (input_record_active || !completed_record_pending);
        passthrough_ready = count != 2;
        s_tready = s_passthrough ? passthrough_ready : record_ready;
        push = s_tvalid && s_tready;
        pop = drop || (m_tvalid && m_tready);
        record_complete = pop && m_tlast && !head_passthrough;
        record_delivered = m_tvalid && m_tready && m_tlast && !head_passthrough;
        delivered_beat = m_tvalid && m_tready && !head_passthrough;
        first_delivered = delivered_beat &&
                          (read_pointer ? first_slot1 : first_slot0);
        backpressured = m_tvalid && !m_tready && !head_passthrough;
        idle = count == 0;
    end

    // Authorization is captured at admission. The owner publishes mutations on
    // the same edge as its generation, so stale offers disappear immediately.
    // New admissions override clearing only for their newly owned free bank.
    always_ff @(posedge aclk) begin
        if (!aresetn || queue_flush) begin
            authorized_slot0 <= 1'b0;
            authorized_slot1 <= 1'b0;
        end else begin
            if (generation_changed) begin
                authorized_slot0 <= 1'b0;
                authorized_slot1 <= 1'b0;
            end
            if (push) begin
                // The scheduler admits only current-generation tuples; the
                // executable contract below checks every accepted transfer.
                if (write_pointer)
                    authorized_slot1 <= 1'b1;
                else
                    authorized_slot0 <= 1'b1;
            end
        end
    end

`ifndef SYNTHESIS
    logic [31:0] reference_generation0, reference_generation1;
    always_ff @(posedge aclk) begin
        if (!aresetn || queue_flush) begin
            reference_generation0 <= '0;
            reference_generation1 <= '0;
        end else begin
            if (count != 0)
                assert (head_authorized ==
                    ((read_pointer ? reference_generation1 : reference_generation0) == service_generation))
                    else $fatal(1, "cached queue authorization differs from generation ownership");
            if (push) begin
                assert (s_generation == service_generation)
                    else $fatal(1, "output queue admitted a non-current generation");
                if (write_pointer) reference_generation1 <= s_generation;
                else reference_generation0 <= s_generation;
            end
        end
    end
`endif

    // Retain the completed owner locally before updating shared accounting.
    always_ff @(posedge aclk) begin
        if (!aresetn || queue_flush) begin
            retirement_event_valid <= 1'b0;
            retirement_routes <= '0;
        end else begin
            retirement_event_valid <= record_complete;
            if (record_complete) retirement_event_route <= completed_route;
            // Decode locally before the accounting event crosses regions.
            for (int route = 0; route < ROUTE_COUNT; route++)
                retirement_routes[route] <= record_complete &&
                    completed_route == ROUTE_W'(route);
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || queue_flush) begin
            read_pointer <= 1'b0;
            write_pointer <= 1'b0;
            count <= '0;
            input_record_active <= 1'b0;
            completed_record_pending <= 1'b0;
        end else begin
            // Only the free slot may change without a transfer. Keep the wide
            // data-bank enable local to registered capacity; authorization and
            // input valid advance ownership below, not every payload bit.
            if (count != 2) begin
                if (write_pointer) begin
                    data_slot1 <= s_tdata;
                    keep_slot1 <= s_tkeep;
                    last_slot1 <= s_tlast;
                    route_slot1 <= s_route;
                    first_slot1 <= s_first;
                    passthrough_slot1 <= s_passthrough;
                    enqueue_cycle_slot1 <= s_enqueue_cycle;
                end else begin
                    data_slot0 <= s_tdata;
                    keep_slot0 <= s_tkeep;
                    last_slot0 <= s_tlast;
                    route_slot0 <= s_route;
                    first_slot0 <= s_first;
                    passthrough_slot0 <= s_passthrough;
                    enqueue_cycle_slot0 <= s_enqueue_cycle;
                end
            end
            if (push) begin
                write_pointer <= !write_pointer;
                input_record_active <= !s_tlast;
            end
            if (pop)
                read_pointer <= !read_pointer;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
            case ({push && s_tlast && !s_passthrough,
                   pop && m_tlast && !head_passthrough})
                2'b10: completed_record_pending <= 1'b1;
                2'b01: completed_record_pending <= 1'b0;
                default: completed_record_pending <=
                    completed_record_pending;
            endcase
        end
    end
endmodule

// The source selector is colocated with its output queue, independently of
// scheduler arbitration. It adds no storage or handshake latency.
(* keep_hierarchy = "yes" *)
module qshell_output_source_mux #(parameter int WIDTH = 1) (
    input logic legacy_enable,
    input logic record_active,
    input logic [WIDTH-1:0] record_payload,
    input logic record_valid,
    input logic [WIDTH-1:0] legacy_payload,
    input logic legacy_valid,
    output logic [WIDTH-1:0] payload,
    output logic valid,
    output logic passthrough
);
    always_comb begin
        payload = record_payload;
        valid = record_valid;
        passthrough = 1'b0;
        if (legacy_enable && !record_active) begin
            payload = legacy_payload;
            valid = legacy_valid;
            passthrough = 1'b1;
        end
    end
endmodule

(* keep_hierarchy = "yes" *)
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
    input  logic [SERVICE_SLOTS-1:0]                  delivery_available,
    input  logic [SERVICE_SLOTS-1:0][31:0]            service_generation,
    input  logic [SERVICE_SLOTS-1:0]                  service_generation_changed,
    output logic [ROUTE_SLOTS-1:0][31:0]              route_occupancy,
    output logic [ROUTE_SLOTS-1:0]                    route_idle,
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
    output logic                                      continuation_ready,

    output logic [SERVICE_SLOTS-1:0][DATA_W-1:0]      m_tdata,
    output logic [SERVICE_SLOTS-1:0][KEEP_W-1:0]      m_tkeep,
    output logic [SERVICE_SLOTS-1:0]                  m_tlast,
    output logic [SERVICE_SLOTS-1:0]                  m_tvalid,
    input  logic [SERVICE_SLOTS-1:0]                  m_tready,
    input  logic                                      passthrough_enable,
    input  logic                                      passthrough_flush,
    input  logic [31:0]                               passthrough_generation,
    input  logic [DATA_W-1:0]                         passthrough_tdata,
    input  logic [KEEP_W-1:0]                         passthrough_tkeep,
    input  logic                                      passthrough_tlast,
    input  logic                                      passthrough_tvalid,
    output logic                                      passthrough_tready,
    output logic [SERVICE_SLOTS-1:0]                  output_queue_idle
);
    localparam int ROUTE_INDEX_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS);
    localparam int SERVICE_INDEX_W = SERVICE_SLOTS <= 1 ? 1 : $clog2(SERVICE_SLOTS);
    localparam int QUEUE_INDEX_W = QUEUE_DEPTH <= 1 ? 1 : $clog2(QUEUE_DEPTH);
    localparam int OCCUPANCY_W = $clog2(QUEUE_DEPTH + 1);
    localparam int BUFFERED_OCCUPANCY_W = $clog2(SERVICE_SLOTS + 1);
    localparam int TOTAL_OCCUPANCY_W =
        $clog2(QUEUE_DEPTH + SERVICE_SLOTS + 1);
    localparam int BEAT_INDEX_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    localparam int RECORD_BEAT_W = DATA_W + KEEP_W + 1;
    localparam int ROUTE_MEMORY_DEPTH = QUEUE_DEPTH * MAX_RECORD_BEATS;
    localparam int MEMORY_ADDRESS_W = ROUTE_MEMORY_DEPTH <= 1 ?
                                      1 : $clog2(ROUTE_MEMORY_DEPTH);
    localparam logic [ROUTE_INDEX_W-1:0] LAST_ROUTE = ROUTE_INDEX_W'(ROUTE_SLOTS - 1);
    localparam logic [QUEUE_INDEX_W-1:0] LAST_QUEUE = QUEUE_INDEX_W'(QUEUE_DEPTH - 1);
    localparam logic [BEAT_INDEX_W-1:0] LAST_BEAT = BEAT_INDEX_W'(MAX_RECORD_BEATS - 1);

    logic [SERVICE_SLOTS-1:0][DATA_W-1:0] scheduler_tdata;
    logic [SERVICE_SLOTS-1:0][KEEP_W-1:0] scheduler_tkeep;
    logic [SERVICE_SLOTS-1:0] scheduler_tlast;
    logic [SERVICE_SLOTS-1:0] scheduler_tvalid;
    logic [SERVICE_SLOTS-1:0] scheduler_tready;
    logic [SERVICE_SLOTS-1:0] output_queue_s_tvalid;
    logic [SERVICE_SLOTS-1:0] output_queue_s_tready;
    logic [SERVICE_SLOTS-1:0] output_queue_record_ready;
    logic [SERVICE_SLOTS-1:0] output_queue_passthrough_ready;
    logic [ROUTE_SLOTS-1:0][31:0] retained_high_water;
    logic [SERVICE_SLOTS-1:0] output_queue_s_passthrough;
    logic [SERVICE_SLOTS-1:0][DATA_W-1:0] output_queue_s_tdata;
    logic [SERVICE_SLOTS-1:0][KEEP_W-1:0] output_queue_s_tkeep;
    logic [SERVICE_SLOTS-1:0] output_queue_s_tlast;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_queue_s_route;
    logic [SERVICE_SLOTS-1:0][31:0] output_queue_s_generation;
    logic [SERVICE_SLOTS-1:0] output_queue_s_first;
    logic [SERVICE_SLOTS-1:0][63:0] output_queue_s_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] scheduler_route;
    logic [SERVICE_SLOTS-1:0][31:0] scheduler_generation;

    logic                                      incoming_memory_write_valid;
    logic [ROUTE_INDEX_W-1:0]                  incoming_memory_write_route;
    logic [MEMORY_ADDRESS_W-1:0]               incoming_memory_write_address;
    logic [RECORD_BEAT_W-1:0]                  incoming_memory_write_data;
    logic                                      memory_write_enable;
    logic [ROUTE_INDEX_W-1:0]                  memory_write_route;
    logic [MEMORY_ADDRESS_W-1:0]               memory_write_address;
    logic [RECORD_BEAT_W-1:0]                  memory_write_data;
    logic [ROUTE_SLOTS-1:0]                    memory_read_enable;
    logic [ROUTE_SLOTS-1:0][MEMORY_ADDRESS_W-1:0]
                                               memory_read_address;
    logic [ROUTE_SLOTS-1:0][RECORD_BEAT_W-1:0] memory_read_data;
    logic [SERVICE_INDEX_W-1:0] queue_service [ROUTE_SLOTS][QUEUE_DEPTH];
    logic [31:0] queue_generation [ROUTE_SLOTS][QUEUE_DEPTH];
    logic [63:0] queue_enqueue_cycle [ROUTE_SLOTS][QUEUE_DEPTH];

    logic [ROUTE_SLOTS-1:0][QUEUE_INDEX_W-1:0] queue_head;
    logic [ROUTE_SLOTS-1:0][QUEUE_INDEX_W-1:0] queue_tail;
    logic [ROUTE_SLOTS-1:0][OCCUPANCY_W-1:0] occupancy;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0]
                                               buffered_occupancy;
    logic [ROUTE_SLOTS-1:0][TOTAL_OCCUPANCY_W-1:0]
                                               total_occupancy;

    logic [ROUTE_SLOTS-1:0][TOTAL_OCCUPANCY_W-1:0] admission_limit;
    logic [ROUTE_SLOTS-1:0] route_has_capacity;
    // Compute local admission thresholds before selecting with remote releases.
    (* keep = "true" *)
    logic [ROUTE_SLOTS-1:0][SERVICE_SLOTS:0] admission_by_release;

    logic capture_active;
    logic drop_active;
    logic [ROUTE_INDEX_W-1:0] capture_route;
    logic [BEAT_INDEX_W-1:0] capture_beat;

    logic bypass_active;
    logic [ROUTE_INDEX_W-1:0] bypass_route;
    logic [SERVICE_INDEX_W-1:0] bypass_service;
    logic [31:0] bypass_generation;

    logic [SERVICE_SLOTS-1:0] output_active;
    // This is the registered arbitration-to-BRAM boundary. Preserve it so
    // synthesis cannot forward-retime route selection through the output
    // queue and back into BRAM address/enable logic.
    (* keep = "true", dont_touch = "true" *)
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_route;
    logic [SERVICE_SLOTS-1:0][31:0] output_generation;
    logic [SERVICE_SLOTS-1:0][BEAT_INDEX_W-1:0] output_beat;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] round_robin_cursor;
    logic [SERVICE_SLOTS-1:0][63:0] output_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0] output_latency_sampled;
    logic [SERVICE_SLOTS-1:0] candidate_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] candidate_route;
    logic [SERVICE_SLOTS-1:0] candidate_pending;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] pending_candidate_route;
    logic [SERVICE_SLOTS-1:0] output_queue_record_complete;
    logic [SERVICE_SLOTS-1:0] output_queue_record_delivered;
    logic [SERVICE_SLOTS-1:0] output_queue_retirement_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_queue_retirement_route;
    logic [SERVICE_SLOTS-1:0][ROUTE_SLOTS-1:0] output_queue_retirement_routes;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0] buffered_enqueued_pending;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0] buffered_retired_pending;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_queue_completed_route;
    logic [SERVICE_SLOTS-1:0] output_queue_delivered_beat;
    logic [SERVICE_SLOTS-1:0] output_queue_first_delivered;
    logic [SERVICE_SLOTS-1:0][63:0] output_queue_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0] output_queue_backpressured;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0]
                                               buffered_record_complete;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0]
                                               buffered_record_enqueued;
    logic enqueue_commit_valid;
    logic [ROUTE_INDEX_W-1:0] enqueue_commit_route;
    logic [SERVICE_INDEX_W-1:0] enqueue_commit_service;
    logic [ROUTE_SLOTS-1:0] enqueue_record;
    logic [ROUTE_SLOTS-1:0] dequeue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_enqueue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_dequeue_record;
    logic [ROUTE_SLOTS-1:0] telemetry_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0] telemetry_service_request_record;
    logic [SERVICE_SLOTS-1:0] telemetry_service_output_beat;
    logic [SERVICE_SLOTS-1:0] telemetry_service_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0][63:0] telemetry_service_invalidation_delta;
    logic [ROUTE_SLOTS-1:0] counter_enqueue_record;
    logic [ROUTE_SLOTS-1:0] counter_dequeue_record;
    logic [ROUTE_SLOTS-1:0] counter_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0] counter_service_request_record;
    logic [SERVICE_SLOTS-1:0] counter_service_output_beat;
    logic [SERVICE_SLOTS-1:0] counter_service_backpressure_cycle;
    logic [SERVICE_SLOTS-1:0][63:0] counter_service_invalidation_delta;
    logic [ROUTE_SLOTS-1:0] stale_head;
    // Preserve the local telemetry command boundary; otherwise retiming can
    // absorb occupancy and timestamp arithmetic into these registers' control
    // pins and couple it back into scheduler state.
    (* keep = "true", dont_touch = "true" *)
    logic [ROUTE_SLOTS-1:0] route_latency_event_valid;
    (* keep = "true", dont_touch = "true" *)
    logic [ROUTE_SLOTS-1:0][63:0] route_latency_event_value;
    logic [SERVICE_SLOTS-1:0] latency_command_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] latency_command_route;
    logic [SERVICE_SLOTS-1:0][63:0] latency_command_start;
    logic [SERVICE_SLOTS-1:0][63:0] latency_command_finish;

    logic input_route_valid;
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

    function automatic logic [63:0] saturating_add(
        input logic [63:0] value,
        input logic [63:0] delta
    );
        logic [64:0] extended_sum;
        begin
            extended_sum = {1'b0, value} + {1'b0, delta};
            saturating_add = extended_sum[64] ? {64{1'b1}} :
                             extended_sum[63:0];
        end
    endfunction

    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : route_latency_statistics
        qshell_latency_statistics #(
            .SLOTS(1),
            .INDEX_W(1),
            .VALUE_W(64)
        ) inst_statistics (
            .aclk(aclk),
            .aresetn(aresetn),
            .clear(flush),
            .event_valid(route_latency_event_valid[route]),
            .event_index(1'b0),
            .event_value(route_latency_event_value[route]),
            .samples(route_queue_latency_samples[route]),
            .minimum(route_queue_latency_minimum[route]),
            .maximum(route_queue_latency_maximum[route]),
            .total(route_queue_latency_total[route])
        );
    end

    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : route_payload_storage
        (* ram_style = "block" *)
        logic [RECORD_BEAT_W-1:0] memory [0:ROUTE_MEMORY_DEPTH-1];

        always_ff @(posedge aclk) begin
            if (memory_write_enable &&
                memory_write_route == ROUTE_INDEX_W'(route))
                memory[memory_write_address] <= memory_write_data;
            if (memory_read_enable[route])
                memory_read_data[route] <= memory[memory_read_address[route]];
        end
    end

    always_comb begin : input_metadata
        input_route_valid = s_route_slot < ROUTE_SLOTS;
        input_service_valid = s_service_slot < SERVICE_SLOTS;
        input_route = s_route_slot[ROUTE_INDEX_W-1:0];
        input_service = s_service_slot[SERVICE_INDEX_W-1:0];
        // Every admitted record crosses the bounded complete-record queue.
        // This removes the dedicated combinational bypass across the
        // reconfigurable application boundary. Service policy still controls
        // admission, but no payload is exposed before the complete record is
        // resident.
        input_shared = input_service_valid;
    end

    always_comb begin : select_candidates
        candidate_valid = '0;
        candidate_route = '0;
        stale_head = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (occupancy[route] != 0 &&
                queue_generation[route][queue_head[route]] !=
                    service_generation[queue_service[route][queue_head[route]]])
                stale_head[route] = 1'b1;
        end
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            for (int offset = 1; offset <= ROUTE_SLOTS; offset++) begin
                int route;
                route = int'(round_robin_cursor[service]) + offset;
                if (route >= ROUTE_SLOTS)
                    route = route - ROUTE_SLOTS;
                if (!candidate_valid[service] && occupancy[route] != 0 &&
                    !stale_head[route] &&
                    queue_service[route][queue_head[route]] ==
                        SERVICE_INDEX_W'(service)) begin
                    candidate_valid[service] = 1'b1;
                    candidate_route[service] = route[ROUTE_INDEX_W-1:0];
                end
            end
        end
    end

    always_comb begin : stream_outputs
        // Complete-record admission reserves storage before accepting the
        // first beat. Continuations then drain from registered capture/drop
        // ownership without repeating service or capacity qualification.
        continuation_ready = capture_active || drop_active;
        s_tready = 1'b0;
        scheduler_tdata = '0;
        scheduler_tkeep = '0;
        scheduler_tlast = '0;
        scheduler_tvalid = '0;
        scheduler_route = '0;
        scheduler_generation = '0;
        route_occupancy = '0;
        route_idle = '1;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            // Pending registered events preserve the exact visible count while
            // the committed state is updated from local event registers.
            logic [TOTAL_OCCUPANCY_W:0] buffered_effective;
            logic [BUFFERED_OCCUPANCY_W:0] buffered_pending_sum;
            logic [TOTAL_OCCUPANCY_W+1:0] charged_count;
            buffered_pending_sum =
                {1'b0, BUFFERED_OCCUPANCY_W'(buffered_occupancy[route])} +
                {1'b0, buffered_enqueued_pending[route]};
            buffered_effective =
                {1'b0, TOTAL_OCCUPANCY_W'(buffered_occupancy[route])} +
                {1'b0, TOTAL_OCCUPANCY_W'(buffered_enqueued_pending[route])} -
                {1'b0, TOTAL_OCCUPANCY_W'(buffered_retired_pending[route])};
            // The accepted final beat has already reserved its slot while
            // enqueue_commit_valid crosses the local accounting boundary.
            total_occupancy[route] =
                TOTAL_OCCUPANCY_W'(occupancy[route]) +
                TOTAL_OCCUPANCY_W'(buffered_effective) +
                TOTAL_OCCUPANCY_W'(enqueue_commit_valid &&
                    enqueue_commit_route == ROUTE_INDEX_W'(route));
            route_occupancy[route] = 32'(total_occupancy[route]);
            // A snapshot must not report a high-water mark below a freshly
            // charged occupancy while the retained maximum catches up.
            route_high_water_occupancy[route] =
                retained_high_water[route] > 32'(total_occupancy[route]) ?
                retained_high_water[route] : 32'(total_occupancy[route]);
            // Clamp before narrowing, then compare occupancy within each bank.
            admission_limit[route] = route_queue_limit[route] >= 32'(QUEUE_DEPTH) ?
                TOTAL_OCCUPANCY_W'(QUEUE_DEPTH) :
                TOTAL_OCCUPANCY_W'(route_queue_limit[route]);
            // Precompute every bounded release outcome from core-local state.
            // The arriving retirement count selects a result without entering
            // the admission arithmetic. Widen operands to avoid modular tests.
            charged_count = (TOTAL_OCCUPANCY_W+2)'(occupancy[route]) +
                (TOTAL_OCCUPANCY_W+2)'(buffered_occupancy[route]) +
                (TOTAL_OCCUPANCY_W+2)'(buffered_enqueued_pending[route]) +
                (TOTAL_OCCUPANCY_W+2)'(enqueue_commit_valid &&
                    enqueue_commit_route == ROUTE_INDEX_W'(route));
            for (int releases = 0; releases <= SERVICE_SLOTS; releases++)
                admission_by_release[route][releases] = charged_count <
                    ((TOTAL_OCCUPANCY_W+2)'(admission_limit[route]) +
                     (TOTAL_OCCUPANCY_W+2)'(releases));
            route_has_capacity[route] =
                admission_by_release[route][buffered_retired_pending[route]];
            if (occupancy[route] != 0 ||
                (enqueue_commit_valid &&
                 enqueue_commit_route == ROUTE_INDEX_W'(route)) ||
                buffered_pending_sum !=
                    {1'b0, buffered_retired_pending[route]} ||
                (capture_active && capture_route == ROUTE_INDEX_W'(route)) ||
                (bypass_active && bypass_route == ROUTE_INDEX_W'(route)))
                route_idle[route] = 1'b0;
            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                if (output_active[service] &&
                    output_route[service] == ROUTE_INDEX_W'(route))
                    route_idle[route] = 1'b0;
            end
        end

        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            // Invalid payload is unobservable. Do not put lifecycle/generation
            // qualification in the wide data mux as well as the valid path.
            scheduler_tdata[service] = memory_read_data[output_route[service]]
                [DATA_W-1:0];
            scheduler_tkeep[service] = memory_read_data[output_route[service]]
                [DATA_W +: KEEP_W];
            scheduler_tlast[service] = memory_read_data[output_route[service]]
                [RECORD_BEAT_W-1];
            scheduler_route[service] = output_route[service];
            scheduler_generation[service] = output_generation[service];
            scheduler_tvalid[service] = output_active[service] &&
                service_available[service] &&
                output_generation[service] == service_generation[service];
        end

        // Choose the payload independently of admission. An inactive stored
        // output has no valid payload to preserve; invalid or shared incoming
        // records may therefore drive its data pins without being accepted.
        // Lifecycle/generation qualification remains solely on valid/ready.
        if (!capture_active && !drop_active) begin
            if (bypass_active) begin
                scheduler_tdata[bypass_service] = s_tdata;
                scheduler_tkeep[bypass_service] = s_tkeep;
                scheduler_tlast[bypass_service] = s_tlast;
                scheduler_route[bypass_service] = bypass_route;
                scheduler_generation[bypass_service] = bypass_generation;
            end else if (input_service_valid && !output_active[input_service]) begin
                scheduler_tdata[input_service] = s_tdata;
                scheduler_tkeep[input_service] = s_tkeep;
                scheduler_tlast[input_service] = s_tlast;
                scheduler_route[input_service] = input_route;
                scheduler_generation[input_service] = s_service_generation;
            end
        end

        if (capture_active || drop_active) begin
            s_tready = 1'b1;
        end else if (bypass_active) begin
            scheduler_tvalid[bypass_service] = s_tvalid &&
                                       service_available[bypass_service] &&
                                       bypass_generation ==
                                           service_generation[bypass_service];
            s_tready = scheduler_tready[bypass_service] &&
                       service_available[bypass_service] &&
                       bypass_generation == service_generation[bypass_service];
        end else if (input_route_valid && input_service_valid &&
                     route_enabled[input_route] &&
                     service_available[input_service]) begin
            if (s_service_generation != service_generation[input_service]) begin
                s_tready = 1'b1;
            end else if (input_shared) begin
                s_tready = route_has_capacity[input_route];
            end else if (!output_active[input_service]) begin
                scheduler_tvalid[input_service] = s_tvalid;
                s_tready = scheduler_tready[input_service];
            end
        end
    end

    always_ff @(posedge aclk) begin : register_memory_write_command
        if (!aresetn || flush) begin
            memory_write_enable <= 1'b0;
        end else begin
            memory_write_enable <= incoming_memory_write_valid;
            // The write-enable token qualifies the registered tuple at RAM.
            // Capturing an invalid tuple cannot write storage, and avoids a
            // global admission/occupancy enable on the wide payload bank.
            memory_write_route <= incoming_memory_write_route;
            memory_write_address <= incoming_memory_write_address;
            memory_write_data <= incoming_memory_write_data;
        end
    end

    always_comb begin : memory_controls
        incoming_memory_write_valid = 1'b0;
        incoming_memory_write_route = '0;
        incoming_memory_write_address = '0;
        incoming_memory_write_data = {s_tlast, s_tkeep, s_tdata};
        memory_read_enable = '0;
        memory_read_address = '0;

        if (s_tvalid && s_tready && !drop_active) begin
            if (capture_active) begin
                incoming_memory_write_valid = 1'b1;
                incoming_memory_write_route = capture_route;
                incoming_memory_write_address = queue_address(
                    queue_tail[capture_route], capture_beat);
            end else if (!bypass_active && input_route_valid &&
                         input_service_valid && input_shared &&
                         s_service_generation ==
                             service_generation[input_service]) begin
                incoming_memory_write_valid = 1'b1;
                incoming_memory_write_route = input_route;
                incoming_memory_write_address = queue_address(
                    queue_tail[input_route], '0);
            end
        end

        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            if (output_active[service]) begin
                // Prefetch depends on local queue capacity and the stored
                // record boundary, not on the 32-bit service-generation
                // authorization compare. A stale/unavailable service may
                // cause one harmless unread prefetch before output_active is
                // cleared, but no unauthorized beat can become valid.
                // Speculatively read the sequential address even for the
                // final beat. The extra read is never exposed after the
                // record completes, and removing the BRAM-output TLAST test
                // keeps one BRAM's data pin from driving another BRAM's
                // address pins while preserving one beat/cycle service.
                // The address belongs to the registered record owner even
                // while stalled. Only the read enable depends on readiness;
                // qualifying the address too couples legacy authorization to
                // the BRAM address arithmetic for an otherwise idle port.
                memory_read_address[output_route[service]] = queue_address(
                    queue_head[output_route[service]],
                    output_beat[service] + 1'b1);
                // An active stored record excludes legacy passthrough. Use
                // its local queue credit directly, rather than carrying the
                // mutually exclusive mode selector into the BRAM enable.
                if (output_queue_record_ready[service] && service_available[service]) begin
                    memory_read_enable[output_route[service]] = 1'b1;
                end
            end else if (candidate_pending[service] &&
                         service_available[service]) begin
                memory_read_enable[pending_candidate_route[service]] = 1'b1;
                memory_read_address[pending_candidate_route[service]] =
                    queue_address(
                        queue_head[pending_candidate_route[service]], '0);
            end
        end
    end

    always_comb begin : registered_retirement_decode
        buffered_retired_pending = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++)
            for (int service = 0; service < SERVICE_SLOTS; service++)
                buffered_retired_pending[route] = buffered_retired_pending[route] +
                    BUFFERED_OCCUPANCY_W'(output_queue_retirement_routes[service][route]);
    end

    always_comb begin : occupancy_events
        enqueue_record = '0;
        dequeue_record = stale_head;
        telemetry_enqueue_record = '0;
        telemetry_dequeue_record = stale_head;
        telemetry_backpressure_cycle = '0;
        telemetry_service_request_record = '0;
        buffered_record_enqueued = '0;
        buffered_record_complete = '0;
        if (enqueue_commit_valid) begin
            enqueue_record[enqueue_commit_route] = 1'b1;
            telemetry_enqueue_record[enqueue_commit_route] = 1'b1;
            telemetry_service_request_record[enqueue_commit_service] = 1'b1;
        end
        telemetry_service_output_beat = '0;
        telemetry_service_backpressure_cycle = '0;
        telemetry_service_invalidation_delta = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (stale_head[route])
                telemetry_service_invalidation_delta[
                    queue_service[route][queue_head[route]]] =
                    telemetry_service_invalidation_delta[
                        queue_service[route][queue_head[route]]] + 1'b1;
        end
        if (bypass_active &&
            bypass_generation != service_generation[bypass_service])
            telemetry_service_invalidation_delta[bypass_service] =
                telemetry_service_invalidation_delta[bypass_service] + 1'b1;
        if (s_tvalid && !s_tready) begin
            if (capture_active)
                telemetry_backpressure_cycle[capture_route] = 1'b1;
            else if (bypass_active)
                telemetry_backpressure_cycle[bypass_route] = 1'b1;
            else if (input_route_valid)
                telemetry_backpressure_cycle[input_route] = 1'b1;
        end
        if (s_tvalid && s_tready && s_tlast && !drop_active) begin
            if (bypass_active) begin
                telemetry_enqueue_record[bypass_route] = 1'b1;
                telemetry_dequeue_record[bypass_route] = 1'b1;
                telemetry_service_request_record[bypass_service] = 1'b1;
            end else if (input_route_valid && input_service_valid &&
                         s_service_generation == service_generation[input_service] &&
                         !input_shared) begin
                telemetry_enqueue_record[input_route] = 1'b1;
                telemetry_dequeue_record[input_route] = 1'b1;
                telemetry_service_request_record[input_service] = 1'b1;
            end
        end
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            telemetry_service_output_beat[service] =
                output_queue_delivered_beat[service];
            telemetry_service_backpressure_cycle[service] =
                output_queue_backpressured[service];
            if (output_active[service] && scheduler_tvalid[service] &&
                scheduler_tready[service] && scheduler_tlast[service]) begin
                dequeue_record[output_route[service]] = 1'b1;
                buffered_record_enqueued[output_route[service]] =
                    buffered_record_enqueued[output_route[service]] + 1'b1;
            end
            if (output_queue_record_complete[service]) begin
                buffered_record_complete[
                    output_queue_completed_route[service]] =
                    buffered_record_complete[
                        output_queue_completed_route[service]] + 1'b1;
                if (output_queue_record_delivered[service]) begin
                    telemetry_dequeue_record[
                        output_queue_completed_route[service]] = 1'b1;
                end else begin
                    telemetry_service_invalidation_delta[service] =
                        telemetry_service_invalidation_delta[service] + 1'b1;
                end
            end
        end
    end

    always_ff @(posedge aclk) begin : scheduler_state
        if (!aresetn || flush) begin
            queue_head <= '0;
            queue_tail <= '0;
            occupancy <= '0;
            buffered_occupancy <= '0;
            buffered_enqueued_pending <= '0;
            retained_high_water <= '0;
            route_enqueued_records <= '0;
            route_dequeued_records <= '0;
            route_backpressure_cycles <= '0;
            service_request_records <= '0;
            service_output_beats <= '0;
            service_backpressure_cycles <= '0;
            service_invalidated_records <= '0;
            counter_enqueue_record <= '0;
            counter_dequeue_record <= '0;
            counter_backpressure_cycle <= '0;
            counter_service_request_record <= '0;
            counter_service_output_beat <= '0;
            counter_service_backpressure_cycle <= '0;
            counter_service_invalidation_delta <= '0;
            route_latency_event_valid <= '0;
            // Event payload is inaccessible while valid is clear. Keeping
            // reset off it prevents occupancy/timestamp selection from being
            // absorbed into the wide payload registers' reset pins.
            latency_command_valid <= '0;
            enqueue_commit_valid <= 1'b0;
            capture_active <= 1'b0;
            drop_active <= 1'b0;
            capture_route <= '0;
            capture_beat <= '0;
            bypass_active <= 1'b0;
            bypass_route <= '0;
            bypass_service <= '0;
            bypass_generation <= '0;
            output_active <= '0;
            candidate_pending <= '0;
            output_route <= '0;
            output_generation <= '0;
            output_beat <= '0;
            output_enqueue_cycle <= '0;
            output_latency_sampled <= '0;
            for (int service = 0; service < SERVICE_SLOTS; service++)
                round_robin_cursor[service] <= LAST_ROUTE;
        end else begin
            // Telemetry events cross a register before wide saturating
            // counters. Scheduler ready/occupancy/queue decisions therefore
            // cannot be absorbed into 64-bit counter carry chains.
            enqueue_commit_valid <= 1'b0;
            buffered_enqueued_pending <= buffered_record_enqueued;
            counter_enqueue_record <= telemetry_enqueue_record;
            counter_dequeue_record <= telemetry_dequeue_record;
            counter_backpressure_cycle <= telemetry_backpressure_cycle;
            counter_service_request_record <= telemetry_service_request_record;
            counter_service_output_beat <= telemetry_service_output_beat;
            counter_service_backpressure_cycle <=
                telemetry_service_backpressure_cycle;
            counter_service_invalidation_delta <=
                telemetry_service_invalidation_delta;

            // Capture both timestamp operands before subtraction.  This keeps
            // dynamic queue metadata and the application handshake away from
            // the statistics carry chain.
            route_latency_event_valid <= '0;
            latency_command_valid <= '0;
            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                if (latency_command_valid[service] &&
                    latency_command_finish[service] != {64{1'b1}} &&
                    latency_command_start[service] != {64{1'b1}}) begin
                    route_latency_event_valid[
                        latency_command_route[service]] <= 1'b1;
                    route_latency_event_value[
                        latency_command_route[service]] <=
                        latency_command_finish[service] -
                        latency_command_start[service];
                end
            end
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                case ({enqueue_record[route], dequeue_record[route]})
                    2'b10: occupancy[route] <= occupancy[route] + 1'b1;
                    2'b01: occupancy[route] <= occupancy[route] - 1'b1;
                    default: begin end
                endcase
                if (buffered_enqueued_pending[route] !=
                    buffered_retired_pending[route])
                    buffered_occupancy[route] <= BUFFERED_OCCUPANCY_W'(
                        buffered_occupancy[route] +
                        buffered_enqueued_pending[route] -
                        buffered_retired_pending[route]);
                // Sample the already-charged visible occupancy, rather than
                // charging the pending enqueue a second time or coupling the
                // high-water enable to an external consumer's current ready.
                if (total_occupancy[route] > retained_high_water[route])
                    retained_high_water[route] <= 32'(total_occupancy[route]);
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
                if (dequeue_record[route]) begin
                    if (queue_head[route] == LAST_QUEUE)
                        queue_head[route] <= '0;
                    else
                        queue_head[route] <= queue_head[route] + 1'b1;
                end
            end

            if (bypass_active &&
                bypass_generation != service_generation[bypass_service])
                bypass_active <= 1'b0;

            if (s_tvalid && s_tready) begin
                if (drop_active) begin
                    if (s_tlast)
                        drop_active <= 1'b0;
                end else if (capture_active) begin
                    if (s_tlast) begin
                        queue_enqueue_cycle[capture_route][queue_tail[capture_route]] <=
                            telemetry_cycle;
                        enqueue_commit_valid <= 1'b1;
                        enqueue_commit_route <= capture_route;
                        enqueue_commit_service <= queue_service[capture_route][
                            queue_tail[capture_route]];
                        capture_active <= 1'b0;
                        capture_beat <= '0;
                        if (queue_tail[capture_route] == LAST_QUEUE)
                            queue_tail[capture_route] <= '0;
                        else
                            queue_tail[capture_route] <=
                                queue_tail[capture_route] + 1'b1;
                    end else begin
                        capture_beat <= capture_beat + 1'b1;
                    end
                end else if (bypass_active) begin
                    if (s_tlast) begin
                        route_latency_event_valid[bypass_route] <= 1'b1;
                        route_latency_event_value[bypass_route] <= 64'd0;
                        bypass_active <= 1'b0;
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
                    if (s_tlast) begin
                        queue_enqueue_cycle[input_route][queue_tail[input_route]] <=
                            telemetry_cycle;
                        enqueue_commit_valid <= 1'b1;
                        enqueue_commit_route <= input_route;
                        enqueue_commit_service <= input_service;
                        if (queue_tail[input_route] == LAST_QUEUE)
                            queue_tail[input_route] <= '0;
                        else
                            queue_tail[input_route] <= queue_tail[input_route] + 1'b1;
                    end else begin
                        capture_active <= 1'b1;
                        capture_route <= input_route;
                        capture_beat <= 1;
                    end
                end else if (!s_tlast) begin
                    bypass_active <= 1'b1;
                    bypass_route <= input_route;
                    bypass_service <= input_service;
                    bypass_generation <= s_service_generation;
                end else begin
                    route_latency_event_valid[input_route] <= 1'b1;
                    route_latency_event_value[input_route] <= 64'd0;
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
                if (output_queue_first_delivered[service]) begin
                    latency_command_valid[service] <= 1'b1;
                    latency_command_route[service] <=
                        output_queue_completed_route[service];
                    latency_command_start[service] <=
                        output_queue_enqueue_cycle[service];
                    latency_command_finish[service] <= telemetry_cycle;
                end
                if (output_active[service]) begin
                    if (output_generation[service] !=
                        service_generation[service]) begin
                        output_active[service] <= 1'b0;
                        output_beat[service] <= '0;
                        output_latency_sampled[service] <= 1'b0;
                    end else if (scheduler_tvalid[service] && scheduler_tready[service]) begin
                        if (!output_latency_sampled[service])
                            output_latency_sampled[service] <= 1'b1;
                        if (scheduler_tlast[service]) begin
                            output_active[service] <= 1'b0;
                            output_beat[service] <= '0;
                            output_latency_sampled[service] <= 1'b0;
                            round_robin_cursor[service] <= output_route[service];
                        end else begin
                            output_beat[service] <= output_beat[service] + 1'b1;
                        end
                    end
                end else if (candidate_pending[service] &&
                             dequeue_record[pending_candidate_route[service]]) begin
                    // A paused candidate refers to the current queue head,
                    // not to whichever service owns the head after retirement.
                    // Cancel on the same edge that advances that head, before
                    // a replacement record can be selected by another service.
                    candidate_pending[service] <= 1'b0;
                end else if (candidate_pending[service] &&
                             service_available[service] &&
                             output_queue_idle[service]) begin
                    output_active[service] <= 1'b1;
                    candidate_pending[service] <= 1'b0;
                    output_route[service] <= pending_candidate_route[service];
                    output_generation[service] <= queue_generation[
                        pending_candidate_route[service]][
                            queue_head[pending_candidate_route[service]]];
                    output_beat[service] <= '0;
                    output_enqueue_cycle[service] <= queue_enqueue_cycle[
                        pending_candidate_route[service]][
                            queue_head[pending_candidate_route[service]]];
                    output_latency_sampled[service] <= 1'b0;
                end else if (service_available[service] &&
                             output_queue_idle[service] &&
                             candidate_valid[service]) begin
                    candidate_pending[service] <= 1'b1;
                    pending_candidate_route[service] <=
                        candidate_route[service];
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
        if (aresetn && !flush) begin
            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                assert (output_queue_retirement_routes[service] ==
                    (output_queue_retirement_valid[service] ?
                        (ROUTE_SLOTS'(1) << output_queue_retirement_route[service]) : '0))
                    else $fatal(1, "decoded retirement changed route attribution or cycle");
                if (output_queue_retirement_valid[service])
                    assert (int'(output_queue_retirement_route[service]) < ROUTE_SLOTS)
                        else $fatal(1, "retirement identified an unconfigured route");
                if (output_queue_s_tvalid[service]) begin
                    if (output_queue_s_passthrough[service])
                        assert (passthrough_tready == output_queue_s_tready[service])
                            else $fatal(1, "legacy credit differs from actual queue acceptance");
                    else
                        assert (scheduler_tready[service] == output_queue_s_tready[service])
                            else $fatal(1, "record credit differs from actual queue acceptance");
                end
            end
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                logic [TOTAL_OCCUPANCY_W+1:0] visible_count;
                logic expected_idle;
                visible_count = (TOTAL_OCCUPANCY_W+2)'(occupancy[route]) +
                    (TOTAL_OCCUPANCY_W+2)'(buffered_occupancy[route]) +
                    (TOTAL_OCCUPANCY_W+2)'(buffered_enqueued_pending[route]) -
                    (TOTAL_OCCUPANCY_W+2)'(buffered_retired_pending[route]) +
                    (TOTAL_OCCUPANCY_W+2)'(enqueue_commit_valid &&
                        enqueue_commit_route == ROUTE_INDEX_W'(route));
                assert (visible_count <= (TOTAL_OCCUPANCY_W+2)'(
                            QUEUE_DEPTH + SERVICE_SLOTS) &&
                        visible_count == (TOTAL_OCCUPANCY_W+2)'(
                            total_occupancy[route]))
                    else $fatal(1, "visible occupancy exceeded its physical bound or wrapped");
                expected_idle = route_occupancy[route] == 0 &&
                    !(capture_active && capture_route == ROUTE_INDEX_W'(route)) &&
                    !(bypass_active && bypass_route == ROUTE_INDEX_W'(route));
                for (int service = 0; service < SERVICE_SLOTS; service++)
                    if (output_active[service] &&
                        output_route[service] == ROUTE_INDEX_W'(route))
                        expected_idle = 1'b0;
                assert (route_idle[route] == expected_idle)
                    else $fatal(1, "route idle disagrees with visible records and in-flight ownership");
                assert (int'(buffered_retired_pending[route]) <= SERVICE_SLOTS)
                    else $fatal(1, "retirement count exceeded the number of producers");
                assert (route_has_capacity[route] ==
                        (total_occupancy[route] < admission_limit[route]))
                    else $fatal(1, "route admission disagrees with visible occupancy and limit");
                assert ({1'b0, buffered_retired_pending[route]} <=
                        ({1'b0, buffered_occupancy[route]} +
                         {1'b0, buffered_enqueued_pending[route]}))
                    else $fatal(1, "retirement exceeds charged records");
            end
        end
        if (aresetn && capture_active && s_tvalid && s_tready &&
            !s_tlast && capture_beat == LAST_BEAT)
            $fatal(1, "record exceeds scheduler beat capacity");
        if (aresetn && bypass_active && s_tvalid && s_tready &&
            (s_route_slot != 32'(bypass_route) ||
             s_service_slot != 32'(bypass_service)))
            $fatal(1, "bypass metadata changed within a record");
    end
`endif
    always_comb begin : output_queue_credit_select
        // Do not advance the BRAM read/prefetch state while a service is
        // paused; the registered payload must resume at the same beat.
        // Select independent local credits, never feed the source-mode mux
        // through the remote queue and back into scheduler arbitration.
        scheduler_tready = output_queue_record_ready & service_available;
        passthrough_tready = 1'b0;

        // Select credits locally using the same mode predicate as the remote
        // source mux. Its selected-mode output must not feed back here.
        if (SERVICE_SLOTS > 0 && passthrough_enable &&
            !output_active[0]) begin
            scheduler_tready[0] = 1'b0;
            passthrough_tready = output_queue_passthrough_ready[0];
        end
    end

    for (genvar service = 0; service < SERVICE_SLOTS; service++) begin : output_queues
        if (service == 0) begin : gateway
            qshell_output_source_mux #(
                .WIDTH(DATA_W + KEEP_W + 1 + ROUTE_INDEX_W + 32 + 1 + 64)
            ) inst_source_mux (
                .legacy_enable(passthrough_enable),
                .record_active(output_active[service]),
                .record_payload({scheduler_tdata[service], scheduler_tkeep[service],
                    scheduler_tlast[service], scheduler_route[service], scheduler_generation[service],
                    ~output_latency_sampled[service], output_enqueue_cycle[service]}),
                .record_valid(scheduler_tvalid[service]),
                .legacy_payload({passthrough_tdata, passthrough_tkeep, passthrough_tlast,
                    {ROUTE_INDEX_W{1'b0}}, passthrough_generation, 1'b0, telemetry_cycle}),
                .legacy_valid(passthrough_tvalid),
                .payload({output_queue_s_tdata[service], output_queue_s_tkeep[service],
                    output_queue_s_tlast[service], output_queue_s_route[service],
                    output_queue_s_generation[service], output_queue_s_first[service],
                    output_queue_s_enqueue_cycle[service]}),
                .valid(output_queue_s_tvalid[service]),
                .passthrough(output_queue_s_passthrough[service])
            );
        end else begin : record_only
            assign output_queue_s_tdata[service] = scheduler_tdata[service];
            assign output_queue_s_tkeep[service] = scheduler_tkeep[service];
            assign output_queue_s_tlast[service] = scheduler_tlast[service];
            assign output_queue_s_route[service] = scheduler_route[service];
            assign output_queue_s_generation[service] = scheduler_generation[service];
            assign output_queue_s_first[service] = ~output_latency_sampled[service];
            assign output_queue_s_enqueue_cycle[service] = output_enqueue_cycle[service];
            assign output_queue_s_tvalid[service] = scheduler_tvalid[service];
            assign output_queue_s_passthrough[service] = 1'b0;
        end
        qshell_scheduler_output_queue #(
            .DATA_W(DATA_W),
            .KEEP_W(KEEP_W),
            .ROUTE_W(ROUTE_INDEX_W),
            .ROUTE_COUNT(ROUTE_SLOTS),
            .PASSTHROUGH_QUEUE(service == 0)
        ) inst_output_queue (
            .aclk(aclk),
            .aresetn(aresetn),
            .flush(flush),
            .passthrough_flush(passthrough_flush),
            .s_tdata(output_queue_s_tdata[service]),
            .s_tkeep(output_queue_s_tkeep[service]),
            .s_tlast(output_queue_s_tlast[service]),
            .s_tvalid(output_queue_s_tvalid[service]),
            .s_passthrough(output_queue_s_passthrough[service]),
            .s_tready(output_queue_s_tready[service]),
            .record_ready(output_queue_record_ready[service]),
            .passthrough_ready(output_queue_passthrough_ready[service]),
            .s_route(output_queue_s_route[service]),
            .s_generation(output_queue_s_generation[service]),
            .s_first(output_queue_s_first[service]),
            .s_enqueue_cycle(output_queue_s_enqueue_cycle[service]),
            .service_available(delivery_available[service]),
            .passthrough_enable(passthrough_enable && (service == 0)),
            .service_generation(service_generation[service]),
            .generation_changed(service_generation_changed[service]),
            .m_tdata(m_tdata[service]),
            .m_tkeep(m_tkeep[service]),
            .m_tlast(m_tlast[service]),
            .m_tvalid(m_tvalid[service]),
            .m_tready(m_tready[service]),
            .record_complete(output_queue_record_complete[service]),
            .record_delivered(output_queue_record_delivered[service]),
            .retirement_event_valid(output_queue_retirement_valid[service]),
            .retirement_event_route(output_queue_retirement_route[service]),
            .retirement_routes(output_queue_retirement_routes[service]),
            .completed_route(output_queue_completed_route[service]),
            .delivered_beat(output_queue_delivered_beat[service]),
            .first_delivered(output_queue_first_delivered[service]),
            .delivered_enqueue_cycle(output_queue_enqueue_cycle[service]),
            .backpressured(output_queue_backpressured[service]),
            .idle(output_queue_idle[service])
        );
    end
endmodule
