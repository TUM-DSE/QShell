`timescale 1ns / 1ps

// A complete record is framed and authorized before any beat becomes visible
// to the decoder slot. Multiple logical routes share one physical output; a
// crossbar may use the stamped destination endpoint without changing semantics.
module qshell_route_dispatcher #(
    parameter int ROUTE_SLOTS = 4,
    parameter int MAX_RECORD_BEATS = 65,
    parameter int OWNERSHIP_SLOTS_PER_ROUTE = 16,
    parameter int SERVICE_SLOTS = 1,
    parameter int QUEUE_DEPTH = 8,
    parameter int ERROR_CODE_COUNT = 66,
    // When set, s_tkeep_bytes/s_tkeep_contiguous carry a keep summary that
    // was registered with the beat upstream, so continuation framing checks
    // do not count keep bits behind the ingress register.
    parameter bit KEEP_SUMMARY_INPUT = 1'b0
) (
    input  logic         aclk,
    input  logic         aresetn,

    qshell_route_config.responder route_config,
    qshell_correction_ownership.provider correction_ownership,

    // Physical decoder-slot lifecycle state.
    input  logic [SERVICE_SLOTS-1:0]       service_state_valid,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_endpoint_id,
    input  logic [SERVICE_SLOTS-1:0]       service_available,
    input  logic [SERVICE_SLOTS-1:0]       service_quarantined,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_generation,
    input  logic [SERVICE_SLOTS-1:0]       service_scheduler_configured,
    input  logic [SERVICE_SLOTS-1:0]       service_scheduler_shared,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_streams,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_records,
    input  logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_record_beats,
    input  logic [ROUTE_SLOTS-1:0][31:0]   route_occupancy,
    input  logic [ROUTE_SLOTS-1:0]         scheduler_route_idle,
    input  logic                            retirement_safe,
    input  logic                            release_context_valid,
    input  logic [31:0]                     release_context_id,
    output logic                            release_context_ready,
    output logic                            release_context_permitted,
    output logic [ROUTE_SLOTS-1:0]         scheduler_route_enabled,
    output logic [ROUTE_SLOTS-1:0][31:0]   scheduler_route_queue_limit,
    output logic [ROUTE_SLOTS-1:0][31:0]   telemetry_route_capability_id,
    output logic [ROUTE_SLOTS-1:0][63:0]   telemetry_route_overflow_attempts,
    input  logic [63:0]  telemetry_cycle,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_samples,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_minimum,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_maximum,
    output logic [ROUTE_SLOTS-1:0][63:0] telemetry_dispatch_latency_total,
    input  logic round_trip_event_valid,
    input  logic [31:0] round_trip_event_route_slot,
    input  logic [31:0] round_trip_event_route_version,
    input  logic [31:0] round_trip_event_service_generation,
    input  logic [63:0] round_trip_event_latency,
    output logic [ROUTE_SLOTS-1:0] route_health_event_valid,
    output logic [ROUTE_SLOTS-1:0][31:0] route_health_event_route_version,
    output logic [ROUTE_SLOTS-1:0][31:0] route_health_event_service_generation,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_observed_cycles,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_threshold_cycles,
    output logic [ROUTE_SLOTS-1:0][63:0] route_health_event_cycle,
    input  logic         quiesced,
    input  logic         configuration_safe,

    input  logic [511:0] s_tdata,
    input  logic [63:0]  s_tkeep,
    input  logic [6:0]   s_tkeep_bytes,
    input  logic         s_tkeep_contiguous,
    input  logic         s_tlast,
    input  logic         s_tvalid,
    output logic         s_tready,
    output logic         ingress_drain_active,
    output logic         ingress_packet_active,
    output logic         configuration_reserved,

    output logic [511:0] m_tdata,
    output logic [63:0]  m_tkeep,
    output logic         m_tlast,
    output logic         m_tvalid,
    input  logic         m_tready,
    output logic [31:0]  m_service_slot,
    output logic [31:0]  m_service_generation,
    output logic [31:0]  m_route_slot,

    output logic         error_valid,
    input  logic         error_ready,
    output logic [15:0]  error_code,
    output logic [31:0]  error_capability_id,
    output logic [63:0]  error_observed,
    output logic [63:0]  error_expected,

    output logic [63:0]  ingress_accepted,
    output logic [63:0]  ingress_rejected,
    input  logic         rejection_snapshot_capture,
    output logic         rejection_snapshot_busy,
    output logic         rejection_snapshot_done,
    input  logic [$clog2(ERROR_CODE_COUNT)-1:0] rejection_snapshot_read_index,
    output logic [63:0]  rejection_snapshot_read_data,
    output logic [63:0]  route_installs,
    output logic [63:0]  route_commits,
    output logic [63:0]  route_removals,
    output logic [63:0]  threshold_crossings,
    output logic [6:0][63:0] route_change_reason_commits
);
    // Local registered reset, replicated by synthesis so the route tables do
    // not share one high-fanout reset net with the rest of the service.
    (* max_fanout = 64 *) logic local_aresetn = 1'b0;
    always_ff @(posedge aclk) local_aresetn <= aresetn;
    `include "qshell_abi_generated.svh"

    localparam logic [3:0] CFG_INSTALL = 4'd0;
    localparam logic [3:0] CFG_STAGE = 4'd1;
    localparam logic [3:0] CFG_REMOVE = 4'd2;
    localparam logic [3:0] CFG_READ = 4'd3;
    localparam logic [3:0] CFG_RESET = 4'd4;
    localparam logic [3:0] CFG_CONFIGURE_THRESHOLD = 4'd5;
    localparam logic [3:0] CFG_READ_THRESHOLD = 4'd6;
    localparam logic [3:0] CFG_CLEAR_HEALTH_EVENT = 4'd7;
    localparam logic [3:0] CFG_INSTALL_FALLBACK = 4'd8;
    localparam logic [3:0] CFG_REMOVE_FALLBACK = 4'd9;
    localparam logic [3:0] CFG_TRIGGER_FALLBACK = 4'd10;
    localparam logic [3:0] CFG_CANCEL_CHANGE = 4'd11;
    localparam logic [3:0] CFG_READ_BINDING = 4'd12;
    localparam logic [3:0] CFG_FENCE = 4'd13;

    localparam logic [15:0] RESULT_SUCCESS = 16'd0;
    localparam logic [15:0] RESULT_MALFORMED = 16'd2;
    localparam logic [15:0] RESULT_UNSUPPORTED = 16'd3;
    localparam logic [15:0] RESULT_INVALID_BODY = 16'd4;
    localparam logic [15:0] RESULT_NOT_FOUND = 16'd5;
    localparam logic [15:0] RESULT_CONFLICT = 16'd6;

    localparam int ROUTE_INDEX_W = ROUTE_SLOTS <= 1 ? 1 : $clog2(ROUTE_SLOTS);
    localparam int SERVICE_INDEX_W = SERVICE_SLOTS <= 1 ? 1 :
                                     $clog2(SERVICE_SLOTS);
    localparam int OWNER_INDEX_W = OWNERSHIP_SLOTS_PER_ROUTE <= 1 ?
                                   1 : $clog2(OWNERSHIP_SLOTS_PER_ROUTE);
    localparam int BEAT_INDEX_W = MAX_RECORD_BEATS <= 1 ? 1 : $clog2(MAX_RECORD_BEATS);
    localparam int BEAT_COUNT_W = $clog2(MAX_RECORD_BEATS + 1);
    localparam int MAX_PAYLOAD_BYTES = 16 + (MAX_RECORD_BEATS - 1) * 64;

    typedef enum logic [3:0] {
        ST_IDLE, ST_VALIDATE, ST_ROUTE_SCAN, ST_SERVICE_MATCH, ST_SERVICE_SELECT,
        ST_SERVICE_CHECK, ST_CLASSIFY,
        ST_DECIDE, ST_CAPTURE, ST_REJECT, ST_DISCARD, ST_COMMIT,
        ST_OUTPUT
    } state_t;
    state_t state;

    // Route management is a slow-path transaction.  Capture the request,
    // register all table/service search results, and only then execute it.  A
    // route-table value can therefore end at a lookup register, but cannot
    // traverse the full search/validation tree into another table register's
    // CE pin in one cycle.
    typedef enum logic [2:0] {
        CONFIG_IDLE,
        CONFIG_MATCH,
        CONFIG_LOOKUP,
        CONFIG_OWNERSHIP_READ,
        CONFIG_OWNERSHIP_CHECK,
        CONFIG_SELECT,
        CONFIG_EXECUTE,
        CONFIG_OWNERSHIP_DRAIN
    } config_phase_t;
    config_phase_t config_phase;
    logic configuration_grant;
    logic configuration_grant_eligible;
    logic configuration_request_fence;
    logic [3:0] config_request_op;
    logic [31:0] config_request_capability_id;
    logic [31:0] config_request_context_id;
    logic [31:0] config_request_source_endpoint_id;
    logic [31:0] config_request_decoder_endpoint_id;
    logic [31:0] config_request_correction_endpoint_id;
    logic [31:0] config_request_syndrome_schema_id;
    logic [31:0] config_request_correction_schema_id;
    logic [31:0] config_request_initial_round_id;
    logic [31:0] config_request_initial_route_version;
    logic [31:0] config_request_output_window_rounds;
    logic [31:0] config_request_queue_limit_records;
    logic config_request_threshold_enabled;
    logic [63:0] config_request_maximum_round_trip_cycles;
    // Round-trip health events are registered once with their per-route
    // 64-bit threshold compare; route identity, version and generation are
    // checked against the live tables in the next cycle.
    logic health_event_valid;
    logic [ROUTE_SLOTS-1:0] health_event_route;
    logic [ROUTE_SLOTS-1:0] health_event_over;
    logic [31:0] health_event_route_version;
    logic [31:0] health_event_service_generation;
    logic [63:0] health_event_latency;
    // Table indices are -1 (none) or a slot. Narrow signed registers keep that
    // meaning while bounding the index decoders to a few bits.
    (* max_fanout = 32 *) logic signed [ROUTE_INDEX_W:0] config_found_index;
    logic signed [ROUTE_INDEX_W:0] config_free_index;
    logic signed [SERVICE_INDEX_W:0] config_matched_service_index;
    logic signed [SERVICE_INDEX_W:0] config_fallback_service_index;
    logic signed [ROUTE_INDEX_W:0] config_install_index;
    integer config_admitted_routes;
    integer config_policy_max_streams;
    integer config_open_corrections;
    logic [ROUTE_INDEX_W-1:0] config_ownership_route;
    logic [OWNER_INDEX_W-1:0] config_ownership_owner;

    integer lookup_found_index;
    integer lookup_free_index;
    integer lookup_service_index;
    integer lookup_fallback_service_index;
    integer lookup_install_index;
    integer lookup_admitted_routes;
    integer lookup_policy_max_streams;
    integer lookup_open_corrections;

    logic enforcement_active;
    logic route_valid[ROUTE_SLOTS];
    logic route_enabled[ROUTE_SLOTS];
    logic [31:0] route_capability[ROUTE_SLOTS];
    logic [31:0] route_context[ROUTE_SLOTS];
    logic [31:0] route_source_endpoint[ROUTE_SLOTS];
    logic [31:0] route_active_endpoint[ROUTE_SLOTS];
    logic [31:0] route_correction_endpoint[ROUTE_SLOTS];
    logic [31:0] route_syndrome_schema[ROUTE_SLOTS];
    logic [31:0] route_correction_schema[ROUTE_SLOTS];
    logic [31:0] route_expected_round[ROUTE_SLOTS];
    logic [31:0] route_active_version[ROUTE_SLOTS];
    (* keep = "true", dont_touch = "true" *)
    logic [31:0] route_incremented_version[ROUTE_SLOTS];
    logic [31:0] route_increment_base[ROUTE_SLOTS];
    logic [ROUTE_SLOTS-1:0] route_version_ready;
    // One-bit registered replacement for comparing the increment base with
    // the active version: a route is not ready for the cycle after any write
    // to its active version (including reset), while the increment pipeline
    // catches up.
    logic [ROUTE_SLOTS-1:0] route_version_written;
    for (genvar route = 0; route < ROUTE_SLOTS; route++) begin : version_readiness
        assign route_version_ready[route] = !route_version_written[route];
    end
    logic [31:0] route_output_window[ROUTE_SLOTS];
    logic [31:0] route_queue_limit[ROUTE_SLOTS];
    logic [31:0] route_expected_sequence[ROUTE_SLOTS];
    logic [31:0] route_service_generation[ROUTE_SLOTS];
    logic route_round_open[ROUTE_SLOTS];
    logic route_pending_valid[ROUTE_SLOTS];
    logic [31:0] route_pending_endpoint[ROUTE_SLOTS];
    logic [31:0] route_pending_service_generation[ROUTE_SLOTS];
    logic [7:0] route_pending_reason[ROUTE_SLOTS];
    logic route_fallback_valid[ROUTE_SLOTS];
    logic [31:0] route_fallback_endpoint[ROUTE_SLOTS];
    logic [31:0] route_fallback_service_generation[ROUTE_SLOTS];
    logic [7:0] route_last_commit_reason[ROUTE_SLOTS];
    logic [31:0] route_last_commit_route_version[ROUTE_SLOTS];
    logic [31:0] route_last_commit_endpoint[ROUTE_SLOTS];
    logic route_automatic_trigger_seen[ROUTE_SLOTS];
    logic [ROUTE_SLOTS-1:0] automatic_fallback_condition;
    logic [ROUTE_SLOTS-1:0][7:0] automatic_fallback_reason;
    // Registered fallback decision. It is acted on one cycle after it was
    // qualified, and only if neither a configuration step nor a record commit
    // could have rewritten the route table in between; acting then is the
    // same as acting in the qualifying cycle before the next input change.
    logic [ROUTE_SLOTS-1:0] fallback_decision;
    logic [ROUTE_SLOTS-1:0][7:0] fallback_decision_reason;
    logic fallback_decision_settled;
    logic fallback_commit_settled;
    integer fallback_active_slot[ROUTE_SLOTS], fallback_target_slot[ROUTE_SLOTS];
    logic [ROUTE_SLOTS-1:0][31:0] fallback_lookup_active_endpoint;
    logic [ROUTE_SLOTS-1:0][31:0] fallback_lookup_target_endpoint;
    logic fallback_lookup_valid;
    logic [SERVICE_SLOTS-1:0] fallback_lookup_directory_valid;
    logic [SERVICE_SLOTS-1:0][31:0] fallback_lookup_directory_endpoint;
    logic route_threshold_enabled[ROUTE_SLOTS];
    logic [63:0] route_maximum_round_trip_cycles[ROUTE_SLOTS];
    // Health event payload is written only by the event itself and is
    // reported masked by route_health_event_valid, so configuration and
    // flush clear only the valid bit (b2-v49: config → health payload CE
    // L5–L9 on 5×64-bit per route). Host-visible values are unchanged.
    logic [ROUTE_SLOTS-1:0][31:0] health_payload_route_version;
    logic [ROUTE_SLOTS-1:0][31:0] health_payload_service_generation;
    logic [ROUTE_SLOTS-1:0][63:0] health_payload_observed_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] health_payload_threshold_cycles;
    logic [ROUTE_SLOTS-1:0][63:0] health_payload_cycle;
    always_comb
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            route_health_event_route_version[route] =
                route_health_event_valid[route] ? health_payload_route_version[route] : '0;
            route_health_event_service_generation[route] =
                route_health_event_valid[route] ? health_payload_service_generation[route] : '0;
            route_health_event_observed_cycles[route] =
                route_health_event_valid[route] ? health_payload_observed_cycles[route] : '0;
            route_health_event_threshold_cycles[route] =
                route_health_event_valid[route] ? health_payload_threshold_cycles[route] : '0;
            route_health_event_cycle[route] =
                route_health_event_valid[route] ? health_payload_cycle[route] : '0;
        end


    localparam int OWNERSHIP_DEPTH =
        ROUTE_SLOTS * OWNERSHIP_SLOTS_PER_ROUTE;
    localparam int OWNERSHIP_ADDR_W = OWNERSHIP_DEPTH <= 1 ?
                                      1 : $clog2(OWNERSHIP_DEPTH);

    typedef struct packed {
        logic [31:0] capability;
        logic [31:0] context_id;
        logic [31:0] round_id;
        logic [31:0] route_version;
        logic [31:0] producer_endpoint;
        logic [31:0] destination_endpoint;
        logic [31:0] correction_schema;
        logic [31:0] service_generation;
        logic [31:0] service_slot;
        logic [63:0] request_start_cycle;
        logic [31:0] expected_sequence;
        logic correction_closed;
    } ownership_record_t;

    logic ownership_valid[ROUTE_SLOTS][OWNERSHIP_SLOTS_PER_ROUTE];
    logic ownership_open[ROUTE_SLOTS][OWNERSHIP_SLOTS_PER_ROUTE];
    logic [31:0] ownership_open_count[ROUTE_SLOTS];
    localparam int OWNERSHIP_RECORD_W = $bits(ownership_record_t);
    logic ownership_memory_write_valid;
    logic [OWNERSHIP_ADDR_W-1:0] ownership_memory_write_address;
    ownership_record_t ownership_memory_write_data;
    logic ownership_memory_read_enable;
    logic [OWNERSHIP_ADDR_W-1:0] ownership_memory_read_address;
    ownership_record_t ownership_memory_read_data;
    // Ownership count pipeline (b3-v66: ownership BRAM → compare →
    // config_open_corrections CE, L6). CONFIG_OWNERSHIP_CHECK registers the
    // read record, the next cycle registers the authority match, the cycle
    // after counts it. CONFIG_OWNERSHIP_DRAIN holds two cycles after the
    // last owner so CONFIG_EXECUTE sees the full count (+2 configuration
    // cycles).
    logic owner_check_pending_q, owner_check_live_q, owner_match_q;
    logic [$bits(ownership_memory_read_data.service_slot)-1:0] owner_slot_q;
    logic [31:0] owner_generation_q;
    logic config_drain_second;
    ownership_record_t ownership_lookup_record;
    logic ownership_memory_publish_valid;
    logic [ROUTE_INDEX_W-1:0] ownership_memory_publish_route;
    logic [OWNER_INDEX_W-1:0] ownership_memory_publish_owner;
    logic [31:0] ownership_insert_slot[ROUTE_SLOTS];
    // Correction-ownership interface tokens. Dispatcher to validator: the
    // acceptance grant is a register, computed from the previous cycle's
    // idle conditions and excluding any transition that could end them in
    // that cycle (ingress acceptance, configuration grant or request, an
    // ownership query); while the validator offers a record the dispatcher
    // blocks ingress and configuration, so the conditions still hold when
    // the grant is used. Validator to dispatcher: the acceptance handshake
    // is registered (route, owner, end of round) and applied one cycle
    // later. ownership_lookup_record is only rewritten by a new query, and
    // the next ownership-memory access (query, release, configuration or
    // round retention) is at least two cycles after the handshake, after
    // this write.
    logic ownership_accept_ready;
    logic correction_update_valid;
    logic [31:0] correction_update_route_slot;
    logic [31:0] correction_update_owner_slot;
    logic correction_update_end_of_round;


    typedef enum logic [2:0] {
        OWNERSHIP_LOOKUP_IDLE,
        OWNERSHIP_LOOKUP_ROUTE,
        OWNERSHIP_LOOKUP_OWNER,
        OWNERSHIP_LOOKUP_WAIT,
        OWNERSHIP_LOOKUP_CAPTURE,
        OWNERSHIP_LOOKUP_RESPOND
    } ownership_lookup_state_t;
    ownership_lookup_state_t ownership_lookup_state;
    logic [ROUTE_INDEX_W-1:0] ownership_lookup_route;
    logic [OWNER_INDEX_W-1:0] ownership_lookup_owner;
    logic [ROUTE_INDEX_W-1:0] ownership_lookup_matched_route;
    logic [OWNER_INDEX_W-1:0] ownership_lookup_matched_owner;
    logic [OWNER_INDEX_W-1:0] ownership_lookup_probes;
    logic ownership_lookup_route_found;
    logic ownership_lookup_owner_found;
    logic [31:0] ownership_lookup_context;
    logic [31:0] ownership_lookup_producer_endpoint;
    logic [31:0] ownership_lookup_destination_endpoint;
    logic [31:0] ownership_lookup_correction_schema;
    logic [31:0] ownership_lookup_route_version;
    logic [31:0] ownership_lookup_service_generation;
    logic [31:0] ownership_lookup_service_slot;
    logic [63:0] ownership_lookup_request_start_cycle;
    logic [31:0] ownership_lookup_expected_sequence;
    logic ownership_lookup_correction_closed;

    typedef enum logic [2:0] {
        RELEASE_LOOKUP_IDLE,
        RELEASE_LOOKUP_ROUTE,
        RELEASE_LOOKUP_OWNER,
        RELEASE_LOOKUP_WAIT,
        RELEASE_LOOKUP_RESPOND
    } release_lookup_state_t;
    release_lookup_state_t release_lookup_state;
    logic [31:0] release_lookup_context;
    logic [ROUTE_INDEX_W-1:0] release_lookup_route;
    logic [OWNER_INDEX_W-1:0] release_lookup_owner;

    localparam int STORED_BEAT_W = 1 + 64 + 512;
    logic memory_write_enable;
    logic [BEAT_INDEX_W-1:0] memory_write_address;
    logic [STORED_BEAT_W-1:0] memory_write_data;
    logic memory_read_enable;
    logic [BEAT_INDEX_W-1:0] memory_read_address;
    logic [STORED_BEAT_W-1:0] memory_read_data;

    always_comb begin : ownership_memory_read_command
        ownership_memory_read_enable = 1'b0;
        ownership_memory_read_address = '0;
        if (ownership_lookup_state == OWNERSHIP_LOOKUP_OWNER) begin
            ownership_memory_read_enable = 1'b1;
            ownership_memory_read_address = ownership_address(
                ownership_lookup_matched_route, ownership_lookup_owner);
        end else if (release_lookup_state == RELEASE_LOOKUP_OWNER) begin
            ownership_memory_read_enable = 1'b1;
            ownership_memory_read_address = ownership_address(
                release_lookup_route, release_lookup_owner);
        end else if (config_phase == CONFIG_OWNERSHIP_READ) begin
            ownership_memory_read_enable = 1'b1;
            ownership_memory_read_address = ownership_address(
                config_ownership_route, config_ownership_owner);
        end
    end

    qshell_route_record_memory #(
        .DEPTH(OWNERSHIP_DEPTH),
        .DATA_W(OWNERSHIP_RECORD_W),
        .ADDR_W(OWNERSHIP_ADDR_W)
    ) inst_ownership_memory (
        .clk(aclk),
        .write_enable(ownership_memory_write_valid),
        .write_address(ownership_memory_write_address),
        .write_data(ownership_memory_write_data),
        .read_enable(ownership_memory_read_enable),
        .read_address(ownership_memory_read_address),
        .read_data(ownership_memory_read_data)
    );

    qshell_route_record_memory #(
        .DEPTH(MAX_RECORD_BEATS),
        .DATA_W(STORED_BEAT_W),
        .ADDR_W(BEAT_INDEX_W)
    ) inst_record_memory (
        .clk(aclk),
        .write_enable(memory_write_enable),
        .write_address(memory_write_address),
        .write_data(memory_write_data),
        .read_enable(memory_read_enable),
        .read_address(memory_read_address),
        .read_data(memory_read_data)
    );
    logic [STORED_BEAT_W-1:0] captured_first_beat;
    logic [15:0] pending_rejection_code;
    logic [31:0] pending_rejection_capability;
    logic [31:0] pending_rejection_observed;
    logic [31:0] pending_rejection_expected;
    logic pending_rejection_ended;
    wire [STORED_BEAT_W-1:0] output_beat = memory_read_data;
    logic [15:0] decision_error_code;
    logic [31:0] decision_error_capability;
    logic [31:0] decision_error_observed;
    logic [31:0] decision_error_expected;
    logic decision_lookup_found;
    logic decision_record_complete;
    logic [ROUTE_INDEX_W-1:0] decision_route_index;
    logic [31:0] decision_service_slot;
    logic [31:0] decision_service_generation;
    logic decision_end_of_round;
    logic [63:0] decision_accept_cycle;
    logic [STORED_BEAT_W-1:0] decision_stored_beat;
    logic [BEAT_COUNT_W-1:0] record_beats;
    logic memory_write_command_valid;
    (* keep = "true", dont_touch = "true" *)
    logic [BEAT_INDEX_W-1:0] memory_write_command_address;
    (* keep = "true", dont_touch = "true" *)
    logic [STORED_BEAT_W-1:0] memory_write_command_data;
    logic incoming_tail_write;
    logic [31:0] capture_remaining_payload;
    logic capture_complete;
    logic capture_framing_error_valid;
    logic [15:0] capture_framing_error_code;
    logic [31:0] capture_framing_error_observed;
    logic [31:0] capture_framing_error_expected;
    logic [BEAT_COUNT_W-1:0] capture_record_beats;
    logic [63:0] capture_last_cycle;
    logic [BEAT_INDEX_W-1:0] output_index;
    logic ingress_packet_open;
    logic [ROUTE_INDEX_W-1:0] captured_route_index;
    logic [31:0] captured_service_slot;
    logic [31:0] captured_service_generation;
    logic captured_end_of_round;
    logic [63:0] captured_completion_cycle;
    logic captured_commit_fallback;
    logic [7:0] captured_commit_fallback_reason;
    logic dispatch_latency_pending;
    logic [ROUTE_INDEX_W-1:0] dispatch_latency_route;
    logic [63:0] dispatch_latency_start_cycle;

    logic first_valid;
    logic [15:0] first_error_code;
    logic first_record_complete;
    logic [31:0] first_remaining_payload;
    logic [31:0] first_payload_bytes;
    logic [7:0] first_record_class;
    logic [15:0] first_flags;
    logic [31:0] first_context_id;
    logic [31:0] first_round_id;
    logic [31:0] first_schema_id;
    logic [31:0] first_source_endpoint_id;
    logic [31:0] first_destination_endpoint_id;
    logic [31:0] first_route_capability_id;
    logic [31:0] first_route_version;
    logic [31:0] first_record_sequence;

    logic [15:0] framing_error_code;
    logic [31:0] framing_error_observed;
    logic [31:0] framing_error_expected;
    logic [ROUTE_INDEX_W-1:0] ingress_route_scan_index;
    // Endpoint-to-slot lookup: one registered parallel compare, then a
    // balanced lowest-index tree. Two cycles independent of slot count.
    localparam int SERVICE_LEAVES = 2 ** SERVICE_INDEX_W;
    logic [SERVICE_SLOTS-1:0] service_match;
    logic [2*SERVICE_LEAVES-1:1][SERVICE_INDEX_W:0] service_match_tree;
    for (genvar leaf = 0; leaf < SERVICE_LEAVES; leaf++) begin : service_match_leaves
        if (leaf < SERVICE_SLOTS)
            assign service_match_tree[SERVICE_LEAVES + leaf] =
                {service_match[leaf], SERVICE_INDEX_W'(leaf)};
        else
            assign service_match_tree[SERVICE_LEAVES + leaf] = '0;
    end
    for (genvar node = 1; node < SERVICE_LEAVES; node++) begin : service_match_nodes
        assign service_match_tree[node] =
            service_match_tree[2*node][SERVICE_INDEX_W] ?
                service_match_tree[2*node] : service_match_tree[2*node+1];
    end
    logic [15:0] checked_framing_error_code;
    logic [31:0] checked_framing_error_observed;
    logic [31:0] checked_framing_error_expected;
    logic [15:0] checked_identity_error_code;
    logic [31:0] checked_identity_error_observed;
    logic [31:0] checked_identity_error_expected;
    logic [15:0] checked_progression_error_code;
    logic [31:0] checked_progression_error_observed;
    logic [31:0] checked_progression_error_expected;
    logic [15:0] checked_service_error_code;
    logic [31:0] checked_service_error_observed;
    logic [31:0] checked_service_error_expected;
    logic [31:0] decision_route_endpoint;
    logic [31:0] decision_route_service_generation;
    logic [31:0] decision_route_queue_limit;
    logic [31:0] decision_route_occupancy;
    logic [BEAT_COUNT_W-1:0] decision_total_beats;

    logic telemetry_clear;
    // Overflow attempts are counted one cycle after the decision from a
    // registered event (telemetry +1 cycle), so the route index decode does
    // not reach the 64-bit counter enables.
    logic overflow_event_valid;
    logic [ROUTE_INDEX_W-1:0] overflow_event_route;
    always_ff @(posedge aclk) begin : overflow_attempt_counters
        for (int index = 0; index < ROUTE_SLOTS; index++) begin
            if (telemetry_clear)
                telemetry_route_overflow_attempts[index] <= '0;
            else if (overflow_event_valid &&
                     overflow_event_route == ROUTE_INDEX_W'(index) &&
                     !(&telemetry_route_overflow_attempts[index]))
                telemetry_route_overflow_attempts[index] <=
                    telemetry_route_overflow_attempts[index] + 1'b1;
        end
    end
    logic rejection_event_valid;
    logic [15:0] rejection_event_code;
    logic route_change_event_valid;
    logic [7:0] route_change_event_reason;
    logic route_install_counter_event;
    logic route_commit_counter_event;
    logic route_removal_counter_event;
    logic dispatch_latency_event_valid;
    logic [ROUTE_INDEX_W-1:0] dispatch_latency_event_route;
    logic [63:0] dispatch_latency_event_value;

    // The first beat's remaining payload is also computed from the incoming
    // beat and registered at capture, so continuation framing checks read a
    // register instead of the captured-beat header parse.
    logic [31:0] ingress_first_remaining_payload;
    qshell_record_first_beat inst_ingress_remaining (
        .data(s_tdata[511:0]),
        .keep(s_tkeep),
        .last(s_tlast),
        .valid(),
        .error_code(),
        .record_complete(),
        .remaining_payload(ingress_first_remaining_payload),
        .payload_bytes(),
        .record_class(),
        .flags(),
        .context_id(),
        .round_id(),
        .schema_id(),
        .source_endpoint_id(),
        .destination_endpoint_id(),
        .route_capability_id(),
        .route_version(),
        .record_sequence()
    );

    // Parse only the captured first beat. The ingress FSM must not become a
    // data-select input to route authorization or the registered decision.
    qshell_record_first_beat inst_first_beat_checker (
        .data(captured_first_beat[511:0]),
        .keep(captured_first_beat[575:512]),
        .last(captured_first_beat[576]),
        .valid(first_valid),
        .error_code(first_error_code),
        .record_complete(first_record_complete),
        .remaining_payload(first_remaining_payload),
        .payload_bytes(first_payload_bytes),
        .record_class(first_record_class),
        .flags(first_flags),
        .context_id(first_context_id),
        .round_id(first_round_id),
        .schema_id(first_schema_id),
        .source_endpoint_id(first_source_endpoint_id),
        .destination_endpoint_id(first_destination_endpoint_id),
        .route_capability_id(first_route_capability_id),
        .route_version(first_route_version),
        .record_sequence(first_record_sequence)
    );

    function automatic logic [63:0] saturating_increment(
        input logic [63:0] value
    );
        saturating_increment = &value ? value : value + 1'b1;
    endfunction

    qshell_event_counter_bank #(
        .COUNTERS(ERROR_CODE_COUNT),
        .INDEX_W($clog2(ERROR_CODE_COUNT)),
        .COUNTER_W(64)
    ) inst_ingress_rejection_counters (
        .aclk(aclk),
        .aresetn(local_aresetn),
        .clear(telemetry_clear),
        .event_valid(rejection_event_valid),
        .event_index(rejection_event_code[6:0]),
        .snapshot_capture(rejection_snapshot_capture),
        .snapshot_busy(rejection_snapshot_busy),
        .snapshot_done(rejection_snapshot_done),
        .snapshot_read_index(rejection_snapshot_read_index),
        .snapshot_read_data(rejection_snapshot_read_data)
    );

    qshell_small_event_counter_bank #(
        .COUNTERS(QSHELL_ROUTE_CHANGE_REASON_COUNT),
        .INDEX_W(8),
        .COUNTER_W(64)
    ) inst_route_change_counters (
        .aclk(aclk),
        .aresetn(local_aresetn),
        .clear(telemetry_clear),
        .event_valid(route_change_event_valid),
        .event_index(route_change_event_reason),
        .counters(route_change_reason_commits)
    );

    qshell_latency_statistics #(
        .SLOTS(ROUTE_SLOTS),
        .INDEX_W(ROUTE_INDEX_W),
        .VALUE_W(64)
    ) inst_dispatch_latency_statistics (
        .aclk(aclk),
        .aresetn(local_aresetn),
        .clear(telemetry_clear),
        .event_valid(dispatch_latency_event_valid),
        .event_index(dispatch_latency_event_route),
        .event_value(dispatch_latency_event_value),
        .samples(telemetry_dispatch_latency_samples),
        .minimum(telemetry_dispatch_latency_minimum),
        .maximum(telemetry_dispatch_latency_maximum),
        .total(telemetry_dispatch_latency_total)
    );

    function automatic logic [3:0] keep_octet_bytes(input logic [7:0] keep);
        begin
            case (keep)
                8'h00: keep_octet_bytes = 4'd0;
                8'h01: keep_octet_bytes = 4'd1;
                8'h03: keep_octet_bytes = 4'd2;
                8'h07: keep_octet_bytes = 4'd3;
                8'h0f: keep_octet_bytes = 4'd4;
                8'h1f: keep_octet_bytes = 4'd5;
                8'h3f: keep_octet_bytes = 4'd6;
                8'h7f: keep_octet_bytes = 4'd7;
                8'hff: keep_octet_bytes = 4'd8;
                default: keep_octet_bytes = 4'd0;
            endcase
        end
    endfunction

    function automatic logic keep_is_contiguous(input logic [63:0] keep_value);
        keep_is_contiguous =
            !(|(keep_value[63:1] & ~keep_value[62:0]));
    endfunction

    function automatic logic [6:0] low_valid_bytes(
        input logic [63:0] keep_value
    );
        logic [5:0] lower_half;
        logic [5:0] upper_half;
        begin
            lower_half =
                (6'(keep_octet_bytes(keep_value[7:0])) +
                 6'(keep_octet_bytes(keep_value[15:8]))) +
                (6'(keep_octet_bytes(keep_value[23:16])) +
                 6'(keep_octet_bytes(keep_value[31:24])));
            upper_half =
                (6'(keep_octet_bytes(keep_value[39:32])) +
                 6'(keep_octet_bytes(keep_value[47:40]))) +
                (6'(keep_octet_bytes(keep_value[55:48])) +
                 6'(keep_octet_bytes(keep_value[63:56])));
            low_valid_bytes = 7'(lower_half) + 7'(upper_half);
        end
    endfunction

    task automatic queue_rejection(
        input logic [15:0] code,
        input logic [31:0] capability,
        input logic [31:0] observed,
        input logic [31:0] expected,
        input logic ended
    );
        begin
            pending_rejection_code <= code;
            pending_rejection_capability <= capability;
            pending_rejection_observed <= observed;
            pending_rejection_expected <= expected;
            pending_rejection_ended <= ended;
            state <= ST_REJECT;
        end
    endtask

    function automatic logic [OWNERSHIP_ADDR_W-1:0] ownership_address(
        input logic [ROUTE_INDEX_W-1:0] route_index,
        input logic [OWNER_INDEX_W-1:0] owner_index
    );
        ownership_address = OWNERSHIP_ADDR_W'(
            int'(route_index) * OWNERSHIP_SLOTS_PER_ROUTE + int'(owner_index));
    endfunction

    // Rounds are retained in consecutive ring slots, and the expected round and
    // the insert slot advance together, so the slot of a retained round follows
    // from its distance to the next expected round. The lookup probes that slot
    // first; the remaining slots are still scanned if it does not match.
    function automatic logic [OWNER_INDEX_W-1:0] predicted_owner_slot(
        input logic [ROUTE_INDEX_W-1:0] route_index,
        input logic [31:0] round_id
    );
        logic [31:0] slot;
        begin
            if ((OWNERSHIP_SLOTS_PER_ROUTE & (OWNERSHIP_SLOTS_PER_ROUTE - 1)) == 0) begin
                slot = ownership_insert_slot[route_index] + round_id -
                       route_expected_round[route_index];
                predicted_owner_slot = slot[OWNER_INDEX_W-1:0];
            end else begin
                predicted_owner_slot = '0;
            end
        end
    endfunction

    task automatic retain_round_ownership(
        input logic [ROUTE_INDEX_W-1:0] index,
        input logic [31:0] service_slot,
        input logic [63:0] request_start_cycle
    );

        logic [OWNER_INDEX_W-1:0] insert_slot;
        logic [OWNER_INDEX_W-1:0] expire_slot;
        int retained_entries;
        int expire_index;
        begin
            insert_slot = ownership_insert_slot[index][OWNER_INDEX_W-1:0];
            retained_entries = route_output_window[index] + 1;
            expire_index = int'(insert_slot) - retained_entries;
            if (expire_index < 0)
                expire_index += OWNERSHIP_SLOTS_PER_ROUTE;
            expire_slot = OWNER_INDEX_W'(expire_index);
            if (expire_slot != insert_slot) begin
                ownership_valid[index][expire_slot] <= 1'b0;
                if (ownership_open[index][expire_slot]) begin
                    ownership_open[index][expire_slot] <= 1'b0;
                    ownership_open_count[index] <=
                        ownership_open_count[index] - 1'b1;
                end
            end
            ownership_memory_write_valid <= 1'b1;
            ownership_memory_write_address <=
                ownership_address(index, insert_slot);
            ownership_memory_write_data.capability <= route_capability[index];
            ownership_memory_write_data.context_id <= route_context[index];
            ownership_memory_write_data.round_id <= route_expected_round[index];
            ownership_memory_write_data.route_version <=
                route_active_version[index];
            ownership_memory_write_data.producer_endpoint <=

                route_active_endpoint[index];
            ownership_memory_write_data.destination_endpoint <=
                route_correction_endpoint[index];
            ownership_memory_write_data.correction_schema <=
                route_correction_schema[index];
            ownership_memory_write_data.service_generation <=
                route_service_generation[index];

            ownership_memory_write_data.service_slot <= service_slot;
            ownership_memory_write_data.request_start_cycle <=
                request_start_cycle;
            ownership_memory_write_data.expected_sequence <= '0;
            ownership_memory_write_data.correction_closed <= 1'b0;
            ownership_memory_publish_valid <= 1'b1;
            ownership_memory_publish_route <= index;
            ownership_memory_publish_owner <= insert_slot;
            if (insert_slot == OWNER_INDEX_W'(OWNERSHIP_SLOTS_PER_ROUTE - 1))
                ownership_insert_slot[index] <= '0;
            else
                ownership_insert_slot[index] <= 32'(insert_slot + 1'b1);
        end
    endtask

    // Version arithmetic is independent of fallback/eligibility priority and
    // management fences. The configuration lookup and record-validation state
    // machines separate consecutive commits by more than this one-cycle stage.
    always_ff @(posedge aclk) begin
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            route_increment_base[route] <= route_active_version[route];
            route_incremented_version[route] <= route_active_version[route] + 1'b1;
        end
    end

    task automatic commit_route_change(
        input logic [ROUTE_INDEX_W-1:0] index,
        input logic [31:0] endpoint,
        input logic [31:0] generation,
        input logic [7:0] reason
    );
        begin
            route_active_endpoint[index] <= endpoint;
            route_active_version[index] <= route_incremented_version[index];
            route_version_written[index] <= 1'b1;
`ifndef SYNTHESIS
            if (route_increment_base[index] != route_active_version[index])
                $fatal(1, "route version commit before increment pipeline settled");
`endif
            route_service_generation[index] <= generation;
            route_last_commit_reason[index] <= reason;
            route_last_commit_route_version[index] <= route_incremented_version[index];
            route_last_commit_endpoint[index] <= endpoint;
            if (reason != QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND) begin
                route_fallback_valid[index] <= 1'b0;
                route_fallback_endpoint[index] <= '0;
                route_fallback_service_generation[index] <= '0;
            end
            route_pending_valid[index] <= 1'b0;
            route_pending_endpoint[index] <= '0;
            route_pending_service_generation[index] <= '0;
            route_pending_reason[index] <= QSHELL_ROUTE_CHANGE_REASON_NONE;
            route_commit_counter_event <= 1'b1;
            route_change_event_valid <=
                reason > QSHELL_ROUTE_CHANGE_REASON_NONE &&
                int'(reason) < QSHELL_ROUTE_CHANGE_REASON_COUNT;
            route_change_event_reason <= reason;
        end
    endtask

    task automatic commit_pending_change(
        input logic [ROUTE_INDEX_W-1:0] index
    );
        begin
            commit_route_change(index, route_pending_endpoint[index],
                                route_pending_service_generation[index],
                                route_pending_reason[index]);
        end
    endtask

    task automatic accept_complete_record(
        input logic [ROUTE_INDEX_W-1:0] index,
        input logic end_of_round
    );
        begin
            ingress_accepted <= saturating_increment(ingress_accepted);
            if (!end_of_round) begin
                route_expected_sequence[index] <=
                    route_expected_sequence[index] + 1'b1;
                route_round_open[index] <= 1'b1;
            end
        end
    endtask

    task automatic finish_record_acceptance(
        input logic [ROUTE_INDEX_W-1:0] route_index,
        input logic end_of_round
    );
        begin
            accept_complete_record(route_index, end_of_round);
            if (end_of_round) begin
                captured_commit_fallback <=
                    fallback_decision[route_index] &&
                    !route_automatic_trigger_seen[route_index];
                captured_commit_fallback_reason <=
                    fallback_decision_reason[route_index];
                state <= ST_COMMIT;
            end else begin
                state <= ST_OUTPUT;
            end
        end
    endtask

    always_comb begin : route_status_and_framing
        route_config.table_nonempty = 1'b0;
        route_config.summary_capability_id = '0;
        route_config.summary_route_version = '0;
        scheduler_route_enabled = '0;
        scheduler_route_queue_limit = '0;
        telemetry_route_capability_id = '0;
        for (int index = 0; index < ROUTE_SLOTS; index++) begin
            scheduler_route_enabled[index] = route_enabled[index];
            scheduler_route_queue_limit[index] = route_queue_limit[index];
            if (route_valid[index]) begin
                telemetry_route_capability_id[index] = route_capability[index];
            end
            if (!route_config.table_nonempty && route_enabled[index]) begin
                route_config.table_nonempty = 1'b1;
                route_config.summary_capability_id = route_capability[index];
                route_config.summary_route_version = route_active_version[index];
            end
        end

        framing_error_code = '0;
        framing_error_observed = '0;
        framing_error_expected = '0;
        if (!first_valid) begin
            framing_error_code = first_error_code;
        end else if (first_payload_bytes > MAX_PAYLOAD_BYTES) begin
            framing_error_code = QSHELL_ERROR_INVALID_LENGTH;
            framing_error_observed = first_payload_bytes;
            framing_error_expected = MAX_PAYLOAD_BYTES;
        end

    end

    // Background endpoint discovery: a registered snapshot, a registered
    // parallel compare and a registered lowest-index selection, three cycles
    // independent of the slot count. Indices are published together with the
    // exact endpoint identities searched; eligibility below rechecks all
    // mutable availability/generation/policy state, so a result computed from
    // an older snapshot is never authority.
    logic fallback_snapshot_valid, fallback_match_valid;
    logic [SERVICE_SLOTS-1:0] fallback_snapshot_directory_valid, fallback_match_directory_valid;
    logic [SERVICE_SLOTS-1:0][31:0] fallback_snapshot_directory_endpoint;
    logic [SERVICE_SLOTS-1:0][31:0] fallback_match_directory_endpoint;
    logic [ROUTE_SLOTS-1:0][31:0] fallback_snapshot_active_endpoint, fallback_match_active_endpoint;
    logic [ROUTE_SLOTS-1:0][31:0] fallback_snapshot_target_endpoint, fallback_match_target_endpoint;
    logic [ROUTE_SLOTS-1:0][SERVICE_SLOTS-1:0] fallback_match_active, fallback_match_target;

    // Selected route/service state for configuration decisions, registered
    // from the registered lookup indices (stable from CONFIG_LOOKUP until
    // CONFIG_EXECUTE, at least one cycle). Route enable and limits change
    // only through configuration; service state is published one cycle
    // later, like the other per-slot authority copies.
    // Selected route entry fields. Mutating configuration runs only while
    // the record path is idle and other table writers are fenced by
    // config_phase, so these copies equal the live entry at CONFIG_EXECUTE.
    logic config_sel_route_pending_valid;
    logic [31:0] config_sel_route_fallback_endpoint;
    logic config_sel_route_round_open;
    logic [7:0] config_sel_route_pending_reason;
    logic [31:0] config_sel_route_pending_endpoint;
    logic [31:0] config_sel_route_active_endpoint;
    logic config_sel_route_fallback_valid;
    logic [31:0] config_sel_route_fallback_service_generation;
    logic [31:0] config_sel_route_active_version;
    logic config_sel_route_threshold_enabled;
    logic [31:0] config_sel_route_syndrome_schema;
    logic [31:0] config_sel_route_source_endpoint;
    logic [31:0] config_sel_route_service_generation;
    logic [31:0] config_sel_route_pending_service_generation;
    logic [31:0] config_sel_route_output_window;
    logic [63:0] config_sel_route_maximum_round_trip_cycles;
    logic [31:0] config_sel_route_last_commit_route_version;
    logic [7:0] config_sel_route_last_commit_reason;
    logic [31:0] config_sel_route_last_commit_endpoint;
    logic [31:0] config_sel_route_expected_round;
    logic [31:0] config_sel_route_correction_schema;
    logic [31:0] config_sel_route_correction_endpoint;
    logic [31:0] config_sel_route_context;
    logic [31:0] config_sel_route_queue_limit;
    logic config_sel_service_scheduler_configured;
    logic [31:0] config_sel_service_scheduler_max_records;
    logic config_sel_route_enabled;
    logic config_sel_limit_over_depth;
    logic config_sel_limit_over_service;
    logic config_sel_service_available;
    logic config_sel_service_quarantined;
    logic [31:0] config_sel_service_generation;
    // Request-body checks, registered from the request registers. They are
    // read in CONFIG_EXECUTE, at least two cycles after the request was
    // captured; the admission comparison is read at least one cycle after
    // CONFIG_LOOKUP loaded its operands.
    logic config_check_capability_zero;
    logic config_check_stage_invalid;
    logic config_check_install_invalid;
    logic config_check_threshold_invalid;
    logic config_check_limit_over_depth;
    logic config_check_admission_full;
    always_ff @(posedge aclk) begin : config_request_checks
        config_check_capability_zero <= config_request_capability_id == 0;
        config_check_stage_invalid <= config_request_capability_id == 0 ||
            config_request_decoder_endpoint_id == 0;
        config_check_install_invalid <= config_request_capability_id == 0 ||
            config_request_source_endpoint_id == 0 ||
            config_request_decoder_endpoint_id == 0 ||
            config_request_correction_endpoint_id == 0 ||
            config_request_syndrome_schema_id == 0 ||
            config_request_correction_schema_id == 0 ||
            config_request_initial_route_version == 0 ||
            config_request_output_window_rounds[31] ||
            config_request_output_window_rounds >= OWNERSHIP_SLOTS_PER_ROUTE ||
            config_request_queue_limit_records == 0 ||
            config_request_queue_limit_records[31];
        config_check_threshold_invalid <= config_request_capability_id == 0 ||
            (config_request_threshold_enabled &&
             config_request_maximum_round_trip_cycles == 0) ||
            (!config_request_threshold_enabled &&
             config_request_maximum_round_trip_cycles != 0);
        config_check_limit_over_depth <=
            config_request_queue_limit_records > QUEUE_DEPTH;
        config_check_admission_full <=
            config_admitted_routes >= config_policy_max_streams;
    end

    logic config_sel_request_limit_over_service;
    // Wide compares used by CONFIG_EXECUTE, registered with the other
    // selected copies so the route-table write enables do not carry 32/64-bit
    // carry chains (b2-v54: config_found_index → route_* CE/D L9 with
    // LOOKAHEAD8). Request registers are stable from CONFIG_MATCH and route
    // tables change only in CONFIG_EXECUTE, so these equal the live compares.
    logic config_sel_active_version_max;
    logic config_sel_decoder_is_active, config_sel_decoder_is_pending;
    logic config_sel_pending_not_planned, config_sel_pending_not_explicit;
    logic config_sel_pending_differs_fallback;
    logic config_sel_threshold_changed;
    always_ff @(posedge aclk) begin : config_selection
        logic [ROUTE_INDEX_W-1:0] route;
        logic [SERVICE_INDEX_W-1:0] service;
        route = config_found_index[ROUTE_INDEX_W-1:0];
        service = config_matched_service_index[SERVICE_INDEX_W-1:0];
        config_sel_route_enabled <= route_enabled[route];
        config_sel_route_pending_valid <= route_pending_valid[route];
        config_sel_route_fallback_endpoint <= route_fallback_endpoint[route];
        config_sel_route_round_open <= route_round_open[route];
        config_sel_route_pending_reason <= route_pending_reason[route];
        config_sel_route_pending_endpoint <= route_pending_endpoint[route];
        config_sel_route_active_endpoint <= route_active_endpoint[route];
        config_sel_route_fallback_valid <= route_fallback_valid[route];
        config_sel_route_fallback_service_generation <= route_fallback_service_generation[route];
        config_sel_route_active_version <= route_active_version[route];
        config_sel_route_threshold_enabled <= route_threshold_enabled[route];
        config_sel_route_syndrome_schema <= route_syndrome_schema[route];
        config_sel_route_source_endpoint <= route_source_endpoint[route];
        config_sel_route_service_generation <= route_service_generation[route];
        config_sel_route_pending_service_generation <= route_pending_service_generation[route];
        config_sel_route_output_window <= route_output_window[route];
        config_sel_route_maximum_round_trip_cycles <= route_maximum_round_trip_cycles[route];
        config_sel_route_last_commit_route_version <= route_last_commit_route_version[route];
        config_sel_route_last_commit_reason <= route_last_commit_reason[route];
        config_sel_route_last_commit_endpoint <= route_last_commit_endpoint[route];
        config_sel_route_expected_round <= route_expected_round[route];
        config_sel_route_correction_schema <= route_correction_schema[route];
        config_sel_route_correction_endpoint <= route_correction_endpoint[route];
        config_sel_route_context <= route_context[route];
        config_sel_route_queue_limit <= route_queue_limit[route];
        config_sel_active_version_max <= route_active_version[route] == 32'hffff_ffff;
        config_sel_decoder_is_active <=
            config_request_decoder_endpoint_id == route_active_endpoint[route];
        config_sel_decoder_is_pending <=
            config_request_decoder_endpoint_id == route_pending_endpoint[route];
        config_sel_pending_not_planned <=
            route_pending_reason[route] != QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND;
        config_sel_pending_not_explicit <=
            route_pending_reason[route] != QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK;
        config_sel_pending_differs_fallback <=
            route_pending_endpoint[route] != route_fallback_endpoint[route] ||
            route_pending_service_generation[route] !=
                route_fallback_service_generation[route];
        config_sel_threshold_changed <=
            route_threshold_enabled[route] != config_request_threshold_enabled ||
            route_maximum_round_trip_cycles[route] !=
                config_request_maximum_round_trip_cycles;
        config_sel_limit_over_depth <= route_queue_limit[route] > QUEUE_DEPTH;
        config_sel_request_limit_over_service <= service_scheduler_configured[service] &&
            config_request_queue_limit_records > service_scheduler_max_records[service];
        config_sel_limit_over_service <= service_scheduler_configured[service] &&
            route_queue_limit[route] > service_scheduler_max_records[service];
        config_sel_service_available <= service_available[service];
        config_sel_service_quarantined <= service_quarantined[service];
        config_sel_service_generation <= service_generation[service];
        config_sel_service_scheduler_configured <= service_scheduler_configured[service];
        config_sel_service_scheduler_max_records <= service_scheduler_max_records[service];
    end

`ifndef SYNTHESIS
    // The registered compares must equal the live compares when used.
    always_ff @(posedge aclk)
        if (config_phase == CONFIG_EXECUTE && config_found_index >= 0) begin : sel_compare_check
            logic [ROUTE_INDEX_W-1:0] r;
            r = config_found_index[ROUTE_INDEX_W-1:0];
            if (config_sel_active_version_max != (route_active_version[r] == 32'hffff_ffff) ||
                config_sel_decoder_is_active !=
                    (config_request_decoder_endpoint_id == route_active_endpoint[r]) ||
                config_sel_decoder_is_pending !=
                    (config_request_decoder_endpoint_id == route_pending_endpoint[r]) ||
                config_sel_pending_not_planned !=
                    (route_pending_reason[r] != QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND) ||
                config_sel_pending_not_explicit !=
                    (route_pending_reason[r] != QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK) ||
                config_sel_pending_differs_fallback !=
                    (route_pending_endpoint[r] != route_fallback_endpoint[r] ||
                     route_pending_service_generation[r] !=
                         route_fallback_service_generation[r]) ||
                config_sel_threshold_changed !=
                    (route_threshold_enabled[r] != config_request_threshold_enabled ||
                     route_maximum_round_trip_cycles[r] !=
                         config_request_maximum_round_trip_cycles))
                $fatal(1, "registered configuration compare diverged from live state");
        end
`endif

    always_ff @(posedge aclk) begin : ownership_count_pipeline
        owner_check_pending_q <= local_aresetn &&
            config_phase == CONFIG_OWNERSHIP_CHECK;
        owner_check_live_q <=
            ownership_valid[config_ownership_route][config_ownership_owner] &&
            ownership_open[config_ownership_route][config_ownership_owner];
        owner_slot_q <= ownership_memory_read_data.service_slot;
        owner_generation_q <= ownership_memory_read_data.service_generation;
        owner_match_q <= local_aresetn && owner_check_pending_q &&
            owner_check_live_q && owner_slot_q < SERVICE_SLOTS &&
            service_state_valid[owner_slot_q] &&
            service_available[owner_slot_q] &&
            !service_quarantined[owner_slot_q] &&
            service_generation[owner_slot_q] == owner_generation_q;
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk)
        if (config_phase == CONFIG_EXECUTE &&
            (owner_check_pending_q || owner_match_q))
            $fatal(1, "ownership count pipeline not drained at CONFIG_EXECUTE");
`endif

    // The first-beat register loads every idle cycle: it is read only after
    // the FSM leaves ST_IDLE, which happens on the cycle the beat is taken,
    // so the enable is the idle state instead of the stream handshake
    // (b3-v66: route_config_pipeline op → captured_first_beat CE, L5).
    always_ff @(posedge aclk)
        if (state == ST_IDLE)
            captured_first_beat <= {s_tlast, s_tkeep, s_tdata};

    // Health payload loads every cycle while its valid bit is clear and
    // freezes when the event sets it, so its enables are the registered
    // valid bits rather than the 32-bit event match (b3-v68: health_payload
    // CE). Readers mask the payload with route_health_event_valid.
    always_ff @(posedge aclk)
        for (int r = 0; r < ROUTE_SLOTS; r++)
            if (!route_health_event_valid[r]) begin
                health_payload_route_version[r] <= health_event_route_version;
                health_payload_service_generation[r] <=
                    health_event_service_generation;
                health_payload_observed_cycles[r] <= health_event_latency;
                health_payload_threshold_cycles[r] <=
                    route_maximum_round_trip_cycles[r];
                health_payload_cycle[r] <= telemetry_cycle;
            end

    // Stored first beat: payload only, no reset (b3-v74: local reset →
    // decision_stored_beat CE). It is read only after ST_VALIDATE and the
    // route scan have written it, both of which follow a reset.
    always_ff @(posedge aclk) begin : decision_stored_beat_load
        if (state == ST_VALIDATE)
            decision_stored_beat <= captured_first_beat;
        if (state == ST_ROUTE_SCAN &&
            route_valid[ingress_route_scan_index] &&
            route_capability[ingress_route_scan_index] ==
                decision_error_capability) begin
            decision_stored_beat[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] <=
                route_active_endpoint[ingress_route_scan_index];
            decision_stored_beat[QSHELL_ROUTE_VERSION_LSB +: 32] <=
                route_active_version[ingress_route_scan_index];
        end
    end

    always_ff @(posedge aclk) begin : health_event_stage
        health_event_valid <= local_aresetn && round_trip_event_valid;
        health_event_route_version <= round_trip_event_route_version;
        health_event_service_generation <= round_trip_event_service_generation;
        health_event_latency <= round_trip_event_latency;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            health_event_route[route] <= round_trip_event_route_slot == route;
            health_event_over[route] <=
                round_trip_event_latency > route_maximum_round_trip_cycles[route];
        end
    end

    function automatic integer lowest_match(input logic [SERVICE_SLOTS-1:0] hits);
        lowest_match = -1;
        for (int slot = SERVICE_SLOTS - 1; slot >= 0; slot--)
            if (hits[slot])
                lowest_match = slot;
    endfunction

    always_ff @(posedge aclk) begin : scan_fallback_endpoints
        fallback_snapshot_directory_valid <= service_state_valid;
        fallback_snapshot_directory_endpoint <= service_endpoint_id;
        fallback_match_directory_valid <= fallback_snapshot_directory_valid;
        fallback_match_directory_endpoint <= fallback_snapshot_directory_endpoint;
        fallback_lookup_directory_valid <= fallback_match_directory_valid;
        fallback_lookup_directory_endpoint <= fallback_match_directory_endpoint;
        for (int route = 0; route < ROUTE_SLOTS; route++) begin
            fallback_snapshot_active_endpoint[route] <= route_active_endpoint[route];
            fallback_snapshot_target_endpoint[route] <= route_fallback_endpoint[route];
            fallback_match_active_endpoint[route] <= fallback_snapshot_active_endpoint[route];
            fallback_match_target_endpoint[route] <= fallback_snapshot_target_endpoint[route];
            fallback_lookup_active_endpoint[route] <= fallback_match_active_endpoint[route];
            fallback_lookup_target_endpoint[route] <= fallback_match_target_endpoint[route];
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                fallback_match_active[route][slot] <=
                    fallback_snapshot_directory_valid[slot] &&
                    fallback_snapshot_directory_endpoint[slot] ==
                        fallback_snapshot_active_endpoint[route];
                fallback_match_target[route][slot] <=
                    fallback_snapshot_directory_valid[slot] &&
                    fallback_snapshot_directory_endpoint[slot] ==
                        fallback_snapshot_target_endpoint[route];
            end
        end
        if (!local_aresetn) begin
            fallback_snapshot_valid <= 1'b0;
            fallback_match_valid <= 1'b0;
            fallback_lookup_valid <= 1'b0;
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                fallback_active_slot[route] <= -1;
                fallback_target_slot[route] <= -1;
            end
        end else begin
            fallback_snapshot_valid <= 1'b1;
            fallback_match_valid <= fallback_snapshot_valid;
            fallback_lookup_valid <= fallback_match_valid;
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                fallback_active_slot[route] <= lowest_match(fallback_match_active[route]);
                fallback_target_slot[route] <= lowest_match(fallback_match_target[route]);
            end
        end
    end

    always_comb begin : qualify_automatic_fallback
        automatic_fallback_condition = '0;
        automatic_fallback_reason = '0;
        for (int index = 0; index < ROUTE_SLOTS; index++) begin
            int active_slot;
            int fallback_slot;
            active_slot = fallback_active_slot[index];
            fallback_slot = fallback_target_slot[index];
            // An index is never authority: reject stale discovery after a
            // route rewrite or a slot endpoint mutation.
            if (active_slot >= 0 &&
                (!service_state_valid[active_slot] ||
                 service_endpoint_id[active_slot] != route_active_endpoint[index]))
                active_slot = -1;
            if (fallback_lookup_valid &&
                fallback_lookup_directory_valid == service_state_valid &&
                fallback_lookup_directory_endpoint == service_endpoint_id &&
                fallback_lookup_active_endpoint[index] == route_active_endpoint[index] &&
                fallback_lookup_target_endpoint[index] == route_fallback_endpoint[index] &&
                route_valid[index] && route_enabled[index] &&
                route_fallback_valid[index] &&
                route_active_version[index] != 32'hffff_ffff &&
                fallback_slot >= 0 &&
                service_state_valid[fallback_slot] &&
                service_endpoint_id[fallback_slot] == route_fallback_endpoint[index] &&
                service_available[fallback_slot] &&
                !service_quarantined[fallback_slot] &&
                service_generation[fallback_slot] ==
                    route_fallback_service_generation[index] &&
                route_queue_limit[index] <= QUEUE_DEPTH &&
                (!service_scheduler_configured[fallback_slot] ||
                 route_queue_limit[index] <=
                     service_scheduler_max_records[fallback_slot])) begin
                if (active_slot >= 0 &&
                    service_quarantined[active_slot]) begin
                    automatic_fallback_condition[index] = 1'b1;
                    automatic_fallback_reason[index] =
                        QSHELL_ROUTE_CHANGE_REASON_SERVICE_QUARANTINED;
                end else if (active_slot < 0 ||
                             !service_available[active_slot]) begin
                    automatic_fallback_condition[index] = 1'b1;
                    automatic_fallback_reason[index] =
                        QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE;
                end else if (service_generation[active_slot] !=
                             route_service_generation[index]) begin
                    automatic_fallback_condition[index] = 1'b1;
                    automatic_fallback_reason[index] =
                        QSHELL_ROUTE_CHANGE_REASON_SERVICE_GENERATION_CHANGED;
                end else if (route_health_event_valid[index] &&
                             health_payload_route_version[index] ==
                                 route_active_version[index] &&
                             health_payload_service_generation[index] ==
                                 route_service_generation[index]) begin
                    automatic_fallback_condition[index] = 1'b1;
                    automatic_fallback_reason[index] =
                        QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD;
                end
            end
        end
    end

    always_ff @(posedge aclk) begin : register_fallback_decision
        if (!local_aresetn) begin
            fallback_decision <= '0;
            fallback_decision_reason <= '0;
            fallback_decision_settled <= 1'b0;
            fallback_commit_settled <= 1'b0;
        end else begin
            fallback_decision <= automatic_fallback_condition;
            fallback_decision_reason <= automatic_fallback_reason;
            fallback_decision_settled <= state == ST_IDLE && config_phase == CONFIG_IDLE;
            // A round-end commit acts on the decision registered in the
            // previous cycle, when the record path itself does not write the
            // fields it depends on; require that configuration did not either.
            fallback_commit_settled <= config_phase == CONFIG_IDLE;
        end
    end

    // Registered comparison vectors for the configuration lookup. They are
    // free-running and read in CONFIG_LOOKUP, one cycle after CONFIG_MATCH;
    // the request registers were loaded before CONFIG_MATCH, and route and
    // service tables only change while configuration is idle, so the
    // vectors equal the live comparisons. The lookup below only combines
    // these bits; no 32-bit comparison is in series with the priority
    // encoders.
    logic [ROUTE_SLOTS-1:0] lookup_match_capability;
    logic [ROUTE_SLOTS-1:0] lookup_match_free;
    logic [ROUTE_SLOTS-1:0] lookup_match_admitted;
    logic [ROUTE_SLOTS-1:0] lookup_match_reinstall_endpoint;
    logic [SERVICE_SLOTS-1:0] lookup_match_service;
    logic [ROUTE_SLOTS-1:0][SERVICE_SLOTS-1:0] lookup_match_fallback_service;
    logic [ROUTE_SLOTS-1:0][SERVICE_SLOTS-1:0] lookup_match_generation_differs;
    logic [SERVICE_SLOTS-1:0] lookup_service_configured;
    logic [SERVICE_SLOTS-1:0][31:0] lookup_service_max_streams;
    always_ff @(posedge aclk) begin : route_configuration_match
        for (int index = 0; index < ROUTE_SLOTS; index++) begin
            lookup_match_capability[index] <= route_valid[index] &&
                route_capability[index] == config_request_capability_id;
            lookup_match_free[index] <= !route_valid[index];
            lookup_match_admitted[index] <= route_enabled[index] &&
                (route_active_endpoint[index] ==
                     config_request_decoder_endpoint_id ||
                 (route_pending_valid[index] &&
                  route_pending_endpoint[index] ==
                      config_request_decoder_endpoint_id) ||
                 (route_fallback_valid[index] &&
                  route_fallback_endpoint[index] ==
                      config_request_decoder_endpoint_id));
            lookup_match_reinstall_endpoint[index] <= !route_enabled[index] &&
                route_active_endpoint[index] == config_request_decoder_endpoint_id;
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                lookup_match_fallback_service[index][slot] <=
                    service_state_valid[slot] && route_fallback_valid[index] &&
                    service_endpoint_id[slot] == route_fallback_endpoint[index];
                lookup_match_generation_differs[index][slot] <=
                    route_service_generation[index] != service_generation[slot];
            end
        end
        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            lookup_match_service[slot] <= service_state_valid[slot] &&
                service_endpoint_id[slot] == config_request_decoder_endpoint_id;
            lookup_service_configured[slot] <= service_scheduler_configured[slot];
            lookup_service_max_streams[slot] <= service_scheduler_max_streams[slot];
        end
    end

    always_comb begin : route_configuration_lookup
        lookup_found_index = -1;
        lookup_free_index = -1;
        lookup_service_index = -1;
        lookup_fallback_service_index = -1;
        lookup_install_index = -1;
        lookup_admitted_routes = 0;
        lookup_policy_max_streams = 1;
        lookup_open_corrections = 0;

        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            if (lookup_match_service[slot] && lookup_service_index < 0)
                lookup_service_index = slot;
        end
        for (int index = 0; index < ROUTE_SLOTS; index++) begin
            if (lookup_match_capability[index] && lookup_found_index < 0)
                lookup_found_index = index;
            if (lookup_match_free[index] && lookup_free_index < 0) begin
                lookup_free_index = index;
                lookup_install_index = index;
            end
        end
        if (lookup_found_index >= 0) begin
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                if (lookup_match_fallback_service[lookup_found_index][slot] &&
                    lookup_fallback_service_index < 0)
                    lookup_fallback_service_index = slot;
            end
        end
        if (lookup_service_index >= 0) begin
            lookup_policy_max_streams =
                lookup_service_configured[lookup_service_index] ?
                lookup_service_max_streams[lookup_service_index] : 1;
            for (int index = 0; index < ROUTE_SLOTS; index++) begin
                if (lookup_match_admitted[index] && index != lookup_found_index)
                    lookup_admitted_routes++;
            end
        end
        if (lookup_found_index >= 0 &&
            lookup_service_index >= 0 &&
            lookup_match_reinstall_endpoint[lookup_found_index] &&
            lookup_match_generation_differs[lookup_found_index][lookup_service_index])
            lookup_install_index = lookup_found_index;
    end

    always_comb begin : correction_ownership_response
        correction_ownership.response_valid =
            ownership_lookup_state == OWNERSHIP_LOOKUP_RESPOND;
        correction_ownership.route_found = ownership_lookup_route_found;
        correction_ownership.owner_found = ownership_lookup_owner_found;
        correction_ownership.route_slot = 32'(ownership_lookup_matched_route);
        correction_ownership.owner_slot = 32'(ownership_lookup_matched_owner);
        correction_ownership.context_id = ownership_lookup_context;
        correction_ownership.producer_endpoint_id =
            ownership_lookup_producer_endpoint;
        correction_ownership.destination_endpoint_id =
            ownership_lookup_destination_endpoint;
        correction_ownership.correction_schema_id =
            ownership_lookup_correction_schema;
        correction_ownership.route_version = ownership_lookup_route_version;
        correction_ownership.service_generation =
            ownership_lookup_service_generation;
        correction_ownership.service_slot = ownership_lookup_service_slot;
        correction_ownership.request_start_cycle =
            ownership_lookup_request_start_cycle;
        correction_ownership.expected_sequence =
            ownership_lookup_expected_sequence;
        correction_ownership.correction_closed =
            ownership_lookup_correction_closed;
        correction_ownership.validation_active = enforcement_active;
    end

    always_ff @(posedge aclk) begin : scan_release_context
        if (!local_aresetn) begin
            release_lookup_state <= RELEASE_LOOKUP_IDLE;
            release_lookup_context <= '0;
            release_lookup_route <= '0;
            release_lookup_owner <= '0;
            release_context_ready <= 1'b0;
            release_context_permitted <= 1'b0;
        end else if (!enforcement_active) begin
            release_lookup_state <= RELEASE_LOOKUP_IDLE;
            release_context_ready <= release_context_valid;
            release_context_permitted <= 1'b1;
        end else begin
            case (release_lookup_state)
                RELEASE_LOOKUP_IDLE: begin
                    release_context_ready <= 1'b0;
                    if (release_context_valid &&
                        !configuration_grant &&
                        !correction_ownership.query_valid &&
                        !correction_ownership.accept_offered &&
                        config_phase == CONFIG_IDLE &&
                        ownership_lookup_state == OWNERSHIP_LOOKUP_IDLE) begin
                        release_lookup_context <= release_context_id;
                        release_lookup_route <= '0;
                        release_lookup_owner <= '0;
                        release_context_permitted <= 1'b1;
                        release_lookup_state <= RELEASE_LOOKUP_ROUTE;
                    end
                end
                RELEASE_LOOKUP_ROUTE: begin
                    if (!release_context_valid) begin
                        release_lookup_state <= RELEASE_LOOKUP_IDLE;
                    end else if (route_valid[release_lookup_route] &&
                                 route_context[release_lookup_route] ==
                                     release_lookup_context) begin
                        release_context_permitted <= 1'b0;
                        release_lookup_state <= RELEASE_LOOKUP_RESPOND;
                    end else if (release_lookup_route ==
                                 ROUTE_INDEX_W'(ROUTE_SLOTS - 1)) begin
                        release_lookup_route <= '0;
                        release_lookup_owner <= '0;
                        release_lookup_state <= RELEASE_LOOKUP_OWNER;
                    end else begin
                        release_lookup_route <= release_lookup_route + 1'b1;
                    end
                end
                RELEASE_LOOKUP_OWNER: begin
                    if (!release_context_valid)
                        release_lookup_state <= RELEASE_LOOKUP_IDLE;
                    else
                        release_lookup_state <= RELEASE_LOOKUP_WAIT;
                end
                RELEASE_LOOKUP_WAIT: begin
                    if (!release_context_valid) begin
                        release_lookup_state <= RELEASE_LOOKUP_IDLE;
                    end else if (ownership_valid[release_lookup_route]
                                                [release_lookup_owner] &&
                                 ownership_memory_read_data.context_id ==
                                     release_lookup_context) begin
                        release_context_permitted <= 1'b0;
                        release_lookup_state <= RELEASE_LOOKUP_RESPOND;
                    end else if (release_lookup_owner ==
                                 OWNER_INDEX_W'(OWNERSHIP_SLOTS_PER_ROUTE - 1)) begin
                        if (release_lookup_route ==
                            ROUTE_INDEX_W'(ROUTE_SLOTS - 1)) begin
                            release_lookup_state <= RELEASE_LOOKUP_RESPOND;
                        end else begin
                            release_lookup_route <= release_lookup_route + 1'b1;
                            release_lookup_owner <= '0;
                            release_lookup_state <= RELEASE_LOOKUP_OWNER;
                        end
                    end else begin
                        release_lookup_owner <= release_lookup_owner + 1'b1;
                        release_lookup_state <= RELEASE_LOOKUP_OWNER;
                    end
                end
                RELEASE_LOOKUP_RESPOND: begin
                    release_context_ready <= 1'b1;
                    if (!release_context_valid) begin
                        release_context_ready <= 1'b0;
                        release_lookup_state <= RELEASE_LOOKUP_IDLE;
                    end
                end
                default: release_lookup_state <= RELEASE_LOOKUP_IDLE;
            endcase
        end
    end

    always_ff @(posedge aclk) begin : scan_correction_ownership
        if (!local_aresetn || !enforcement_active) begin
            ownership_lookup_state <= OWNERSHIP_LOOKUP_IDLE;
            ownership_lookup_route <= '0;
            ownership_lookup_owner <= '0;
            ownership_lookup_matched_route <= '0;
            ownership_lookup_matched_owner <= '0;
            ownership_lookup_probes <= '0;
            ownership_lookup_route_found <= 1'b0;
            ownership_lookup_owner_found <= 1'b0;
            ownership_lookup_context <= '0;
            ownership_lookup_producer_endpoint <= '0;
            ownership_lookup_destination_endpoint <= '0;
            ownership_lookup_correction_schema <= '0;
            ownership_lookup_route_version <= '0;
            ownership_lookup_service_generation <= '0;
            ownership_lookup_service_slot <= '0;
            ownership_lookup_request_start_cycle <= '0;
            ownership_lookup_expected_sequence <= '0;
            ownership_lookup_correction_closed <= 1'b0;
        end else begin
            case (ownership_lookup_state)
                OWNERSHIP_LOOKUP_IDLE: begin
                    if (correction_ownership.query_valid &&
                        !configuration_grant &&
                        config_phase == CONFIG_IDLE &&
                        release_lookup_state == RELEASE_LOOKUP_IDLE) begin
                        ownership_lookup_route <= '0;
                        ownership_lookup_owner <= '0;
                        ownership_lookup_matched_route <= '0;
                        ownership_lookup_matched_owner <= '0;
                        ownership_lookup_route_found <= 1'b0;
                        ownership_lookup_owner_found <= 1'b0;
                        ownership_lookup_context <= '0;
                        ownership_lookup_producer_endpoint <= '0;
                        ownership_lookup_destination_endpoint <= '0;
                        ownership_lookup_correction_schema <= '0;
                        ownership_lookup_route_version <= '0;
                        ownership_lookup_service_generation <= '0;
                        ownership_lookup_service_slot <= '0;
                        ownership_lookup_request_start_cycle <= '0;
                        ownership_lookup_expected_sequence <= '0;
                        ownership_lookup_correction_closed <= 1'b0;
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_ROUTE;
                    end
                end
                OWNERSHIP_LOOKUP_ROUTE: begin
                    if (route_valid[ownership_lookup_route] &&
                        route_capability[ownership_lookup_route] ==
                            correction_ownership.query_capability_id) begin
                        ownership_lookup_route_found <= 1'b1;
                        ownership_lookup_matched_route <= ownership_lookup_route;
                        ownership_lookup_owner <= predicted_owner_slot(
                            ownership_lookup_route,
                            correction_ownership.query_round_id);
                        ownership_lookup_probes <= '0;
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_OWNER;
                    end else if (ownership_lookup_route ==
                                 ROUTE_INDEX_W'(ROUTE_SLOTS-1)) begin
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_RESPOND;
                    end else begin
                        ownership_lookup_route <= ownership_lookup_route + 1'b1;
                    end
                end
                OWNERSHIP_LOOKUP_OWNER: begin

                    if (!correction_ownership.query_valid)
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_IDLE;
                    else
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_WAIT;
                end

                OWNERSHIP_LOOKUP_WAIT: begin
                    if (!correction_ownership.query_valid) begin
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_IDLE;
                    end else if (
                        ownership_valid[ownership_lookup_matched_route]
                                       [ownership_lookup_owner] &&
                        ownership_memory_read_data.capability ==

                            correction_ownership.query_capability_id &&
                        ownership_memory_read_data.round_id ==
                            correction_ownership.query_round_id) begin
                        ownership_lookup_owner_found <= 1'b1;
                        ownership_lookup_matched_owner <= ownership_lookup_owner;
                        ownership_lookup_record <= ownership_memory_read_data;
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_CAPTURE;
                    end else if (ownership_lookup_probes ==
                                 OWNER_INDEX_W'(OWNERSHIP_SLOTS_PER_ROUTE-1)) begin
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_RESPOND;
                    end else begin
                        ownership_lookup_probes <= ownership_lookup_probes + 1'b1;
                        if (ownership_lookup_owner ==
                            OWNER_INDEX_W'(OWNERSHIP_SLOTS_PER_ROUTE-1))
                            ownership_lookup_owner <= '0;
                        else
                            ownership_lookup_owner <= ownership_lookup_owner + 1'b1;
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_OWNER;
                    end
                end
                OWNERSHIP_LOOKUP_CAPTURE: begin

                    ownership_lookup_owner_found <= 1'b1;
                    ownership_lookup_context <= ownership_lookup_record.context_id;
                    ownership_lookup_producer_endpoint <=
                        ownership_lookup_record.producer_endpoint;
                    ownership_lookup_destination_endpoint <=
                        ownership_lookup_record.destination_endpoint;
                    ownership_lookup_correction_schema <=
                        ownership_lookup_record.correction_schema;

                    ownership_lookup_route_version <=
                        ownership_lookup_record.route_version;
                    ownership_lookup_service_generation <=

                        ownership_lookup_record.service_generation;

                    ownership_lookup_service_slot <=
                        ownership_lookup_record.service_slot;
                    ownership_lookup_request_start_cycle <=

                        ownership_lookup_record.request_start_cycle;
                    ownership_lookup_expected_sequence <=
                        ownership_lookup_record.expected_sequence;
                    ownership_lookup_correction_closed <=
                        ownership_lookup_record.correction_closed;

                    ownership_lookup_state <= OWNERSHIP_LOOKUP_RESPOND;
                end
                OWNERSHIP_LOOKUP_RESPOND: begin
                    if (!correction_ownership.query_valid)
                        ownership_lookup_state <= OWNERSHIP_LOOKUP_IDLE;
                end
                default: ownership_lookup_state <= OWNERSHIP_LOOKUP_IDLE;
            endcase
        end
    end

    assign configuration_request_fence = route_config.valid &&
                                         route_config.op != CFG_RESET &&
                                         route_config.op != CFG_READ_BINDING;

    always_comb begin
        configuration_grant_eligible = route_config.valid &&
            route_config.op != CFG_RESET &&
            config_phase == CONFIG_IDLE &&
            ownership_lookup_state == OWNERSHIP_LOOKUP_IDLE &&
            release_lookup_state == RELEASE_LOOKUP_IDLE &&
            correction_ownership.validator_idle &&
            !correction_ownership.query_valid &&
            !release_context_valid &&
            !correction_ownership.accept_offered &&
            !route_config.response_valid && !error_valid &&
            (route_config.op == CFG_READ_BINDING ||
             (configuration_request_fence && state == ST_IDLE &&
              configuration_safe));
        correction_ownership.accept_ready = ownership_accept_ready;
        // Diagnostic reads may cross a stalled partial record; mutations
        // retain both the idle-state and complete-record fences.
        if (route_config.valid && route_config.op == CFG_RESET) begin
            // Epoch reset is the destructive escape hatch for partial ingress,
            // stalled output, and pending diagnostics; it must not wait for
            // datapath quiescence or downstream stream readiness.
            route_config.ready = config_phase == CONFIG_IDLE &&
                                 !route_config.response_valid;
        end else begin
            route_config.ready = configuration_grant;
        end
        s_tready = (state == ST_IDLE || state == ST_DISCARD ||
                    (state != ST_REJECT && ingress_packet_open)) &&
                   config_phase == CONFIG_IDLE &&
                   ownership_lookup_state == OWNERSHIP_LOOKUP_IDLE &&
                   !(configuration_request_fence && state == ST_IDLE) &&
                   !(route_config.valid && route_config.ready) &&
                   // Superset of a same-cycle ownership acceptance.
                   !(correction_ownership.accept_offered &&
                     correction_ownership.accept_ready) &&
                   (!error_valid || error_ready);

        ingress_drain_active = !enforcement_active && ingress_packet_open;
        ingress_packet_active = ingress_packet_open;
        configuration_reserved = configuration_grant;
        m_tvalid = state == ST_OUTPUT ||
                   (state == ST_COMMIT && record_beats != 0 &&
                    route_version_ready[captured_route_index]);
        m_tdata = output_index == 0 ? decision_stored_beat[511:0] :
                  output_beat[511:0];
        m_tkeep = output_index == 0 ? decision_stored_beat[575:512] :
                  output_beat[575:512];
        m_tlast = output_index == 0 ? decision_stored_beat[576] :
                  output_beat[576];
        m_service_slot = captured_service_slot;
        m_service_generation = captured_service_generation;
        m_route_slot = 32'(captured_route_index);
    end

    // Every accepted tail beat terminates at a registered RAM command.
    assign incoming_tail_write = s_tvalid && s_tready &&
                                 state != ST_IDLE && state != ST_DISCARD &&
                                 capture_record_beats <
                                     BEAT_COUNT_W'(MAX_RECORD_BEATS);
    always_ff @(posedge aclk) begin : register_record_write_command
        if (!local_aresetn) begin
            memory_write_command_valid <= 1'b0;
        end else begin
            memory_write_command_valid <= incoming_tail_write;
        end
    end
    // Command payload is only used with its valid bit; no reset.
    always_ff @(posedge aclk) begin
        memory_write_command_address <= BEAT_INDEX_W'(capture_record_beats);
        memory_write_command_data <= {s_tlast, s_tkeep, s_tdata};
    end

    // Payload capture and semantic acceptance are separated from RAM pins.
    always_comb begin : record_memory_control
        memory_write_enable = local_aresetn && memory_write_command_valid;
        memory_write_address = memory_write_command_address;
        memory_write_data = memory_write_command_data;
        memory_read_enable = 1'b0;
        memory_read_address = '0;

        if (local_aresetn && state == ST_COMMIT &&
            record_beats > 1 && output_index == 0) begin
            // The first beat remains in the accepted-header register; prefetch
            // the first stored continuation while semantic acceptance commits.
            memory_read_enable = 1'b1;
            memory_read_address = output_index == 0 ? BEAT_INDEX_W'(1) :
                                  output_index;
        end else if (local_aresetn && m_tvalid && m_tready &&
                     BEAT_COUNT_W'(output_index) + 1'b1 != record_beats) begin
            memory_read_enable = 1'b1;
            memory_read_address = output_index + 1'b1;
        end
    end

    always_ff @(posedge aclk) begin : state_and_configuration
        if (!local_aresetn) begin
            enforcement_active <= 1'b0;
            ownership_accept_ready <= 1'b0;
            correction_update_valid <= 1'b0;
            state <= ST_IDLE;
            config_phase <= CONFIG_IDLE;
            configuration_grant <= 1'b0;
            config_request_op <= '0;
            config_request_capability_id <= '0;
            config_request_context_id <= '0;
            config_request_source_endpoint_id <= '0;
            config_request_decoder_endpoint_id <= '0;
            config_request_correction_endpoint_id <= '0;
            config_request_syndrome_schema_id <= '0;
            config_request_correction_schema_id <= '0;
            config_request_initial_round_id <= '0;
            config_request_initial_route_version <= '0;
            config_request_output_window_rounds <= '0;
            config_request_queue_limit_records <= '0;
            config_request_threshold_enabled <= 1'b0;
            config_request_maximum_round_trip_cycles <= '0;
            config_found_index <= -1;
            config_free_index <= -1;
            config_matched_service_index <= -1;
            config_fallback_service_index <= -1;
            config_install_index <= -1;
            config_admitted_routes <= 0;
            config_policy_max_streams <= 1;
            config_open_corrections <= 0;
            config_ownership_route <= '0;
            config_ownership_owner <= '0;
            record_beats <= '0;
            output_index <= '0;
            capture_remaining_payload <= '0;
            capture_complete <= 1'b0;
            capture_framing_error_valid <= 1'b0;
            capture_framing_error_code <= '0;
            capture_framing_error_observed <= '0;
            capture_framing_error_expected <= '0;
            capture_record_beats <= '0;
            capture_last_cycle <= '0;
            ingress_packet_open <= 1'b0;

            // Captured beat payloads are inaccessible outside their valid
            // states; reset only state and compact control metadata.

            pending_rejection_code <= '0;
            pending_rejection_capability <= '0;
            pending_rejection_observed <= '0;
            pending_rejection_expected <= '0;
            pending_rejection_ended <= 1'b0;
            checked_framing_error_code <= '0;
            checked_framing_error_observed <= '0;
            checked_framing_error_expected <= '0;
            checked_identity_error_code <= '0;
            checked_identity_error_observed <= '0;
            checked_identity_error_expected <= '0;
            checked_progression_error_code <= '0;
            checked_progression_error_observed <= '0;
            checked_progression_error_expected <= '0;
            checked_service_error_code <= '0;
            checked_service_error_observed <= '0;
            checked_service_error_expected <= '0;
            ingress_route_scan_index <= '0;
            service_match <= '0;
            captured_route_index <= '0;
            captured_service_slot <= '0;
            captured_service_generation <= '0;
            captured_end_of_round <= 1'b0;
            captured_completion_cycle <= '0;
            captured_commit_fallback <= 1'b0;
            captured_commit_fallback_reason <=
                QSHELL_ROUTE_CHANGE_REASON_NONE;
            dispatch_latency_pending <= 1'b0;
            dispatch_latency_route <= '0;
            dispatch_latency_start_cycle <= '0;
            route_config.response_valid <= 1'b0;
            route_config.result <= '0;
            route_config.read_context_id <= '0;
            route_config.read_source_endpoint_id <= '0;
            route_config.read_decoder_endpoint_id <= '0;
            route_config.read_correction_endpoint_id <= '0;
            route_config.read_syndrome_schema_id <= '0;
            route_config.read_correction_schema_id <= '0;
            route_config.read_expected_round_id <= '0;
            route_config.read_active_route_version <= '0;
            route_config.read_output_window_rounds <= '0;
            route_config.read_queue_limit_records <= '0;
            route_config.read_pending_valid <= 1'b0;
            route_config.read_pending_endpoint_id <= '0;
            route_config.read_pending_service_generation <= '0;
            route_config.read_pending_reason <= QSHELL_ROUTE_CHANGE_REASON_NONE;
            route_config.read_fallback_valid <= 1'b0;
            route_config.read_fallback_endpoint_id <= '0;
            route_config.read_fallback_service_generation <= '0;
            route_config.read_last_commit_reason <=
                QSHELL_ROUTE_CHANGE_REASON_NONE;
            route_config.read_last_commit_route_version <= '0;
            route_config.read_last_commit_endpoint_id <= '0;
            route_config.read_active_service_generation <= '0;
            route_config.read_threshold_enabled <= 1'b0;
            route_config.read_maximum_round_trip_cycles <= '0;
            error_valid <= 1'b0;
            error_code <= '0;
            error_capability_id <= '0;
            error_observed <= '0;
            error_expected <= '0;
            ingress_accepted <= '0;
            ingress_rejected <= '0;
            route_installs <= '0;
            route_commits <= '0;
            route_removals <= '0;
            route_install_counter_event <= 1'b0;
            route_commit_counter_event <= 1'b0;
            route_removal_counter_event <= 1'b0;
            threshold_crossings <= '0;
            telemetry_clear <= 1'b1;
            overflow_event_valid <= 1'b0;
            rejection_event_valid <= 1'b0;
            rejection_event_code <= '0;
            route_change_event_valid <= 1'b0;
            route_change_event_reason <= '0;
            dispatch_latency_event_valid <= 1'b0;
            dispatch_latency_event_route <= '0;
            dispatch_latency_event_value <= '0;
            ownership_memory_write_valid <= 1'b0;
            ownership_memory_publish_valid <= 1'b0;
            for (int index = 0; index < ROUTE_SLOTS; index++) begin
                route_valid[index] <= 1'b0;
                route_enabled[index] <= 1'b0;
                route_capability[index] <= '0;
                route_context[index] <= '0;
                route_source_endpoint[index] <= '0;
                route_active_endpoint[index] <= '0;
                route_correction_endpoint[index] <= '0;
                route_syndrome_schema[index] <= '0;
                route_correction_schema[index] <= '0;
                route_expected_round[index] <= '0;
                route_active_version[index] <= '0;
                route_version_written[index] <= 1'b1;
                route_output_window[index] <= '0;
                route_queue_limit[index] <= '0;
                route_expected_sequence[index] <= '0;
                route_service_generation[index] <= '0;
                route_round_open[index] <= 1'b0;
                route_pending_valid[index] <= 1'b0;
                route_pending_endpoint[index] <= '0;
                route_pending_service_generation[index] <= '0;
                route_pending_reason[index] <= QSHELL_ROUTE_CHANGE_REASON_NONE;
                route_fallback_valid[index] <= 1'b0;
                route_fallback_endpoint[index] <= '0;
                route_fallback_service_generation[index] <= '0;
                route_last_commit_reason[index] <=
                    QSHELL_ROUTE_CHANGE_REASON_NONE;
                route_last_commit_route_version[index] <= '0;
                route_last_commit_endpoint[index] <= '0;
                route_automatic_trigger_seen[index] <= 1'b0;
                route_threshold_enabled[index] <= 1'b0;
                route_maximum_round_trip_cycles[index] <= '0;
                route_health_event_valid[index] <= 1'b0;
                ownership_insert_slot[index] <= '0;

                ownership_open_count[index] <= '0;
                for (int owner = 0; owner < OWNERSHIP_SLOTS_PER_ROUTE; owner++) begin
                    // Validity invalidates all retained metadata. Wide payload
                    // banks are initialized when an owner is inserted rather
                    // than distributed from global reset.
                    ownership_valid[index][owner] <= 1'b0;
                    ownership_open[index][owner] <= 1'b0;
                end

            end
        end else begin
            route_version_written <= '0;
            if (route_config.valid && route_config.ready)
                configuration_grant <= 1'b0;
            else
                configuration_grant <= configuration_grant_eligible;
            telemetry_clear <= 1'b0;
            overflow_event_valid <= 1'b0;
            rejection_event_valid <= 1'b0;
            route_change_event_valid <= 1'b0;
            route_install_counter_event <= 1'b0;
            route_commit_counter_event <= 1'b0;
            route_removal_counter_event <= 1'b0;
            if (route_install_counter_event)
                route_installs <= saturating_increment(route_installs);
            if (route_commit_counter_event)
                route_commits <= saturating_increment(route_commits);
            if (route_removal_counter_event)
                route_removals <= saturating_increment(route_removals);
            dispatch_latency_event_valid <= 1'b0;
            ownership_memory_write_valid <= 1'b0;
            ownership_memory_publish_valid <= 1'b0;
            if (ownership_memory_publish_valid) begin
                ownership_valid[ownership_memory_publish_route]
                               [ownership_memory_publish_owner] <= 1'b1;
                if (!ownership_open[ownership_memory_publish_route]
                                   [ownership_memory_publish_owner])
                    ownership_open_count[ownership_memory_publish_route] <=
                        ownership_open_count[ownership_memory_publish_route] +
                        1'b1;
                ownership_open[ownership_memory_publish_route]
                              [ownership_memory_publish_owner] <= 1'b1;
            end

            if (route_config.valid && route_config.ready) begin
                config_request_op <= route_config.op;
                config_request_capability_id <= route_config.capability_id;
                config_request_context_id <= route_config.context_id;
                config_request_source_endpoint_id <= route_config.source_endpoint_id;
                config_request_decoder_endpoint_id <= route_config.decoder_endpoint_id;
                config_request_correction_endpoint_id <=
                    route_config.correction_endpoint_id;
                config_request_syndrome_schema_id <= route_config.syndrome_schema_id;
                config_request_correction_schema_id <=
                    route_config.correction_schema_id;
                config_request_initial_round_id <= route_config.initial_round_id;
                config_request_initial_route_version <=
                    route_config.initial_route_version;
                config_request_output_window_rounds <=
                    route_config.output_window_rounds;
                config_request_queue_limit_records <=
                    route_config.queue_limit_records;
                config_request_threshold_enabled <= route_config.threshold_enabled;
                config_request_maximum_round_trip_cycles <=
                    route_config.maximum_round_trip_cycles;
                // One cycle for the registered match vectors (lookup_match_*).
                config_phase <= CONFIG_MATCH;
            end else if (config_phase == CONFIG_MATCH) begin
                config_phase <= CONFIG_LOOKUP;
            end else if (config_phase == CONFIG_LOOKUP) begin
                config_found_index <= (ROUTE_INDEX_W+1)'(lookup_found_index);
                config_free_index <= (ROUTE_INDEX_W+1)'(lookup_free_index);
                config_matched_service_index <= (SERVICE_INDEX_W+1)'(lookup_service_index);
                config_fallback_service_index <= (SERVICE_INDEX_W+1)'(lookup_fallback_service_index);
                config_install_index <= (ROUTE_INDEX_W+1)'(lookup_install_index);
                config_admitted_routes <= lookup_admitted_routes;
                config_policy_max_streams <= lookup_policy_max_streams;
                config_open_corrections <= 0;
                if (lookup_found_index >= 0) begin
                    config_ownership_route <=
                        ROUTE_INDEX_W'(lookup_found_index);
                    config_ownership_owner <= '0;
                    config_phase <= CONFIG_OWNERSHIP_READ;
                end else begin
                    // One cycle for the registered selection (config_sel_*).
                    config_phase <= CONFIG_SELECT;
                end
            end else if (config_phase == CONFIG_SELECT) begin
                config_phase <= CONFIG_EXECUTE;
            end else if (config_phase == CONFIG_OWNERSHIP_READ) begin
                config_phase <= CONFIG_OWNERSHIP_CHECK;
            end else if (config_phase == CONFIG_OWNERSHIP_DRAIN) begin
                config_drain_second <= 1'b1;
                if (config_drain_second)
                    config_phase <= CONFIG_EXECUTE;
            end else if (config_phase == CONFIG_OWNERSHIP_CHECK) begin
                config_drain_second <= 1'b0;
                if (config_ownership_owner ==
                    OWNER_INDEX_W'(OWNERSHIP_SLOTS_PER_ROUTE - 1)) begin
                    config_phase <= CONFIG_OWNERSHIP_DRAIN;
                end else begin
                    config_ownership_owner <= config_ownership_owner + 1'b1;
                    config_phase <= CONFIG_OWNERSHIP_READ;
                end
            end

            if (owner_match_q)
                config_open_corrections <= config_open_corrections + 1;

            if (dispatch_latency_pending && m_tvalid) begin
                dispatch_latency_pending <= 1'b0;
                if (telemetry_cycle != 64'hffff_ffff_ffff_ffff &&
                    dispatch_latency_start_cycle != 64'hffff_ffff_ffff_ffff) begin
                    dispatch_latency_event_valid <= 1'b1;
                    dispatch_latency_event_route <= dispatch_latency_route;
                    dispatch_latency_event_value <=
                        telemetry_cycle - dispatch_latency_start_cycle;
                end
            end

            for (int event_route = 0; event_route < ROUTE_SLOTS;
                 event_route++) begin
                if (health_event_valid &&
                    health_event_route[event_route] &&
                    route_valid[event_route] && route_enabled[event_route] &&
                    route_threshold_enabled[event_route] &&
                    health_event_route_version ==
                        route_active_version[event_route] &&
                    health_event_service_generation ==
                        route_service_generation[event_route] &&
                    health_event_over[event_route]) begin
                    threshold_crossings <=
                        saturating_increment(threshold_crossings);
                    if (!route_health_event_valid[event_route])
                        route_health_event_valid[event_route] <= 1'b1;
                end
            end

            for (int index = 0; index < ROUTE_SLOTS; index++) begin
                if (!fallback_decision[index])
                    route_automatic_trigger_seen[index] <= 1'b0;
                if (state == ST_IDLE && config_phase == CONFIG_IDLE &&
                    fallback_decision_settled &&
                    !quiesced &&
                    !(s_tvalid && s_tready) &&
                    !(route_config.valid && route_config.ready) &&
                    fallback_decision[index] &&
                    route_version_ready[index] &&
                    !route_pending_valid[index] &&
                    !route_automatic_trigger_seen[index]) begin
                    route_automatic_trigger_seen[index] <= 1'b1;
                    if (route_round_open[index]) begin
                        route_pending_valid[index] <= 1'b1;
                        route_pending_endpoint[index] <=
                            route_fallback_endpoint[index];
                        route_pending_service_generation[index] <=
                            route_fallback_service_generation[index];
                        route_pending_reason[index] <=
                            fallback_decision_reason[index];
                    end else begin
                        commit_route_change(
                            index[ROUTE_INDEX_W-1:0],
                            route_fallback_endpoint[index],
                            route_fallback_service_generation[index],
                            fallback_decision_reason[index]);
                    end
                end
            end

            if (route_config.response_valid && route_config.response_ready)
                route_config.response_valid <= 1'b0;
            if (error_valid && error_ready)
                error_valid <= 1'b0;

            ownership_accept_ready <= state == ST_IDLE &&
                !(s_tvalid && s_tready) &&
                !configuration_grant && !configuration_grant_eligible &&
                config_phase == CONFIG_IDLE &&
                !(route_config.valid && route_config.ready) &&
                // Lookup, configuration response and error each idle in
                // the next cycle (a lookup without a query returns to idle
                // from every state except ROUTE and CAPTURE).
                !correction_ownership.query_valid &&
                ownership_lookup_state != OWNERSHIP_LOOKUP_ROUTE &&
                ownership_lookup_state != OWNERSHIP_LOOKUP_CAPTURE &&
                !(route_config.response_valid && !route_config.response_ready) &&
                !(error_valid && !error_ready);
            // Register the acceptance handshake; decode and apply it next
            // cycle.
            correction_update_valid <= correction_ownership.accept_valid &&
                                       correction_ownership.accept_ready;
            correction_update_route_slot <= correction_ownership.accept_route_slot;
            correction_update_owner_slot <= correction_ownership.accept_owner_slot;
            correction_update_end_of_round <=
                correction_ownership.accept_end_of_round;
            if (correction_update_valid &&
                correction_update_route_slot < ROUTE_SLOTS &&
                correction_update_owner_slot <
                    OWNERSHIP_SLOTS_PER_ROUTE) begin : apply_correction_update
                logic [ROUTE_INDEX_W-1:0] accept_route;
                logic [OWNER_INDEX_W-1:0] accept_owner;
                ownership_record_t updated_record;
                accept_route = correction_update_route_slot[ROUTE_INDEX_W-1:0];
                accept_owner = correction_update_owner_slot[OWNER_INDEX_W-1:0];
                updated_record = ownership_lookup_record;
                updated_record.expected_sequence =
                    ownership_lookup_record.expected_sequence + 1'b1;
                if (correction_update_end_of_round)
                    updated_record.correction_closed = 1'b1;
                ownership_memory_write_valid <= 1'b1;
                ownership_memory_write_address <=
                    ownership_address(accept_route, accept_owner);
                ownership_memory_write_data <= updated_record;
                if (correction_update_end_of_round &&
                    ownership_open[accept_route][accept_owner]) begin
                    ownership_open[accept_route][accept_owner] <= 1'b0;
                    ownership_open_count[accept_route] <=
                        ownership_open_count[accept_route] - 1'b1;

                end
            end

            if (config_phase == CONFIG_EXECUTE &&
                (config_request_op != CFG_TRIGGER_FALLBACK || config_found_index < 0 ||
                 route_version_ready[config_found_index])) begin : configure
                int found_index;
                int free_index;
                int config_service_index;
                int fallback_service_index;
                int install_index;
                int open_corrections;
                found_index = config_found_index;
                free_index = config_free_index;
                config_service_index = config_matched_service_index;
                fallback_service_index = config_fallback_service_index;
                install_index = config_install_index;
                open_corrections = config_open_corrections;
                config_phase <= CONFIG_IDLE;

                route_config.response_valid <= 1'b1;
                route_config.result <= RESULT_SUCCESS;
                route_config.read_context_id <= '0;
                route_config.read_source_endpoint_id <= '0;
                route_config.read_decoder_endpoint_id <= '0;
                route_config.read_correction_endpoint_id <= '0;
                route_config.read_syndrome_schema_id <= '0;
                route_config.read_correction_schema_id <= '0;
                route_config.read_expected_round_id <= '0;
                route_config.read_active_route_version <= '0;
                route_config.read_output_window_rounds <= '0;
                route_config.read_queue_limit_records <= '0;
                route_config.read_pending_valid <= 1'b0;
                route_config.read_pending_endpoint_id <= '0;
                route_config.read_pending_service_generation <= '0;
                route_config.read_pending_reason <=
                    QSHELL_ROUTE_CHANGE_REASON_NONE;
                route_config.read_fallback_valid <= 1'b0;
                route_config.read_fallback_endpoint_id <= '0;
                route_config.read_fallback_service_generation <= '0;
                route_config.read_last_commit_reason <=
                    QSHELL_ROUTE_CHANGE_REASON_NONE;
                route_config.read_last_commit_route_version <= '0;
                route_config.read_last_commit_endpoint_id <= '0;
                route_config.read_active_service_generation <= '0;
                route_config.read_threshold_enabled <= 1'b0;
                route_config.read_maximum_round_trip_cycles <= '0;

                case (config_request_op)
                    CFG_INSTALL: begin
                        if (config_check_install_invalid) begin
                            route_config.result <= RESULT_INVALID_BODY;
                        end else if (config_service_index < 0) begin
                            route_config.result <= RESULT_CONFLICT;
                        end else if (!config_sel_service_available ||
                                     config_sel_service_quarantined || quiesced) begin
                            route_config.result <= RESULT_CONFLICT;
                        end else if (config_check_limit_over_depth ||
                                     config_sel_request_limit_over_service ||
                                     config_check_admission_full) begin
                            route_config.result <= RESULT_CONFLICT;
                        end else if ((found_index >= 0 && install_index != found_index) ||
                                     install_index < 0) begin
                            route_config.result <= RESULT_CONFLICT;
                        end else begin
                            enforcement_active <= 1'b1;
                            route_install_counter_event <= 1'b1;
                            route_valid[install_index] <= 1'b1;
                            route_enabled[install_index] <= 1'b1;
                            route_capability[install_index] <= config_request_capability_id;
                            route_context[install_index] <= config_request_context_id;
                            route_source_endpoint[install_index] <= config_request_source_endpoint_id;
                            route_active_endpoint[install_index] <= config_request_decoder_endpoint_id;
                            route_correction_endpoint[install_index] <=
                                config_request_correction_endpoint_id;
                            route_syndrome_schema[install_index] <= config_request_syndrome_schema_id;
                            route_correction_schema[install_index] <=
                                config_request_correction_schema_id;
                            route_expected_round[install_index] <= config_request_initial_round_id;
                            route_active_version[install_index] <=
                                config_request_initial_route_version;
                            route_version_written[install_index] <= 1'b1;
                            route_output_window[install_index] <= config_request_output_window_rounds;
                            route_queue_limit[install_index] <= config_request_queue_limit_records;
                            route_expected_sequence[install_index] <= '0;
                            route_service_generation[install_index] <=
                                config_sel_service_generation;
                            route_round_open[install_index] <= 1'b0;
                            route_pending_valid[install_index] <= 1'b0;
                            route_pending_endpoint[install_index] <= '0;
                            route_pending_service_generation[install_index] <= '0;
                            route_pending_reason[install_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_fallback_valid[install_index] <= 1'b0;
                            route_fallback_endpoint[install_index] <= '0;
                            route_fallback_service_generation[install_index] <= '0;
                            route_last_commit_reason[install_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_last_commit_route_version[install_index] <= '0;
                            route_last_commit_endpoint[install_index] <= '0;
                            route_automatic_trigger_seen[install_index] <= 1'b0;
                            route_threshold_enabled[install_index] <= 1'b0;
                            route_maximum_round_trip_cycles[install_index] <= '0;
                            route_health_event_valid[install_index] <= 1'b0;
                            ownership_insert_slot[install_index] <= '0;

                            ownership_open_count[install_index] <= '0;

                            for (int owner = 0;
                                 owner < OWNERSHIP_SLOTS_PER_ROUTE; owner++) begin
                                ownership_valid[install_index][owner] <= 1'b0;
                                ownership_open[install_index][owner] <= 1'b0;
                            end
                        end
                    end

                    CFG_STAGE: begin
                        if (config_check_stage_invalid)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_service_index < 0)
                            route_config.result <= RESULT_CONFLICT;
                        else if (!config_sel_service_available ||
                                 config_sel_service_quarantined || quiesced ||
                                 config_sel_active_version_max ||
                                 config_sel_limit_over_depth ||
                                 config_sel_limit_over_service ||
                                 config_check_admission_full)
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_pending_valid[found_index] <= 1'b1;
                            route_pending_endpoint[found_index] <=
                                config_request_decoder_endpoint_id;
                            route_pending_service_generation[found_index] <=
                                config_sel_service_generation;
                            route_pending_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND;
                        end
                    end

                    CFG_REMOVE: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_sel_route_round_open)
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_removal_counter_event <= 1'b1;
                            route_enabled[found_index] <= 1'b0;
                            route_pending_valid[found_index] <= 1'b0;
                            route_pending_endpoint[found_index] <= '0;
                            route_pending_service_generation[found_index] <= '0;
                            route_pending_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_fallback_valid[found_index] <= 1'b0;
                            route_fallback_endpoint[found_index] <= '0;
                            route_fallback_service_generation[found_index] <= '0;
                            route_last_commit_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_last_commit_route_version[found_index] <= '0;
                            route_last_commit_endpoint[found_index] <= '0;
                            route_automatic_trigger_seen[found_index] <= 1'b0;
                            route_threshold_enabled[found_index] <= 1'b0;
                            route_maximum_round_trip_cycles[found_index] <= '0;
                        end
                    end

                    CFG_FENCE: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_sel_route_enabled ||
                                 !scheduler_route_idle[found_index] ||
                                 open_corrections != 0 || !retirement_safe ||
                                 ((state == ST_CAPTURE || state == ST_OUTPUT) &&
                                  captured_route_index ==
                                      ROUTE_INDEX_W'(found_index)))
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_valid[found_index] <= 1'b0;
                            route_enabled[found_index] <= 1'b0;
                            route_capability[found_index] <= '0;
                            route_context[found_index] <= '0;
                            route_source_endpoint[found_index] <= '0;
                            route_active_endpoint[found_index] <= '0;
                            route_correction_endpoint[found_index] <= '0;
                            route_syndrome_schema[found_index] <= '0;
                            route_correction_schema[found_index] <= '0;
                            route_expected_round[found_index] <= '0;
                            route_active_version[found_index] <= '0;
                            route_version_written[found_index] <= 1'b1;
                            route_output_window[found_index] <= '0;
                            route_queue_limit[found_index] <= '0;
                            route_expected_sequence[found_index] <= '0;
                            route_service_generation[found_index] <= '0;
                            route_round_open[found_index] <= 1'b0;
                            route_pending_valid[found_index] <= 1'b0;
                            route_pending_endpoint[found_index] <= '0;
                            route_pending_service_generation[found_index] <= '0;
                            route_pending_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_fallback_valid[found_index] <= 1'b0;
                            route_fallback_endpoint[found_index] <= '0;
                            route_fallback_service_generation[found_index] <= '0;
                            route_last_commit_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_last_commit_route_version[found_index] <= '0;
                            route_last_commit_endpoint[found_index] <= '0;
                            route_automatic_trigger_seen[found_index] <= 1'b0;
                            route_threshold_enabled[found_index] <= 1'b0;
                            route_maximum_round_trip_cycles[found_index] <= '0;
                            route_health_event_valid[found_index] <= 1'b0;
                            ownership_insert_slot[found_index] <= '0;
                            for (int owner = 0;
                                 owner < OWNERSHIP_SLOTS_PER_ROUTE; owner++)
                                ownership_valid[found_index][owner] <= 1'b0;
                        end
                    end

                    CFG_READ: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else begin
                            route_config.read_context_id <= config_sel_route_context;
                            route_config.read_source_endpoint_id <=
                                config_sel_route_source_endpoint;
                            route_config.read_decoder_endpoint_id <=
                                config_sel_route_active_endpoint;
                            route_config.read_correction_endpoint_id <=
                                config_sel_route_correction_endpoint;
                            route_config.read_syndrome_schema_id <=
                                config_sel_route_syndrome_schema;
                            route_config.read_correction_schema_id <=
                                config_sel_route_correction_schema;
                            route_config.read_expected_round_id <=
                                config_sel_route_expected_round;
                            route_config.read_active_route_version <=
                                config_sel_route_active_version;
                            route_config.read_output_window_rounds <=
                                config_sel_route_output_window;
                            route_config.read_queue_limit_records <= config_sel_route_queue_limit;
                            route_config.read_pending_valid <= config_sel_route_pending_valid;
                            route_config.read_pending_endpoint_id <=
                                config_sel_route_pending_endpoint;
                        end
                    end

                    CFG_CONFIGURE_THRESHOLD: begin
                        if (config_check_threshold_invalid)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_sel_route_round_open ||
                                 open_corrections != 0)
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_threshold_enabled[found_index] <=
                                config_request_threshold_enabled;
                            route_maximum_round_trip_cycles[found_index] <=
                                config_request_maximum_round_trip_cycles;
                            if (config_sel_threshold_changed) begin
                                route_health_event_valid[found_index] <= 1'b0;
                            end
                        end
                    end

                    CFG_READ_THRESHOLD: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else begin
                            route_config.read_threshold_enabled <=
                                config_sel_route_threshold_enabled;
                            route_config.read_maximum_round_trip_cycles <=
                                config_sel_route_maximum_round_trip_cycles;
                        end
                    end

                    CFG_CLEAR_HEALTH_EVENT: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0)
                            route_config.result <= RESULT_NOT_FOUND;
                        else begin
                            route_health_event_valid[found_index] <= 1'b0;
                        end
                    end

                    CFG_INSTALL_FALLBACK: begin
                        if (config_check_stage_invalid)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_sel_decoder_is_active ||
                                 (config_sel_route_pending_valid &&
                                  config_sel_decoder_is_pending))
                            route_config.result <= RESULT_CONFLICT;
                        else if (config_service_index < 0 ||
                                 !config_sel_service_available ||
                                 config_sel_service_quarantined ||
                                 quiesced ||
                                 config_sel_limit_over_depth ||
                                 config_sel_limit_over_service ||
                                 config_check_admission_full)
                            route_config.result <= RESULT_CONFLICT;
                        else if (config_sel_route_pending_valid &&
                                 config_sel_pending_not_planned)
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_fallback_valid[found_index] <= 1'b1;
                            route_fallback_endpoint[found_index] <=
                                config_request_decoder_endpoint_id;
                            route_fallback_service_generation[found_index] <=
                                config_sel_service_generation;
                            route_automatic_trigger_seen[found_index] <= 1'b0;
                        end
                    end

                    CFG_REMOVE_FALLBACK: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (config_sel_route_pending_valid &&
                                 config_sel_pending_not_planned)
                            route_config.result <= RESULT_CONFLICT;
                        else begin
                            route_fallback_valid[found_index] <= 1'b0;
                            route_fallback_endpoint[found_index] <= '0;
                            route_fallback_service_generation[found_index] <= '0;
                            route_automatic_trigger_seen[found_index] <= 1'b0;
                        end
                    end

                    CFG_TRIGGER_FALLBACK: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else if (!config_sel_route_fallback_valid ||
                                 fallback_service_index < 0 ||
                                 !service_available[fallback_service_index] ||
                                 service_quarantined[fallback_service_index] ||
                                 service_generation[fallback_service_index] !=
                                     route_fallback_service_generation[
                                         found_index] ||
                                 config_sel_active_version_max)
                            route_config.result <= RESULT_CONFLICT;
                        else if (config_sel_route_pending_valid &&
                                 (config_sel_pending_differs_fallback ||
                                  config_sel_pending_not_explicit))
                            route_config.result <= RESULT_CONFLICT;
                        else if (!config_sel_route_pending_valid) begin
                            if (config_sel_route_round_open) begin
                                route_pending_valid[found_index] <= 1'b1;
                                route_pending_endpoint[found_index] <=
                                    config_sel_route_fallback_endpoint;
                                route_pending_service_generation[found_index] <=
                                    config_sel_route_fallback_service_generation;
                                route_pending_reason[found_index] <=
                                    QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK;
                            end else begin
                                commit_route_change(
                                    found_index[ROUTE_INDEX_W-1:0],
                                    config_sel_route_fallback_endpoint,
                                    route_fallback_service_generation[
                                        found_index],
                                    QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK);
                            end
                        end
                    end

                    CFG_CANCEL_CHANGE: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else begin
                            route_pending_valid[found_index] <= 1'b0;
                            route_pending_endpoint[found_index] <= '0;
                            route_pending_service_generation[found_index] <= '0;
                            route_pending_reason[found_index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                        end
                    end

                    CFG_READ_BINDING: begin
                        if (config_check_capability_zero)
                            route_config.result <= RESULT_INVALID_BODY;
                        else if (found_index < 0 || !config_sel_route_enabled)
                            route_config.result <= RESULT_NOT_FOUND;
                        else begin
                            route_config.read_decoder_endpoint_id <=
                                config_sel_route_active_endpoint;
                            route_config.read_active_route_version <=
                                config_sel_route_active_version;
                            route_config.read_active_service_generation <=
                                config_sel_route_service_generation;
                            route_config.read_pending_valid <=
                                config_sel_route_pending_valid;
                            route_config.read_pending_endpoint_id <=
                                config_sel_route_pending_endpoint;
                            route_config.read_pending_service_generation <=
                                config_sel_route_pending_service_generation;
                            route_config.read_pending_reason <=
                                config_sel_route_pending_reason;
                            route_config.read_fallback_valid <=
                                config_sel_route_fallback_valid;
                            route_config.read_fallback_endpoint_id <=
                                config_sel_route_fallback_endpoint;
                            route_config.read_fallback_service_generation <=
                                config_sel_route_fallback_service_generation;
                            route_config.read_last_commit_reason <=
                                config_sel_route_last_commit_reason;
                            route_config.read_last_commit_route_version <=
                                config_sel_route_last_commit_route_version;
                            route_config.read_last_commit_endpoint_id <=
                                config_sel_route_last_commit_endpoint;
                        end
                    end

                    CFG_RESET: begin
                        enforcement_active <= 1'b0;
                        error_valid <= 1'b0;
                        pending_rejection_code <= '0;
                        output_index <= '0;
                        record_beats <= '0;
                        ingress_accepted <= '0;
                        ingress_rejected <= '0;
                        route_installs <= '0;
                        route_commits <= '0;
                        route_removals <= '0;
                        threshold_crossings <= '0;
                        telemetry_clear <= 1'b1;
                        overflow_event_valid <= 1'b0;
                        rejection_event_valid <= 1'b0;
                        route_change_event_valid <= 1'b0;
                        dispatch_latency_pending <= 1'b0;
                        dispatch_latency_event_valid <= 1'b0;
                        for (int index = 0; index < ROUTE_SLOTS; index++) begin
                            route_valid[index] <= 1'b0;
                            route_enabled[index] <= 1'b0;
                            route_pending_valid[index] <= 1'b0;
                            route_pending_endpoint[index] <= '0;
                            route_pending_service_generation[index] <= '0;
                            route_pending_reason[index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_fallback_valid[index] <= 1'b0;
                            route_fallback_endpoint[index] <= '0;
                            route_fallback_service_generation[index] <= '0;
                            route_last_commit_reason[index] <=
                                QSHELL_ROUTE_CHANGE_REASON_NONE;
                            route_last_commit_route_version[index] <= '0;
                            route_last_commit_endpoint[index] <= '0;
                            route_automatic_trigger_seen[index] <= 1'b0;
                            route_round_open[index] <= 1'b0;
                            route_threshold_enabled[index] <= 1'b0;
                            route_maximum_round_trip_cycles[index] <= '0;
                            route_health_event_valid[index] <= 1'b0;
                            route_expected_sequence[index] <= '0;
                            ownership_insert_slot[index] <= '0;

                            ownership_open_count[index] <= '0;

                            for (int owner = 0;
                                 owner < OWNERSHIP_SLOTS_PER_ROUTE; owner++) begin
                                ownership_valid[index][owner] <= 1'b0;
                                ownership_open[index][owner] <= 1'b0;
                            end
                        end
                    end

                    default: route_config.result <= RESULT_UNSUPPORTED;
                endcase
            end

            if (s_tvalid && s_tready) begin : consume_stream
                ingress_packet_open <= !s_tlast;
                case (state)
                    ST_IDLE: begin
                        state <= ST_VALIDATE;
                    end
                    ST_CAPTURE: begin end
                    ST_DISCARD: begin
                        if (s_tlast)
                            state <= ST_IDLE;
                    end
                    default: begin end
                endcase
                if (state == ST_IDLE) begin
                    capture_complete <= s_tlast;
                    capture_framing_error_valid <= 1'b0;
                    capture_framing_error_code <= '0;
                    capture_framing_error_observed <= '0;
                    capture_framing_error_expected <= '0;
                    capture_record_beats <= 1;
                    capture_remaining_payload <= ingress_first_remaining_payload;
                    capture_last_cycle <= telemetry_cycle;
                end else if (state != ST_DISCARD) begin : capture_continuation
                    logic [6:0] valid_bytes;
                    logic keep_valid;
                    logic [31:0] remaining_before;
                    valid_bytes = KEEP_SUMMARY_INPUT ? s_tkeep_bytes :
                                  low_valid_bytes(s_tkeep);
                    keep_valid = KEEP_SUMMARY_INPUT ? s_tkeep_contiguous :
                                 keep_is_contiguous(s_tkeep);
                    remaining_before = capture_remaining_payload;
                    if (capture_record_beats < BEAT_COUNT_W'(MAX_RECORD_BEATS))
                        capture_record_beats <= capture_record_beats + 1'b1;
                    if (s_tlast) begin
                        capture_complete <= 1'b1;
                        capture_last_cycle <= telemetry_cycle;
                    end
                    if (!capture_framing_error_valid) begin
                        if (capture_record_beats >=
                            BEAT_COUNT_W'(MAX_RECORD_BEATS)) begin
                            capture_framing_error_valid <= 1'b1;
                            capture_framing_error_code <= QSHELL_ERROR_INVALID_LENGTH;
                            capture_framing_error_observed <=
                                32'(capture_record_beats) + 1'b1;
                            capture_framing_error_expected <= MAX_RECORD_BEATS;
                        end else if (!keep_valid || valid_bytes == 0) begin
                            capture_framing_error_valid <= 1'b1;
                            capture_framing_error_code <= QSHELL_ERROR_INVALID_KEEP;
                            capture_framing_error_observed <= keep_valid ?
                                32'(valid_bytes) : 32'hffff_ffff;
                            capture_framing_error_expected <= remaining_before;
                        end else if (remaining_before <= 64) begin
                            if (valid_bytes != remaining_before[6:0]) begin
                                capture_framing_error_valid <= 1'b1;
                                capture_framing_error_code <= QSHELL_ERROR_INVALID_LENGTH;
                                capture_framing_error_observed <= 32'(valid_bytes);
                                capture_framing_error_expected <= remaining_before;
                            end else if (!s_tlast) begin
                                capture_framing_error_valid <= 1'b1;
                                capture_framing_error_code <= QSHELL_ERROR_UNEXPECTED_LAST;
                                capture_framing_error_expected <= 1;
                            end else begin
                                capture_remaining_payload <= '0;
                            end
                        end else if (valid_bytes != 7'd64) begin
                            capture_framing_error_valid <= 1'b1;
                            capture_framing_error_code <= QSHELL_ERROR_INVALID_KEEP;
                            capture_framing_error_observed <= 32'(valid_bytes);
                            capture_framing_error_expected <= 64;
                        end else if (s_tlast) begin
                            capture_framing_error_valid <= 1'b1;
                            capture_framing_error_observed <= 1;
                            capture_framing_error_code <= QSHELL_ERROR_UNEXPECTED_LAST;
                        end else begin
                            capture_remaining_payload <= remaining_before - 64;
                        end
                    end
                end
            end


            if (state == ST_REJECT) begin
                error_valid <= 1'b1;
                error_code <= pending_rejection_code;
                error_capability_id <= pending_rejection_capability;
                error_observed <= {32'd0, pending_rejection_observed};
                error_expected <= {32'd0, pending_rejection_expected};
                ingress_rejected <= saturating_increment(ingress_rejected);
                rejection_event_valid <=
                    int'(pending_rejection_code) < ERROR_CODE_COUNT;
                rejection_event_code <= pending_rejection_code;
                state <= (pending_rejection_ended || !ingress_packet_open) ?
                         ST_IDLE : ST_DISCARD;
            end

            if (state == ST_VALIDATE) begin
                // Capture parser results before walking route and service
                // tables. No first-beat bit crosses both table searches into
                // a decision register in one cycle.
                checked_framing_error_code <= framing_error_code;
                checked_framing_error_observed <= framing_error_observed;
                checked_framing_error_expected <= framing_error_expected;
                checked_identity_error_code <= '0;
                checked_identity_error_observed <= '0;
                checked_identity_error_expected <= '0;
                checked_progression_error_code <= '0;
                checked_progression_error_observed <= '0;
                checked_progression_error_expected <= '0;
                checked_service_error_code <= '0;
                checked_service_error_observed <= '0;
                checked_service_error_expected <= '0;
                decision_error_capability <= first_route_capability_id;
                decision_lookup_found <= 1'b0;
                decision_record_complete <= first_record_complete;
                decision_end_of_round <=
                    (first_flags & QSHELL_FLAG_END_OF_ROUND) != 0;
                decision_accept_cycle <= telemetry_cycle;
                decision_total_beats <= first_payload_bytes <= 16 ?
                    BEAT_COUNT_W'(1) :
                    BEAT_COUNT_W'(2 + ((first_payload_bytes - 17) >> 6));
                ingress_route_scan_index <= '0;
                state <= ST_ROUTE_SCAN;
            end

            if (state == ST_ROUTE_SCAN) begin : scan_ingress_route
                logic [ROUTE_INDEX_W-1:0] route_slot;
                route_slot = ingress_route_scan_index;
                if (route_valid[route_slot] &&
                    route_capability[route_slot] == decision_error_capability) begin
                    decision_lookup_found <= 1'b1;
                    decision_route_index <= route_slot;
                    decision_route_endpoint <= route_active_endpoint[route_slot];
                    decision_route_service_generation <=
                        route_service_generation[route_slot];
                    decision_route_queue_limit <= route_queue_limit[route_slot];
                    decision_route_occupancy <= route_occupancy[route_slot];

                    if (first_record_class != QSHELL_CLASS_SYNDROME) begin
                        checked_identity_error_code <=
                            QSHELL_ERROR_UNKNOWN_RECORD_CLASS;
                        checked_identity_error_observed <=
                            {24'd0, first_record_class};
                        checked_identity_error_expected <=
                            {24'd0, QSHELL_CLASS_SYNDROME};
                    end else if (!route_enabled[route_slot] || quiesced) begin
                        checked_identity_error_code <=
                            QSHELL_ERROR_ROUTE_DISABLED;
                        checked_identity_error_observed <=
                            decision_error_capability;
                    end else if (first_route_version != 0) begin
                        checked_identity_error_code <=
                            QSHELL_ERROR_INGRESS_ROUTE_VERSION_NONZERO;
                        checked_identity_error_observed <= first_route_version;
                    end else if (first_source_endpoint_id !=
                                 route_source_endpoint[route_slot]) begin
                        checked_identity_error_code <= QSHELL_ERROR_SOURCE_MISMATCH;
                        checked_identity_error_observed <= first_source_endpoint_id;
                        checked_identity_error_expected <=
                            route_source_endpoint[route_slot];
                    end else if (first_destination_endpoint_id != 0) begin
                        checked_identity_error_code <=
                            QSHELL_ERROR_CORRECTION_DESTINATION_MISMATCH;
                        checked_identity_error_observed <=
                            first_destination_endpoint_id;
                    end else if (first_context_id != route_context[route_slot]) begin
                        checked_identity_error_code <= QSHELL_ERROR_CONTEXT_MISMATCH;
                        checked_identity_error_observed <= first_context_id;
                        checked_identity_error_expected <= route_context[route_slot];
                    end else if (first_schema_id !=
                                 route_syndrome_schema[route_slot]) begin
                        checked_identity_error_code <= QSHELL_ERROR_SCHEMA_MISMATCH;
                        checked_identity_error_observed <= first_schema_id;
                        checked_identity_error_expected <=
                            route_syndrome_schema[route_slot];
                    end

                    if (first_round_id != route_expected_round[route_slot]) begin
                        checked_progression_error_code <= QSHELL_ERROR_ROUND_REPLAY;
                        checked_progression_error_observed <= first_round_id;
                        checked_progression_error_expected <=
                            route_expected_round[route_slot];
                    end else if (first_record_sequence !=
                                 route_expected_sequence[route_slot]) begin
                        checked_progression_error_code <=
                            QSHELL_ERROR_SEQUENCE_MISMATCH;
                        checked_progression_error_observed <= first_record_sequence;
                        checked_progression_error_expected <=
                            route_expected_sequence[route_slot];
                    end

                    state <= ST_SERVICE_MATCH;
                end else if (route_slot == ROUTE_INDEX_W'(ROUTE_SLOTS - 1)) begin
                    checked_identity_error_code <=
                        first_record_class != QSHELL_CLASS_SYNDROME ?
                            QSHELL_ERROR_UNKNOWN_RECORD_CLASS :
                            QSHELL_ERROR_UNKNOWN_CAPABILITY;
                    checked_identity_error_observed <=
                        first_record_class != QSHELL_CLASS_SYNDROME ?
                            {24'd0, first_record_class} :
                            decision_error_capability;
                    checked_identity_error_expected <=
                        first_record_class != QSHELL_CLASS_SYNDROME ?
                            {24'd0, QSHELL_CLASS_SYNDROME} : 32'd0;
                    state <= ST_CLASSIFY;
                end else begin
                    ingress_route_scan_index <= ingress_route_scan_index + 1'b1;
                end
            end

            if (state == ST_SERVICE_MATCH) begin : match_ingress_service
                for (int slot = 0; slot < SERVICE_SLOTS; slot++)
                    service_match[slot] <= service_state_valid[slot] &&
                        service_endpoint_id[slot] == decision_route_endpoint;
                state <= ST_SERVICE_SELECT;
            end

            if (state == ST_SERVICE_SELECT) begin : select_ingress_service
                // Lowest matching slot, as the former serial scan chose. The
                // check state revalidates every mutable field of that slot.
                if (service_match_tree[1][SERVICE_INDEX_W]) begin
                    decision_service_slot <=
                        32'(service_match_tree[1][SERVICE_INDEX_W-1:0]);
                    decision_service_generation <= service_generation[
                        service_match_tree[1][SERVICE_INDEX_W-1:0]];
                    state <= ST_SERVICE_CHECK;
                end else begin
                    checked_service_error_code <=
                        QSHELL_ERROR_SERVICE_UNAVAILABLE;
                    checked_service_error_observed <= decision_route_endpoint;
                    decision_service_slot <= '0;
                    decision_service_generation <= '0;
                    state <= ST_CLASSIFY;
                end
            end

            if (state == ST_SERVICE_CHECK) begin : check_selected_service
                logic [SERVICE_INDEX_W-1:0] service_slot;
                service_slot = SERVICE_INDEX_W'(decision_service_slot);
                    if (!service_state_valid[service_slot] ||
                        service_endpoint_id[service_slot] != decision_route_endpoint ||
                        !service_available[service_slot]) begin
                        checked_service_error_code <=
                            QSHELL_ERROR_SERVICE_UNAVAILABLE;
                        checked_service_error_observed <= decision_route_endpoint;
                    end else if (decision_route_service_generation !=
                                 service_generation[service_slot]) begin
                        checked_service_error_code <=
                            QSHELL_ERROR_SERVICE_UNAVAILABLE;
                        checked_service_error_observed <=
                            service_generation[service_slot];
                        checked_service_error_expected <=
                            decision_route_service_generation;
                    end else if (service_quarantined[service_slot]) begin
                        checked_service_error_code <=
                            QSHELL_ERROR_SERVICE_QUARANTINED;
                        checked_service_error_observed <= decision_route_endpoint;
                    end else if (service_scheduler_configured[service_slot] &&
                                 32'(decision_total_beats) >
                                     service_scheduler_max_record_beats[
                                         service_slot]) begin
                        checked_service_error_code <= QSHELL_ERROR_INVALID_LENGTH;
                        checked_service_error_observed <=
                            32'(decision_total_beats);
                        checked_service_error_expected <=
                            service_scheduler_max_record_beats[service_slot];
                    end else if (service_scheduler_shared[service_slot] &&
                                 (decision_route_occupancy >= QUEUE_DEPTH ||
                                  decision_route_occupancy >=
                                      decision_route_queue_limit)) begin
                        checked_service_error_code <= QSHELL_ERROR_QUEUE_OVERFLOW;
                        checked_service_error_observed <= decision_route_occupancy;
                        checked_service_error_expected <=
                            decision_route_queue_limit < QUEUE_DEPTH ?
                                decision_route_queue_limit : QUEUE_DEPTH;
                    end
                    state <= ST_CLASSIFY;
            end

            if (state == ST_CLASSIFY) begin
                if (checked_framing_error_code != 0) begin
                    decision_error_code <= checked_framing_error_code;
                    decision_error_observed <= checked_framing_error_observed;
                    decision_error_expected <= checked_framing_error_expected;
                end else if (checked_identity_error_code != 0) begin
                    decision_error_code <= checked_identity_error_code;
                    decision_error_observed <= checked_identity_error_observed;
                    decision_error_expected <= checked_identity_error_expected;
                end else if (checked_progression_error_code != 0) begin
                    decision_error_code <= checked_progression_error_code;
                    decision_error_observed <= checked_progression_error_observed;
                    decision_error_expected <= checked_progression_error_expected;
                end else begin
                    decision_error_code <= checked_service_error_code;
                    decision_error_observed <= checked_service_error_observed;
                    decision_error_expected <= checked_service_error_expected;
                end
                state <= ST_DECIDE;
            end

            if (state == ST_DECIDE) begin
                if (decision_error_code != 0) begin
                    if (decision_error_code == QSHELL_ERROR_QUEUE_OVERFLOW &&
                        decision_lookup_found) begin
                        overflow_event_valid <= 1'b1;
                        overflow_event_route <= decision_route_index;
                    end
                    queue_rejection(decision_error_code,
                                  decision_error_capability,
                                  decision_error_observed,
                                  decision_error_expected,
                                  decision_stored_beat[576]);
                end else begin
                    captured_route_index <= decision_route_index;
                    captured_service_slot <= decision_service_slot;
                    captured_service_generation <= decision_service_generation;
                    captured_end_of_round <= decision_end_of_round;
                    if (capture_framing_error_valid) begin
                        queue_rejection(capture_framing_error_code,
                                        route_capability[decision_route_index],
                                        capture_framing_error_observed,
                                        capture_framing_error_expected,
                                        !ingress_packet_open);
                    end else if (capture_complete) begin
                        record_beats <= capture_record_beats;
                        output_index <= '0;
                        captured_completion_cycle <= capture_record_beats == 1 ?
                            decision_accept_cycle : capture_last_cycle;
                        dispatch_latency_pending <= 1'b1;
                        dispatch_latency_route <= decision_route_index;
                        dispatch_latency_start_cycle <=
                            capture_record_beats == 1 ? decision_accept_cycle :
                            capture_last_cycle;
                        finish_record_acceptance(decision_route_index,
                                                 decision_end_of_round);
                    end else begin
                        state <= ST_CAPTURE;
                    end
                end
            end

            if (state == ST_CAPTURE && capture_framing_error_valid) begin
                queue_rejection(capture_framing_error_code,
                                route_capability[captured_route_index],
                                capture_framing_error_observed,
                                capture_framing_error_expected,
                                !ingress_packet_open);
            end else if (state == ST_CAPTURE && capture_complete) begin
                record_beats <= capture_record_beats;
                output_index <= '0;
                captured_completion_cycle <= capture_record_beats == 1 ?
                    decision_accept_cycle : capture_last_cycle;
                dispatch_latency_pending <= 1'b1;
                dispatch_latency_route <= captured_route_index;
                dispatch_latency_start_cycle <= capture_record_beats == 1 ?
                    decision_accept_cycle : capture_last_cycle;
                finish_record_acceptance(captured_route_index,
                                         captured_end_of_round);
            end

            if (state == ST_COMMIT && route_version_ready[captured_route_index]) begin
                // Keep ownership writes, sequence mutation, and route rebinding
                // out of the semantic acceptance cycle.
                retain_round_ownership(captured_route_index,
                                       captured_service_slot,
                                       captured_completion_cycle);
                route_expected_sequence[captured_route_index] <= '0;
                route_expected_round[captured_route_index] <=
                    route_expected_round[captured_route_index] + 1'b1;
                route_round_open[captured_route_index] <= 1'b0;
                if (route_pending_valid[captured_route_index]) begin
                    commit_pending_change(captured_route_index);
                end else if (captured_commit_fallback &&
                             fallback_decision[captured_route_index] &&
                             fallback_commit_settled &&
                             !route_automatic_trigger_seen[captured_route_index]) begin
                    route_automatic_trigger_seen[captured_route_index] <= 1'b1;
                    commit_route_change(
                        captured_route_index,
                        route_fallback_endpoint[captured_route_index],
                        route_fallback_service_generation[captured_route_index],
                        captured_commit_fallback_reason);
                end
                captured_commit_fallback <= 1'b0;
                state <= record_beats == 0 ? ST_IDLE : ST_OUTPUT;
            end

            if (m_tvalid && m_tready) begin
                if (BEAT_COUNT_W'(output_index) + 1'b1 == record_beats) begin
                    output_index <= '0;
                    record_beats <= '0;
                    state <= ST_IDLE;
                end else begin
                    output_index <= output_index + 1'b1;
                end
            end

            // Run last so a simultaneous transfer cannot override reset.
            // Keep consuming only the tail of any already accepted packet.
            if (config_phase == CONFIG_EXECUTE &&
                config_request_op == CFG_RESET)
                state <= ingress_packet_open ? ST_DISCARD : ST_IDLE;
        end
    end

    initial begin
        if (ROUTE_SLOTS < 1)
            $fatal(1, "ROUTE_SLOTS must be positive");
        if (MAX_RECORD_BEATS < 1)
            $fatal(1, "MAX_RECORD_BEATS must be positive");
        if (OWNERSHIP_SLOTS_PER_ROUTE < 1)
            $fatal(1, "OWNERSHIP_SLOTS_PER_ROUTE must be positive");
        if (SERVICE_SLOTS < 1)
            $fatal(1, "SERVICE_SLOTS must be positive");
        if (QUEUE_DEPTH < 1)
            $fatal(1, "QUEUE_DEPTH must be positive");
        if (ERROR_CODE_COUNT < QSHELL_ERROR_CODE_COUNT)
            $fatal(1, "error counter bank must cover generated error codes");
    end

`ifndef SYNTHESIS
    // A stalled beat is held: while valid stays high from a stalled cycle,
    // the beat is unchanged. (After an accepted beat the next one may differ
    // even if it stalls at once.)
    logic output_stalled_q;
    always_ff @(posedge aclk) begin
        output_stalled_q <= local_aresetn && m_tvalid && !m_tready;
        if (local_aresetn && output_stalled_q && m_tvalid) begin
            assert ($stable(m_tdata));
            assert ($stable(m_tkeep));
            assert ($stable(m_tlast));
        end
        if (local_aresetn && m_tvalid)
            assert (!s_tready);
        // The registered acceptance grant implies the live idle conditions.
        if (local_aresetn && ownership_accept_ready)
            assert (state == ST_IDLE && !configuration_grant &&
                    config_phase == CONFIG_IDLE &&
                    ownership_lookup_state == OWNERSHIP_LOOKUP_IDLE &&
                    !route_config.response_valid && !error_valid);
    end
`endif
endmodule
module qshell_route_record_memory #(
    parameter int DEPTH = 65,
    parameter int DATA_W = 577,
    parameter int ADDR_W = $clog2(DEPTH)
) (
    input  logic              clk,
    input  logic              write_enable,
    input  logic [ADDR_W-1:0] write_address,
    input  logic [DATA_W-1:0] write_data,
    input  logic              read_enable,
    input  logic [ADDR_W-1:0] read_address,
    output logic [DATA_W-1:0] read_data
);
    (* ram_style = "block" *) logic [DATA_W-1:0] memory [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (write_enable)
            memory[write_address] <= write_data;
        if (read_enable)
            read_data <= memory[read_address];
    end
endmodule
