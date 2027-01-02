`timescale 1ns / 1ps

import lynxTypes::*;

// The shell identity: 64 hexadecimal digits that a shell build defines from
// its inputs (QSHELL_SHELL_IDENTITY in CMake). Zero means "no identity".
`ifndef QSHELL_SHELL_IDENTITY
`define QSHELL_SHELL_IDENTITY 0
`endif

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
    // Read-only shell identity, least significant word first.
    localparam logic [11:0] REG_SHELL_IDENTITY_0 = 12'h040;
    localparam logic [11:0] REG_SHELL_IDENTITY_1 = 12'h048;
    localparam logic [11:0] REG_SHELL_IDENTITY_2 = 12'h050;
    localparam logic [11:0] REG_SHELL_IDENTITY_3 = 12'h058;
    // The rest of the identity's 64-byte block reads as zero. A host bridge
    // may read a whole 64-byte beat for a single 64-bit load, so every word
    // of a block that holds a register must read successfully.
    localparam logic [11:0] REG_IDENTITY_BLOCK_END = 12'h080;
    localparam logic [255:0] SHELL_IDENTITY = 256'h `QSHELL_SHELL_IDENTITY;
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
    localparam logic [4:0] STATE_DECODE = 5'd21;
    localparam logic [4:0] STATE_RESPONSE_STAGE = 5'd22;
    localparam logic [4:0] STATE_RESPONSE_ROWS = 5'd23;

    // Response body sources. A finishing state records which source holds
    // its body (one-hot, zero unless the result is a success); the body is
    // assembled one cycle later in STATE_RESPONSE_STAGE from registers that
    // are stable or were captured in the finishing cycle. The body select
    // therefore never depends on command validation in the same cycle.
    localparam int BODY_ECHO_32 = 0;
    localparam int BODY_ECHO_64 = 1;
    localparam int BODY_ECHO_128 = 2;
    localparam int BODY_ECHO_352 = 3;
    localparam int BODY_ROUTE_READ = 4;
    localparam int BODY_ROUTE_THRESHOLD = 5;
    localparam int BODY_ROUTE_BINDING = 6;
    localparam int BODY_RESET_EPOCH = 7;
    localparam int BODY_FRAME_CONTEXT = 8;
    localparam int BODY_FRAME_WORD = 9;
    localparam int BODY_DATAPATH_SNAPSHOT = 10;
    localparam int BODY_SERVICE_STATE_READ = 11;
    localparam int BODY_SERVICE_SCHEDULER_READ = 12;
    localparam int BODY_SERVICE_BINDING = 13;
    localparam int BODY_SERVICE_STATE_APPLY = 14;
    localparam int BODY_SERVICE_SCHEDULER_APPLY = 15;
    localparam int BODY_COUNTER_SNAPSHOT = 16;
    localparam int BODY_CONTROL_STATUS = 17;
    localparam int BODY_DATAPATH_ROUTE = 18;
    localparam int BODY_DATAPATH_SERVICE = 19;
    localparam int BODY_DATAPATH_SERVICE_HEALTH = 20;
    localparam int BODY_ROUTE_DISPATCH_LATENCY = 21;
    localparam int BODY_ROUTE_QUEUE_LATENCY = 22;
    localparam int BODY_ROUTE_RETURN_LATENCY = 23;
    localparam int BODY_SERVICE_LATENCY = 24;
    localparam int BODY_ROUTE_HEALTH_EVENT = 25;
    localparam int BODY_CONTROL_EVENTS = 26;
    localparam int BODY_ROUTE_CHANGE_REASON = 27;
    localparam int BODY_SLOT_TRACE_STATUS = 28;
    localparam int BODY_REJECTION = 29;
    localparam int BODY_SLOT_TRACE_SEQUENCE = 30;
    localparam int BODY_SLOT_TRACE_RECORD = 31;
    localparam int BODY_NONE = 32;
    localparam int BODY_SOURCES = 32;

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
    localparam int ROUTE_INDEX_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS);
    localparam logic [1:0] SERVICE_UPDATE_NONE = 2'd0;
    localparam logic [1:0] SERVICE_UPDATE_STATE = 2'd1;
    localparam logic [1:0] SERVICE_UPDATE_SCHEDULER = 2'd2;

    logic [4:0] state;
    logic [511:0] command_buffer;
    logic [511:0] execution_command;
    // Registered command decode (STATE_DECODE). Header validity, the
    // operation-specific body checks and the shared snapshot request checks
    // (body words 0..3: snapshot generation, slot, endpoint or capability,
    // service generation) are evaluated one cycle before execution, so
    // execution chooses a result from flags.
    logic decoded_header_valid;
    logic decoded_body_invalid;
    logic decoded_snapshot_generation_ok;
    logic decoded_route_slot_ok;
    logic decoded_service_slot_ok;
    logic decoded_service_identity_ok;
    logic decoded_route_capability_ok;
    logic decoded_datapath_snapshot_exhausted;
    // Response header and body select, registered by finish_response.
    logic [15:0] response_opcode;
    logic [15:0] response_body_bytes;
    logic [BODY_SOURCES-1:0] response_body_select;
    // External response data captured every cycle, so the body stage reads
    // the values present in the finishing cycle whatever the responder
    // does after its handshake.
    logic [31:0] route_read_context_id, route_read_source_endpoint_id;
    logic [31:0] route_read_decoder_endpoint_id, route_read_correction_endpoint_id;
    logic [31:0] route_read_syndrome_schema_id, route_read_correction_schema_id;
    logic [31:0] route_read_expected_round_id, route_read_active_route_version;
    logic [31:0] route_read_output_window_rounds, route_read_queue_limit_records;
    logic route_read_threshold_enabled;
    logic [63:0] route_read_maximum_round_trip_cycles;
    logic route_read_pending_valid;
    logic [7:0] route_read_pending_reason;
    logic [31:0] route_read_pending_endpoint_id, route_read_pending_service_generation;
    logic route_read_fallback_valid;
    logic [7:0] route_read_last_commit_reason;
    logic [31:0] route_read_fallback_endpoint_id, route_read_fallback_service_generation;
    logic [31:0] route_read_last_commit_route_version, route_read_last_commit_endpoint_id;
    logic [31:0] route_read_active_service_generation;
    logic [15:0] frame_read_qubit_count, frame_read_physical_slot;
    logic [31:0] frame_read_generation;
    logic [63:0] frame_read_x, frame_read_z;
    logic [63:0] rejection_read_data;
    logic [415:0] slot_trace_record_q;
    // Registered per-slot strobes: high exactly in STATE_SERVICE_APPLY for
    // the updated slot, and in STATE_RESET_COMMIT for the epoch reset, so
    // service state never decodes the command state.
    logic [SERVICE_SLOTS-1:0] service_apply_state_strobe;
    logic [SERVICE_SLOTS-1:0] service_apply_scheduler_strobe;
    (* max_fanout = 64 *) logic epoch_reset_strobe;
    logic service_update_next_exhausted;
    // Exact registered companions of service_generation == 32'hffff_ffff
    // and service_init_count > 1, written with the values they describe.
    logic [SERVICE_SLOTS-1:0] service_generation_exhausted;
    logic [SERVICE_SLOTS-1:0] service_init_pending;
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
    logic response_count_accept;
    logic response_count_readback;
    logic response_count_reject;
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
    // Decoded with the held beat: the commit decision reads only these
    // registers, never the splitter's address/data outputs.
    logic held_is_command, held_is_doorbell, held_is_ack;
    logic held_doorbell_ok, held_ack_shape_ok;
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

    // Private reset copies, one per register group, each in its own kept
    // hierarchy so synthesis cannot merge them (the scheme of
    // qshell_control_copy). The input is the service's first reset stage,
    // so the copies have the same depth as every other block's copy.
    logic axi_aresetn, command_aresetn, service_state_aresetn;
    qshell_control_target_reset_copy inst_axi_reset (
        .aclk(aclk), .d(aresetn), .q(axi_aresetn));
    qshell_control_target_reset_copy inst_command_reset (
        .aclk(aclk), .d(aresetn), .q(command_aresetn));
    qshell_control_target_reset_copy inst_service_state_reset (
        .aclk(aclk), .d(aresetn), .q(service_state_aresetn));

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
                    // Bit 62: the shell identity registers exist.
                    (PACKED_HOST_RETURN_CAPABLE ? 8'hc1 : 8'h41), 8'd1,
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
            REG_SHELL_IDENTITY_0:
                read_word_data = SHELL_IDENTITY[63:0];
            REG_SHELL_IDENTITY_1:
                read_word_data = SHELL_IDENTITY[127:64];
            REG_SHELL_IDENTITY_2:
                read_word_data = SHELL_IDENTITY[191:128];
            REG_SHELL_IDENTITY_3:
                read_word_data = SHELL_IDENTITY[255:192];
            default: begin
                if (read_word_address > REG_SHELL_IDENTITY_3 &&
                    read_word_address < REG_IDENTITY_BLOCK_END)
                    read_word_data = '0;
                else if (is_command_word(read_word_address))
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

    // Operation-specific body checks, registered in STATE_DECODE. Service
    // operations are validated by the service policy states instead.
    function automatic logic command_body_invalid;
        logic [15:0] opcode;
        logic [15:0] body_bytes;
        logic [31:0] key;
        logic [7:0] latency_metric;
        logic [7:0] telemetry_path;
        logic [15:0] rejection_code;
        logic [7:0] route_change_reason;
        logic [7:0] threshold_enabled;
        logic [63:0] threshold_cycles;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            body_bytes = execution_command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            key = execution_command[128 +: 32];
            latency_metric = execution_command[
                128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8];
            telemetry_path = execution_command[
                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_PATH_LSB +: 8];
            rejection_code = execution_command[
                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 16];
            route_change_reason = execution_command[
                128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 8];
            threshold_enabled = execution_command[
                128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8];
            threshold_cycles = execution_command[
                128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64];
            case (opcode)
                16'd1: command_body_invalid =
                    body_bytes != QSHELL_INSTALL_ROUTE_BYTES ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB + 31] ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB + 31];
                16'd2: command_body_invalid =
                    body_bytes != QSHELL_STAGE_ROUTE_BYTES ||
                    execution_command[128 + QSHELL_STAGE_ROUTE_CAPABILITY_ID_LSB +: 32] == 32'd0 ||
                    execution_command[128 + QSHELL_STAGE_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] == 32'd0;
                16'd3: command_body_invalid =
                    body_bytes != QSHELL_REMOVE_ROUTE_BYTES || key == 32'd0;
                16'd4: command_body_invalid =
                    body_bytes != QSHELL_READ_ROUTE_BYTES || key == 32'd0;
                16'd59: command_body_invalid =
                    body_bytes != QSHELL_FENCE_ROUTE_BYTES || key == 32'd0;
                16'd32, 16'd33, 16'd35, 16'd60, 16'd61, 16'd62, 16'd63, 16'd255:
                    command_body_invalid = body_bytes != 16'd0;
                16'd34: command_body_invalid =
                    body_bytes != QSHELL_SET_QUIESCE_BYTES ||
                    execution_command[128 +: 8] > 8'd1 ||
                    execution_command[136 +: 56] != 56'd0;
                16'd36: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES;
                16'd37, 16'd38, 16'd40: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES;
                16'd39: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES ||
                    execution_command[
                        128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_RESERVED_LSB +: 24] != 0 ||
                    (latency_metric != QSHELL_LATENCY_METRIC_DISPATCH &&
                     latency_metric != QSHELL_LATENCY_METRIC_QUEUE &&
                     latency_metric != QSHELL_LATENCY_METRIC_RETURN_PATH);
                16'd41: command_body_invalid =
                    body_bytes != QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES ||
                    execution_command[
                        128 + QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] == 0 ||
                    threshold_enabled > 1 ||
                    execution_command[
                        128 + QSHELL_ROUTE_HEALTH_THRESHOLD_RESERVED_LSB +: 24] != 0 ||
                    (threshold_enabled == 1 && threshold_cycles == 0) ||
                    (threshold_enabled == 0 && threshold_cycles != 0);
                16'd42, 16'd44: command_body_invalid =
                    body_bytes != QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES ||
                    key == 0;
                16'd43: command_body_invalid =
                    body_bytes != QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES;
                16'd45: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES ||
                    execution_command[
                        128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_RESERVED_LSB +: 8] != 0 ||
                    (telemetry_path != QSHELL_TELEMETRY_PATH_INGRESS &&
                     telemetry_path != QSHELL_TELEMETRY_PATH_CORRECTION) ||
                    rejection_code == 0 ||
                    rejection_code >= QSHELL_ERROR_CODE_COUNT;
                16'd46: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_BYTES;
                16'd47: command_body_invalid =
                    body_bytes != QSHELL_ROUTE_FALLBACK_BYTES ||
                    execution_command[
                        128 + QSHELL_ROUTE_FALLBACK_CAPABILITY_ID_LSB +: 32] == 0 ||
                    execution_command[
                        128 + QSHELL_ROUTE_FALLBACK_DECODER_ENDPOINT_ID_LSB +: 32] == 0;
                16'd48, 16'd49, 16'd50, 16'd51: command_body_invalid =
                    body_bytes != QSHELL_ROUTE_CHANGE_KEY_BYTES || key == 0;
                16'd52: command_body_invalid =
                    body_bytes != QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_BYTES ||
                    execution_command[
                        128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_RESERVED_LSB +: 24] != 0 ||
                    route_change_reason == QSHELL_ROUTE_CHANGE_REASON_NONE ||
                    int'(route_change_reason) >= QSHELL_ROUTE_CHANGE_REASON_COUNT;
                16'd53: command_body_invalid =
                    body_bytes != 16'(QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES) ||
                    execution_command[128 +
                        QSHELL_INITIALIZE_FRAME_CONTEXT_FLAGS_LSB + 1 +: 15] != 0 ||
                    execution_command[128 +
                        QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] == 0 ||
                    execution_command[128 +
                        QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] == 0 ||
                    execution_command[128 +
                        QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] > 16'd256;
                16'd54: command_body_invalid =
                    body_bytes != 16'(QSHELL_FRAME_CONTEXT_ID_KEY_BYTES) || key == 0;
                16'd55: command_body_invalid =
                    body_bytes != 16'(QSHELL_FRAME_WORD_REQUEST_BYTES) ||
                    key == 0 || execution_command[160 +: 32] == 0 ||
                    execution_command[128 +
                        QSHELL_FRAME_WORD_REQUEST_RESERVED_LSB +: 16] != 0;
                16'd56, 16'd57: command_body_invalid =
                    body_bytes != 16'(QSHELL_FRAME_CONTEXT_KEY_BYTES) ||
                    key == 0 || execution_command[160 +: 32] == 0;
                // Sampled one cycle before execution, which is the same as
                // the trace state changing one cycle later; the read itself
                // is checked again against the live trace state.
                16'd64: command_body_invalid =
                    body_bytes != QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES ||
                    execution_command[128 +: 32] != slot_trace_epoch ||
                    execution_command[160 +: 32] >= slot_trace_count ||
                    execution_command[192 +: 32] > 1 ||
                    !slot_trace_frozen || slot_trace_overflow ||
                    slot_trace_invalid;
                default: command_body_invalid = 1'b0;
            endcase
        end
    endfunction

    // Response body for the one-hot select registered by finish_response.
    // Each source is a register that is stable from the finishing cycle, or
    // a register that the finishing cycle updated to the value the response
    // reports (reset_generation, snapshot and command counters, datapath
    // snapshot payload).
    // Response rows are selected by the request's slot indices into
    // registers in STATE_RESPONSE_ROWS; the body is assembled from them one
    // cycle later in STATE_RESPONSE_STAGE.
    logic [ROUTE_INDEX_W-1:0] rowc_route_index;
    logic [SERVICE_INDEX_W-1:0] rowc_service_index;
    logic [2:0] rowc_reason_index;
    // Replicated row-select copies of the request's indices. They are
    // registered from execution_command, which is stable from
    // STATE_DECODE until the response, so they are settled long before
    // STATE_RESPONSE_ROWS reads the rows (b2-v40: execution_command →
    // route-event rows L2).
    (* max_fanout = 32 *) logic [ROUTE_INDEX_W-1:0] row_route_sel;
    (* max_fanout = 32 *) logic [SERVICE_INDEX_W-1:0] row_service_sel;
    (* max_fanout = 32 *) logic [2:0] row_reason_sel;
    logic [31:0] rowc_route_capability, rowc_route_occupancy, rowc_route_high_water;
    logic [63:0] rowc_route_enqueued, rowc_route_dequeued, rowc_route_overflow, rowc_route_backpressure;
    logic [63:0] rowc_route_latency_samples, rowc_route_latency_minimum;
    logic [63:0] rowc_route_latency_maximum, rowc_route_latency_total;
    logic rowc_route_event_valid;
    logic [31:0] rowc_route_event_version, rowc_route_event_generation;
    logic [63:0] rowc_route_event_observed, rowc_route_event_threshold, rowc_route_event_cycle;
    logic [2:0] rowc_service_lifecycle_row;
    logic [31:0] rowc_service_endpoint_row, rowc_service_generation_row;
    logic [63:0] rowc_service_requests_row, rowc_service_beats_row;
    logic [63:0] rowc_service_backpressure_row, rowc_service_invalidated_row;
    logic [63:0] rowc_service_lifecycle_changes_row, rowc_service_generation_changes_row;
    logic [63:0] rowc_service_healthy_row, rowc_service_fault_row;
    logic [63:0] rowc_service_samples_row, rowc_service_minimum_row;
    logic [63:0] rowc_service_maximum_row, rowc_service_total_row;
    logic [63:0] rowc_reason_commits;
    logic [ROUTE_INDEX_W-1:0] rowq_route_index;
    logic [SERVICE_INDEX_W-1:0] rowq_service_index;
    logic [2:0] rowq_reason_index;
    logic [31:0] rowq_route_capability, rowq_route_occupancy, rowq_route_high_water;
    logic [63:0] rowq_route_enqueued, rowq_route_dequeued, rowq_route_overflow, rowq_route_backpressure;
    logic [63:0] rowq_route_latency_samples, rowq_route_latency_minimum;
    logic [63:0] rowq_route_latency_maximum, rowq_route_latency_total;
    logic rowq_route_event_valid;
    logic [31:0] rowq_route_event_version, rowq_route_event_generation;
    logic [63:0] rowq_route_event_observed, rowq_route_event_threshold, rowq_route_event_cycle;
    logic [2:0] rowq_service_lifecycle_row;
    logic [31:0] rowq_service_endpoint_row, rowq_service_generation_row;
    logic [63:0] rowq_service_requests_row, rowq_service_beats_row;
    logic [63:0] rowq_service_backpressure_row, rowq_service_invalidated_row;
    logic [63:0] rowq_service_lifecycle_changes_row, rowq_service_generation_changes_row;
    logic [63:0] rowq_service_healthy_row, rowq_service_fault_row;
    logic [63:0] rowq_service_samples_row, rowq_service_minimum_row;
    logic [63:0] rowq_service_maximum_row, rowq_service_total_row;
    logic [63:0] rowq_reason_commits;
    // Free-running: the selection inputs (command, body select, snapshot
    // registers) are stable from STATE_RESPONSE_ROWS to STATE_RESPONSE_STAGE,
    // so the copy taken in the ROWS cycle is what the stage reads. No enable.
    // High exactly in STATE_RESPONSE_STAGE (it follows every
    // STATE_RESPONSE_ROWS). A replicated register enables the 512-bit
    // staging load instead of a state decode (b2-v39: state → staging CE).
    (* max_fanout = 64 *) logic response_stage_load;
    always_ff @(posedge aclk)
        response_stage_load <= state == STATE_RESPONSE_ROWS;
    // Staging holds data only; it is read in STATE_RESPONSE_BUILD.
    always_ff @(posedge aclk) begin : load_response_staging
        if (response_stage_load) begin
            response_staging <= '0;
            response_staging[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] <= response_opcode;
            response_staging[QSHELL_CONTROL_HEADER_FLAGS_LSB +: 16] <=
                CONTROL_RESPONSE_FLAG;
            response_staging[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] <=
                response_request_id;
            response_staging[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] <= 16'd1;
            response_staging[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] <=
                response_body_bytes;
            response_staging[128 +: 384] <= response_body_from_select();
        end
    end

    always_ff @(posedge aclk) begin : response_row_register
        rowq_reason_commits <= rowc_reason_commits;
        rowq_reason_index <= rowc_reason_index;
        rowq_route_backpressure <= rowc_route_backpressure;
        rowq_route_capability <= rowc_route_capability;
        rowq_route_dequeued <= rowc_route_dequeued;
        rowq_route_enqueued <= rowc_route_enqueued;
        rowq_route_event_cycle <= rowc_route_event_cycle;
        rowq_route_event_generation <= rowc_route_event_generation;
        rowq_route_event_observed <= rowc_route_event_observed;
        rowq_route_event_threshold <= rowc_route_event_threshold;
        rowq_route_event_valid <= rowc_route_event_valid;
        rowq_route_event_version <= rowc_route_event_version;
        rowq_route_high_water <= rowc_route_high_water;
        rowq_route_index <= rowc_route_index;
        rowq_route_latency_maximum <= rowc_route_latency_maximum;
        rowq_route_latency_minimum <= rowc_route_latency_minimum;
        rowq_route_latency_samples <= rowc_route_latency_samples;
        rowq_route_latency_total <= rowc_route_latency_total;
        rowq_route_occupancy <= rowc_route_occupancy;
        rowq_route_overflow <= rowc_route_overflow;
        rowq_service_backpressure_row <= rowc_service_backpressure_row;
        rowq_service_beats_row <= rowc_service_beats_row;
        rowq_service_endpoint_row <= rowc_service_endpoint_row;
        rowq_service_fault_row <= rowc_service_fault_row;
        rowq_service_generation_changes_row <= rowc_service_generation_changes_row;
        rowq_service_generation_row <= rowc_service_generation_row;
        rowq_service_healthy_row <= rowc_service_healthy_row;
        rowq_service_index <= rowc_service_index;
        rowq_service_invalidated_row <= rowc_service_invalidated_row;
        rowq_service_lifecycle_changes_row <= rowc_service_lifecycle_changes_row;
        rowq_service_lifecycle_row <= rowc_service_lifecycle_row;
        rowq_service_maximum_row <= rowc_service_maximum_row;
        rowq_service_minimum_row <= rowc_service_minimum_row;
        rowq_service_requests_row <= rowc_service_requests_row;
        rowq_service_samples_row <= rowc_service_samples_row;
        rowq_service_total_row <= rowc_service_total_row;
    end

    always_ff @(posedge aclk) begin : register_row_select
        row_route_sel <= execution_command[
            128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: ROUTE_INDEX_W];
        row_service_sel <= execution_command[
            128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: SERVICE_INDEX_W];
        row_reason_sel <= execution_command[
            128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 3];
    end

    always_comb begin : response_row_select
        rowc_route_index = execution_command[
            128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: ROUTE_INDEX_W];
        rowc_service_index = execution_command[
            128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: SERVICE_INDEX_W];
        rowc_reason_index = execution_command[
            128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 3];

        // Row selection by the request's slot index. A failed request
        // has no select bit, so an out-of-range index selects nothing.
        {rowc_route_capability, rowc_route_occupancy, rowc_route_high_water} = '0;
        {rowc_route_enqueued, rowc_route_dequeued, rowc_route_overflow, rowc_route_backpressure} = '0;
        {rowc_route_latency_samples, rowc_route_latency_minimum} = '0;
        {rowc_route_latency_maximum, rowc_route_latency_total} = '0;
        {rowc_route_event_valid, rowc_route_event_version, rowc_route_event_generation} = '0;
        {rowc_route_event_observed, rowc_route_event_threshold, rowc_route_event_cycle} = '0;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            if (row_route_sel == ROUTE_INDEX_W'(route)) begin
                rowc_route_capability = snapshot_route_capability_id[route];
                rowc_route_occupancy = snapshot_route_occupancy[route];
                rowc_route_high_water = snapshot_route_high_water_occupancy[route];
                rowc_route_enqueued = snapshot_route_enqueued_records[route];
                rowc_route_dequeued = snapshot_route_dequeued_records[route];
                rowc_route_overflow = snapshot_route_overflow_attempts[route];
                rowc_route_backpressure = snapshot_route_backpressure_cycles[route];
                rowc_route_event_valid = snapshot_route_health_event_valid[route];
                rowc_route_event_version = snapshot_route_health_event_route_version[route];
                rowc_route_event_generation =
                    snapshot_route_health_event_service_generation[route];
                rowc_route_event_observed = snapshot_route_health_event_observed_cycles[route];
                rowc_route_event_threshold = snapshot_route_health_event_threshold_cycles[route];
                rowc_route_event_cycle = snapshot_route_health_event_cycle[route];
                if (response_body_select[BODY_ROUTE_DISPATCH_LATENCY]) begin
                    rowc_route_latency_samples = snapshot_route_dispatch_latency_samples[route];
                    rowc_route_latency_minimum = snapshot_route_dispatch_latency_minimum[route];
                    rowc_route_latency_maximum = snapshot_route_dispatch_latency_maximum[route];
                    rowc_route_latency_total = snapshot_route_dispatch_latency_total[route];
                end else if (response_body_select[BODY_ROUTE_QUEUE_LATENCY]) begin
                    rowc_route_latency_samples = snapshot_route_queue_latency_samples[route];
                    rowc_route_latency_minimum = snapshot_route_queue_latency_minimum[route];
                    rowc_route_latency_maximum = snapshot_route_queue_latency_maximum[route];
                    rowc_route_latency_total = snapshot_route_queue_latency_total[route];
                end else begin
                    rowc_route_latency_samples = snapshot_route_return_latency_samples[route];
                    rowc_route_latency_minimum = snapshot_route_return_latency_minimum[route];
                    rowc_route_latency_maximum = snapshot_route_return_latency_maximum[route];
                    rowc_route_latency_total = snapshot_route_return_latency_total[route];
                end
            end
        end
        {rowc_service_lifecycle_row, rowc_service_endpoint_row, rowc_service_generation_row} = '0;
        {rowc_service_requests_row, rowc_service_beats_row} = '0;
        {rowc_service_backpressure_row, rowc_service_invalidated_row} = '0;
        {rowc_service_lifecycle_changes_row, rowc_service_generation_changes_row} = '0;
        {rowc_service_healthy_row, rowc_service_fault_row} = '0;
        {rowc_service_samples_row, rowc_service_minimum_row} = '0;
        {rowc_service_maximum_row, rowc_service_total_row} = '0;
        for (int service = 0; service < SERVICE_SLOTS; service++) begin
            if (row_service_sel == SERVICE_INDEX_W'(service)) begin
                rowc_service_lifecycle_row = snapshot_service_lifecycle[service];
                rowc_service_endpoint_row = snapshot_service_endpoint_id[service];
                rowc_service_generation_row = snapshot_service_generation[service];
                rowc_service_requests_row = snapshot_service_request_records[service];
                rowc_service_beats_row = snapshot_service_output_beats[service];
                rowc_service_backpressure_row = snapshot_service_backpressure_cycles[service];
                rowc_service_invalidated_row = snapshot_service_invalidated_records[service];
                rowc_service_lifecycle_changes_row =
                    snapshot_service_lifecycle_changes[service];
                rowc_service_generation_changes_row =
                    snapshot_service_generation_changes[service];
                rowc_service_healthy_row = snapshot_service_healthy_entries[service];
                rowc_service_fault_row = snapshot_service_fault_entries[service];
                rowc_service_samples_row =
                    snapshot_service_round_trip_latency_samples[service];
                rowc_service_minimum_row =
                    snapshot_service_round_trip_latency_minimum[service];
                rowc_service_maximum_row =
                    snapshot_service_round_trip_latency_maximum[service];
                rowc_service_total_row =
                    snapshot_service_round_trip_latency_total[service];
            end
        end
        rowc_reason_commits = '0;
        for (int reason = 0; reason < 7; reason++)
            if (row_reason_sel == 3'(reason))
                rowc_reason_commits = snapshot_route_change_reason_commits[reason];
    end

    function automatic logic [383:0] response_body_from_select;
        logic [383:0] body;
        logic [383:0] term;
        logic [ROUTE_INDEX_W-1:0] route_index;
        logic [SERVICE_INDEX_W-1:0] service_index;
        logic [2:0] reason_index;
        logic [31:0] route_capability, route_occupancy, route_high_water;
        logic [63:0] route_enqueued, route_dequeued, route_overflow, route_backpressure;
        logic [63:0] route_latency_samples, route_latency_minimum;
        logic [63:0] route_latency_maximum, route_latency_total;
        logic route_event_valid;
        logic [31:0] route_event_version, route_event_generation;
        logic [63:0] route_event_observed, route_event_threshold, route_event_cycle;
        logic [2:0] service_lifecycle_row;
        logic [31:0] service_endpoint_row, service_generation_row;
        logic [63:0] service_requests_row, service_beats_row;
        logic [63:0] service_backpressure_row, service_invalidated_row;
        logic [63:0] service_lifecycle_changes_row, service_generation_changes_row;
        logic [63:0] service_healthy_row, service_fault_row;
        logic [63:0] service_samples_row, service_minimum_row;
        logic [63:0] service_maximum_row, service_total_row;
        logic [63:0] reason_commits;
        begin
            route_index = rowq_route_index;
            service_index = rowq_service_index;
            reason_index = rowq_reason_index;
            route_capability = rowq_route_capability;
            route_occupancy = rowq_route_occupancy;
            route_high_water = rowq_route_high_water;
            route_enqueued = rowq_route_enqueued;
            route_dequeued = rowq_route_dequeued;
            route_overflow = rowq_route_overflow;
            route_backpressure = rowq_route_backpressure;
            route_latency_samples = rowq_route_latency_samples;
            route_latency_minimum = rowq_route_latency_minimum;
            route_latency_maximum = rowq_route_latency_maximum;
            route_latency_total = rowq_route_latency_total;
            route_event_valid = rowq_route_event_valid;
            route_event_version = rowq_route_event_version;
            route_event_generation = rowq_route_event_generation;
            route_event_observed = rowq_route_event_observed;
            route_event_threshold = rowq_route_event_threshold;
            route_event_cycle = rowq_route_event_cycle;
            service_lifecycle_row = rowq_service_lifecycle_row;
            service_endpoint_row = rowq_service_endpoint_row;
            service_generation_row = rowq_service_generation_row;
            service_requests_row = rowq_service_requests_row;
            service_beats_row = rowq_service_beats_row;
            service_backpressure_row = rowq_service_backpressure_row;
            service_invalidated_row = rowq_service_invalidated_row;
            service_lifecycle_changes_row = rowq_service_lifecycle_changes_row;
            service_generation_changes_row = rowq_service_generation_changes_row;
            service_healthy_row = rowq_service_healthy_row;
            service_fault_row = rowq_service_fault_row;
            service_samples_row = rowq_service_samples_row;
            service_minimum_row = rowq_service_minimum_row;
            service_maximum_row = rowq_service_maximum_row;
            service_total_row = rowq_service_total_row;
            reason_commits = rowq_reason_commits;

            body = '0;
            if (response_body_select[BODY_ECHO_32])
                body[0 +: 32] |= execution_command[128 +: 32];
            if (response_body_select[BODY_ECHO_64])
                body[0 +: 64] |= execution_command[128 +: 64];
            if (response_body_select[BODY_ECHO_128])
                body[0 +: 128] |= execution_command[128 +: 128];
            if (response_body_select[BODY_ECHO_352])
                body[0 +: 352] |= execution_command[128 +: 352];
            if (response_body_select[BODY_ROUTE_READ]) begin
                term = '0;
                term[QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] =
                    execution_command[128 +: 32];
                term[QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = route_read_context_id;
                term[QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] =
                    route_read_source_endpoint_id;
                term[QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] =
                    route_read_decoder_endpoint_id;
                term[QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] =
                    route_read_correction_endpoint_id;
                term[QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] =
                    route_read_syndrome_schema_id;
                term[QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
                    route_read_correction_schema_id;
                term[QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] =
                    route_read_expected_round_id;
                term[QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] =
                    route_read_active_route_version;
                term[QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] =
                    route_read_output_window_rounds;
                term[QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] =
                    route_read_queue_limit_records;
                body |= term;
            end
            if (response_body_select[BODY_ROUTE_THRESHOLD]) begin
                term = '0;
                term[QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] =
                    execution_command[128 +: 32];
                term[QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] =
                    {7'd0, route_read_threshold_enabled};
                term[QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] =
                    route_read_maximum_round_trip_cycles;
                body |= term;
            end
            if (response_body_select[BODY_ROUTE_BINDING]) begin
                term = '0;
                term[QSHELL_ROUTE_BINDING_CAPABILITY_ID_LSB +: 32] =
                    execution_command[128 +: 32];
                term[QSHELL_ROUTE_BINDING_ACTIVE_ENDPOINT_ID_LSB +: 32] =
                    route_read_decoder_endpoint_id;
                term[QSHELL_ROUTE_BINDING_ACTIVE_ROUTE_VERSION_LSB +: 32] =
                    route_read_active_route_version;
                term[QSHELL_ROUTE_BINDING_ACTIVE_SERVICE_GENERATION_LSB +: 32] =
                    route_read_active_service_generation;
                term[QSHELL_ROUTE_BINDING_PENDING_VALID_LSB +: 8] =
                    {7'd0, route_read_pending_valid};
                term[QSHELL_ROUTE_BINDING_PENDING_REASON_LSB +: 8] =
                    route_read_pending_reason;
                term[QSHELL_ROUTE_BINDING_PENDING_ENDPOINT_ID_LSB +: 32] =
                    route_read_pending_endpoint_id;
                term[QSHELL_ROUTE_BINDING_PENDING_SERVICE_GENERATION_LSB +: 32] =
                    route_read_pending_service_generation;
                term[QSHELL_ROUTE_BINDING_FALLBACK_VALID_LSB +: 8] =
                    {7'd0, route_read_fallback_valid};
                term[QSHELL_ROUTE_BINDING_LAST_COMMIT_REASON_LSB +: 8] =
                    route_read_last_commit_reason;
                term[QSHELL_ROUTE_BINDING_FALLBACK_ENDPOINT_ID_LSB +: 32] =
                    route_read_fallback_endpoint_id;
                term[QSHELL_ROUTE_BINDING_FALLBACK_SERVICE_GENERATION_LSB +: 32] =
                    route_read_fallback_service_generation;
                term[QSHELL_ROUTE_BINDING_LAST_COMMIT_ROUTE_VERSION_LSB +: 32] =
                    route_read_last_commit_route_version;
                term[QSHELL_ROUTE_BINDING_LAST_COMMIT_ENDPOINT_ID_LSB +: 32] =
                    route_read_last_commit_endpoint_id;
                body |= term;
            end
            // reset_generation was advanced in the finishing cycle.
            if (response_body_select[BODY_RESET_EPOCH])
                body[0 +: 32] |= reset_generation;
            if (response_body_select[BODY_FRAME_CONTEXT]) begin
                term = '0;
                term[QSHELL_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] =
                    execution_command[128 +: 32];
                term[QSHELL_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] = frame_read_qubit_count;
                term[QSHELL_FRAME_CONTEXT_PHYSICAL_SLOT_LSB +: 16] = frame_read_physical_slot;
                term[QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32] = frame_read_generation;
                body |= term;
            end
            if (response_body_select[BODY_FRAME_WORD]) begin
                term = '0;
                term[QSHELL_FRAME_WORD_CONTEXT_ID_LSB +: 32] = execution_command[128 +: 32];
                term[QSHELL_FRAME_WORD_FRAME_GENERATION_LSB +: 32] =
                    execution_command[160 +: 32];
                term[QSHELL_FRAME_WORD_PHYSICAL_SLOT_LSB +: 16] = frame_read_physical_slot;
                term[QSHELL_FRAME_WORD_WORD_INDEX_LSB +: 16] = execution_command[192 +: 16];
                term[QSHELL_FRAME_WORD_X_VALUE_LSB +: 64] = frame_read_x;
                term[QSHELL_FRAME_WORD_Z_VALUE_LSB +: 64] = frame_read_z;
                body |= term;
            end
            // The snapshot registers and generation were loaded in the
            // finishing cycle with exactly the values the response reports.
            if (response_body_select[BODY_DATAPATH_SNAPSHOT]) begin
                term = '0;
                term[QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_SNAPSHOT_RESET_GENERATION_LSB +: 32] = reset_generation;
                term[QSHELL_DATAPATH_SNAPSHOT_SHELL_CYCLES_LSB +: 64] = snapshot_shell_cycles;
                term[QSHELL_DATAPATH_SNAPSHOT_INGRESS_ACCEPTED_LSB +: 64] =
                    snapshot_ingress_accepted;
                term[QSHELL_DATAPATH_SNAPSHOT_INGRESS_REJECTED_LSB +: 64] =
                    snapshot_ingress_rejected;
                term[QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_ACCEPTED_LSB +: 64] =
                    snapshot_corrections_accepted;
                term[QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_REJECTED_LSB +: 64] =
                    snapshot_corrections_rejected;
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_STATE_READ]) begin
                term = '0;
                term[0 +: 32] = selected_service_endpoint_id;
                term[32 +: 8] = {7'd0, selected_service_desired_available};
                term[40 +: 8] = {7'd0, selected_service_desired_quarantined};
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_SCHEDULER_READ]) begin
                term = '0;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] =
                    selected_service_endpoint_id;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
                    {7'd0, selected_service_scheduler_shared};
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] =
                    selected_service_scheduler_max_streams;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] =
                    selected_service_scheduler_max_records;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] =
                    selected_service_scheduler_max_record_beats;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] =
                    selected_service_scheduler_interval_cycles;
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_BINDING]) begin
                term = '0;
                term[QSHELL_SERVICE_BINDING_ENDPOINT_ID_LSB +: 32] =
                    selected_service_endpoint_id;
                term[QSHELL_SERVICE_BINDING_SERVICE_GENERATION_LSB +: 32] =
                    selected_service_generation;
                term[QSHELL_SERVICE_BINDING_PHYSICAL_SLOT_LSB +: 16] =
                    16'(service_lookup_match_slot);
                term[QSHELL_SERVICE_BINDING_LIFECYCLE_LSB +: 8] =
                    8'(selected_service_lifecycle);
                term[QSHELL_SERVICE_BINDING_AVAILABLE_LSB +: 8] =
                    {7'd0, selected_service_desired_available};
                term[QSHELL_SERVICE_BINDING_QUARANTINED_LSB +: 8] =
                    {7'd0, selected_service_desired_quarantined};
                term[QSHELL_SERVICE_BINDING_SCHEDULER_CONFIGURED_LSB +: 8] =
                    {7'd0, selected_service_scheduler_configured};
                term[QSHELL_SERVICE_BINDING_DECOUPLED_LSB +: 8] =
                    {7'd0, selected_slot_decoupled};
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_STATE_APPLY]) begin
                term = '0;
                term[0 +: 32] = service_request_endpoint;
                term[32 +: 8] = service_request_available;
                term[40 +: 8] = service_request_quarantined;
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_SCHEDULER_APPLY]) begin
                term = '0;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] =
                    service_request_endpoint;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
                    service_request_scheduler_mode;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] =
                    service_request_max_streams;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] =
                    service_request_max_records;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] =
                    service_request_max_record_beats;
                term[QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] =
                    service_request_interval_cycles;
                body |= term;
            end
            // The snapshot generation and the accepted and readback counters
            // already include this command.
            if (response_body_select[BODY_COUNTER_SNAPSHOT]) begin
                term = '0;
                term[0 +: 32] = snapshot_generation;
                term[32 +: 32] = reset_generation;
                term[64 +: 64] = accepted_commands;
                term[128 +: 64] = rejected_commands;
                term[192 +: 64] = readback_commands;
                body |= term;
            end
            if (response_body_select[BODY_CONTROL_STATUS]) begin
                term = '0;
                term[0 +: 32] = reset_generation;
                term[32 +: 8] = {7'd0, route_config.table_nonempty};
                term[40 +: 8] = {7'd0, |service_state_valid};
                term[48 +: 8] = {7'd0, quiesced};
                term[56 +: 8] = {7'd0, faulted};
                term[64 +: 32] = snapshot_generation;
                body |= term;
            end
            if (response_body_select[BODY_DATAPATH_ROUTE]) begin
                term = '0;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                    route_capability;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_CURRENT_OCCUPANCY_LSB +: 32] =
                    route_occupancy;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_HIGH_WATER_OCCUPANCY_LSB +: 32] =
                    route_high_water;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_ENQUEUED_RECORDS_LSB +: 64] =
                    route_enqueued;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_DEQUEUED_RECORDS_LSB +: 64] =
                    route_dequeued;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_OVERFLOW_ATTEMPTS_LSB +: 64] =
                    route_overflow;
                term[QSHELL_DATAPATH_ROUTE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] =
                    route_backpressure;
                body |= term;
            end
            if (response_body_select[BODY_DATAPATH_SERVICE]) begin
                term = '0;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                    execution_command[
                        128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 16];
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                    {5'd0, service_lifecycle_row};
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                    service_endpoint_row;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                    service_generation_row;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_RECORDS_LSB +: 64] =
                    service_requests_row;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_OUTPUT_BEATS_LSB +: 64] =
                    service_beats_row;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] =
                    service_backpressure_row;
                term[QSHELL_DATAPATH_SERVICE_SNAPSHOT_INVALIDATED_RECORDS_LSB +: 64] =
                    service_invalidated_row;
                body |= term;
            end
            if (response_body_select[BODY_DATAPATH_SERVICE_HEALTH]) begin
                term = '0;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                    execution_command[
                        128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 16];
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                    {5'd0, service_lifecycle_row};
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                    service_endpoint_row;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                    service_generation_row;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_CHANGES_LSB +: 64] =
                    service_lifecycle_changes_row;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_GENERATION_CHANGES_LSB +: 64] =
                    service_generation_changes_row;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_HEALTHY_ENTRIES_LSB +: 64] =
                    service_healthy_row;
                term[QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_FAULT_ENTRIES_LSB +: 64] =
                    service_fault_row;
                body |= term;
            end
            if (response_body_select[BODY_ROUTE_DISPATCH_LATENCY] ||
                response_body_select[BODY_ROUTE_QUEUE_LATENCY] ||
                response_body_select[BODY_ROUTE_RETURN_LATENCY]) begin
                term = '0;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_SLOT_LSB +: 16] =
                    execution_command[
                        128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 16];
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_METRIC_LSB +: 8] =
                    execution_command[
                        128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8];
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                    route_capability;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                    route_latency_samples;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                    route_latency_minimum;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                    route_latency_maximum;
                term[QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                    route_latency_total;
                body |= term;
            end
            if (response_body_select[BODY_SERVICE_LATENCY]) begin
                term = '0;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SERVICE_SLOT_LSB +: 16] =
                    execution_command[
                        128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 16];
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_LIFECYCLE_LSB +: 8] =
                    {5'd0, service_lifecycle_row};
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_ENDPOINT_ID_LSB +: 32] =
                    service_endpoint_row;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] =
                    service_generation_row;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] =
                    service_samples_row;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] =
                    service_minimum_row;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] =
                    service_maximum_row;
                term[QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] =
                    service_total_row;
                body |= term;
            end
            if (response_body_select[BODY_ROUTE_HEALTH_EVENT]) begin
                term = '0;
                term[QSHELL_ROUTE_HEALTH_EVENT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_CAPABILITY_ID_LSB +: 32] =
                    route_capability;
                term[QSHELL_ROUTE_HEALTH_EVENT_EVENT_VALID_LSB +: 8] =
                    {7'd0, route_event_valid};
                term[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_VERSION_LSB +: 32] =
                    route_event_version;
                term[QSHELL_ROUTE_HEALTH_EVENT_SERVICE_GENERATION_LSB +: 32] =
                    route_event_generation;
                term[QSHELL_ROUTE_HEALTH_EVENT_ROUTE_SLOT_LSB +: 16] =
                    execution_command[
                        128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB +: 16];
                term[QSHELL_ROUTE_HEALTH_EVENT_OBSERVED_ROUND_TRIP_CYCLES_LSB +: 64] =
                    route_event_observed;
                term[QSHELL_ROUTE_HEALTH_EVENT_THRESHOLD_CYCLES_LSB +: 64] =
                    route_event_threshold;
                term[QSHELL_ROUTE_HEALTH_EVENT_EVENT_CYCLE_LSB +: 64] =
                    route_event_cycle;
                body |= term;
            end
            if (response_body_select[BODY_CONTROL_EVENTS]) begin
                term = '0;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_RESET_GENERATION_LSB +: 32] =
                    reset_generation;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_INSTALLS_LSB +: 64] =
                    snapshot_route_installs;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_COMMITS_LSB +: 64] =
                    snapshot_route_commits;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_REMOVALS_LSB +: 64] =
                    snapshot_route_removals;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_QUIESCE_CHANGES_LSB +: 64] =
                    snapshot_quiesce_changes;
                term[QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_THRESHOLD_CROSSINGS_LSB +: 64] =
                    snapshot_threshold_crossings;
                body |= term;
            end
            if (response_body_select[BODY_ROUTE_CHANGE_REASON]) begin
                term = '0;
                term[QSHELL_DATAPATH_ROUTE_CHANGE_REASON_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REASON_LSB +: 8] =
                    execution_command[
                        128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 8];
                term[QSHELL_DATAPATH_ROUTE_CHANGE_REASON_COMMITS_LSB +: 64] =
                    reason_commits;
                body |= term;
            end
            if (response_body_select[BODY_SLOT_TRACE_STATUS]) begin
                term = '0;
                term[0 +: 32] = slot_trace_epoch;
                term[32 +: 32] = SLOT_TRACE_SUPPORTED ? 32'd16 : 32'd0;
                term[64 +: 32] = {{27{1'b0}}, slot_trace_count};
                term[96 +: 32] = {28'd0, slot_trace_invalid, slot_trace_overflow,
                                  slot_trace_frozen, slot_trace_enabled};
                body |= term;
            end
            if (response_body_select[BODY_REJECTION]) begin
                term = '0;
                term[QSHELL_DATAPATH_REJECTION_REASON_SNAPSHOT_GENERATION_LSB +: 32] =
                    datapath_snapshot_generation;
                term[QSHELL_DATAPATH_REJECTION_REASON_PATH_LSB +: 8] =
                    pending_rejection_telemetry_path;
                term[QSHELL_DATAPATH_REJECTION_REASON_ERROR_CODE_LSB +: 16] =
                    pending_rejection_code;
                term[QSHELL_DATAPATH_REJECTION_REASON_COUNT_LSB +: 64] =
                    rejection_read_data;
                body |= term;
            end
            if (response_body_select[BODY_SLOT_TRACE_SEQUENCE])
                body[0 +: 32] |= slot_trace_record_q[256 +: 32];
            if (response_body_select[BODY_SLOT_TRACE_RECORD])
                body |= {slot_trace_record_q[352 +: 64],
                         slot_trace_record_q[288 +: 64],
                         slot_trace_record_q[224 +: 32],
                         slot_trace_record_q[192 +: 32],
                         slot_trace_record_q[160 +: 32],
                         slot_trace_record_q[128 +: 32],
                         slot_trace_record_q[96 +: 32],
                         slot_trace_record_q[64 +: 32],
                         slot_trace_record_q[32 +: 32],
                         slot_trace_record_q[0 +: 32]};
            response_body_from_select = body;
        end
    endfunction

    // Decide a response: header fields, counters and the body source. The
    // body itself is assembled in STATE_RESPONSE_STAGE.
    task automatic finish_response(
        input logic [15:0] opcode,
        input logic [31:0] request_id,
        input logic [15:0] result,
        input logic [15:0] body_bytes,
        input int body_source,
        input logic count_readback
    );
        begin
            response_opcode <= opcode;
            response_body_bytes <= body_bytes;
            response_body_select <= '0;
            if (result == RESULT_SUCCESS && body_source < BODY_SOURCES)
                response_body_select[body_source] <= 1'b1;
            response_bytes <= QSHELL_CONTROL_HEADER_BYTES + body_bytes;
            response_result <= result;
            response_request_id <= request_id;
            // Counters advance one cycle later, in STATE_RESPONSE_ROWS, from
            // these registered events, before the body is assembled.
            state <= STATE_RESPONSE_ROWS;
            response_count_accept <= result == RESULT_SUCCESS;
            response_count_readback <= result == RESULT_SUCCESS && count_readback;
            response_count_reject <= result != RESULT_SUCCESS;
        end
    endtask

    task automatic finish_route_response;
        int body_source;
        logic [15:0] response_body_bytes;
        logic count_readback;
        begin
            body_source = BODY_NONE;
            response_body_bytes = 16'd0;
            count_readback = 1'b0;
            if (route_config.result == RESULT_SUCCESS) begin
                case (route_operation)
                    ROUTE_INSTALL: begin
                        response_body_bytes = QSHELL_INSTALL_ROUTE_BYTES;
                        body_source = BODY_ECHO_352;
                    end
                    ROUTE_STAGE, ROUTE_INSTALL_FALLBACK: begin
                        response_body_bytes = route_operation == ROUTE_STAGE ?
                            QSHELL_STAGE_ROUTE_BYTES : QSHELL_ROUTE_FALLBACK_BYTES;
                        body_source = BODY_ECHO_64;
                    end
                    ROUTE_REMOVE: begin
                        response_body_bytes = QSHELL_REMOVE_ROUTE_BYTES;
                        body_source = BODY_ECHO_32;
                    end
                    ROUTE_FENCE: begin
                        response_body_bytes = QSHELL_FENCE_ROUTE_BYTES;
                        body_source = BODY_ECHO_32;
                    end
                    ROUTE_READ: begin
                        response_body_bytes = QSHELL_INSTALL_ROUTE_BYTES;
                        body_source = BODY_ROUTE_READ;
                        count_readback = 1'b1;
                    end
                    ROUTE_CONFIGURE_THRESHOLD: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES;
                        body_source = BODY_ECHO_128;
                    end
                    ROUTE_READ_THRESHOLD: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES;
                        body_source = BODY_ROUTE_THRESHOLD;
                        count_readback = 1'b1;
                    end
                    ROUTE_CLEAR_HEALTH_EVENT: begin
                        response_body_bytes = QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES;
                        body_source = BODY_ECHO_32;
                    end
                    ROUTE_REMOVE_FALLBACK,
                    ROUTE_TRIGGER_FALLBACK,
                    ROUTE_CANCEL_CHANGE: begin
                        response_body_bytes = QSHELL_ROUTE_CHANGE_KEY_BYTES;
                        body_source = BODY_ECHO_32;
                    end
                    ROUTE_READ_BINDING: begin
                        response_body_bytes = QSHELL_ROUTE_BINDING_BYTES;
                        body_source = BODY_ROUTE_BINDING;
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
                epoch_reset_strobe <= 1'b1;
                state <= STATE_RESET_COMMIT;
            end else begin
                finish_response(execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                                execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                                route_config.result, response_body_bytes,
                                body_source, count_readback);
            end
        end
    endtask

    // Successful epoch reset. Runs one cycle after the dispatcher's reset
    // response, so reset_epoch_commit is a plain register that leads the
    // reset_generation update by exactly one cycle. It is entered from the
    // registered epoch_reset_strobe (high in STATE_RESET_COMMIT), and the
    // per-slot service state is cleared by the service block from the same
    // strobe.
    task automatic commit_epoch_reset;
        begin
            quiesced <= 1'b0;
            shell_cycles <= '0;
            quiesce_changes <= '0;
            datapath_snapshot_generation <= '0;
            datapath_snapshot_capture <= 1'b0;
            // Snapshot payload becomes inaccessible when generation
            // zero is published; do not reset the wide payload bank.
            // Submitted length invalidates the command payload.
            submitted_bytes <= '0;
            reset_generation <= reset_generation + 1'b1;
            finish_response(execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                            execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            RESULT_SUCCESS, QSHELL_RESET_EPOCH_RESPONSE_BYTES,
                            BODY_RESET_EPOCH, 1'b0);
        end
    endtask

    task automatic finish_frame_response;
        logic [15:0] result;
        logic [15:0] body_size;
        int body_source;
        logic count_readback;
        begin
            body_size = '0;
            body_source = BODY_NONE;
            count_readback = 1'b0;
            case (frame_config.result)
                3'd0: result = RESULT_SUCCESS;
                3'd2: result = RESULT_NOT_FOUND;
                3'd3, 3'd5: result = RESULT_CONFLICT;
                default: result = RESULT_INVALID_BODY;
            endcase
            case (frame_operation)
                3'd0, 3'd1: begin
                    body_size = 16'(QSHELL_FRAME_CONTEXT_BYTES);
                    body_source = BODY_FRAME_CONTEXT;
                    count_readback = frame_operation == 3'd1;
                end
                3'd2: begin
                    body_size = 16'(QSHELL_FRAME_WORD_BYTES);
                    body_source = BODY_FRAME_WORD;
                    count_readback = 1'b1;
                end
                3'd3, 3'd4: begin
                    body_size = 16'(QSHELL_FRAME_CONTEXT_KEY_BYTES);
                    body_source = BODY_ECHO_64;
                end
                default: begin end
            endcase
            if (result != RESULT_SUCCESS) begin
                body_size = '0;
                count_readback = 1'b0;
            end
            finish_response(execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                            execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            result, body_size, body_source, count_readback);
        end
    endtask

    task automatic finish_datapath_snapshot;
        begin
            datapath_snapshot_generation <= datapath_snapshot_generation + 1'b1;

            finish_response(execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                            execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                            RESULT_SUCCESS, QSHELL_DATAPATH_SNAPSHOT_BYTES,
                            BODY_DATAPATH_SNAPSHOT, 1'b1);
        end
    endtask

    // Registered per-bank snapshot strobes: high exactly in the
    // STATE_SNAPSHOT_FINISH cycle, set on the transition into it, so the
    // wide snapshot banks are enabled by a local register each instead of
    // the command-state decode.
    // max_fanout lets synthesis replicate each strobe next to its bank.
    (* max_fanout = 128 *) logic [3:0] snapshot_bank_capture;
    always_ff @(posedge aclk) begin
        snapshot_bank_capture <= {4{command_aresetn && !datapath_snapshot_capture &&
                                    state == STATE_SNAPSHOT_WAIT &&
                                    telemetry_snapshot_ready}};
    end
    // Snapshot payload: no reset; read only under a published generation.
    always_ff @(posedge aclk) begin : capture_snapshot_banks
        if (snapshot_bank_capture[0]) begin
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
        end
        if (snapshot_bank_capture[1]) begin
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
        end
        if (snapshot_bank_capture[2]) begin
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
        end
        if (snapshot_bank_capture[3]) begin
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
        end
    end
`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (command_aresetn)
            assert (snapshot_bank_capture[0] == (state == STATE_SNAPSHOT_FINISH))
            else $fatal(1, "snapshot strobe diverged from STATE_SNAPSHOT_FINISH");
`endif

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
        logic [SERVICE_INDEX_W-1:0] slot;
        logic scheduler_changed;
        logic state_changed;
        begin
            service_update_kind <= SERVICE_UPDATE_NONE;
            service_update_create <= 1'b0;
            service_update_increment_generation <= 1'b0;
            state_changed = selected_service_desired_available !=
                                service_request_available[0] ||
                            selected_service_desired_quarantined !=
                                service_request_quarantined[0];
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
                                        RESULT_INVALID_BODY, 16'd0, BODY_NONE, 1'b0);
                    end else if (!service_lookup_match_valid &&
                                 !service_lookup_free_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, BODY_NONE, 1'b0);
                    end else begin
                        slot = service_lookup_match_valid ?
                               service_lookup_match_slot :
                               service_lookup_free_slot;
                        if (service_lookup_match_valid && state_changed &&
                            selected_service_generation == 32'hffff_ffff) begin
                            finish_response(service_request_opcode,
                                            service_request_id,
                                            RESULT_CONFLICT, 16'd0, BODY_NONE, 1'b0);
                        end else begin
                            service_update_kind <= SERVICE_UPDATE_STATE;
                            service_update_slot <= slot;
                            for (int index = 0; index < SERVICE_SLOTS; index++)
                                service_apply_state_strobe[index] <=
                                    slot == SERVICE_INDEX_W'(index);
                            service_update_create <=
                                !service_lookup_match_valid;
                            service_update_increment_generation <=
                                service_lookup_match_valid && state_changed;
                            service_update_next_generation <=
                                !service_lookup_match_valid ? 32'd1 :
                                (state_changed ?
                                     selected_service_generation + 1'b1 :
                                     selected_service_generation);
                            service_update_next_exhausted <=
                                service_lookup_match_valid &&
                                (state_changed ?
                                     selected_service_generation == 32'hffff_fffe :
                                     selected_service_generation == 32'hffff_ffff);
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
                                        RESULT_INVALID_BODY, 16'd0, BODY_NONE, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, BODY_NONE, 1'b1);
                    end else begin
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SET_SERVICE_STATE_BYTES,
                                        BODY_SERVICE_STATE_READ, 1'b1);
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
                                        RESULT_INVALID_BODY, 16'd0, BODY_NONE, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, BODY_NONE, 1'b0);
                    end else if (selected_service_desired_available ||
                                 route_config.table_nonempty) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, BODY_NONE, 1'b0);
                    end else if (scheduler_changed &&
                                 selected_service_generation ==
                                     32'hffff_ffff) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_CONFLICT, 16'd0, BODY_NONE, 1'b0);
                    end else begin
                        service_update_kind <= SERVICE_UPDATE_SCHEDULER;
                        service_update_slot <= service_lookup_match_slot;
                        for (int index = 0; index < SERVICE_SLOTS; index++)
                            service_apply_scheduler_strobe[index] <=
                                service_lookup_match_slot == SERVICE_INDEX_W'(index);
                        service_update_increment_generation <=
                            scheduler_changed;
                        service_update_next_generation <= scheduler_changed ?
                            selected_service_generation + 1'b1 :
                            selected_service_generation;
                        service_update_next_exhausted <= scheduler_changed ?
                            selected_service_generation == 32'hffff_fffe :
                            selected_service_generation == 32'hffff_ffff;
                        state <= STATE_SERVICE_APPLY;
                    end
                end

                16'd19: begin
                    if (service_request_body_bytes !=
                            QSHELL_READ_SERVICE_SCHEDULER_BYTES ||
                        service_request_endpoint == 0) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, BODY_NONE, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, BODY_NONE, 1'b1);
                    end else begin
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SERVICE_SCHEDULER_POLICY_BYTES,
                                        BODY_SERVICE_SCHEDULER_READ, 1'b1);
                    end
                end

                16'd58: begin
                    if (service_request_body_bytes !=
                            QSHELL_READ_SERVICE_BINDING_BYTES ||
                        service_request_endpoint == 0) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_INVALID_BODY, 16'd0, BODY_NONE, 1'b0);
                    end else if (!service_lookup_match_valid) begin
                        finish_response(service_request_opcode,
                                        service_request_id,
                                        RESULT_NOT_FOUND, 16'd0, BODY_NONE, 1'b1);
                    end else begin
                        finish_response(service_request_opcode,
                                        service_request_id, RESULT_SUCCESS,
                                        QSHELL_SERVICE_BINDING_BYTES,
                                        BODY_SERVICE_BINDING, 1'b1);
                    end
                end

                default: finish_response(service_request_opcode,
                                         service_request_id,
                                         RESULT_UNSUPPORTED,
                                         16'd0, BODY_NONE, 1'b0);
            endcase
        end
    endtask

    // The per-slot service registers are written by the service block from
    // the registered apply strobes; this task only finishes the response.
    task automatic apply_service_update;
        begin
            case (service_update_kind)
                SERVICE_UPDATE_STATE:
                    finish_response(service_request_opcode,
                                    service_request_id, RESULT_SUCCESS,
                                    QSHELL_SET_SERVICE_STATE_BYTES,
                                    BODY_SERVICE_STATE_APPLY, 1'b0);
                SERVICE_UPDATE_SCHEDULER:
                    finish_response(service_request_opcode,
                                    service_request_id, RESULT_SUCCESS,
                                    QSHELL_SERVICE_SCHEDULER_POLICY_BYTES,
                                    BODY_SERVICE_SCHEDULER_APPLY, 1'b0);
                default: finish_response(service_request_opcode,
                                         service_request_id,
                                         RESULT_UNSUPPORTED,
                                         16'd0, BODY_NONE, 1'b0);
            endcase
        end
    endtask

    // Execution chooses a result and the next state from the registered
    // decode flags. Bodies are selected by source, never assembled here.
    task automatic execute_command;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [15:0] body_bytes;
        logic [7:0] latency_metric;
        begin
            opcode = execution_command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = execution_command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            body_bytes = execution_command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            latency_metric = execution_command[
                128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8];
            if (!decoded_header_valid) begin
                finish_response(opcode, request_id, RESULT_MALFORMED, 16'd0, BODY_NONE, 1'b0);
            end else begin
                case (opcode)
                    16'd1, 16'd2, 16'd3, 16'd4, 16'd59, 16'd41, 16'd42, 16'd44,
                    16'd47, 16'd48, 16'd49, 16'd50, 16'd51, 16'd255: begin
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            case (opcode)
                                16'd1: route_operation <= ROUTE_INSTALL;
                                16'd2: route_operation <= ROUTE_STAGE;
                                16'd3: route_operation <= ROUTE_REMOVE;
                                16'd4: route_operation <= ROUTE_READ;
                                16'd59: route_operation <= ROUTE_FENCE;
                                16'd41: route_operation <= ROUTE_CONFIGURE_THRESHOLD;
                                16'd42: route_operation <= ROUTE_READ_THRESHOLD;
                                16'd44: route_operation <= ROUTE_CLEAR_HEALTH_EVENT;
                                16'd47: route_operation <= ROUTE_INSTALL_FALLBACK;
                                16'd48: route_operation <= ROUTE_REMOVE_FALLBACK;
                                16'd49: route_operation <= ROUTE_TRIGGER_FALLBACK;
                                16'd50: route_operation <= ROUTE_CANCEL_CHANGE;
                                16'd51: route_operation <= ROUTE_READ_BINDING;
                                default: route_operation <= ROUTE_RESET;
                            endcase
                            state <= STATE_ROUTE_REQUEST;
                        end
                    end

                    16'd16, 16'd17, 16'd18, 16'd19, 16'd58: begin
                        capture_service_request(opcode, request_id, body_bytes);
                    end

                    16'd32: begin // snapshot_counters
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            snapshot_generation <= snapshot_generation + 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_COUNTER_SNAPSHOT_BYTES,
                                            BODY_COUNTER_SNAPSHOT, 1'b1);
                        end
                    end

                    16'd33: begin // get_control_status
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_CONTROL_STATUS_BYTES,
                                            BODY_CONTROL_STATUS, 1'b1);
                        end
                    end

                    16'd34: begin // set_quiesce
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            if (quiesced != execution_command[128])
                                quiesce_changes <=
                                    saturating_increment(quiesce_changes);
                            quiesced <= execution_command[128];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_SET_QUIESCE_BYTES,
                                            BODY_ECHO_64, 1'b0);
                        end
                    end

                    16'd35: begin // snapshot_datapath
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else if (decoded_datapath_snapshot_exhausted) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            // Capture on the following edge from a registered
                            // request and publish the response only afterwards.
                            datapath_snapshot_capture <= 1'b1;
                            state <= STATE_DATAPATH_SNAPSHOT;
                        end
                    end

                    // Snapshot reads: generation, slot range and identity
                    // checks were registered in STATE_DECODE.
                    16'd36, 16'd37, 16'd38, 16'd39, 16'd40, 16'd43,
                    16'd46, 16'd52: begin
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else if (!decoded_snapshot_generation_ok) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, BODY_NONE, 1'b1);
                        end else if ((opcode == 16'd36 || opcode == 16'd39 ||
                                      opcode == 16'd43) && !decoded_route_slot_ok) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, BODY_NONE, 1'b1);
                        end else if ((opcode == 16'd37 || opcode == 16'd38 ||
                                      opcode == 16'd40) && !decoded_service_slot_ok) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND,
                                            16'd0, BODY_NONE, 1'b1);
                        end else if (((opcode == 16'd37 || opcode == 16'd38 ||
                                       opcode == 16'd40) && !decoded_service_identity_ok) ||
                                     ((opcode == 16'd39 || opcode == 16'd43) &&
                                      !decoded_route_capability_ok)) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, BODY_NONE, 1'b1);
                        end else begin
                            case (opcode)
                                16'd36: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_ROUTE_SNAPSHOT_BYTES,
                                    BODY_DATAPATH_ROUTE, 1'b1);
                                16'd37: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_SERVICE_SNAPSHOT_BYTES,
                                    BODY_DATAPATH_SERVICE, 1'b1);
                                16'd38: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_BYTES,
                                    BODY_DATAPATH_SERVICE_HEALTH, 1'b1);
                                16'd39: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_BYTES,
                                    latency_metric == QSHELL_LATENCY_METRIC_DISPATCH ?
                                        BODY_ROUTE_DISPATCH_LATENCY :
                                    latency_metric == QSHELL_LATENCY_METRIC_QUEUE ?
                                        BODY_ROUTE_QUEUE_LATENCY :
                                        BODY_ROUTE_RETURN_LATENCY, 1'b1);
                                16'd40: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_BYTES,
                                    BODY_SERVICE_LATENCY, 1'b1);
                                16'd43: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_ROUTE_HEALTH_EVENT_BYTES,
                                    BODY_ROUTE_HEALTH_EVENT, 1'b1);
                                16'd46: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_BYTES,
                                    BODY_CONTROL_EVENTS, 1'b1);
                                default: finish_response(opcode, request_id, RESULT_SUCCESS,
                                    QSHELL_DATAPATH_ROUTE_CHANGE_REASON_BYTES,
                                    BODY_ROUTE_CHANGE_REASON, 1'b1);
                            endcase
                        end
                    end

                    16'd45: begin // read_datapath_rejection_reason
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else if (!decoded_snapshot_generation_ok) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT,
                                            16'd0, BODY_NONE, 1'b1);
                        end else begin
                            state <= STATE_REJECTION_READ;
                        end
                    end

                    16'd53, 16'd54, 16'd55, 16'd56, 16'd57: begin // frame contexts
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            case (opcode)
                                16'd53: frame_operation <= 3'd0;
                                16'd54: frame_operation <= 3'd1;
                                16'd55: frame_operation <= 3'd2;
                                16'd56: frame_operation <= 3'd3;
                                default: frame_operation <= 3'd4;
                            endcase
                            state <= STATE_FRAME_REQUEST;
                        end
                    end

                    16'd60, 16'd61, 16'd62: begin // slot trace clear/arm/freeze
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else if (!SLOT_TRACE_SUPPORTED) begin
                            finish_response(opcode, request_id, RESULT_UNSUPPORTED,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            if (opcode == 16'd60) slot_trace_clear <= 1'b1;
                            if (opcode == 16'd61) slot_trace_arm <= 1'b1;
                            if (opcode == 16'd62) slot_trace_freeze <= 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            16'd0, BODY_NONE, 1'b0);
                        end
                    end
                    16'd63: begin // read_slot_trace_status
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_SLOT_TRACE_STATUS_BYTES,
                                            BODY_SLOT_TRACE_STATUS, 1'b1);
                        end
                    end
                    16'd64: begin // read_slot_trace_record
                        if (decoded_body_invalid) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY,
                                            16'd0, BODY_NONE, 1'b0);
                        end else begin
                            slot_trace_read_request <= 1'b1;
                            state <= STATE_SLOT_TRACE_READ;
                        end
                    end

                    default:
                        finish_response(opcode, request_id, RESULT_UNSUPPORTED,
                                        16'd0, BODY_NONE, 1'b0);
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
        frame_config.residual_forwarding = execution_command[
            128 + QSHELL_INITIALIZE_FRAME_CONTEXT_FLAGS_LSB];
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
        s_axi_ctrl.awready = axi_aresetn && !aw_held && !bvalid;
        s_axi_ctrl.wready = axi_aresetn && !w_held && !bvalid;
        s_axi_ctrl.bvalid = bvalid;
        s_axi_ctrl.bresp = bresp;
        s_axi_ctrl.arready = axi_aresetn && !rvalid;
        s_axi_ctrl.rvalid = rvalid;
        s_axi_ctrl.rresp = rresp;
        s_axi_ctrl.rdata = rdata;

        aw_accept = s_axi_ctrl.awvalid && s_axi_ctrl.awready;
        w_accept = s_axi_ctrl.wvalid && s_axi_ctrl.wready;
        // A write commits only from the held (registered) address and data
        // beats, one cycle after the later of the two is accepted (+1
        // AXI-Lite write cycle, control path only).
        write_commit = !bvalid && aw_held && w_held;
        write_addr = held_awaddr;
        write_data = held_wdata;
        write_strb = held_wstrb;

        write_allowed = 1'b0;
        if (held_is_command) begin
            write_allowed = state == STATE_IDLE;
        end else if (held_is_doorbell) begin
            write_allowed = state == STATE_IDLE && held_doorbell_ok;
        end else if (held_is_ack) begin
            // The request id is compared at commit: it can change while
            // the beat is held.
            write_allowed = state == STATE_DONE && held_ack_shape_ok &&
                            write_data[31:0] == response_request_id;
        end
    end

    // Sampled in STATE_SERVICE_SELECT and held for the policy, apply and
    // response stages of the same command.
    always_ff @(posedge aclk) begin : select_service
        int slot;
        slot = service_lookup_match_valid ? int'(service_lookup_match_slot) :
                                            int'(service_lookup_free_slot);
        if (state == STATE_SERVICE_SELECT) begin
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
    end

    // Responder data, captured every cycle without an enable; the response
    // stage reads the values of the finishing cycle.
    always_ff @(posedge aclk) begin : capture_response_sources
        route_read_context_id <= route_config.read_context_id;
        route_read_source_endpoint_id <= route_config.read_source_endpoint_id;
        route_read_decoder_endpoint_id <= route_config.read_decoder_endpoint_id;
        route_read_correction_endpoint_id <= route_config.read_correction_endpoint_id;
        route_read_syndrome_schema_id <= route_config.read_syndrome_schema_id;
        route_read_correction_schema_id <= route_config.read_correction_schema_id;
        route_read_expected_round_id <= route_config.read_expected_round_id;
        route_read_active_route_version <= route_config.read_active_route_version;
        route_read_output_window_rounds <= route_config.read_output_window_rounds;
        route_read_queue_limit_records <= route_config.read_queue_limit_records;
        route_read_threshold_enabled <= route_config.read_threshold_enabled;
        route_read_maximum_round_trip_cycles <=
            route_config.read_maximum_round_trip_cycles;
        route_read_pending_valid <= route_config.read_pending_valid;
        route_read_pending_reason <= route_config.read_pending_reason;
        route_read_pending_endpoint_id <= route_config.read_pending_endpoint_id;
        route_read_pending_service_generation <=
            route_config.read_pending_service_generation;
        route_read_fallback_valid <= route_config.read_fallback_valid;
        route_read_last_commit_reason <= route_config.read_last_commit_reason;
        route_read_fallback_endpoint_id <= route_config.read_fallback_endpoint_id;
        route_read_fallback_service_generation <=
            route_config.read_fallback_service_generation;
        route_read_last_commit_route_version <=
            route_config.read_last_commit_route_version;
        route_read_last_commit_endpoint_id <= route_config.read_last_commit_endpoint_id;
        route_read_active_service_generation <=
            route_config.read_active_service_generation;
        frame_read_qubit_count <= frame_config.read_qubit_count;
        frame_read_physical_slot <= frame_config.physical_slot;
        frame_read_generation <= frame_config.read_generation;
        frame_read_x <= frame_config.read_x;
        frame_read_z <= frame_config.read_z;
        rejection_read_data <=
            pending_rejection_telemetry_path == QSHELL_TELEMETRY_PATH_INGRESS ?
                telemetry_ingress_rejection_read_data :
                telemetry_correction_rejection_read_data;
        slot_trace_record_q <= slot_trace_read_record;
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
        if (axi_aresetn && write_commit && write_allowed && held_is_command)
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
        // Reset is applied last and only to control state; payload
        // registers (request, command, AXI-Lite hold and read data) take no
        // reset, so no reset net reaches their enables. Each group has its
        // own preserved local reset copy.
        reset_epoch_commit <= 1'b0;
        slot_trace_clear <= 1'b0;
        slot_trace_arm <= 1'b0;
        slot_trace_freeze <= 1'b0;
        slot_trace_read_request <= 1'b0;
        if (shell_cycles != 64'hffff_ffff_ffff_ffff)
            shell_cycles <= shell_cycles + 1'b1;

        service_apply_state_strobe <= '0;
        service_apply_scheduler_strobe <= '0;
        epoch_reset_strobe <= 1'b0;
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
            // service_generation_exhausted and service_init_pending are
            // written together with the values they describe.
            if (service_state_valid[slot]) begin
                if (service_generation_exhausted[slot] &&
                    service_lifecycle[slot] == SERVICE_FAULTY) begin
                    service_lifecycle[slot] <= SERVICE_FAULTY;
                end else if (slot_decoupled[slot] && !slot_decoupled_d[slot]) begin
                    if (service_generation_exhausted[slot]) begin
                        service_lifecycle[slot] <= SERVICE_FAULTY;
                    end else begin
                        service_generation[slot] <=
                            service_generation[slot] + 1'b1;
                        service_generation_exhausted[slot] <=
                            service_generation[slot] == 32'hffff_fffe;
                        service_lifecycle[slot] <= SERVICE_QUIESCING;
                    end
                    service_init_count[slot] <= '0;
                    service_init_pending[slot] <= 1'b0;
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
                    service_init_pending[slot] <= SERVICE_INIT_CYCLES > 1;
                end else if (service_lifecycle[slot] == SERVICE_RESETTING) begin
                    if (service_init_pending[slot]) begin
                        service_init_count[slot] <=
                            service_init_count[slot] - 1'b1;
                        service_init_pending[slot] <=
                            service_init_count[slot] > 2;
                    end else begin
                        service_init_count[slot] <= '0;
                        service_lifecycle[slot] <= SERVICE_HEALTHY;
                    end
                end
            end

            // Command updates, from registered strobes. They follow the
            // autonomous lifecycle above and take precedence over it.
            if (service_apply_state_strobe[slot]) begin
                if (service_update_create) begin
                    service_state_valid[slot] <= 1'b1;
                    service_endpoint_id[slot] <= service_request_endpoint;
                    service_generation[slot] <= service_update_next_generation;
                    service_generation_exhausted[slot] <=
                        service_update_next_exhausted;
                    service_scheduler_configured[slot] <= 1'b0;
                    service_scheduler_shared[slot] <= 1'b0;
                    service_scheduler_max_streams[slot] <= 32'd1;
                    service_scheduler_max_records[slot] <= 32'd1;
                    service_scheduler_max_record_beats[slot] <= 32'd1;
                    service_scheduler_interval_cycles[slot] <= 32'd1;
                end else if (service_update_increment_generation) begin
                    service_generation[slot] <= service_update_next_generation;
                    service_generation_exhausted[slot] <=
                        service_update_next_exhausted;
                end
                service_desired_available[slot] <=
                    service_request_available[0];
                service_desired_quarantined[slot] <=
                    service_request_quarantined[0];
                service_lifecycle[slot] <= service_update_lifecycle;
                if (service_update_lifecycle == SERVICE_RESETTING) begin
                    service_init_count[slot] <= SERVICE_INIT_CYCLES;
                    service_init_pending[slot] <= SERVICE_INIT_CYCLES > 1;
                end else begin
                    service_init_count[slot] <= '0;
                    service_init_pending[slot] <= 1'b0;
                end
            end
            if (service_apply_scheduler_strobe[slot]) begin
                if (service_update_increment_generation) begin
                    service_generation[slot] <= service_update_next_generation;
                    service_generation_exhausted[slot] <=
                        service_update_next_exhausted;
                end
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
            end
            // Epoch reset (STATE_RESET_COMMIT).
            if (epoch_reset_strobe) begin
                service_state_valid[slot] <= 1'b0;
                service_endpoint_id[slot] <= '0;
                service_desired_available[slot] <= 1'b0;
                service_desired_quarantined[slot] <= 1'b0;
                service_generation[slot] <= 32'd1;
                service_generation_exhausted[slot] <= 1'b0;
                service_lifecycle[slot] <= SERVICE_EMPTY;
                service_scheduler_configured[slot] <= 1'b0;
                service_scheduler_shared[slot] <= 1'b0;
                service_scheduler_max_streams[slot] <= 32'd1;
                service_scheduler_max_records[slot] <= 32'd1;
                service_scheduler_max_record_beats[slot] <= 32'd1;
                service_scheduler_interval_cycles[slot] <= 32'd1;
                service_init_count[slot] <= '0;
                service_init_pending[slot] <= 1'b0;
                observed_service_lifecycle[slot] <= SERVICE_EMPTY;
                observed_service_generation[slot] <= 32'd1;
                service_lifecycle_changes[slot] <= '0;
                service_generation_changes[slot] <= '0;
                service_healthy_entries[slot] <= '0;
                service_fault_entries[slot] <= '0;
            end
        end

        if (state == STATE_RESPONSE_ROWS) begin
            if (response_count_accept)
                accepted_commands <= accepted_commands + 1'b1;
            if (response_count_readback)
                readback_commands <= readback_commands + 1'b1;
            if (response_count_reject)
                rejected_commands <= rejected_commands + 1'b1;
            state <= STATE_RESPONSE_STAGE;
        end else if (state == STATE_RESPONSE_STAGE) begin
            // Header fields and the body source were registered when the
            // response was decided; the body is selected into
            // response_staging by load_response_staging in this cycle.
            response_build_word <= '0;
            state <= STATE_RESPONSE_BUILD;
        end else if (state == STATE_RESPONSE_BUILD) begin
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
            state <= STATE_DECODE;
        end else if (state == STATE_DECODE) begin : decode_command
            logic [31:0] word0, word1, word2, word3;
            logic [ROUTE_INDEX_W-1:0] route_slot;
            logic [SERVICE_INDEX_W-1:0] service_slot;
            word0 = execution_command[
                128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32];
            word1 = execution_command[
                128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32];
            word2 = execution_command[
                128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32];
            word3 = execution_command[
                128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32];
            route_slot = word1[ROUTE_INDEX_W-1:0];
            service_slot = word1[SERVICE_INDEX_W-1:0];
            decoded_header_valid <= command_header_valid();
            decoded_body_invalid <= command_body_invalid();
            decoded_snapshot_generation_ok <=
                word0 != 0 && word0 == datapath_snapshot_generation;
            decoded_route_slot_ok <= word1 < ROUTE_SLOTS;
            decoded_service_slot_ok <= word1 < SERVICE_SLOTS;
            decoded_service_identity_ok <= 1'b0;
            for (int service = 0; service < SERVICE_SLOTS; service++)
                if (service_slot == SERVICE_INDEX_W'(service))
                    decoded_service_identity_ok <=
                        word2 == snapshot_service_endpoint_id[service] &&
                        word3 == snapshot_service_generation[service];
            decoded_route_capability_ok <= 1'b0;
            for (int route = 0; route < ROUTE_SLOTS; route++)
                if (route_slot == ROUTE_INDEX_W'(route))
                    decoded_route_capability_ok <=
                        word2 == snapshot_route_capability_id[route];
            decoded_datapath_snapshot_exhausted <=
                datapath_snapshot_generation == 32'hffff_ffff;
            // Request payload for the rejection and slot-trace reads;
            // only those operations consume it.
            pending_rejection_telemetry_path <= execution_command[
                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_PATH_LSB +: 8];
            pending_rejection_code <= execution_command[
                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 16];
            telemetry_rejection_read_index <= execution_command[
                128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 7];
            slot_trace_read_index <= execution_command[160 +: 5];
            slot_trace_expected_epoch <= execution_command[128 +: 32];
            slot_trace_expected_count <= slot_trace_count;
            slot_trace_read_part <= execution_command[192];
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
        end else if (state == STATE_REJECTION_RESPONSE) begin
            finish_response(
                16'd45,
                execution_command[
                    QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                RESULT_SUCCESS,
                QSHELL_DATAPATH_REJECTION_REASON_BYTES,
                BODY_REJECTION,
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
                    RESULT_CONFLICT, 16'd0, BODY_NONE, 1'b0);
            end else begin
                finish_response(
                    16'd64,
                    execution_command[
                        QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32],
                    RESULT_SUCCESS,
                    slot_trace_read_part ?
                        QSHELL_SLOT_TRACE_RECORD_SEQUENCE_BYTES :
                        QSHELL_SLOT_TRACE_RECORD_BYTES,
                    slot_trace_read_part ?
                        BODY_SLOT_TRACE_SEQUENCE : BODY_SLOT_TRACE_RECORD,
                    1'b1);
            end
        end
        if (state == STATE_ROUTE_REQUEST && route_config.ready)
            state <= STATE_ROUTE_RESPONSE;
        if (state == STATE_ROUTE_RESPONSE && route_config.response_valid)
            finish_route_response();
        if (epoch_reset_strobe)
            commit_epoch_reset();
        if (state == STATE_FRAME_REQUEST && frame_config.ready)
            state <= STATE_FRAME_RESPONSE;
        if (state == STATE_FRAME_RESPONSE && frame_config.response_valid)
            finish_frame_response();

        if (aw_accept) begin
            aw_held <= 1'b1;
            held_awaddr <= s_axi_ctrl.awaddr;
            held_awprot <= s_axi_ctrl.awprot;
            held_is_command <= is_command_word(s_axi_ctrl.awaddr[11:0]);
            held_is_doorbell <= s_axi_ctrl.awaddr[11:0] == REG_DOORBELL;
            held_is_ack <= s_axi_ctrl.awaddr[11:0] == REG_ACK;
        end
        if (w_accept) begin
            w_held <= 1'b1;
            held_wdata <= s_axi_ctrl.wdata;
            held_wstrb <= s_axi_ctrl.wstrb;
            held_doorbell_ok <= s_axi_ctrl.wstrb == 8'hff &&
                s_axi_ctrl.wdata[63] && s_axi_ctrl.wdata[62:16] == 47'd0 &&
                s_axi_ctrl.wdata[15:0] >= QSHELL_CONTROL_HEADER_BYTES &&
                s_axi_ctrl.wdata[15:0] <= COMMAND_BYTES;
            held_ack_shape_ok <= s_axi_ctrl.wstrb == 8'hff &&
                s_axi_ctrl.wdata[63] && s_axi_ctrl.wdata[62:32] == 31'd0;
        end

        if (write_commit) begin
            aw_held <= 1'b0;
            w_held <= 1'b0;
            bvalid <= 1'b1;
            bresp <= write_allowed ? 2'b00 : 2'b10;
            if (write_allowed) begin
                if (held_is_command) begin
                    // Command words are written by the payload block below.
                end else if (held_is_doorbell) begin
                    submitted_bytes <= write_data[15:0];
                    state <= STATE_CAPTURE;
                end else if (held_is_ack) begin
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

        // Command state machine, counters and published response info.
        if (!command_aresetn) begin
            state <= STATE_IDLE;
            submitted_bytes <= '0;
            response_bytes <= '0;
            response_result <= '0;
            response_request_id <= '0;
            service_apply_state_strobe <= '0;
            service_apply_scheduler_strobe <= '0;
            epoch_reset_strobe <= 1'b0;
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
            slot_trace_clear <= 1'b0;
            slot_trace_arm <= 1'b0;
            slot_trace_freeze <= 1'b0;
            slot_trace_read_request <= 1'b0;
        end
        // Per-slot service state and its telemetry. Generation zero
        // makes all snapshot payload inaccessible.
        if (!service_state_aresetn) begin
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
            service_init_pending <= '0;
            service_generation_exhausted <= '0;
            observed_service_lifecycle <= '0;
            observed_service_generation <= '0;
            service_lifecycle_changes <= '0;
            service_generation_changes <= '0;
            service_healthy_entries <= '0;
            service_fault_entries <= '0;
        end
        // AXI-Lite handshake state.
        if (!axi_aresetn) begin
            aw_held <= 1'b0;
            w_held <= 1'b0;
            bvalid <= 1'b0;
            rvalid <= 1'b0;
        end
    end

    initial begin
        if (SERVICE_SLOTS < 1 || SERVICE_SLOTS > 65535)
            $fatal(1, "SERVICE_SLOTS must fit the service snapshot key");
        if (ROUTE_SLOTS < 1 || ROUTE_SLOTS > 65535)
            $fatal(1, "ROUTE_SLOTS must fit the route latency snapshot key");
        if (SERVICE_INIT_CYCLES < 1 || SERVICE_INIT_CYCLES > 65535)
            $fatal(1, "SERVICE_INIT_CYCLES must fit in 16 bits");
        // The registered decode assumes one shared snapshot request layout.
        if (QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_DATAPATH_REJECTION_REASON_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_SNAPSHOT_GENERATION_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB ||
            QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB ||
            QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB ||
            QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB ||
            QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB ||
            QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_CAPABILITY_ID_LSB !=
                QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB)
            $fatal(1, "snapshot request layouts diverged from the registered decode");
        if (QSHELL_ROUTE_CHANGE_REASON_COUNT > 7)
            $fatal(1, "route change reason index exceeds the snapshot bank");
    end

endmodule

// Private registered reset copy for one register group of the control
// target; kept as its own hierarchy so copies are never merged.
(* keep_hierarchy = "yes" *)
module qshell_control_target_reset_copy (
    input  logic aclk,
    input  logic d,
    output logic q
);
    (* dont_touch = "true", keep = "true" *) logic copy;
    always_ff @(posedge aclk) copy <= d;
    assign q = copy;
endmodule
