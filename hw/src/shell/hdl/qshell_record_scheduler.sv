`timescale 1ns / 1ps

// A three-entry registered boundary prevents scheduler arbitration, latency,
// and queue state from reaching the application AXI-stream register slice.
// The scheduler's payload reaches the banks one cycle after the handshake
// from registered sources only: each route memory's output register (inside
// the BRAM) and a registered copy of the bypass stream, selected by a
// registered source choice. The BRAM clock-to-out and the route-memory mux
// are no longer one path (b2-v56 .. b3-v74: memory read → mux → bank D /
// input-stage D failed on distance across the service area).
// The input stage adds one cycle; the third bank covers the beat in flight,
// so one beat per cycle is sustained.
module qshell_scheduler_output_queue #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int ROUTE_W = 1
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    // Payload of the beat offered in the previous cycle, assembled by the
    // scheduler from registered sources (BRAM output registers and the
    // registered bypass stream). It is the input stage's payload.
    input  logic [DATA_W-1:0] s_stage_tdata,
    input  logic [KEEP_W-1:0] s_stage_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,
    input  logic [ROUTE_W-1:0] s_route,
    input  logic [31:0]       s_generation,
    input  logic              s_first,
    input  logic [63:0]       s_enqueue_cycle,
    input  logic              service_available,
    input  logic [31:0]       service_generation,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready,
    output logic              record_complete,
    output logic              record_delivered,
    output logic [ROUTE_W-1:0] completed_route,
    output logic              delivered_beat,
    output logic              first_delivered,
    output logic [63:0]       delivered_enqueue_cycle,
    output logic              backpressured,
    output logic              idle
);
    localparam int SLOTS = 3;
    // Input stage: in_valid marks a beat accepted in the previous cycle; its
    // payload is s_stage_* in this cycle. It is committed to the bank at
    // write_pointer in the following cycle.
    logic [DATA_W-1:0] in_data;
    logic [KEEP_W-1:0] in_keep;
    logic in_last, in_first;
    logic [ROUTE_W-1:0] in_route;
    logic [31:0] in_generation;
    logic [63:0] in_enqueue_cycle;
    (* max_fanout = 64 *) logic in_valid;

    // Explicit flip-flop banks; Vivado mapped indexed boundary arrays into
    // LUTRAM, recreating a route and generation cone at the application
    // boundary.
    logic [DATA_W-1:0] data_slot0;
    logic [DATA_W-1:0] data_slot1;
    logic [DATA_W-1:0] data_slot2;
    logic [KEEP_W-1:0] keep_slot0, keep_slot1, keep_slot2;
    logic last_slot0, last_slot1, last_slot2;
    logic first_slot0, first_slot1, first_slot2;
    logic [ROUTE_W-1:0] route_slot0, route_slot1, route_slot2;
    logic [31:0] generation_slot0, generation_slot1, generation_slot2;
    logic [63:0] enqueue_cycle_slot0, enqueue_cycle_slot1, enqueue_cycle_slot2;

    (* max_fanout = 32 *) logic [1:0] read_pointer;
    (* max_fanout = 32 *) logic [1:0] write_pointer;
    (* max_fanout = 64 *) logic [1:0] count;
    logic input_record_active;
    logic completed_record_pending;
    logic record_active_view;
    logic completed_pending_view;
    logic head_authorized;
    logic head_first;
    logic push, pop, drop;

    // Bank enables drive 600-bit banks; each FILL_CHUNK slice of the data
    // banks gets its own dont_touch copy of in_valid and write_pointer.
    localparam int FILL_CHUNK = 64;
    localparam int FILL_CHUNKS = (DATA_W + FILL_CHUNK - 1) / FILL_CHUNK;
    logic in_valid_next;
    logic [1:0] write_pointer_next;
    (* dont_touch = "true" *) logic [FILL_CHUNKS-1:0] in_valid_copy;
    (* dont_touch = "true" *) logic [FILL_CHUNKS-1:0][1:0] write_pointer_copy;

    function automatic logic [1:0] advance(input logic [1:0] pointer);
        return pointer == 2'd2 ? 2'd0 : pointer + 2'd1;
    endfunction

    assign in_data = s_stage_tdata;
    assign in_keep = s_stage_tkeep;

    always_comb begin
        record_active_view = in_valid ? !in_last : input_record_active;
        completed_pending_view = completed_record_pending ||
                                 (in_valid && in_last);
        case (read_pointer)
            2'd1: begin
                m_tdata = data_slot1;
                m_tkeep = keep_slot1;
                m_tlast = last_slot1;
                completed_route = route_slot1;
                delivered_enqueue_cycle = enqueue_cycle_slot1;
                head_authorized = generation_slot1 == service_generation;
                head_first = first_slot1;
            end
            2'd2: begin
                m_tdata = data_slot2;
                m_tkeep = keep_slot2;
                m_tlast = last_slot2;
                completed_route = route_slot2;
                delivered_enqueue_cycle = enqueue_cycle_slot2;
                head_authorized = generation_slot2 == service_generation;
                head_first = first_slot2;
            end
            default: begin
                m_tdata = data_slot0;
                m_tkeep = keep_slot0;
                m_tlast = last_slot0;
                completed_route = route_slot0;
                delivered_enqueue_cycle = enqueue_cycle_slot0;
                head_authorized = generation_slot0 == service_generation;
                head_first = first_slot0;
            end
        endcase
        m_tvalid = count != 0 && head_authorized && service_available;
        drop = count != 0 && !head_authorized;
        // Upstream readiness depends only on registered local state: room
        // for the beat in the input stage and the new one. Application ready
        // cannot reach scheduler BRAM controls.
        s_tready = 3'(count) + 3'(in_valid) <= 3'd2 &&
                   (record_active_view || !completed_pending_view);
        push = s_tvalid && s_tready;
        delivered_beat = m_tvalid && m_tready;
        pop = drop || delivered_beat;
        record_complete = pop && m_tlast;
        record_delivered = delivered_beat && m_tlast;
        first_delivered = delivered_beat && head_first;
        backpressured = m_tvalid && !m_tready;
        idle = count == 0 && !in_valid;
    end

    always_comb begin
        if (!aresetn || flush) begin
            in_valid_next = 1'b0;
            write_pointer_next = '0;
        end else begin
            in_valid_next = push;
            write_pointer_next = in_valid ? advance(write_pointer) : write_pointer;
        end
    end

    always_ff @(posedge aclk) begin : input_stage
        in_last <= s_tlast;
        in_first <= s_first;
        in_route <= s_route;
        in_generation <= s_generation;
        in_enqueue_cycle <= s_enqueue_cycle;
    end

    for (genvar chunk = 0; chunk < FILL_CHUNKS; chunk++) begin : fill_chunks
        localparam int LO = chunk * FILL_CHUNK;
        localparam int W = DATA_W - LO < FILL_CHUNK ? DATA_W - LO : FILL_CHUNK;
        always_ff @(posedge aclk) begin
            in_valid_copy[chunk] <= in_valid_next;
            write_pointer_copy[chunk] <= write_pointer_next;
            if (in_valid_copy[chunk] && write_pointer_copy[chunk] == 2'd0)
                data_slot0[LO +: W] <= in_data[LO +: W];
            if (in_valid_copy[chunk] && write_pointer_copy[chunk] == 2'd1)
                data_slot1[LO +: W] <= in_data[LO +: W];
            if (in_valid_copy[chunk] && write_pointer_copy[chunk] == 2'd2)
                data_slot2[LO +: W] <= in_data[LO +: W];
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (in_valid_copy != {FILL_CHUNKS{in_valid}} ||
            write_pointer_copy != {FILL_CHUNKS{write_pointer}})
            $fatal(1, "output-queue bank enable copies diverged");
    // The input stage always lands in a free bank.
    always_ff @(posedge aclk)
        if (aresetn && !flush && in_valid && count == 2'd3)
            $fatal(1, "output-queue push into an occupied bank");
    always_ff @(posedge aclk)
        if (aresetn && !flush && 3'(count) + 3'(in_valid) > 3'd3)
            $fatal(1, "output-queue overflow");
`endif

    // Metadata banks: no reset; written only by a committed beat.
    always_ff @(posedge aclk) begin
        if (in_valid && write_pointer == 2'd0) begin
            keep_slot0 <= in_keep;
            last_slot0 <= in_last;
            first_slot0 <= in_first;
            route_slot0 <= in_route;
            generation_slot0 <= in_generation;
            enqueue_cycle_slot0 <= in_enqueue_cycle;
        end
        if (in_valid && write_pointer == 2'd1) begin
            keep_slot1 <= in_keep;
            last_slot1 <= in_last;
            first_slot1 <= in_first;
            route_slot1 <= in_route;
            generation_slot1 <= in_generation;
            enqueue_cycle_slot1 <= in_enqueue_cycle;
        end
        if (in_valid && write_pointer == 2'd2) begin
            keep_slot2 <= in_keep;
            last_slot2 <= in_last;
            first_slot2 <= in_first;
            route_slot2 <= in_route;
            generation_slot2 <= in_generation;
            enqueue_cycle_slot2 <= in_enqueue_cycle;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            read_pointer <= '0;
            write_pointer <= '0;
            count <= '0;
            in_valid <= 1'b0;
            input_record_active <= 1'b0;
            completed_record_pending <= 1'b0;
        end else begin
            in_valid <= push;
            if (in_valid) begin
                write_pointer <= advance(write_pointer);
                input_record_active <= !in_last;
            end
            if (pop)
                read_pointer <= advance(read_pointer);
            case ({in_valid, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
            case ({in_valid && in_last, pop && m_tlast})
                2'b10: completed_record_pending <= 1'b1;
                2'b01: completed_record_pending <= 1'b0;
                default: completed_record_pending <=
                    completed_record_pending;
            endcase
        end
    end
endmodule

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

    output logic [SERVICE_SLOTS-1:0][DATA_W-1:0]      m_tdata,
    output logic [SERVICE_SLOTS-1:0][KEEP_W-1:0]      m_tkeep,
    output logic [SERVICE_SLOTS-1:0]                  m_tlast,
    output logic [SERVICE_SLOTS-1:0]                  m_tvalid,
    output logic [SERVICE_SLOTS-1:0][(ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS))-1:0] m_route_slot,
    input  logic [SERVICE_SLOTS-1:0]                  m_tready
);
    // Scheduler-local registered copies of service authority. Generation and
    // availability changes reach the scheduler and its per-slot output queues
    // one cycle after publication, like the slot cuts.
    logic [SERVICE_SLOTS-1:0]       local_service_available;
    logic [SERVICE_SLOTS-1:0][31:0] local_service_generation;
    always_ff @(posedge aclk) begin
        local_service_available <= aresetn ? service_available : '0;
        local_service_generation <= service_generation;
    end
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

    assign m_route_slot = output_queue_completed_route;
    logic [SERVICE_SLOTS-1:0][DATA_W-1:0] scheduler_tdata;
    logic [SERVICE_SLOTS-1:0][KEEP_W-1:0] scheduler_tkeep;
    logic [SERVICE_SLOTS-1:0] scheduler_tlast;
    logic [SERVICE_SLOTS-1:0] scheduler_tvalid;
    logic [SERVICE_SLOTS-1:0] scheduler_tready;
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
    logic [ROUTE_SLOTS-1:0][RECORD_BEAT_W-1:0] memory_read_data_q;
    logic [DATA_W-1:0] s_tdata_q;
    logic [KEEP_W-1:0] s_tkeep_q;
    logic [SERVICE_SLOTS-1:0] stage_from_memory;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] stage_route;
    logic [SERVICE_SLOTS-1:0][DATA_W-1:0] stage_tdata;
    logic [SERVICE_SLOTS-1:0][KEEP_W-1:0] stage_tkeep;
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
    // Records that entered an output queue last cycle, folded into
    // buffered_occupancy one cycle later. Total occupancy counts them in
    // the meantime, so admission sees exactly the unregistered total.
    // Last-beat pushes into each output queue, registered per service with
    // their route; summed per route from registers.
    logic [SERVICE_SLOTS-1:0] buffered_push_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] buffered_push_route;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0]
                                               buffered_enqueue_pending;
    always_comb begin : buffered_enqueue_sum
        buffered_enqueue_pending = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++)
            for (int service = 0; service < SERVICE_SLOTS; service++)
                if (buffered_push_valid[service] &&
                    buffered_push_route[service] == ROUTE_INDEX_W'(route))
                    buffered_enqueue_pending[route] =
                        buffered_enqueue_pending[route] + 1'b1;
    end

    // Registered, already clamped admission limits: route tables change
    // only through configuration, never in the cycle a record is admitted.
    logic [ROUTE_SLOTS-1:0][TOTAL_OCCUPANCY_W-1:0] admission_limit;
    always_ff @(posedge aclk) begin
        for (int route = 0; route < ROUTE_SLOTS; route++)
            admission_limit[route] <= route_queue_limit[route] >= 32'(QUEUE_DEPTH) ?
                TOTAL_OCCUPANCY_W'(QUEUE_DEPTH) :
                TOTAL_OCCUPANCY_W'(route_queue_limit[route]);
    end
    logic [ROUTE_SLOTS-1:0] route_has_capacity;

    logic capture_active;
    logic drop_active;
    logic [ROUTE_INDEX_W-1:0] capture_route;
    logic [BEAT_INDEX_W-1:0] capture_beat;

    (* max_fanout = 32 *) logic bypass_active;
    logic [ROUTE_INDEX_W-1:0] bypass_route;
    (* max_fanout = 32 *) logic [SERVICE_INDEX_W-1:0] bypass_service;
    logic [31:0] bypass_generation;

    (* max_fanout = 32 *) logic [SERVICE_SLOTS-1:0] output_active;
    // This is the registered arbitration-to-BRAM boundary. Preserve it so
    // synthesis cannot forward-retime route selection through the output
    // queue and back into BRAM address/enable logic.
    (* keep = "true", dont_touch = "true" *)
    (* max_fanout = 32 *) logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_route;
    logic [SERVICE_SLOTS-1:0][31:0] output_generation;
    logic [SERVICE_SLOTS-1:0][BEAT_INDEX_W-1:0] output_beat;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] round_robin_cursor;
    logic [SERVICE_SLOTS-1:0][63:0] output_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0] output_latency_sampled;
    logic [SERVICE_SLOTS-1:0] candidate_valid;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] candidate_route;
    logic [SERVICE_SLOTS-1:0] candidate_pending;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] pending_candidate_route;
    logic [SERVICE_SLOTS-1:0][QUEUE_INDEX_W-1:0] pending_candidate_head;
    logic [SERVICE_SLOTS-1:0][31:0] pending_candidate_generation;
    logic [ROUTE_SLOTS-1:0] eligible_head;
    logic [ROUTE_SLOTS-1:0][QUEUE_INDEX_W-1:0] eligible_head_index;
    logic [ROUTE_SLOTS-1:0][SERVICE_INDEX_W-1:0] eligible_service;
    logic [ROUTE_SLOTS-1:0][31:0] eligible_generation;
    logic [SERVICE_SLOTS-1:0] output_queue_record_complete;
    logic [SERVICE_SLOTS-1:0] output_queue_record_delivered;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_queue_completed_route;
    logic [SERVICE_SLOTS-1:0] output_queue_delivered_beat;
    logic [SERVICE_SLOTS-1:0] output_queue_first_delivered;
    logic [SERVICE_SLOTS-1:0][63:0] output_queue_enqueue_cycle;
    logic [SERVICE_SLOTS-1:0] output_queue_backpressured;
    logic [SERVICE_SLOTS-1:0] output_queue_idle;
    logic [ROUTE_SLOTS-1:0][BUFFERED_OCCUPANCY_W-1:0]
                                               buffered_record_complete;
    logic [SERVICE_SLOTS-1:0] buffered_push_next;
    logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] buffered_push_route_next;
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
    // Stale queue heads are detected from registers and dropped one cycle
    // later. A head that is being dequeued in the detecting cycle is not
    // flagged, so each stale record is dropped exactly once; activation
    // revalidates the generation independently.
    logic [ROUTE_SLOTS-1:0] stale_head;
    logic [ROUTE_SLOTS-1:0][SERVICE_INDEX_W-1:0] stale_head_service;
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
            // BRAM output register (no reset, always enabled): the payload
            // path to the output queues starts here, not at the array read.
            memory_read_data_q[route] <= memory_read_data[route];
        end
    end

    // Registered bypass stream and per-service source choice; together with
    // memory_read_data_q they give the payload of the beat offered to each
    // output queue in the previous cycle.
    always_ff @(posedge aclk) begin : output_payload_sources
        s_tdata_q <= s_tdata;
        s_tkeep_q <= s_tkeep;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            stage_from_memory[service] <= output_active[service] &&
                !(bypass_active && bypass_service == SERVICE_INDEX_W'(service));
            stage_route[service] <= output_route[service];
        end
    end

    always_comb begin : output_payload_stage
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            if (stage_from_memory[service]) begin
                stage_tdata[service] = memory_read_data_q[stage_route[service]]
                    [DATA_W-1:0];
                stage_tkeep[service] = memory_read_data_q[stage_route[service]]
                    [DATA_W +: KEEP_W];
            end else begin
                stage_tdata[service] = s_tdata_q;
                stage_tkeep[service] = s_tkeep_q;
            end
        end
    end

    always_comb begin : input_metadata
        input_route_valid = s_route_slot < ROUTE_SLOTS;
        input_service_valid = s_service_slot < SERVICE_SLOTS;
        input_route = s_route_slot[ROUTE_INDEX_W-1:0];
        input_service = s_service_slot[SERVICE_INDEX_W-1:0];
        // Shared services queue complete records for arbitration. An
        // exclusive service has a single stream, so its records pass straight
        // to the registered output queue; the dispatcher has already framed
        // and authorized the complete record before its first beat arrives.
        input_shared = input_service_valid && service_shared[input_service];
    end

    // Bank-local eligibility ends before record-round-robin selection. The
    // head identity travels with the decision and is revalidated at activation.
    always_ff @(posedge aclk) begin
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            eligible_head[route] <= aresetn && !flush && occupancy[route] != 0;
            eligible_head_index[route] <= queue_head[route];
            eligible_service[route] <= queue_service[route][queue_head[route]];
            eligible_generation[route] <= queue_generation[route][queue_head[route]];
        end
    end

    always_comb begin : select_candidates
        candidate_valid = '0;
        candidate_route = '0;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            for (int offset = 1; offset <= ROUTE_SLOTS; offset++) begin
                int route;
                route = int'(round_robin_cursor[service]) + offset;
                if (route >= ROUTE_SLOTS)
                    route = route - ROUTE_SLOTS;
                if (!candidate_valid[service] && eligible_head[route] &&
                    eligible_service[route] == SERVICE_INDEX_W'(service)) begin
                    candidate_valid[service] = 1'b1;
                    candidate_route[service] = route[ROUTE_INDEX_W-1:0];
                end
            end
        end
    end

    always_comb begin : stream_outputs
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
            total_occupancy[route] =
                TOTAL_OCCUPANCY_W'(occupancy[route]) +
                TOTAL_OCCUPANCY_W'(buffered_occupancy[route]) +
                TOTAL_OCCUPANCY_W'(buffered_enqueue_pending[route]);
            route_occupancy[route] = 32'(total_occupancy[route]);
            // Clamp before narrowing, then compare occupancy within each bank.
            route_has_capacity[route] =
                total_occupancy[route] < admission_limit[route];
            // A committed enqueue is counted in occupancy one cycle later;
            // the route is busy meanwhile.
            if (total_occupancy[route] != 0 ||
                (enqueue_commit_valid &&
                 enqueue_commit_route == ROUTE_INDEX_W'(route)) ||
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
            // Payload selection does not wait for the authority check: the
            // output queue banks only become visible through a valid push.
            // The payload source depends only on registered state: a
            // service that is not draining a queued record can only be fed
            // from the input stream (bypass or exclusive), and a bypass to
            // the service overrides its queue. The valid logic below decides
            // whether the beat is pushed.
            if (output_active[service] &&
                !(bypass_active && bypass_service == SERVICE_INDEX_W'(service))) begin
                scheduler_tdata[service] = memory_read_data[output_route[service]]
                    [DATA_W-1:0];
                scheduler_tkeep[service] = memory_read_data[output_route[service]]
                    [DATA_W +: KEEP_W];
                scheduler_tlast[service] = memory_read_data[output_route[service]]
                    [RECORD_BEAT_W-1];
            end else begin
                scheduler_tdata[service] = s_tdata;
                scheduler_tkeep[service] = s_tkeep;
                scheduler_tlast[service] = s_tlast;
            end
            if (output_active[service] && local_service_available[service] &&
                output_generation[service] == local_service_generation[service]) begin
                scheduler_tvalid[service] = 1'b1;
                scheduler_route[service] = output_route[service];
                scheduler_generation[service] = output_generation[service];
            end
        end

        if (capture_active || drop_active) begin
            s_tready = 1'b1;
        end else if (bypass_active) begin
            scheduler_tvalid[bypass_service] = s_tvalid &&
                                       local_service_available[bypass_service] &&
                                       bypass_generation ==
                                           local_service_generation[bypass_service];
            scheduler_route[bypass_service] = bypass_route;
            scheduler_generation[bypass_service] = bypass_generation;
            s_tready = scheduler_tready[bypass_service] &&
                       local_service_available[bypass_service] &&
                       bypass_generation == local_service_generation[bypass_service];
        end else if (input_route_valid && input_service_valid &&
                     route_enabled[input_route] &&
                     local_service_available[input_service]) begin
            if (s_service_generation != local_service_generation[input_service]) begin
                s_tready = 1'b1;
            end else if (input_shared) begin
                s_tready = route_has_capacity[input_route];
            end else if (!output_active[input_service]) begin
                scheduler_tvalid[input_service] = s_tvalid;
                scheduler_route[input_service] = input_route;
                scheduler_generation[input_service] = s_service_generation;
                s_tready = scheduler_tready[input_service];
            end
        end
    end

    logic meta_write_identity, meta_write_cycle;
    logic [ROUTE_INDEX_W-1:0] meta_write_route;
    logic [QUEUE_INDEX_W-1:0] meta_write_index;
    logic [SERVICE_INDEX_W-1:0] meta_write_service;
    logic [31:0] meta_write_generation;
    logic [63:0] meta_write_cycle_value;
    always_ff @(posedge aclk) begin : register_metadata_write
        meta_write_identity <= 1'b0;
        meta_write_cycle <= 1'b0;
        meta_write_route <= input_route;
        meta_write_index <= queue_tail[input_route];
        meta_write_service <= input_service;
        meta_write_generation <= s_service_generation;
        meta_write_cycle_value <= telemetry_cycle;
        if (s_tvalid && s_tready && !drop_active) begin
            if (capture_active) begin
                meta_write_cycle <= s_tlast;
                meta_write_route <= capture_route;
                meta_write_index <= queue_tail[capture_route];
            end else if (!bypass_active && input_shared) begin
                meta_write_identity <= 1'b1;
                meta_write_cycle <= s_tlast;
            end
        end
    end

    // Latency event values depend only on the registered latency commands:
    // a queued route takes its command's difference, any other route zero
    // (bypass and exclusive records). Valid is decided in the control block;
    // a route is either queued or direct, so the sources never collide.
    always_ff @(posedge aclk) begin : latency_event_values
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            route_latency_event_value[route] <= 64'd0;
            for (int service = 0; service < SERVICE_SLOTS; service++)
                if (latency_command_valid[service] &&
                    latency_command_route[service] == ROUTE_INDEX_W'(route))
                    route_latency_event_value[route] <=
                        latency_command_finish[service] -
                        latency_command_start[service];
        end
    end

    always_ff @(posedge aclk) begin : stale_head_detection
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            stale_head[route] <= aresetn && !flush && occupancy[route] != 0 &&
                !dequeue_record[route] &&
                queue_generation[route][queue_head[route]] !=
                    local_service_generation[queue_service[route][queue_head[route]]];
            stale_head_service[route] <= queue_service[route][queue_head[route]];
        end
    end

    always_ff @(posedge aclk) begin : register_memory_write_command
        if (!aresetn || flush) begin
            memory_write_enable <= 1'b0;
        end else begin
            memory_write_enable <= incoming_memory_write_valid;
        end
    end
    always_ff @(posedge aclk) begin
        memory_write_route <= incoming_memory_write_route;
        memory_write_address <= incoming_memory_write_address;
        memory_write_data <= incoming_memory_write_data;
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
                             local_service_generation[input_service]) begin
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
                if (scheduler_tready[service]) begin
                    memory_read_enable[output_route[service]] = 1'b1;
                    memory_read_address[output_route[service]] = queue_address(
                        queue_head[output_route[service]],
                        output_beat[service] + 1'b1);
                end
            end else if (candidate_pending[service] &&
                         local_service_available[service]) begin
                memory_read_enable[pending_candidate_route[service]] = 1'b1;
                memory_read_address[pending_candidate_route[service]] =
                    queue_address(
                        queue_head[pending_candidate_route[service]], '0);
            end
        end
    end

    always_comb begin : occupancy_events
        enqueue_record = '0;
        dequeue_record = stale_head;
        telemetry_enqueue_record = '0;
        telemetry_dequeue_record = stale_head;
        telemetry_backpressure_cycle = '0;
        telemetry_service_request_record = '0;
        buffered_push_next = '0;
        buffered_push_route_next = output_route;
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
                telemetry_service_invalidation_delta[stale_head_service[route]] =
                    telemetry_service_invalidation_delta[
                        stale_head_service[route]] + 1'b1;
        end
        if (bypass_active &&
            bypass_generation != local_service_generation[bypass_service])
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
        // Exclusive records enter the output queue directly. They are
        // dequeued when the output queue delivers them, like queued records.
        if (s_tvalid && s_tready && s_tlast && !drop_active) begin
            if (bypass_active) begin
                telemetry_enqueue_record[bypass_route] = 1'b1;
                telemetry_service_request_record[bypass_service] = 1'b1;
            end else if (!capture_active && input_route_valid &&
                         input_service_valid &&
                         s_service_generation == local_service_generation[input_service] &&
                         !input_shared) begin
                telemetry_enqueue_record[input_route] = 1'b1;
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
                buffered_push_next[service] = 1'b1;
            end else if (!output_active[service] && scheduler_tvalid[service] &&
                         scheduler_tready[service] && scheduler_tlast[service]) begin
                buffered_push_next[service] = 1'b1;
                buffered_push_route_next[service] = scheduler_route[service];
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

    // Queue metadata and event payloads are only read while their valid
    // state says so. They take no reset or flush, so neither reaches the
    // enables of these wide registers.
    always_ff @(posedge aclk) begin : scheduler_payload
        // Metadata writes are applied one cycle after acceptance from a
        // registered command. A queued record becomes visible through
        // enqueue_commit_valid and then occupancy, two cycles after its last
        // beat, so readers never see the entry before it is written.
        if (meta_write_identity)
            begin
                queue_service[meta_write_route][meta_write_index] <= meta_write_service;
                queue_generation[meta_write_route][meta_write_index] <=
                    meta_write_generation;
            end
        if (meta_write_cycle)
            queue_enqueue_cycle[meta_write_route][meta_write_index] <= meta_write_cycle_value;
        // Free-running: the command is read only in the cycle after
        // latency_command_valid was set, so no enable from the delivery
        // and authority logic is needed.
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            latency_command_route[service] <=
                output_queue_completed_route[service];
            latency_command_start[service] <=
                output_queue_enqueue_cycle[service];
            latency_command_finish[service] <= telemetry_cycle;
        end
    end

    // Wide telemetry counters clear from a registered, replicated copy of
    // reset/flush. Their event inputs are registered and zeroed by the
    // same reset/flush, so the one-cycle-later clear loses no post-flush
    // event and keeps no pre-flush one.
    (* max_fanout = 64 *) logic counter_clear_q;
    always_ff @(posedge aclk)
        counter_clear_q <= !aresetn || flush;
    always_ff @(posedge aclk) begin : telemetry_counters
        if (counter_clear_q) begin
            route_enqueued_records <= '0;
            route_dequeued_records <= '0;
            route_backpressure_cycles <= '0;
            service_request_records <= '0;
            service_output_beats <= '0;
            service_backpressure_cycles <= '0;
            service_invalidated_records <= '0;
        end else begin
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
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
            end
        end
    end

    always_ff @(posedge aclk) begin : scheduler_state
        if (!aresetn || flush) begin
            queue_head <= '0;
            queue_tail <= '0;
            occupancy <= '0;
            buffered_occupancy <= '0;
            buffered_push_valid <= '0;
            route_high_water_occupancy <= '0;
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
                end
            end
            buffered_push_valid <= buffered_push_next;
            buffered_push_route <= buffered_push_route_next;
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                case ({enqueue_record[route], dequeue_record[route]})
                    2'b10: occupancy[route] <= occupancy[route] + 1'b1;
                    2'b01: occupancy[route] <= occupancy[route] - 1'b1;
                    default: begin end
                endcase
                if (buffered_enqueue_pending[route] !=
                    buffered_record_complete[route])
                    buffered_occupancy[route] <= BUFFERED_OCCUPANCY_W'(
                        buffered_occupancy[route] +
                        buffered_enqueue_pending[route] -
                        buffered_record_complete[route]);
                if (enqueue_record[route] &&
                    !buffered_record_complete[route] &&
                    total_occupancy[route] + 1'b1 >
                        route_high_water_occupancy[route])
                    route_high_water_occupancy[route] <= 32'(
                        TOTAL_OCCUPANCY_W'(total_occupancy[route]) +
                        TOTAL_OCCUPANCY_W'(1));
                if (dequeue_record[route]) begin
                    if (queue_head[route] == LAST_QUEUE)
                        queue_head[route] <= '0;
                    else
                        queue_head[route] <= queue_head[route] + 1'b1;
                end
            end

            if (bypass_active &&
                bypass_generation != local_service_generation[bypass_service])
                bypass_active <= 1'b0;

            if (s_tvalid && s_tready) begin
                if (drop_active) begin
                    if (s_tlast)
                        drop_active <= 1'b0;
                end else if (capture_active) begin
                    if (s_tlast) begin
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
                        bypass_active <= 1'b0;
                        round_robin_cursor[bypass_service] <= bypass_route;
                    end
                end else if (s_service_generation !=
                             local_service_generation[input_service]) begin
                    if (!s_tlast)
                        drop_active <= 1'b1;
                end else if (input_shared) begin
                    if (s_tlast) begin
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
                    round_robin_cursor[input_service] <= input_route;
                end
            end

            for (int service = 0; service < SERVICE_SLOTS; service++) begin
                if (output_queue_first_delivered[service])
                    latency_command_valid[service] <= 1'b1;
                if (output_active[service]) begin
                    if (output_generation[service] !=
                        local_service_generation[service]) begin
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
                             local_service_available[service] &&
                             output_queue_idle[service]) begin
                    // Generation/head can change after selection, including
                    // stale-head retirement in this very pipeline window.
                    output_active[service] <=
                        occupancy[pending_candidate_route[service]] != 0 &&
                        queue_head[pending_candidate_route[service]] ==
                            pending_candidate_head[service] &&
                        pending_candidate_generation[service] == local_service_generation[service] &&
                        queue_generation[pending_candidate_route[service]][
                            pending_candidate_head[service]] == pending_candidate_generation[service] &&
                        queue_service[pending_candidate_route[service]][
                            pending_candidate_head[service]] == SERVICE_INDEX_W'(service);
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
                end else if (local_service_available[service] &&
                             output_queue_idle[service] &&
                             candidate_valid[service]) begin
                    candidate_pending[service] <= 1'b1;
                    pending_candidate_route[service] <= candidate_route[service];
                    pending_candidate_head[service] <= eligible_head_index[candidate_route[service]];
                    pending_candidate_generation[service] <= eligible_generation[candidate_route[service]];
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
    end
`endif
    for (genvar service = 0; service < SERVICE_SLOTS; service++) begin : output_queues
        qshell_scheduler_output_queue #(
            .DATA_W(DATA_W),
            .KEEP_W(KEEP_W),
            .ROUTE_W(ROUTE_INDEX_W)
        ) inst_output_queue (
            .aclk(aclk),
            .aresetn(aresetn),
            .flush(flush),
            .s_stage_tdata(stage_tdata[service]),
            .s_stage_tkeep(stage_tkeep[service]),
            .s_tlast(scheduler_tlast[service]),
            .s_tvalid(scheduler_tvalid[service]),
            .s_tready(scheduler_tready[service]),
            .s_route(scheduler_route[service]),
            .s_generation(scheduler_generation[service]),
            .s_first(output_active[service] && !output_latency_sampled[service]),
            .s_enqueue_cycle(output_enqueue_cycle[service]),
            .service_available(local_service_available[service]),
            .service_generation(local_service_generation[service]),
            .m_tdata(m_tdata[service]),
            .m_tkeep(m_tkeep[service]),
            .m_tlast(m_tlast[service]),
            .m_tvalid(m_tvalid[service]),
            .m_tready(m_tready[service]),
            .record_complete(output_queue_record_complete[service]),
            .record_delivered(output_queue_record_delivered[service]),
            .completed_route(output_queue_completed_route[service]),
            .delivered_beat(output_queue_delivered_beat[service]),
            .first_delivered(output_queue_first_delivered[service]),
            .delivered_enqueue_cycle(output_queue_enqueue_cycle[service]),
            .backpressured(output_queue_backpressured[service]),
            .idle(output_queue_idle[service])
        );
    end
endmodule
