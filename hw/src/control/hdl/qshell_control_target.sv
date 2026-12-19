`timescale 1ns / 1ps

import lynxTypes::*;

module qshell_control_target #(
    parameter int SERVICE_SLOTS = 1,
    parameter int ROUTE_SLOTS = 4,
    parameter bit PACKED_HOST_RETURN_CAPABLE = 1'b0,
    parameter bit SLOT_TRACE_SUPPORTED = 1'b0,
    parameter int SERVICE_INIT_CYCLES = 2
) (
    AXI4L.s s_axi_ctrl,
    qshell_route_config.requester route_config,
    qshell_frame_config.requester frame_config,
    input logic [SERVICE_SLOTS-1:0] slot_decoupled,
    output logic [SERVICE_SLOTS-1:0] service_state_valid,
    output logic [SERVICE_SLOTS-1:0][31:0] service_endpoint_id,
    output logic [SERVICE_SLOTS-1:0] service_available,
    output logic [SERVICE_SLOTS-1:0] service_quarantined,
    output logic [SERVICE_SLOTS-1:0][31:0] service_generation,
    output logic [SERVICE_SLOTS-1:0][2:0] service_lifecycle,
    output logic [SERVICE_SLOTS-1:0] service_scheduler_configured,
    output logic [SERVICE_SLOTS-1:0] service_scheduler_shared,
    output logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_streams,
    output logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_records,
    output logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_record_beats,
    output logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_interval_cycles,
    output logic quiesced,
    output logic [31:0] reset_generation,
    // One-cycle register, high in the cycle before reset_generation
    // advances. Consumers register it to obtain an epoch flush that is
    // aligned with the published generation without a wide compare.
    output logic reset_epoch_commit,
    output logic [63:0] datapath_shell_cycles,
    output logic telemetry_snapshot_capture,
    input logic telemetry_snapshot_ready,
    output logic [6:0] telemetry_rejection_read_index,
    input logic [63:0] telemetry_ingress_rejection_read_data,
    input logic [63:0] telemetry_correction_rejection_read_data,
    output logic slot_trace_clear,
    output logic slot_trace_arm,
    output logic slot_trace_freeze,
    output logic slot_trace_read_request,
    output logic [4:0] slot_trace_read_index,
    input logic slot_trace_enabled,
    input logic slot_trace_frozen,
    input logic [31:0] slot_trace_epoch,
    input logic [4:0] slot_trace_count,
    input logic slot_trace_overflow,
    input logic slot_trace_invalid,
    input logic slot_trace_read_valid,
    input logic [415:0] slot_trace_read_record,
    input logic [63:0] datapath_ingress_accepted,
    input logic [63:0] datapath_ingress_rejected,
    input logic [63:0] datapath_corrections_accepted,
    input logic [63:0] datapath_corrections_rejected,
    input logic [63:0] datapath_route_installs,
    input logic [63:0] datapath_route_commits,
    input logic [63:0] datapath_route_removals,
    input logic [63:0] datapath_threshold_crossings,
    input logic [6:0][63:0] datapath_route_change_reason_commits,
    input logic [ROUTE_SLOTS-1:0][31:0] datapath_route_capability_id,
    input logic [ROUTE_SLOTS-1:0][31:0] datapath_route_occupancy,
    input logic [ROUTE_SLOTS-1:0][31:0] datapath_route_high_water_occupancy,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_enqueued_records,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_dequeued_records,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_overflow_attempts,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_backpressure_cycles,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_request_records,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_output_beats,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_backpressure_cycles,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_invalidated_records,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_dispatch_latency_samples,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_dispatch_latency_minimum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_dispatch_latency_maximum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_dispatch_latency_total,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_queue_latency_samples,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_queue_latency_minimum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_queue_latency_maximum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_queue_latency_total,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_return_latency_samples,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_return_latency_minimum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_return_latency_maximum,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_return_latency_total,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_round_trip_latency_samples,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_round_trip_latency_minimum,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_round_trip_latency_maximum,
    input logic [SERVICE_SLOTS-1:0][63:0] datapath_service_round_trip_latency_total,
    input logic [ROUTE_SLOTS-1:0] datapath_route_health_event_valid,
    input logic [ROUTE_SLOTS-1:0][31:0] datapath_route_health_event_route_version,
    input logic [ROUTE_SLOTS-1:0][31:0] datapath_route_health_event_service_generation,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_health_event_observed_cycles,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_health_event_threshold_cycles,
    input logic [ROUTE_SLOTS-1:0][63:0] datapath_route_health_event_cycle,
    input logic aclk,
    input logic aresetn
);
    `include "qshell_abi_generated.svh"

    localparam logic [63:0] CONTROL_MAGIC = 64'h0000_0000_3143_5351; // "QSC1"
    localparam logic [15:0] CONTROL_ABI_VERSION = 16'd1;
    localparam int COMMAND_BYTES = 64;
    localparam int RESPONSE_BYTES = 64;

    localparam logic [11:0] REG_MAGIC = 12'h000;
    localparam logic [11:0] REG_VERSION = 12'h008;
    localparam logic [11:0] REG_STATUS = 12'h010;
    localparam logic [11:0] REG_DOORBELL = 12'h018;
    localparam logic [11:0] REG_ACK = 12'h020;
    localparam logic [11:0] REG_RESPONSE_INFO = 12'h028;
    localparam logic [11:0] REG_LIVE_ROUTE = 12'h030;
    localparam logic [11:0] REG_SNAPSHOT_GENERATION = 12'h038;
    localparam logic [11:0] COMMAND_BASE = 12'h100;
    localparam logic [11:0] RESPONSE_BASE = 12'h180;

    localparam logic [4:0] STATE_IDLE = 5'd0;
    localparam logic [4:0] STATE_EXECUTE = 5'd1;
    localparam logic [4:0] STATE_DONE = 5'd2;
    localparam logic [4:0] STATE_ROUTE_REQUEST = 5'd3;
    localparam logic [4:0] STATE_ROUTE_RESPONSE = 5'd4;
    localparam logic [4:0] STATE_FRAME_REQUEST = 5'd5;
    localparam logic [4:0] STATE_FRAME_RESPONSE = 5'd6;
    localparam logic [4:0] STATE_DATAPATH_SNAPSHOT = 5'd7;
    localparam logic [4:0] STATE_CAPTURE = 5'd8;
    localparam logic [4:0] STATE_RESPONSE_BUILD = 5'd9;
    localparam logic [4:0] STATE_SNAPSHOT_FINISH = 5'd10;
    localparam logic [4:0] STATE_SNAPSHOT_WAIT = 5'd11;
    localparam logic [4:0] STATE_REJECTION_READ = 5'd12;
    localparam logic [4:0] STATE_REJECTION_RESPONSE = 5'd13;
    localparam logic [4:0] STATE_SERVICE_LOOKUP = 5'd14;
    localparam logic [4:0] STATE_SERVICE_POLICY = 5'd15;
    localparam logic [4:0] STATE_SERVICE_APPLY = 5'd16;
    localparam logic [4:0] STATE_SERVICE_SCHEDULER_POLICY = 5'd17;
    localparam logic [4:0] STATE_SLOT_TRACE_READ = 5'd18;
    localparam logic [4:0] STATE_RESET_COMMIT = 5'd19;
    localparam logic [4:0] STATE_SERVICE_SELECT = 5'd20;

    localparam logic [3:0] ROUTE_INSTALL = 4'd0;
    localparam logic [3:0] ROUTE_STAGE = 4'd1;
    localparam logic [3:0] ROUTE_REMOVE = 4'd2;
    localparam logic [3:0] ROUTE_READ = 4'd3;
    localparam logic [3:0] ROUTE_RESET = 4'd4;
    localparam logic [3:0] ROUTE_CONFIGURE_THRESHOLD = 4'd5;
    localparam logic [3:0] ROUTE_READ_THRESHOLD = 4'd6;
    localparam logic [3:0] ROUTE_CLEAR_HEALTH_EVENT = 4'd7;
    localparam logic [3:0] ROUTE_INSTALL_FALLBACK = 4'd8;
    localparam logic [3:0] ROUTE_REMOVE_FALLBACK = 4'd9;
    localparam logic [3:0] ROUTE_TRIGGER_FALLBACK = 4'd10;
    localparam logic [3:0] ROUTE_CANCEL_CHANGE = 4'd11;
    localparam logic [3:0] ROUTE_READ_BINDING = 4'd12;
    localparam logic [3:0] ROUTE_FENCE = 4'd13;

    localparam logic [15:0] RESULT_SUCCESS = 16'd0;
    localparam logic [15:0] RESULT_MALFORMED = 16'd2;
    localparam logic [15:0] RESULT_UNSUPPORTED = 16'd3;
    localparam logic [15:0] RESULT_INVALID_BODY = 16'd4;
    localparam logic [15:0] RESULT_NOT_FOUND = 16'd5;
    localparam logic [15:0] RESULT_CONFLICT = 16'd6;

    localparam logic [15:0] CONTROL_RESPONSE_FLAG = 16'h0001;

    localparam logic [2:0] SERVICE_EMPTY = 3'd0;
    localparam logic [2:0] SERVICE_LOADING = 3'd1;
    localparam logic [2:0] SERVICE_RESETTING = 3'd2;
    localparam logic [2:0] SERVICE_HEALTHY = 3'd3;
    localparam logic [2:0] SERVICE_QUIESCING = 3'd4;
    localparam logic [2:0] SERVICE_FAULTY = 3'd5;

    localparam int SERVICE_INDEX_W = SERVICE_SLOTS <= 1 ?
                                     1 : $clog2(SERVICE_SLOTS);
    localparam logic [1:0] SERVICE_UPDATE_NONE = 2'd0;
    localparam logic [1:0] SERVICE_UPDATE_STATE = 2'd1;
    localparam logic [1:0] SERVICE_UPDATE_SCHEDULER = 2'd2;

    logic [4:0] state;
    logic [511:0] command_buffer;
    logic [511:0] execution_command;
    logic [15:0] service_request_opcode;
    logic [31:0] service_request_id;
    logic [15:0] service_request_body_bytes;
    logic [31:0] service_request_endpoint;
    logic [7:0] service_request_available;
    logic [7:0] service_request_quarantined;
    logic [15:0] service_request_state_reserved;
    logic [7:0] service_request_scheduler_mode;
    logic [23:0] service_request_scheduler_reserved;
    logic [31:0] service_request_max_streams;
    logic [31:0] service_request_max_records;
    logic [31:0] service_request_max_record_beats;
    logic [31:0] service_request_interval_cycles;
    logic [SERVICE_INDEX_W-1:0] service_lookup_slot;
    logic service_lookup_match_valid;
    logic [SERVICE_INDEX_W-1:0] service_lookup_match_slot;
    logic service_lookup_free_valid;
    logic [SERVICE_INDEX_W-1:0] service_lookup_free_slot;
    logic [1:0] service_update_kind;
    logic [SERVICE_INDEX_W-1:0] service_update_slot;
    logic service_update_create;
    logic service_update_increment_generation;
    logic service_scheduler_changed;
    logic [31:0] service_update_next_generation;
    logic [2:0] service_update_lifecycle;
    logic [511:0] response_buffer;
    logic [511:0] response_staging;
    logic [2:0] response_build_word;
    logic [15:0] submitted_bytes;
    logic [15:0] response_bytes;
    logic [15:0] response_result;
    logic [31:0] response_request_id;
    logic [31:0] slot_trace_expected_epoch;
    logic [4:0] slot_trace_expected_count;
    logic slot_trace_read_part;

    logic [3:0] route_operation;
    logic [2:0] frame_operation;
    logic [SERVICE_SLOTS-1:0] service_desired_available;
    logic [SERVICE_SLOTS-1:0] service_desired_quarantined;
    // Registered copy of the looked-up slot's state, taken in
    // STATE_SERVICE_SELECT. Policy and responses read these registers, never
    // a per-slot mux, so the response path does not depend on SERVICE_SLOTS.
    logic selected_service_desired_available, selected_service_desired_quarantined;
    logic [31:0] selected_service_generation, selected_service_endpoint_id;
    logic selected_service_scheduler_shared, selected_service_scheduler_configured;
    logic [31:0] selected_service_scheduler_max_streams, selected_service_scheduler_max_records;
    logic [31:0] selected_service_scheduler_max_record_beats;
    logic [31:0] selected_service_scheduler_interval_cycles;
    logic [2:0] selected_service_lifecycle;
    logic selected_slot_decoupled;
    logic [SERVICE_SLOTS-1:0] slot_decoupled_d;
    logic [SERVICE_SLOTS-1:0][15:0] service_init_count;
    logic faulted;
    logic [31:0] snapshot_generation;
    logic [63:0] accepted_commands;
    logic [63:0] rejected_commands;
    logic [63:0] readback_commands;
    logic [63:0] shell_cycles;
    logic [63:0] quiesce_changes;
    logic [31:0] datapath_snapshot_generation;
    // Snapshot payload is invalid while the generation is zero. A registered
    // capture request gives the wide atomic snapshot a replicable FD source.
    (* max_fanout = 128 *) logic datapath_snapshot_capture;
    logic [63:0] snapshot_shell_cycles;
    logic [63:0] snapshot_ingress_accepted;
    logic [63:0] snapshot_ingress_rejected;
    logic [63:0] snapshot_corrections_accepted;
    logic [63:0] snapshot_corrections_rejected;
    logic [ROUTE_SLOTS-1:0][31:0] snapshot_route_capability_id;
    logic [ROUTE_SLOTS-1:0][31:0] snapshot_route_occupancy;
    logic [ROUTE_SLOTS-1:0][31:0] snapshot_route_high_water_occupancy;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_enqueued_records;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_dequeued_records;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_overflow_attempts;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_backpressure_cycles;
    logic [SERVICE_SLOTS-1:0][31:0] snapshot_service_endpoint_id;
    logic [SERVICE_SLOTS-1:0][31:0] snapshot_service_generation;
    logic [SERVICE_SLOTS-1:0][2:0] snapshot_service_lifecycle;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_request_records;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_output_beats;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_backpressure_cycles;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_invalidated_records;
    logic [SERVICE_SLOTS-1:0][2:0] observed_service_lifecycle;
    logic [SERVICE_SLOTS-1:0][31:0] observed_service_generation;
    logic [SERVICE_SLOTS-1:0][63:0] service_lifecycle_changes;
    logic [SERVICE_SLOTS-1:0][63:0] service_generation_changes;
    logic [SERVICE_SLOTS-1:0][63:0] service_healthy_entries;
    logic [SERVICE_SLOTS-1:0][63:0] service_fault_entries;
    logic [SERVICE_SLOTS-1:0] service_lifecycle_change_pending;
    logic [SERVICE_SLOTS-1:0] service_generation_change_pending;
    logic [SERVICE_SLOTS-1:0][63:0] effective_service_lifecycle_changes;
    logic [SERVICE_SLOTS-1:0][63:0] effective_service_generation_changes;
    logic [SERVICE_SLOTS-1:0][63:0] effective_service_healthy_entries;
    logic [SERVICE_SLOTS-1:0][63:0] effective_service_fault_entries;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_lifecycle_changes;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_generation_changes;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_healthy_entries;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_fault_entries;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_dispatch_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_dispatch_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_dispatch_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_dispatch_latency_total;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_queue_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_queue_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_queue_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_queue_latency_total;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_return_latency_samples;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_return_latency_minimum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_return_latency_maximum;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_return_latency_total;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_round_trip_latency_samples;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_round_trip_latency_minimum;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_round_trip_latency_maximum;
    logic [SERVICE_SLOTS-1:0][63:0] snapshot_service_round_trip_latency_total;
    logic [ROUTE_SLOTS-1:0] snapshot_route_health_event_valid;
    logic [ROUTE_SLOTS-1:0][31:0] snapshot_route_health_event_route_version;
    logic [ROUTE_SLOTS-1:0][31:0] snapshot_route_health_event_service_generation;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_health_event_observed_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_health_event_threshold_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] snapshot_route_health_event_cycle;
    logic [7:0] pending_rejection_telemetry_path;
    logic [15:0] pending_rejection_code;
    logic [63:0] snapshot_route_installs;
    logic [63:0] snapshot_route_commits;
    logic [63:0] snapshot_route_removals;
    logic [63:0] snapshot_quiesce_changes;
    logic [63:0] snapshot_threshold_crossings;
    logic [6:0][63:0] snapshot_route_change_reason_commits;

    logic aw_held;
    logic w_held;
    logic [AXI_ADDR_BITS-1:0] held_awaddr;
    logic [2:0] held_awprot;
    logic [AXIL_DATA_BITS-1:0] held_wdata;
    logic [AXIL_DATA_BITS/8-1:0] held_wstrb;
    logic bvalid;
    logic [1:0] bresp;
    logic rvalid;
    logic [1:0] rresp;
    logic [AXIL_DATA_BITS-1:0] rdata;
    logic [11:0] read_word_address;
    logic [AXIL_DATA_BITS-1:0] read_word_data;
    logic [1:0] read_word_response;

    logic aw_accept;
    logic w_accept;
    logic write_commit;
    logic [AXI_ADDR_BITS-1:0] write_addr;
    logic [AXIL_DATA_BITS-1:0] write_data;
    logic [AXIL_DATA_BITS/8-1:0] write_strb;
    logic write_allowed;

    assign datapath_shell_cycles = shell_cycles;
    assign telemetry_snapshot_capture = datapath_snapshot_capture;

    function automatic logic is_command_word(input logic [11:0] address);
        is_command_word = address >= COMMAND_BASE &&
                          address < COMMAND_BASE + COMMAND_BYTES &&
                          address[2:0] == 3'b000;
    endfunction

    function automatic logic is_response_word(input logic [11:0] address);
        is_response_word = address >= RESPONSE_BASE &&
                           address < RESPONSE_BASE + RESPONSE_BYTES &&
                           address[2:0] == 3'b000;
    endfunction

    function automatic logic [63:0] saturating_increment(
        input logic [63:0] value
    );
        saturating_increment = &value ? value : value + 1'b1;
    endfunction

    // AXI-Lite managers may issue a narrow read at any byte lane of a 64-bit
    // register. Decode the containing word, then publish data and response
    // together from one combinational result. Besides making subword accesses
    // legal, this avoids overlapping whole-vector and part-select assignments
    // to the registered read response.
    always_comb begin
        read_word_address = {s_axi_ctrl.araddr[11:3], 3'b000};
        read_word_data = '0;
        read_word_response = 2'b00;
        case (read_word_address)
            REG_MAGIC:
                read_word_data = CONTROL_MAGIC;
            REG_VERSION:
                read_word_data = {
                    (PACKED_HOST_RETURN_CAPABLE ? 8'h81 : 8'h01), 8'd1,
                    RESPONSE_BYTES[15:0], COMMAND_BYTES[15:0],
                    CONTROL_ABI_VERSION
                };
            REG_STATUS:
                read_word_data = {
                    reset_generation,
                    25'd0,
                    (|service_state_valid),
                    route_config.table_nonempty,
                    faulted,
                    quiesced,
                    state == STATE_DONE,
                    state == STATE_IDLE ? 2'd0 :
                    state == STATE_DONE ? 2'd2 : 2'd1
                };
            // Action-word reads are inert, including wide header reads.
            REG_DOORBELL, REG_ACK:
                read_word_data = '0;
            REG_RESPONSE_INFO:
                read_word_data = {
                    response_request_id, response_bytes, response_result
                };
            REG_LIVE_ROUTE:
                read_word_data = {
                    route_config.summary_route_version,
                    route_config.summary_capability_id
                };
            REG_SNAPSHOT_GENERATION:
                read_word_data = snapshot_generation;
            default: begin
                if (is_command_word(read_word_address))
                    read_word_data = command_buffer[
                        (read_word_address - COMMAND_BASE) * 8 +: 64];
                else if (is_response_word(read_word_address))
                    read_word_data = response_buffer[
                        (read_word_address - RESPONSE_BASE) * 8 +: 64];
                else
                    read_word_response = 2'b10;
            end
        endcase
    end

    function automatic logic command_header_valid;
        logic [15:0] body_bytes;
        begin
            body_bytes = execution_command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            command_header_valid =
                submitted_bytes >= QSHELL_CONTROL_HEADER_BYTES &&
                submitted_bytes <= COMMAND_BYTES &&
                execution_command[QSHELL_CONTROL_HEADER_FLAGS_LSB +: 16] == 16'd0 &&
                execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] != 32'd0 &&
                execution_command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] == 16'd1 &&
                body_bytes == submitted_bytes - QSHELL_CONTROL_HEADER_BYTES &&
                execution_command[QSHELL_CONTROL_HEADER_RESERVED_LSB +: 32] == 32'd0;
        end
    endfunction

    task automatic finish_response(
        input logic [15:0] opcode,
        input logic [31:0] request_id,
        input logic [15:0] result,
        input logic [15:0] body_bytes,
        input logic [383:0] body,
        input logic count_readback
    );
        logic [511:0] next_response;
        begin
            next_response = '0;
            next_response[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
            next_response[QSHELL_CONTROL_HEADER_FLAGS_LSB +: 16] = CONTROL_RESPONSE_FLAG;
            next_response[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
            next_response[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
            next_response[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
            next_response[128 +: 384] = body;
            // First isolate operation-specific response selection.  The
            // externally readable response bank is then populated one 64-bit
            // word per cycle and is not published until complete.
            response_staging <= next_response;
            response_build_word <= '0;
            response_bytes <= QSHELL_CONTROL_HEADER_BYTES + body_bytes;
            response_result <= result;
            response_request_id <= request_id;
            state <= STATE_RESPONSE_BUILD;
            if (result == RESULT_SUCCESS) begin
                accepted_commands <= accepted_commands + 1'b1;
                if (count_readback)
                    readback_commands <= readback_commands + 1'b1;
            end else begin
                rejected_commands <= rejected_commands + 1'b1;
            end
        end
    endtask

    task automatic finish_route_response;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [15:0] response_body_bytes;
        logic [383:0] response_body;
        logic count_readback;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            response_body_bytes = 16'd0;
            response_body = '0;
            count_readback = 1'b0;

            if (route_config.result == RESULT_SUCCESS) begin
                case (route_operation)
                    ROUTE_INSTALL: begin
                        response_body_bytes = QSHELL_INSTALL_ROUTE_BYTES;
                        response_body[0 +: 352] = execution_command[128 +: 352];
                    end
                    ROUTE_STAGE: begin
                        response_body_bytes = QSHELL_STAGE_ROUTE_BYTES;
                        response_body[0 +: 64] = execution_command[128 +: 64];
                    end
                    ROUTE_REMOVE: begin
                        response_body_bytes = QSHELL_REMOVE_ROUTE_BYTES;
                        response_body[0 +: 32] = execution_command[128 +: 32];
                    end
                    ROUTE_FENCE: begin
                        response_body_bytes = QSHELL_FENCE_ROUTE_BYTES;
                        response_body[0 +: 32] = command_buffer[128 +: 32];
                    end
                    ROUTE_READ: begin
                        response_body_bytes = QSHELL_INSTALL_ROUTE_BYTES;
                        response_body[QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] =
                            execution_command[128 +: 32];
                        response_body[QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] =
                            route_config.read_context_id;
                        response_body[QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_source_endpoint_id;
                        response_body[QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_decoder_endpoint_id;
                        response_body[QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_correction_endpoint_id;
                        response_body[QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] =
                            route_config.read_syndrome_schema_id;
                        response_body[QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
                            route_config.read_correction_schema_id;
                        response_body[QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] =
                            route_config.read_expected_round_id;
                        response_body[QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] =
                            route_config.read_active_route_version;
                        response_body[QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] =
                            route_config.read_output_window_rounds;
                        response_body[QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] =
                            route_config.read_queue_limit_records;
                        count_readback = 1'b1;
                    end
                    ROUTE_CONFIGURE_THRESHOLD: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES;
                        response_body[0 +: 128] = execution_command[128 +: 128];
                    end
                    ROUTE_READ_THRESHOLD: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES;
                        response_body[QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] =
                            execution_command[128 +: 32];
                        response_body[QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] =
                            {7'd0, route_config.read_threshold_enabled};
                        response_body[QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] =
                            route_config.read_maximum_round_trip_cycles;
                        count_readback = 1'b1;
                    end
                    ROUTE_CLEAR_HEALTH_EVENT: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES;
                        response_body[0 +: 32] = execution_command[128 +: 32];
                    end
                    ROUTE_INSTALL_FALLBACK: begin
                        response_body_bytes = QSHELL_ROUTE_FALLBACK_BYTES;
                        response_body[0 +: 64] = execution_command[128 +: 64];
                    end
                    ROUTE_REMOVE_FALLBACK,
                    ROUTE_TRIGGER_FALLBACK,
                    ROUTE_CANCEL_CHANGE: begin
                        response_body_bytes = QSHELL_ROUTE_CHANGE_KEY_BYTES;
                        response_body[0 +: 32] = execution_command[128 +: 32];
                    end
                    ROUTE_READ_BINDING: begin
                        response_body_bytes = QSHELL_ROUTE_BINDING_BYTES;
                        response_body[QSHELL_ROUTE_BINDING_CAPABILITY_ID_LSB +: 32] =
                            execution_command[128 +: 32];
                        response_body[QSHELL_ROUTE_BINDING_ACTIVE_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_decoder_endpoint_id;
                        response_body[QSHELL_ROUTE_BINDING_ACTIVE_ROUTE_VERSION_LSB +: 32] =
                            route_config.read_active_route_version;
                        response_body[QSHELL_ROUTE_BINDING_ACTIVE_SERVICE_GENERATION_LSB +: 32] =
                            route_config.read_active_service_generation;
                        response_body[QSHELL_ROUTE_BINDING_PENDING_VALID_LSB +: 8] =
                            {7'd0, route_config.read_pending_valid};
                        response_body[QSHELL_ROUTE_BINDING_PENDING_REASON_LSB +: 8] =
                            route_config.read_pending_reason;
                        response_body[QSHELL_ROUTE_BINDING_PENDING_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_pending_endpoint_id;
                        response_body[QSHELL_ROUTE_BINDING_PENDING_SERVICE_GENERATION_LSB +: 32] =
                            route_config.read_pending_service_generation;
                        response_body[QSHELL_ROUTE_BINDING_FALLBACK_VALID_LSB +: 8] =
                            {7'd0, route_config.read_fallback_valid};
                        response_body[QSHELL_ROUTE_BINDING_LAST_COMMIT_REASON_LSB +: 8] =
                            route_config.read_last_commit_reason;
                        response_body[QSHELL_ROUTE_BINDING_FALLBACK_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_fallback_endpoint_id;
                        response_body[QSHELL_ROUTE_BINDING_FALLBACK_SERVICE_GENERATION_LSB +: 32] =
                            route_config.read_fallback_service_generation;
                        response_body[QSHELL_ROUTE_BINDING_LAST_COMMIT_ROUTE_VERSION_LSB +: 32] =
                            route_config.read_last_commit_route_version;
                        response_body[QSHELL_ROUTE_BINDING_LAST_COMMIT_ENDPOINT_ID_LSB +: 32] =
                            route_config.read_last_commit_endpoint_id;
                        count_readback = 1'b1;
                    end
                    ROUTE_RESET: begin
                        // Applied in the next cycle by commit_epoch_reset.
                    end
                    default: begin end
                endcase
            end

            if (route_config.result == RESULT_SUCCESS && route_operation == ROUTE_RESET) begin
                reset_epoch_commit <= 1'b1;
                state <= STATE_RESET_COMMIT;
            end else begin
                finish_response(opcode, request_id, route_config.result,
                                response_body_bytes, response_body, count_readback);
            end
        end
    endtask

    // Successful epoch reset. Runs one cycle after the dispatcher's reset
    // response, so reset_epoch_commit is a plain register that leads the
    // reset_generation update by exactly one cycle.
    task automatic commit_epoch_reset;
        logic [15:0] response_body_bytes;
        logic [383:0] response_body;
        begin
            response_body_bytes = 16'd0;
            response_body = '0;
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                service_state_valid[slot] <= 1'b0;
                service_endpoint_id[slot] <= '0;
                service_desired_available[slot] <= 1'b0;
                service_desired_quarantined[slot] <= 1'b0;
                service_generation[slot] <= 32'd1;
                service_lifecycle[slot] <= SERVICE_EMPTY;
                service_scheduler_configured[slot] <= 1'b0;
                service_scheduler_shared[slot] <= 1'b0;
                service_scheduler_max_streams[slot] <= 32'd1;
                service_scheduler_max_records[slot] <= 32'd1;
                service_scheduler_max_record_beats[slot] <= 32'd1;
                service_scheduler_interval_cycles[slot] <= 32'd1;
                service_init_count[slot] <= '0;
            end
            quiesced <= 1'b0;
            shell_cycles <= '0;
            quiesce_changes <= '0;
            datapath_snapshot_generation <= '0;
            datapath_snapshot_capture <= 1'b0;
            // Snapshot payload becomes inaccessible when generation
            // zero is published; do not reset the wide payload bank.
            observed_service_lifecycle <= '0;
            observed_service_generation <= {SERVICE_SLOTS{32'd1}};
            service_lifecycle_changes <= '0;
            service_generation_changes <= '0;
            service_healthy_entries <= '0;
            service_fault_entries <= '0;
            // Submitted length invalidates the command payload.
            submitted_bytes <= '0;
            reset_generation <= reset_generation + 1'b1;
            response_body_bytes = QSHELL_RESET_EPOCH_RESPONSE_BYTES;
            response_body[0 +: 32] = reset_generation + 1'b1;
            finish_response(execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                            execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            RESULT_SUCCESS, response_body_bytes, response_body, 1'b0);
        end
    endtask

    task automatic finish_frame_response;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [15:0] result;
        logic [15:0] body_size;
        logic [383:0] body;
        logic count_readback;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            body = '0;
            body_size = '0;
            count_readback = 1'b0;
            case (frame_config.result)
                3'd0: result = RESULT_SUCCESS;
                3'd2: result = RESULT_NOT_FOUND;
                3'd3, 3'd5: result = RESULT_CONFLICT;
                default: result = RESULT_INVALID_BODY;
            endcase
            if (result == RESULT_SUCCESS) begin
                case (frame_operation)
                    3'd0, 3'd1: begin
                        body_size = 16'(QSHELL_FRAME_CONTEXT_BYTES);
                        body[QSHELL_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] =
                            execution_command[128 +: 32];
                        body[QSHELL_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] =
                            frame_config.read_qubit_count;
                        body[QSHELL_FRAME_CONTEXT_PHYSICAL_SLOT_LSB +: 16] =
                            frame_config.physical_slot;
                        body[QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32] =
                            frame_config.read_generation;
                        count_readback = frame_operation == 3'd1;
                    end
                    3'd2: begin
                        body_size = 16'(QSHELL_FRAME_WORD_BYTES);
                        body[QSHELL_FRAME_WORD_CONTEXT_ID_LSB +: 32] =
                            execution_command[128 +: 32];
                        body[QSHELL_FRAME_WORD_FRAME_GENERATION_LSB +: 32] =
                            execution_command[160 +: 32];
                        body[QSHELL_FRAME_WORD_PHYSICAL_SLOT_LSB +: 16] =
                            frame_config.physical_slot;
                        body[QSHELL_FRAME_WORD_WORD_INDEX_LSB +: 16] =
                            execution_command[192 +: 16];
                        body[QSHELL_FRAME_WORD_X_VALUE_LSB +: 64] =
                            frame_config.read_x;
                        body[QSHELL_FRAME_WORD_Z_VALUE_LSB +: 64] =
                            frame_config.read_z;
                        count_readback = 1'b1;
                    end
                    3'd3, 3'd4: begin
                        body_size = 16'(QSHELL_FRAME_CONTEXT_KEY_BYTES);
                        body[0 +: 64] = execution_command[128 +: 64];
                    end
                    default: begin end
                endcase
            end
            finish_response(opcode, request_id, result, body_size, body,
                            count_readback);
        end
    endtask

    task automatic finish_datapath_snapshot;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [31:0] next_snapshot_generation;
        logic [383:0] response_body;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            next_snapshot_generation = datapath_snapshot_generation + 1'b1;
            response_body = '0;

            datapath_snapshot_generation <= next_snapshot_generation;
            snapshot_shell_cycles <= shell_cycles;
            snapshot_ingress_accepted <= datapath_ingress_accepted;
            snapshot_ingress_rejected <= datapath_ingress_rejected;
            snapshot_corrections_accepted <= datapath_corrections_accepted;
            snapshot_corrections_rejected <= datapath_corrections_rejected;
            snapshot_route_capability_id <= datapath_route_capability_id;
            snapshot_route_occupancy <= datapath_route_occupancy;
            snapshot_route_high_water_occupancy <=
                datapath_route_high_water_occupancy;
            snapshot_route_enqueued_records <= datapath_route_enqueued_records;
            snapshot_route_dequeued_records <= datapath_route_dequeued_records;
            snapshot_route_overflow_attempts <=
                datapath_route_overflow_attempts;
            snapshot_route_backpressure_cycles <=
                datapath_route_backpressure_cycles;
            snapshot_service_endpoint_id <= service_endpoint_id;
            snapshot_service_generation <= service_generation;
            snapshot_service_lifecycle <= service_lifecycle;
            snapshot_service_request_records <= datapath_service_request_records;
            snapshot_service_output_beats <= datapath_service_output_beats;
            snapshot_service_backpressure_cycles <=
                datapath_service_backpressure_cycles;
            snapshot_service_invalidated_records <=
                datapath_service_invalidated_records;
            snapshot_service_lifecycle_changes <=
                effective_service_lifecycle_changes;
            snapshot_service_generation_changes <=
                effective_service_generation_changes;
            snapshot_service_healthy_entries <= effective_service_healthy_entries;
            snapshot_service_fault_entries <= effective_service_fault_entries;
            snapshot_route_dispatch_latency_samples <=
                datapath_route_dispatch_latency_samples;
            snapshot_route_dispatch_latency_minimum <=
                datapath_route_dispatch_latency_minimum;
            snapshot_route_dispatch_latency_maximum <=
                datapath_route_dispatch_latency_maximum;
            snapshot_route_dispatch_latency_total <=
                datapath_route_dispatch_latency_total;
            snapshot_route_queue_latency_samples <=
                datapath_route_queue_latency_samples;
            snapshot_route_queue_latency_minimum <=
                datapath_route_queue_latency_minimum;
            snapshot_route_queue_latency_maximum <=
                datapath_route_queue_latency_maximum;
            snapshot_route_queue_latency_total <= datapath_route_queue_latency_total;
            snapshot_route_return_latency_samples <=
                datapath_route_return_latency_samples;
            snapshot_route_return_latency_minimum <=
                datapath_route_return_latency_minimum;
            snapshot_route_return_latency_maximum <=
                datapath_route_return_latency_maximum;
            snapshot_route_return_latency_total <=
                datapath_route_return_latency_total;
            snapshot_service_round_trip_latency_samples <=
                datapath_service_round_trip_latency_samples;
            snapshot_service_round_trip_latency_minimum <=
                datapath_service_round_trip_latency_minimum;
            snapshot_service_round_trip_latency_maximum <=
                datapath_service_round_trip_latency_maximum;
            snapshot_service_round_trip_latency_total <=
                datapath_service_round_trip_latency_total;
            snapshot_route_health_event_valid <= datapath_route_health_event_valid;
            snapshot_route_health_event_route_version <=
                datapath_route_health_event_route_version;
            snapshot_route_health_event_service_generation <=
                datapath_route_health_event_service_generation;
            snapshot_route_health_event_observed_cycles <=
                datapath_route_health_event_observed_cycles;
            snapshot_route_health_event_threshold_cycles <=
                datapath_route_health_event_threshold_cycles;
            snapshot_route_health_event_cycle <= datapath_route_health_event_cycle;
            snapshot_route_installs <= datapath_route_installs;
            snapshot_route_commits <= datapath_route_commits;
            snapshot_route_removals <= datapath_route_removals;
            snapshot_quiesce_changes <= quiesce_changes;
            snapshot_threshold_crossings <= datapath_threshold_crossings;
            snapshot_route_change_reason_commits <=
                datapath_route_change_reason_commits;

            response_body[QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                next_snapshot_generation;
            response_body[QSHELL_DATAPATH_SNAPSHOT_RESET_GENERATION_LSB +: 32] =
                reset_generation;
            response_body[QSHELL_DATAPATH_SNAPSHOT_SHELL_CYCLES_LSB +: 64] =
                shell_cycles;
            response_body[QSHELL_DATAPATH_SNAPSHOT_INGRESS_ACCEPTED_LSB +: 64] =
                datapath_ingress_accepted;
            response_body[QSHELL_DATAPATH_SNAPSHOT_INGRESS_REJECTED_LSB +: 64] =
                datapath_ingress_rejected;
            response_body[QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_ACCEPTED_LSB +: 64] =
                datapath_corrections_accepted;
            response_body[QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_REJECTED_LSB +: 64] =
                datapath_corrections_rejected;
            finish_response(opcode, request_id, RESULT_SUCCESS,
                            QSHELL_DATAPATH_SNAPSHOT_BYTES,
                            response_body, 1'b1);
        end
    endtask

    task automatic capture_service_request(
        input logic [15:0] opcode,
        input logic [31:0] request_id,
        input logic [15:0] body_bytes
    );
        begin
            service_request_opcode <= opcode;
            service_request_id <= request_id;
            service_request_body_bytes <= body_bytes;
            service_request_endpoint <= execution_command[128 +: 32];
            service_request_available <= execution_command[128 + 32 +: 8];
            service_request_quarantined <= execution_command[128 + 40 +: 8];
            service_request_state_reserved <= execution_command[128 + 48 +: 16];
            service_request_scheduler_mode <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8];
            service_request_scheduler_reserved <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_RESERVED_LSB +: 24];
            service_request_max_streams <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32];
            service_request_max_records <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32];
            service_request_max_record_beats <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32];
            service_request_interval_cycles <= execution_command[
                128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32];
            service_lookup_slot <= '0;
            service_lookup_match_valid <= 1'b0;
            service_lookup_match_slot <= '0;
            service_lookup_free_valid <= 1'b0;
            service_lookup_free_slot <= '0;
            state <= STATE_SERVICE_LOOKUP;
        end
    endtask

    task automatic execute_service_policy;
        int slot;
        logic scheduler_changed;
        logic [383:0] response_body;
        begin
            response_body = '0;
            service_update_kind <= SERVICE_UPDATE_NONE;
            service_update_create <= 1'b0;
            service_update_increment_generation <= 1'b0;
            case (service_request_opcode)
                16'd16: begin
                    if (service_request_body_bytes !=
                            QSHELL_SET_SERVICE_STATE_BYTES ||
                        service_request_endpoint == 0 ||
                        service_request_available > 8'd1 ||
                        service_request_quarantined > 8'd1 ||
                        service_request_state_reserved != 0 ||
                        (service_request_available[0] &&
                         service_request_quarantined[0])) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                    end else if (!service_lookup_match_valid &&
                                 !service_lookup_free_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, '0, 1'b0);
                    end else begin
                        slot = service_lookup_match_valid ?
                               int'(service_lookup_match_slot) :
                               int'(service_lookup_free_slot);
                        if (service_lookup_match_valid &&
                            (selected_service_desired_available !=
                                 service_request_available[0] ||
                             selected_service_desired_quarantined !=
                                 service_request_quarantined[0]) &&
                            selected_service_generation == 32'hffff_ffff) begin
                            finish_response(service_request_opcode,
                                            service_request_id,
                                            RESULT_CONFLICT, 16'd0, '0, 1'b0);
                        end else begin
                            service_update_kind <= SERVICE_UPDATE_STATE;
                            service_update_slot <= SERVICE_INDEX_W'(slot);
                            service_update_create <=
                                !service_lookup_match_valid;
                            service_update_increment_generation <=
                                service_lookup_match_valid &&
                                (selected_service_desired_available !=
                                     service_request_available[0] ||
                                 selected_service_desired_quarantined !=
                                     service_request_quarantined[0]);
                            service_update_next_generation <=
                                !service_lookup_match_valid ? 32'd1 :
                                ((selected_service_desired_available !=
                                      service_request_available[0] ||
                                  selected_service_desired_quarantined !=
                                      service_request_quarantined[0]) ?
                                     selected_service_generation + 1'b1 :
                                     selected_service_generation);
                            if (service_request_quarantined[0])
                                service_update_lifecycle <= SERVICE_FAULTY;
                            else if (!service_request_available[0])
                                service_update_lifecycle <= SERVICE_EMPTY;
                            else if (selected_slot_decoupled)
                                service_update_lifecycle <= SERVICE_LOADING;
                            else
                                service_update_lifecycle <= SERVICE_RESETTING;
                            state <= STATE_SERVICE_APPLY;
                        end
                    end
                end

                16'd17: begin
                    if (service_request_body_bytes !=
                            QSHELL_READ_SERVICE_STATE_BYTES ||
                        service_request_endpoint == 0) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, '0, 1'b1);
                    end else begin
                        slot = int'(service_lookup_match_slot);
                        response_body[0 +: 32] = selected_service_endpoint_id;
                        response_body[32 +: 8] =
                            {7'd0, selected_service_desired_available};
                        response_body[40 +: 8] =
                            {7'd0, selected_service_desired_quarantined};
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SET_SERVICE_STATE_BYTES,
                                        response_body, 1'b1);
                    end
                end

                16'd18: begin
                    scheduler_changed = service_scheduler_changed;
                    if (service_request_body_bytes !=
                            QSHELL_SERVICE_SCHEDULER_POLICY_BYTES ||
                        service_request_endpoint == 0 ||
                        service_request_scheduler_mode >
                            QSHELL_SCHEDULER_MODE_BOUNDED ||
                        service_request_scheduler_reserved != 0 ||
                        service_request_max_streams == 0 ||
                        service_request_max_records == 0 ||
                        service_request_max_record_beats == 0 ||
                        service_request_interval_cycles == 0 ||
                        (service_request_scheduler_mode ==
                             QSHELL_SCHEDULER_MODE_EXCLUSIVE &&
                         service_request_max_streams != 1)) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, '0, 1'b0);
                    end else if (selected_service_desired_available ||
                                 route_config.table_nonempty) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, '0, 1'b0);
                    end else if (scheduler_changed &&
                                 selected_service_generation ==
                                     32'hffff_ffff) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, '0, 1'b0);
                    end else begin
                        service_update_kind <= SERVICE_UPDATE_SCHEDULER;
                        service_update_slot <= service_lookup_match_slot;
                        service_update_increment_generation <=
                            scheduler_changed;
                        service_update_next_generation <= scheduler_changed ?
                            selected_service_generation + 1'b1 :
                            selected_service_generation;
                        state <= STATE_SERVICE_APPLY;
                    end
                end

                16'd19: begin
                    if (service_request_body_bytes !=
                            QSHELL_READ_SERVICE_SCHEDULER_BYTES ||
                        service_request_endpoint == 0) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, '0, 1'b1);
                    end else begin
                        slot = int'(service_lookup_match_slot);
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] =
                            selected_service_endpoint_id;
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
                            {7'd0, selected_service_scheduler_shared};
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] =
                            selected_service_scheduler_max_streams;
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] =
                            selected_service_scheduler_max_records;
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] =
                            selected_service_scheduler_max_record_beats;
                        response_body[
                            QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] =
                            selected_service_scheduler_interval_cycles;
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SERVICE_SCHEDULER_POLICY_BYTES,
                                        response_body, 1'b1);
                    end
                end

                16'd58: begin
                    if (service_request_body_bytes !=
                            QSHELL_READ_SERVICE_BINDING_BYTES ||
                        service_request_endpoint == 0) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, '0, 1'b1);
                    end else begin
                        slot = int'(service_lookup_match_slot);
                        response_body[QSHELL_SERVICE_BINDING_ENDPOINT_ID_LSB +: 32] =
                            selected_service_endpoint_id;
                        response_body[QSHELL_SERVICE_BINDING_SERVICE_GENERATION_LSB +: 32] =
                            selected_service_generation;
                        response_body[QSHELL_SERVICE_BINDING_PHYSICAL_SLOT_LSB +: 16] =
                            16'(slot);
                        response_body[QSHELL_SERVICE_BINDING_LIFECYCLE_LSB +: 8] =
                            selected_service_lifecycle;
                        response_body[QSHELL_SERVICE_BINDING_AVAILABLE_LSB +: 8] =
                            {7'd0, selected_service_desired_available};
                        response_body[QSHELL_SERVICE_BINDING_QUARANTINED_LSB +: 8] =
                            {7'd0, selected_service_desired_quarantined};
                        response_body[QSHELL_SERVICE_BINDING_SCHEDULER_CONFIGURED_LSB +: 8] =
                            {7'd0, selected_service_scheduler_configured};
                        response_body[QSHELL_SERVICE_BINDING_DECOUPLED_LSB +: 8] =
                            {7'd0, selected_slot_decoupled};
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SERVICE_BINDING_BYTES,
                                        response_body, 1'b1);
                    end
                end

                default: finish_response(service_request_opcode,
                                         service_request_id,
                                         RESULT_UNSUPPORTED,
                                         16'd0, '0, 1'b0);
            endcase
        end
    endtask

    task automatic apply_service_update;
        int slot;
        logic [383:0] response_body;
        begin
            slot = int'(service_update_slot);
            response_body = '0;
            case (service_update_kind)
                SERVICE_UPDATE_STATE: begin
                    if (service_update_create) begin
                        service_state_valid[slot] <= 1'b1;
                        service_endpoint_id[slot] <= service_request_endpoint;
                        service_generation[slot] <= service_update_next_generation;
                        service_scheduler_configured[slot] <= 1'b0;
                        service_scheduler_shared[slot] <= 1'b0;
                        service_scheduler_max_streams[slot] <= 32'd1;
                        service_scheduler_max_records[slot] <= 32'd1;
                        service_scheduler_max_record_beats[slot] <= 32'd1;
                        service_scheduler_interval_cycles[slot] <= 32'd1;
                    end else if (service_update_increment_generation) begin
                        service_generation[slot] <= service_update_next_generation;
                    end
                    service_desired_available[slot] <=
                        service_request_available[0];
                    service_desired_quarantined[slot] <=
                        service_request_quarantined[0];
                    service_init_count[slot] <= '0;
                    service_lifecycle[slot] <= service_update_lifecycle;
                    if (service_update_lifecycle == SERVICE_RESETTING)
                        service_init_count[slot] <= SERVICE_INIT_CYCLES;
                    response_body[0 +: 32] = service_request_endpoint;
                    response_body[32 +: 8] = service_request_available;
                    response_body[40 +: 8] = service_request_quarantined;
                    finish_response(service_request_opcode,
                                    service_request_id, RESULT_SUCCESS,
                                    QSHELL_SET_SERVICE_STATE_BYTES,
                                    response_body, 1'b0);
                end

                SERVICE_UPDATE_SCHEDULER: begin
                    if (service_update_increment_generation)
                        service_generation[slot] <= service_update_next_generation;
                    service_scheduler_configured[slot] <= 1'b1;
                    service_scheduler_shared[slot] <=
                        service_request_scheduler_mode[0];
                    service_scheduler_max_streams[slot] <=
                        service_request_max_streams;
                    service_scheduler_max_records[slot] <=
                        service_request_max_records;
                    service_scheduler_max_record_beats[slot] <=
                        service_request_max_record_beats;
                    service_scheduler_interval_cycles[slot] <=
                        service_request_interval_cycles;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] =
                        service_request_endpoint;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
                        service_request_scheduler_mode;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] =
                        service_request_max_streams;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] =
                        service_request_max_records;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] =
                        service_request_max_record_beats;
                    response_body[
                        QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] =
                        service_request_interval_cycles;
                    finish_response(service_request_opcode,
                                    service_request_id, RESULT_SUCCESS,
                                    QSHELL_SERVICE_SCHEDULER_POLICY_BYTES,
                                    response_body, 1'b0);
                end

                default: finish_response(service_request_opcode,
                                         service_request_id,
                                         RESULT_UNSUPPORTED,
                                         16'd0, '0, 1'b0);
            endcase
        end
    endtask

    task automatic execute_command;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [15:0] body_bytes;
        logic [383:0] response_body;
        logic [31:0] key;
        logic [31:0] next_snapshot_generation;
        int route_index;
        int datapath_service_index;
        int datapath_latency_route_index;
        logic [7:0] latency_metric;
        logic [7:0] telemetry_path;
        logic [15:0] rejection_code;
        logic [7:0] route_change_reason;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            body_bytes = execution_command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            response_body = '0;
            route_index = -1;
            datapath_service_index = -1;
            datapath_latency_route_index = -1;
            latency_metric = '0;
            telemetry_path = '0;
            rejection_code = '0;
            route_change_reason = '0;
            if (!command_header_valid()) begin
                finish_response(opcode, request_id, RESULT_MALFORMED, 16'd0, '0, 1'b0);
            end else begin
                case (opcode)
                    16'd1: begin // install_route
                        if (body_bytes != QSHELL_INSTALL_ROUTE_BYTES ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB + 31] ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB + 31]) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_INSTALL;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd2: begin // stage_route
                        if (body_bytes != QSHELL_STAGE_ROUTE_BYTES ||
                            execution_command[128 + QSHELL_STAGE_ROUTE_CAPABILITY_ID_LSB +: 32] == 32'd0 ||
                            execution_command[128 + QSHELL_STAGE_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_STAGE;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd3: begin // remove_route
                        key = execution_command[128 +: 32];
                        if (body_bytes != QSHELL_REMOVE_ROUTE_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_REMOVE;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd4: begin // read_route
                        key = execution_command[128 +: 32];
                        if (body_bytes != QSHELL_READ_ROUTE_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_READ;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd59: begin // fence_route
                        key = execution_command[128 +: 32];
                        if (body_bytes != QSHELL_FENCE_ROUTE_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_FENCE;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd16, 16'd17, 16'd18, 16'd19, 16'd58: begin
                        capture_service_request(opcode, request_id, body_bytes);
                    end

                    16'd32: begin // snapshot_counters
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            next_snapshot_generation = snapshot_generation + 1'b1;
                            snapshot_generation <= next_snapshot_generation;
                            response_body[0 +: 32] = next_snapshot_generation;
                            response_body[32 +: 32] = reset_generation;
                            response_body[64 +: 64] = accepted_commands + 1'b1;
                            response_body[128 +: 64] = rejected_commands;
                            response_body[192 +: 64] = readback_commands + 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_COUNTER_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd33: begin // get_control_status
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            response_body[0 +: 32] = reset_generation;
                            response_body[32 +: 8] = {7'd0, route_config.table_nonempty};
                            response_body[40 +: 8] = {7'd0, |service_state_valid};
                            response_body[48 +: 8] = {7'd0, quiesced};
                            response_body[56 +: 8] = {7'd0, faulted};
                            response_body[64 +: 32] = snapshot_generation;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_CONTROL_STATUS_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd34: begin // set_quiesce
                        if (body_bytes != QSHELL_SET_QUIESCE_BYTES ||
                            execution_command[128 +: 8] > 8'd1 ||
                            execution_command[136 +: 56] != 56'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            if (quiesced != execution_command[128])
                                quiesce_changes <=
                                    saturating_increment(quiesce_changes);
                            quiesced <= execution_command[128];
                            response_body[0 +: 64] = execution_command[128 +: 64];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_SET_QUIESCE_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    16'd35: begin // snapshot_datapath
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (datapath_snapshot_generation == 32'hffff_ffff) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT, 16'd0, '0, 1'b0);
                        end else begin
                            // Capture on the following edge from a registered
                            // request and publish the response only afterwards.
                            datapath_snapshot_capture <= 1'b1;
                            state <= STATE_DATAPATH_SNAPSHOT;
                        end
                    end

                    16'd36: begin // read_datapath_route
                        route_index = execution_command[
                            128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32];
                        if (body_bytes !=
                            QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (route_index < 0 || route_index >= ROUTE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                                snapshot_route_capability_id[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_CURRENT_OCCUPANCY_LSB +: 32] =
                                snapshot_route_occupancy[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_HIGH_WATER_OCCUPANCY_LSB +: 32] =
                                snapshot_route_high_water_occupancy[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_ENQUEUED_RECORDS_LSB +: 64] =
                                snapshot_route_enqueued_records[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_DEQUEUED_RECORDS_LSB +: 64] =
                                snapshot_route_dequeued_records[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_OVERFLOW_ATTEMPTS_LSB +: 64] =
                                snapshot_route_overflow_attempts[route_index];
                            response_body[QSHELL_DATAPATH_ROUTE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] =
                                snapshot_route_backpressure_cycles[route_index];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_ROUTE_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd37: begin // read_datapath_service
                        datapath_service_index = execution_command[
                            128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32];
                        if (body_bytes !=
                            QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (datapath_service_index < 0 ||
                                     datapath_service_index >= SERVICE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] !=
                                         snapshot_service_endpoint_id[datapath_service_index] ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] !=
                                         snapshot_service_generation[datapath_service_index]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                                datapath_service_index[15:0];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                                {5'd0, snapshot_service_lifecycle[datapath_service_index]};
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                                snapshot_service_endpoint_id[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                                snapshot_service_generation[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_RECORDS_LSB +: 64] =
                                snapshot_service_request_records[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_OUTPUT_BEATS_LSB +: 64] =
                                snapshot_service_output_beats[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] =
                                snapshot_service_backpressure_cycles[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_SNAPSHOT_INVALIDATED_RECORDS_LSB +: 64] =
                                snapshot_service_invalidated_records[datapath_service_index];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_SERVICE_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd38: begin // read_datapath_service_health
                        datapath_service_index = execution_command[
                            128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32];
                        if (body_bytes !=
                            QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (datapath_service_index < 0 ||
                                     datapath_service_index >= SERVICE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] !=
                                         snapshot_service_endpoint_id[datapath_service_index] ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] !=
                                         snapshot_service_generation[datapath_service_index]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                                datapath_service_index[15:0];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                                {5'd0, snapshot_service_lifecycle[datapath_service_index]};
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                                snapshot_service_endpoint_id[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                                snapshot_service_generation[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_CHANGES_LSB +: 64] =
                                snapshot_service_lifecycle_changes[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_GENERATION_CHANGES_LSB +: 64] =
                                snapshot_service_generation_changes[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_HEALTHY_ENTRIES_LSB +: 64] =
                                snapshot_service_healthy_entries[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_FAULT_ENTRIES_LSB +: 64] =
                                snapshot_service_fault_entries[datapath_service_index];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd39: begin // read_datapath_route_latency
                        datapath_latency_route_index = execution_command[
                            128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32];
                        latency_metric = execution_command[
                            128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8];
                        if (body_bytes !=
                                QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES ||
                            execution_command[
                                128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_RESERVED_LSB +: 24] != 0 ||
                            (latency_metric != QSHELL_LATENCY_METRIC_DISPATCH &&
                             latency_metric != QSHELL_LATENCY_METRIC_QUEUE &&
                             latency_metric != QSHELL_LATENCY_METRIC_RETURN_PATH)) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (datapath_latency_route_index < 0 ||
                                     datapath_latency_route_index >= ROUTE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] !=
                                     snapshot_route_capability_id[
                                         datapath_latency_route_index]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_SLOT_LSB +: 16] =
                                datapath_latency_route_index[15:0];
                            response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_METRIC_LSB +: 8] =
                                latency_metric;
                            response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                                snapshot_route_capability_id[
                                    datapath_latency_route_index];
                            case (latency_metric)
                                QSHELL_LATENCY_METRIC_DISPATCH: begin
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                                        snapshot_route_dispatch_latency_samples[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_dispatch_latency_minimum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_dispatch_latency_maximum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                                        snapshot_route_dispatch_latency_total[
                                            datapath_latency_route_index];
                                end
                                QSHELL_LATENCY_METRIC_QUEUE: begin
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                                        snapshot_route_queue_latency_samples[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_queue_latency_minimum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_queue_latency_maximum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                                        snapshot_route_queue_latency_total[
                                            datapath_latency_route_index];
                                end
                                default: begin
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                                        snapshot_route_return_latency_samples[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_return_latency_minimum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                                        snapshot_route_return_latency_maximum[
                                            datapath_latency_route_index];
                                    response_body[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                                        snapshot_route_return_latency_total[
                                            datapath_latency_route_index];
                                end
                            endcase
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd40: begin // read_datapath_service_latency
                        datapath_service_index = execution_command[
                            128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32];
                        if (body_bytes !=
                            QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (datapath_service_index < 0 ||
                                     datapath_service_index >= SERVICE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] !=
                                         snapshot_service_endpoint_id[datapath_service_index] ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] !=
                                         snapshot_service_generation[datapath_service_index]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                                datapath_service_index[15:0];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                                {5'd0, snapshot_service_lifecycle[datapath_service_index]};
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                                snapshot_service_endpoint_id[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                                snapshot_service_generation[datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                                snapshot_service_round_trip_latency_samples[
                                    datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                                snapshot_service_round_trip_latency_minimum[
                                    datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                                snapshot_service_round_trip_latency_maximum[
                                    datapath_service_index];
                            response_body[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                                snapshot_service_round_trip_latency_total[
                                    datapath_service_index];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd41: begin // configure_route_health_threshold
                        if (body_bytes != QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES ||
                            execution_command[
                                128 + QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] == 0 ||
                            execution_command[
                                128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] > 1 ||
                            execution_command[
                                128 + QSHELL_ROUTE_HEALTH_THRESHOLD_RESERVED_LSB +: 24] != 0 ||
                            (execution_command[
                                 128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] == 1 &&
                             execution_command[
                                 128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] == 0) ||
                            (execution_command[
                                 128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] == 0 &&
                             execution_command[
                                 128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] != 0)) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_CONFIGURE_THRESHOLD;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd42: begin // read_route_health_threshold
                        if (body_bytes != QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_READ_THRESHOLD;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd43: begin // read_route_health_event
                        route_index = execution_command[
                            128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB +: 32];
                        if (body_bytes != QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else if (route_index < 0 || route_index >= ROUTE_SLOTS) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, '0, 1'b1);
                        end else if (execution_command[
                                         128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] !=
                                     snapshot_route_capability_id[route_index]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                                snapshot_route_capability_id[route_index];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_EVENT_VALID_LSB +: 8] =
                                {7'd0, snapshot_route_health_event_valid[route_index]};
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_VERSION_LSB +: 32] =
                                snapshot_route_health_event_route_version[route_index];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_SERVICE_GENERATION_LSB +: 32] =
                                snapshot_route_health_event_service_generation[route_index];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_SLOT_LSB +: 16] =
                                route_index[15:0];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_OBSERVED_ROUND_TRIP_CYCLES_LSB +: 64] =
                                snapshot_route_health_event_observed_cycles[route_index];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_THRESHOLD_CYCLES_LSB +: 64] =
                                snapshot_route_health_event_threshold_cycles[route_index];
                            response_body[QSHELL_ROUTE_HEALTH_EVENT_EVENT_CYCLE_LSB +: 64] =
                                snapshot_route_health_event_cycle[route_index];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_ROUTE_HEALTH_EVENT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd44: begin // clear_route_health_event
                        if (body_bytes != QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_CLEAR_HEALTH_EVENT;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd45: begin // read_datapath_rejection_reason
                        telemetry_path = execution_command[
                            128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_PATH_LSB +: 8];
                        rejection_code = execution_command[
                            128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 16];
                        if (body_bytes !=
                                QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES ||
                            execution_command[
                                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_RESERVED_LSB +: 8] != 0 ||
                            (telemetry_path != QSHELL_TELEMETRY_PATH_INGRESS &&
                             telemetry_path != QSHELL_TELEMETRY_PATH_CORRECTION) ||
                            rejection_code == 0 ||
                            rejection_code >= QSHELL_ERROR_CODE_COUNT) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            pending_rejection_telemetry_path <= telemetry_path;
                            pending_rejection_code <= rejection_code;
                            telemetry_rejection_read_index <= rejection_code[6:0];
                            state <= STATE_REJECTION_READ;
                        end
                    end

                    16'd46: begin // read_datapath_control_events
                        if (body_bytes !=
                            QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_BYTES) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, '0, 1'b1);
                        end else begin
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_RESET_GENERATION_LSB +: 32] =
                                reset_generation;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_INSTALLS_LSB +: 64] =
                                snapshot_route_installs;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_COMMITS_LSB +: 64] =
                                snapshot_route_commits;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_REMOVALS_LSB +: 64] =
                                snapshot_route_removals;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_QUIESCE_CHANGES_LSB +: 64] =
                                snapshot_quiesce_changes;
                            response_body[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_THRESHOLD_CROSSINGS_LSB +: 64] =
                                snapshot_threshold_crossings;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd47: begin // install_route_fallback
                        if (body_bytes != QSHELL_ROUTE_FALLBACK_BYTES ||
                            execution_command[
                                128 + QSHELL_ROUTE_FALLBACK_CAPABILITY_ID_LSB +: 32] == 0 ||
                            execution_command[
                                128 + QSHELL_ROUTE_FALLBACK_DECODER_ENDPOINT_ID_LSB +: 32] == 0) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_INSTALL_FALLBACK;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd48: begin // remove_route_fallback
                        if (body_bytes != QSHELL_ROUTE_CHANGE_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_REMOVE_FALLBACK;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd49: begin // trigger_route_fallback
                        if (body_bytes != QSHELL_ROUTE_CHANGE_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_TRIGGER_FALLBACK;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd50: begin // cancel_route_change
                        if (body_bytes != QSHELL_ROUTE_CHANGE_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_CANCEL_CHANGE;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd51: begin // read_route_binding
                        if (body_bytes != QSHELL_ROUTE_CHANGE_KEY_BYTES ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_READ_BINDING;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd52: begin // read_datapath_route_change_reason
                        route_change_reason = execution_command[
                            128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 8];
                        if (body_bytes !=
                                QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_BYTES ||
                            execution_command[
                                128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_RESERVED_LSB +: 24] != 0 ||
                            route_change_reason ==
                                QSHELL_ROUTE_CHANGE_REASON_NONE ||
                            int'(route_change_reason) >=
                                QSHELL_ROUTE_CHANGE_REASON_COUNT) begin
                            finish_response(opcode, request_id,
                                            RESULT_INVALID_BODY, 16'd0,
                                            '0, 1'b0);
                        end else if (execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] == 0 ||
                                     execution_command[
                                         128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] !=
                                         datapath_snapshot_generation) begin
                            finish_response(opcode, request_id,
                                            RESULT_CONFLICT, 16'd0,
                                            '0, 1'b1);
                        end else begin
                            response_body[
                                QSHELL_DATAPATH_ROUTE_CHANGE_REASON_SNAPSHOT_GENERATION_LSB +: 32] =
                                datapath_snapshot_generation;
                            response_body[
                                QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REASON_LSB +: 8] =
                                route_change_reason;
                            response_body[
                                QSHELL_DATAPATH_ROUTE_CHANGE_REASON_COMMITS_LSB +: 64] =
                                snapshot_route_change_reason_commits[
                                    route_change_reason];
                            finish_response(
                                opcode, request_id, RESULT_SUCCESS,
                                QSHELL_DATAPATH_ROUTE_CHANGE_REASON_BYTES,
                                response_body, 1'b1);
                        end
                    end

                    16'd53: begin // initialize_frame_context
                        if (body_bytes != 16'(QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES) ||
                            execution_command[128 +
                                QSHELL_INITIALIZE_FRAME_CONTEXT_RESERVED_LSB +: 16] != 0 ||
                            execution_command[128 +
                                QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] == 0 ||
                            execution_command[128 +
                                QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] == 0 ||
                            execution_command[128 +
                                QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] > 16'd256) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            frame_operation <= 3'd0;
                            state <= STATE_FRAME_REQUEST;
                        end
                    end
                    16'd54: begin // read_frame_context
                        if (body_bytes != 16'(QSHELL_FRAME_CONTEXT_ID_KEY_BYTES) ||
                            execution_command[128 +: 32] == 0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            frame_operation <= 3'd1;
                            state <= STATE_FRAME_REQUEST;
                        end
                    end
                    16'd55: begin // read_frame_word
                        if (body_bytes != 16'(QSHELL_FRAME_WORD_REQUEST_BYTES) ||
                            execution_command[128 +: 32] == 0 ||
                            execution_command[160 +: 32] == 0 ||
                            execution_command[128 +
                                QSHELL_FRAME_WORD_REQUEST_RESERVED_LSB +: 16] != 0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            frame_operation <= 3'd2;
                            state <= STATE_FRAME_REQUEST;
                        end
                    end
                    16'd56, 16'd57: begin // clear/release_frame_context
                        if (body_bytes != 16'(QSHELL_FRAME_CONTEXT_KEY_BYTES) ||
                            execution_command[128 +: 32] == 0 ||
                            execution_command[160 +: 32] == 0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            frame_operation <= opcode == 16'd56 ? 3'd3 : 3'd4;
                            state <= STATE_FRAME_REQUEST;
                        end
                    end

                    16'd60, 16'd61, 16'd62: begin // slot trace clear/arm/freeze
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else if (!SLOT_TRACE_SUPPORTED) begin
                            finish_response(opcode, request_id, RESULT_UNSUPPORTED,
                                            16'd0, '0, 1'b0);
                        end else begin
                            if (opcode == 16'd60) slot_trace_clear <= 1'b1;
                            if (opcode == 16'd61) slot_trace_arm <= 1'b1;
                            if (opcode == 16'd62) slot_trace_freeze <= 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            16'd0, '0, 1'b0);
                        end
                    end
                    16'd63: begin // read_slot_trace_status
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            response_body[0 +: 32] = slot_trace_epoch;
                            response_body[32 +: 32] = SLOT_TRACE_SUPPORTED
                                ? 32'd16 : 32'd0;
                            response_body[64 +: 32] = {{27{1'b0}}, slot_trace_count};
                            response_body[96 +: 32] = {28'd0, slot_trace_invalid,
                                slot_trace_overflow, slot_trace_frozen,
                                slot_trace_enabled};
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_SLOT_TRACE_STATUS_BYTES,
                                            response_body, 1'b1);
                        end
                    end
                    16'd64: begin // read_slot_trace_record
                        if (body_bytes != QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES ||
                            execution_command[128 +: 32] != slot_trace_epoch ||
                            execution_command[160 +: 32] >= slot_trace_count ||
                            execution_command[192 +: 32] > 1 ||
                            !slot_trace_frozen || slot_trace_overflow ||
                            slot_trace_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, '0, 1'b0);
                        end else begin
                            slot_trace_read_index <= execution_command[160 +: 5];
                            slot_trace_expected_epoch <= execution_command[128 +: 32];
                            slot_trace_expected_count <= slot_trace_count;
                            slot_trace_read_part <= execution_command[192];
                            slot_trace_read_request <= 1'b1;
                            state <= STATE_SLOT_TRACE_READ;
                        end
                    end
                    16'd255: begin // reset_epoch
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_operation <= ROUTE_RESET;
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    default:
                        finish_response(opcode, request_id, RESULT_UNSUPPORTED, 16'd0, '0, 1'b0);
                endcase
            end
        end
    endtask

    always_comb begin
        route_config.valid = state == STATE_ROUTE_REQUEST;
        route_config.op = route_operation;
        route_config.capability_id = execution_command[128 +: 32];
        route_config.context_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32];
        route_config.source_endpoint_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32];
        route_config.decoder_endpoint_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32];
        if (route_operation == ROUTE_STAGE)
            route_config.decoder_endpoint_id =
                execution_command[128 + QSHELL_STAGE_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32];
        if (route_operation == ROUTE_INSTALL_FALLBACK)
            route_config.decoder_endpoint_id = execution_command[
                128 + QSHELL_ROUTE_FALLBACK_DECODER_ENDPOINT_ID_LSB +: 32];
        route_config.correction_endpoint_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32];
        route_config.syndrome_schema_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32];
        route_config.correction_schema_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32];
        route_config.initial_round_id =
            execution_command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32];
        route_config.initial_route_version =
            execution_command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32];
        route_config.output_window_rounds =
            execution_command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32];
        route_config.queue_limit_records =
            execution_command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32];
        route_config.threshold_enabled =
            execution_command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB];
        route_config.maximum_round_trip_cycles = execution_command[
            128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64];
        route_config.response_ready = state == STATE_ROUTE_RESPONSE;

        frame_config.valid = state == STATE_FRAME_REQUEST;
        frame_config.op = frame_operation;
        frame_config.context_id = execution_command[128 +: 32];
        frame_config.frame_generation = execution_command[160 +: 32];
        frame_config.qubit_count = execution_command[
            128 + QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16];
        frame_config.word_index = execution_command[
            128 + QSHELL_FRAME_WORD_REQUEST_WORD_INDEX_LSB +: 16];
        frame_config.response_ready = state == STATE_FRAME_RESPONSE;

        service_lifecycle_change_pending = '0;
        service_generation_change_pending = '0;
        effective_service_lifecycle_changes = service_lifecycle_changes;
        effective_service_generation_changes = service_generation_changes;
        effective_service_healthy_entries = service_healthy_entries;
        effective_service_fault_entries = service_fault_entries;
        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            service_lifecycle_change_pending[slot] =
                service_state_valid[slot] &&
                service_lifecycle[slot] != observed_service_lifecycle[slot];
            service_generation_change_pending[slot] =
                service_state_valid[slot] &&
                service_generation[slot] != observed_service_generation[slot];
            if (service_lifecycle_change_pending[slot]) begin
                effective_service_lifecycle_changes[slot] =
                    saturating_increment(service_lifecycle_changes[slot]);
                if (service_lifecycle[slot] == SERVICE_HEALTHY)
                    effective_service_healthy_entries[slot] =
                        saturating_increment(service_healthy_entries[slot]);
                if (service_lifecycle[slot] == SERVICE_FAULTY)
                    effective_service_fault_entries[slot] =
                        saturating_increment(service_fault_entries[slot]);
            end
            if (service_generation_change_pending[slot])
                effective_service_generation_changes[slot] =
                    saturating_increment(service_generation_changes[slot]);

            // The decoupler output is registered once, like every other
            // consumer of it in the service, so availability follows it by
            // the same single cycle.
            service_available[slot] = service_state_valid[slot] &&
                                      service_lifecycle[slot] == SERVICE_HEALTHY &&
                                      !slot_decoupled_d[slot];
            service_quarantined[slot] = service_state_valid[slot] &&
                                        service_lifecycle[slot] == SERVICE_FAULTY;
        end
        faulted = |service_quarantined;

        // No handshake completes while the target is held in reset.
        s_axi_ctrl.awready = aresetn && !aw_held && !bvalid;
        s_axi_ctrl.wready = aresetn && !w_held && !bvalid;
        s_axi_ctrl.bvalid = bvalid;
        s_axi_ctrl.bresp = bresp;
        s_axi_ctrl.arready = aresetn && !rvalid;
        s_axi_ctrl.rvalid = rvalid;
        s_axi_ctrl.rresp = rresp;
        s_axi_ctrl.rdata = rdata;

        aw_accept = s_axi_ctrl.awvalid && s_axi_ctrl.awready;
        w_accept = s_axi_ctrl.wvalid && s_axi_ctrl.wready;
        write_commit = !bvalid && (aw_held || aw_accept) && (w_held || w_accept);
        write_addr = aw_held ? held_awaddr : s_axi_ctrl.awaddr;
        write_data = w_held ? held_wdata : s_axi_ctrl.wdata;
        write_strb = w_held ? held_wstrb : s_axi_ctrl.wstrb;

        write_allowed = 1'b0;
        if (is_command_word(write_addr[11:0])) begin
            write_allowed = state == STATE_IDLE;
        end else if (write_addr[11:0] == REG_DOORBELL) begin
            write_allowed = state == STATE_IDLE && write_strb == 8'hff &&
                            write_data[63] && write_data[62:16] == 47'd0 &&
                            write_data[15:0] >= QSHELL_CONTROL_HEADER_BYTES &&
                            write_data[15:0] <= COMMAND_BYTES;
        end else if (write_addr[11:0] == REG_ACK) begin
            write_allowed = state == STATE_DONE && write_strb == 8'hff &&
                            write_data[63] && write_data[62:32] == 31'd0 &&
                            write_data[31:0] == response_request_id;
        end
    end

    always_ff @(posedge aclk) begin : select_service
        int slot;
        slot = service_lookup_match_valid ? int'(service_lookup_match_slot) :
                                            int'(service_lookup_free_slot);
        selected_service_desired_available <= service_desired_available[slot];
        selected_service_desired_quarantined <= service_desired_quarantined[slot];
        selected_service_generation <= service_generation[slot];
        selected_service_endpoint_id <= service_endpoint_id[slot];
        selected_service_scheduler_shared <= service_scheduler_shared[slot];
        selected_service_scheduler_max_streams <= service_scheduler_max_streams[slot];
        selected_service_scheduler_max_records <= service_scheduler_max_records[slot];
        selected_service_scheduler_max_record_beats <= service_scheduler_max_record_beats[slot];
        selected_service_scheduler_interval_cycles <= service_scheduler_interval_cycles[slot];
        selected_service_lifecycle <= service_lifecycle[slot];
        selected_service_scheduler_configured <= service_scheduler_configured[slot];
        selected_slot_decoupled <= slot_decoupled[slot];
    end

    // The command buffer is payload: it is interpreted only after a
    // doorbell publishes its length, so reset does not reach its enables.
    // Command-word writes travel as a registered token (word one-hot, data,
    // strobes) and land one cycle later. A doorbell is a separate AXI-Lite
    // transaction that commits at least one cycle after this write's commit,
    // and capture reads the buffer one cycle after the doorbell, so the
    // command is complete when captured.
    logic [7:0] command_write_word;
    logic [63:0] command_write_data;
    logic [7:0] command_write_strb;
    always_ff @(posedge aclk) begin
        command_write_word <= '0;
        if (aresetn && write_commit && write_allowed && is_command_word(write_addr[11:0]))
            command_write_word[(write_addr[11:0] - COMMAND_BASE) >> 3] <= 1'b1;
        command_write_data <= write_data;
        command_write_strb <= write_strb;
    end
    always_ff @(posedge aclk) begin
        for (int word = 0; word < 8; word++)
            for (int byte_index = 0; byte_index < 8; byte_index++)
                if (command_write_word[word] && command_write_strb[byte_index])
                    command_buffer[word * 64 + byte_index * 8 +: 8] <=
                        command_write_data[byte_index * 8 +: 8];
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            state <= STATE_IDLE;
            // Buffer payloads are inaccessible until their published lengths
            // and state make them valid.
            submitted_bytes <= '0;
            response_bytes <= '0;
            response_result <= '0;
            response_request_id <= '0;
            route_operation <= ROUTE_INSTALL;
            frame_operation <= '0;
            service_request_opcode <= '0;
            service_request_id <= '0;
            service_request_body_bytes <= '0;
            service_request_endpoint <= '0;
            service_request_available <= '0;
            service_request_quarantined <= '0;
            service_request_state_reserved <= '0;
            service_request_scheduler_mode <= '0;
            service_request_scheduler_reserved <= '0;
            service_request_max_streams <= '0;
            service_request_max_records <= '0;
            service_request_max_record_beats <= '0;
            service_request_interval_cycles <= '0;
            service_lookup_slot <= '0;
            service_lookup_match_valid <= 1'b0;
            service_lookup_match_slot <= '0;
            service_lookup_free_valid <= 1'b0;
            service_lookup_free_slot <= '0;
            service_update_kind <= SERVICE_UPDATE_NONE;
            service_update_slot <= '0;
            service_update_create <= 1'b0;
            service_update_increment_generation <= 1'b0;
            service_update_next_generation <= 32'd1;
            service_update_lifecycle <= SERVICE_EMPTY;
            service_state_valid <= '0;
            service_endpoint_id <= '0;
            service_desired_available <= '0;
            service_desired_quarantined <= '0;
            service_generation <= '0;
            service_lifecycle <= '0;
            service_scheduler_configured <= '0;
            service_scheduler_shared <= '0;
            service_scheduler_max_streams <= '0;
            service_scheduler_max_records <= '0;
            service_scheduler_max_record_beats <= '0;
            service_scheduler_interval_cycles <= '0;
            slot_decoupled_d <= '0;
            service_init_count <= '0;
            quiesced <= 1'b0;
            reset_generation <= '0;
            reset_epoch_commit <= 1'b0;
            snapshot_generation <= '0;
            accepted_commands <= '0;
            rejected_commands <= '0;
            readback_commands <= '0;
            shell_cycles <= '0;
            quiesce_changes <= '0;
            datapath_snapshot_generation <= '0;
            datapath_snapshot_capture <= 1'b0;
            telemetry_rejection_read_index <= '0;
            pending_rejection_telemetry_path <= '0;
            pending_rejection_code <= '0;
            slot_trace_clear <= 1'b0;
            slot_trace_arm <= 1'b0;
            slot_trace_freeze <= 1'b0;
            slot_trace_read_request <= 1'b0;
            slot_trace_read_index <= '0;
            // Generation zero makes all snapshot payload inaccessible.
            observed_service_lifecycle <= '0;
            observed_service_generation <= '0;
            service_lifecycle_changes <= '0;
            service_generation_changes <= '0;
            service_healthy_entries <= '0;
            service_fault_entries <= '0;
            aw_held <= 1'b0;
            w_held <= 1'b0;
            held_awaddr <= '0;
            held_awprot <= '0;
            held_wdata <= '0;
            held_wstrb <= '0;
            bvalid <= 1'b0;
            bresp <= 2'b00;
            rvalid <= 1'b0;
            rresp <= 2'b00;
            rdata <= '0;
        end else begin
            reset_epoch_commit <= 1'b0;
            slot_trace_clear <= 1'b0;
            slot_trace_arm <= 1'b0;
            slot_trace_freeze <= 1'b0;
            slot_trace_read_request <= 1'b0;
            if (shell_cycles != 64'hffff_ffff_ffff_ffff)
                shell_cycles <= shell_cycles + 1'b1;

            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                slot_decoupled_d[slot] <= slot_decoupled[slot];
                if (service_lifecycle_change_pending[slot]) begin
                    observed_service_lifecycle[slot] <= service_lifecycle[slot];
                    service_lifecycle_changes[slot] <=
                        effective_service_lifecycle_changes[slot];
                    service_healthy_entries[slot] <=
                        effective_service_healthy_entries[slot];
                    service_fault_entries[slot] <=
                        effective_service_fault_entries[slot];
                end
                if (service_generation_change_pending[slot]) begin
                    observed_service_generation[slot] <= service_generation[slot];
                    service_generation_changes[slot] <=
                        effective_service_generation_changes[slot];
                end
                if (service_state_valid[slot]) begin
                    if (service_generation[slot] == 32'hffff_ffff &&
                        service_lifecycle[slot] == SERVICE_FAULTY) begin
                        service_lifecycle[slot] <= SERVICE_FAULTY;
                    end else if (slot_decoupled[slot] && !slot_decoupled_d[slot]) begin
                        if (service_generation[slot] == 32'hffff_ffff) begin
                            service_lifecycle[slot] <= SERVICE_FAULTY;
                        end else begin
                            service_generation[slot] <=
                                service_generation[slot] + 1'b1;
                            service_lifecycle[slot] <= SERVICE_QUIESCING;
                        end
                        service_init_count[slot] <= '0;
                    end else if (slot_decoupled[slot]) begin
                        if (service_desired_quarantined[slot]) begin
                            service_lifecycle[slot] <= SERVICE_FAULTY;
                        end else if (service_desired_available[slot]) begin
                            if (service_lifecycle[slot] == SERVICE_QUIESCING)
                                service_lifecycle[slot] <= SERVICE_LOADING;
                        end else begin
                            service_lifecycle[slot] <= SERVICE_EMPTY;
                        end
                    end else if (service_desired_quarantined[slot]) begin
                        service_lifecycle[slot] <= SERVICE_FAULTY;
                    end else if (!service_desired_available[slot]) begin
                        service_lifecycle[slot] <= SERVICE_EMPTY;
                    end else if (slot_decoupled_d[slot] ||
                                 service_lifecycle[slot] == SERVICE_LOADING ||
                                 service_lifecycle[slot] == SERVICE_QUIESCING) begin
                        service_lifecycle[slot] <= SERVICE_RESETTING;
                        service_init_count[slot] <= SERVICE_INIT_CYCLES;
                    end else if (service_lifecycle[slot] == SERVICE_RESETTING) begin
                        if (service_init_count[slot] > 1) begin
                            service_init_count[slot] <=
                                service_init_count[slot] - 1'b1;
                        end else begin
                            service_init_count[slot] <= '0;
                            service_lifecycle[slot] <= SERVICE_HEALTHY;
                        end
                    end
                end
            end

            if (state == STATE_RESPONSE_BUILD) begin
                response_buffer[response_build_word*64 +: 64] <=
                    response_staging[response_build_word*64 +: 64];
                if (response_build_word == 3'd7) begin
                    state <= STATE_DONE;
                    response_build_word <= '0;
                end else begin
                    response_build_word <= response_build_word + 1'b1;
                end
            end else if (state == STATE_CAPTURE) begin
                // Isolate AXI-Lite writes from command decode and all
                // operation-specific control.  The payload bank itself has no
                // execution fanout.
                execution_command <= command_buffer;
                state <= STATE_EXECUTE;
            end else if (state == STATE_EXECUTE) begin
                execute_command();
            end else if (state == STATE_SERVICE_LOOKUP) begin
                if (!service_lookup_match_valid &&
                    service_state_valid[service_lookup_slot] &&
                    service_endpoint_id[service_lookup_slot] ==
                        service_request_endpoint) begin
                    service_lookup_match_valid <= 1'b1;
                    service_lookup_match_slot <= service_lookup_slot;
                end
                if (!service_lookup_free_valid &&
                    !service_state_valid[service_lookup_slot]) begin
                    service_lookup_free_valid <= 1'b1;
                    service_lookup_free_slot <= service_lookup_slot;
                end
                if (service_lookup_slot ==
                    SERVICE_INDEX_W'(SERVICE_SLOTS - 1)) begin
                    state <= STATE_SERVICE_SELECT;
                end else begin
                    service_lookup_slot <= service_lookup_slot + 1'b1;
                end
            end else if (state == STATE_SERVICE_SELECT) begin
                // selected_* now hold the matched (or free) slot's state.
                state <= STATE_SERVICE_POLICY;
            end else if (state == STATE_SERVICE_POLICY) begin
                if (service_request_opcode == 16'd18) begin : capture_scheduler_change
                    int slot;
                    service_scheduler_changed <= 1'b0;
                    if (service_lookup_match_valid) begin
                        slot = int'(service_lookup_match_slot);
                        service_scheduler_changed <=
                            !selected_service_scheduler_configured ||
                            selected_service_scheduler_shared !=
                                service_request_scheduler_mode[0] ||
                            selected_service_scheduler_max_streams !=
                                service_request_max_streams ||
                            selected_service_scheduler_max_records !=
                                service_request_max_records ||
                            selected_service_scheduler_max_record_beats !=
                                service_request_max_record_beats ||
                            selected_service_scheduler_interval_cycles !=
                                service_request_interval_cycles;
                    end
                    state <= STATE_SERVICE_SCHEDULER_POLICY;
                end else begin
                    execute_service_policy();
                end
            end else if (state == STATE_SERVICE_SCHEDULER_POLICY) begin
                execute_service_policy();
            end else if (state == STATE_SERVICE_APPLY) begin
                apply_service_update();
            end
            // The request register is asserted only in the snapshot state.
            // Gate the wide bank directly from that FD so synthesis can honor
            // MAX_FANOUT instead of creating one unreplicable state/capture LUT.
            if (datapath_snapshot_capture) begin
                // Producer-local snapshot banks capture on this edge. Wait a
                // cycle before consuming their registered outputs.
                datapath_snapshot_capture <= 1'b0;
                state <= STATE_SNAPSHOT_WAIT;
            end else if (state == STATE_SNAPSHOT_WAIT &&
                         telemetry_snapshot_ready) begin
                state <= STATE_SNAPSHOT_FINISH;
            end else if (state == STATE_SNAPSHOT_FINISH) begin
                finish_datapath_snapshot();
            end else if (state == STATE_REJECTION_READ) begin
                state <= STATE_REJECTION_RESPONSE;
            end else if (state == STATE_REJECTION_RESPONSE) begin : finish_rejection_read
                logic [383:0] rejection_body;
                rejection_body = '0;
                rejection_body[
                    QSHELL_DATAPATH_REJECTION_REASON_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                rejection_body[
                    QSHELL_DATAPATH_REJECTION_REASON_PATH_LSB +: 8] =
                    pending_rejection_telemetry_path;
                rejection_body[
                    QSHELL_DATAPATH_REJECTION_REASON_ERROR_CODE_LSB +: 16] =
                    pending_rejection_code;
                rejection_body[
                    QSHELL_DATAPATH_REJECTION_REASON_COUNT_LSB +: 64] =
                    pending_rejection_telemetry_path ==
                        QSHELL_TELEMETRY_PATH_INGRESS ?
                        telemetry_ingress_rejection_read_data :
                        telemetry_correction_rejection_read_data;
                finish_response(
                    16'd45,
                    execution_command[
                        QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                    RESULT_SUCCESS,
                    QSHELL_DATAPATH_REJECTION_REASON_BYTES,
                    rejection_body,
                    1'b1);
            end else if (state == STATE_SLOT_TRACE_READ &&
                         (slot_trace_read_valid ||
                          slot_trace_epoch != slot_trace_expected_epoch ||
                          slot_trace_count != slot_trace_expected_count ||
                          !slot_trace_frozen || slot_trace_overflow ||
                          slot_trace_invalid)) begin
                if (!slot_trace_read_valid ||
                    slot_trace_epoch != slot_trace_expected_epoch ||
                    slot_trace_count != slot_trace_expected_count ||
                    !slot_trace_frozen || slot_trace_overflow ||
                    slot_trace_invalid) begin
                    finish_response(
                        16'd64,
                        execution_command[
                            QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                        RESULT_CONFLICT, 16'd0, '0, 1'b0);
                end else begin
                    if (slot_trace_read_part) begin
                        finish_response(
                            16'd64,
                            execution_command[
                                QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            RESULT_SUCCESS,
                            QSHELL_SLOT_TRACE_RECORD_SEQUENCE_BYTES,
                            {352'd0, slot_trace_read_record[256 +: 32]},
                            1'b1);
                    end else begin
                        finish_response(
                            16'd64,
                            execution_command[
                                QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            RESULT_SUCCESS,
                            QSHELL_SLOT_TRACE_RECORD_BYTES,
                            {slot_trace_read_record[352 +: 64],
                             slot_trace_read_record[288 +: 64],
                             slot_trace_read_record[224 +: 32],
                             slot_trace_read_record[192 +: 32],
                             slot_trace_read_record[160 +: 32],
                             slot_trace_read_record[128 +: 32],
                             slot_trace_read_record[96 +: 32],
                             slot_trace_read_record[64 +: 32],
                             slot_trace_read_record[32 +: 32],
                             slot_trace_read_record[0 +: 32]},
                            1'b1);
                    end
                end
            end
            if (state == STATE_ROUTE_REQUEST && route_config.ready)
                state <= STATE_ROUTE_RESPONSE;
            if (state == STATE_ROUTE_RESPONSE && route_config.response_valid)
                finish_route_response();
            if (state == STATE_RESET_COMMIT)
                commit_epoch_reset();
            if (state == STATE_FRAME_REQUEST && frame_config.ready)
                state <= STATE_FRAME_RESPONSE;
            if (state == STATE_FRAME_RESPONSE && frame_config.response_valid)
                finish_frame_response();

            if (aw_accept) begin
                aw_held <= 1'b1;
                held_awaddr <= s_axi_ctrl.awaddr;
                held_awprot <= s_axi_ctrl.awprot;
            end
            if (w_accept) begin
                w_held <= 1'b1;
                held_wdata <= s_axi_ctrl.wdata;
                held_wstrb <= s_axi_ctrl.wstrb;
            end

            if (write_commit) begin
                aw_held <= 1'b0;
                w_held <= 1'b0;
                bvalid <= 1'b1;
                bresp <= write_allowed ? 2'b00 : 2'b10;
                if (write_allowed) begin
                    if (is_command_word(write_addr[11:0])) begin
                        // Command words are written by the payload block below.
                    end else if (write_addr[11:0] == REG_DOORBELL) begin
                        submitted_bytes <= write_data[15:0];
                        state <= STATE_CAPTURE;
                    end else if (write_addr[11:0] == REG_ACK) begin
                        state <= STATE_IDLE;
                        response_bytes <= '0;
                        response_result <= '0;
                        response_request_id <= '0;
                    end
                end
            end else if (bvalid && s_axi_ctrl.bready) begin
                bvalid <= 1'b0;
            end

            if (!rvalid && s_axi_ctrl.arvalid && s_axi_ctrl.arready) begin
                rvalid <= 1'b1;
                rresp <= read_word_response;
                rdata <= read_word_data;
            end else if (rvalid && s_axi_ctrl.rready) begin
                rvalid <= 1'b0;
            end
        end
    end

    initial begin
        if (SERVICE_SLOTS < 1 || SERVICE_SLOTS > 65535)
            $fatal(1, "SERVICE_SLOTS must fit the service snapshot key");
        if (ROUTE_SLOTS < 1 || ROUTE_SLOTS > 65535)
            $fatal(1, "ROUTE_SLOTS must fit the route latency snapshot key");
        if (SERVICE_INIT_CYCLES < 1 || SERVICE_INIT_CYCLES > 65535)
            $fatal(1, "SERVICE_INIT_CYCLES must fit in 16 bits");
    end

endmodule
