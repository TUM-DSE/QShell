`timescale 1ns / 1ps

import lynxTypes::*;
import coyote_peer_pkg::*;

// Device-free round trip over the Coyote peer link:
//
//   partner -> Aurora transport -> link model -> Aurora transport ->
//   QShell ingress (stamping, arbitration) -> dispatcher -> slot-0 decoder
//   (loopback) -> correction router -> QShell egress -> transport -> partner
//
// Checks several admitted contexts interleaved over one peer endpoint with
// byte-exact corrections in order per context; that peer ingress waits for
// admission; that a forged producer source endpoint is overwritten; that
// records for unadmitted or host-only contexts are rejected and produce no
// correction; that host traffic keeps the host return; lossless operation
// under a long decoder stall; and a cable cut with re-admission.
module tb;
    `include "qshell_abi_generated.svh"

    localparam logic [31:0] PEER_ENDPOINT = 32'h8000_0001;
    localparam logic [31:0] HOST_ENDPOINT = 32'h0000_0030;
    localparam logic [31:0] DECODER_ENDPOINT = 32'h0000_0040;
    localparam int CONTEXTS = 4;

    logic aclk = 1'b0;
    logic init_clk = 1'b0;
    logic uclk_a = 1'b0, uclk_b = 1'b0;
    always #2.0 aclk = !aclk;
    always #5.0 init_clk = !init_clk;
    always #1.2412 uclk_a = !uclk_a;
    always #1.2413 uclk_b = !uclk_b;
    logic aresetn = 1'b0;
    logic sys_reset = 1'b1;

    // ------------------------------------------------------------------
    // Link: transport A (partner) <-> transport B (QShell)
    // ------------------------------------------------------------------
    logic cable_cut = 1'b0;
    logic a_pma, a_rpb, b_pma, b_rpb;
    logic [255:0] a_tx_d, a_rx_d, b_tx_d, b_rx_d;
    logic [31:0]  a_tx_k, a_rx_k, b_tx_k, b_rx_k;
    logic a_tx_l, a_tx_v, a_tx_r, a_rx_l, a_rx_v;
    logic b_tx_l, b_tx_v, b_tx_r, b_rx_l, b_rx_v;
    logic [15:0] a_nfc_d, b_nfc_d;
    logic a_nfc_v, a_nfc_r, b_nfc_v, b_nfc_r;
    logic a_ch, b_ch, a_he, b_he, a_se, b_se, a_cv, a_cp, b_cv, b_cp;

    peer_aurora_link_model #(.WIRE_NS(60.0), .LINK_UP_NS(300.0), .CRC_LATENCY(2), .CC_INTERVAL(997))
    inst_link (
        .a_user_clk(uclk_a), .a_pma_init(a_pma), .a_reset_pb(a_rpb),
        .a_tx_tdata(a_tx_d), .a_tx_tkeep(a_tx_k), .a_tx_tlast(a_tx_l), .a_tx_tvalid(a_tx_v), .a_tx_tready(a_tx_r),
        .a_rx_tdata(a_rx_d), .a_rx_tkeep(a_rx_k), .a_rx_tlast(a_rx_l), .a_rx_tvalid(a_rx_v),
        .a_nfc_tdata(a_nfc_d), .a_nfc_tvalid(a_nfc_v), .a_nfc_tready(a_nfc_r),
        .a_channel_up(a_ch), .a_hard_err(a_he), .a_soft_err(a_se), .a_crc_valid(a_cv), .a_crc_pass(a_cp),
        .b_user_clk(uclk_b), .b_pma_init(b_pma), .b_reset_pb(b_rpb),
        .b_tx_tdata(b_tx_d), .b_tx_tkeep(b_tx_k), .b_tx_tlast(b_tx_l), .b_tx_tvalid(b_tx_v), .b_tx_tready(b_tx_r),
        .b_rx_tdata(b_rx_d), .b_rx_tkeep(b_rx_k), .b_rx_tlast(b_rx_l), .b_rx_tvalid(b_rx_v),
        .b_nfc_tdata(b_nfc_d), .b_nfc_tvalid(b_nfc_v), .b_nfc_tready(b_nfc_r),
        .b_channel_up(b_ch), .b_hard_err(b_he), .b_soft_err(b_se), .b_crc_valid(b_cv), .b_crc_pass(b_cp),
        .cable_cut(cable_cut), .corrupt_a_to_b(1'b0), .corrupt_b_to_a(1'b0),
        .hard_err_a(1'b0), .soft_err_b(1'b0)
    );

    logic [511:0] a_s_d, a_m_d, b_s_d, b_m_d;
    logic [63:0] a_s_k, a_m_k, b_s_k, b_m_k;
    logic a_s_l, a_s_v, a_s_r, a_m_l, a_m_v, a_m_r;
    logic b_s_l, b_s_v, b_s_r, b_m_l, b_m_v, b_m_r;
    peer_link_status_t st_a;
    peer_link_status_t [0:0] st_b;
    peer_link_control_t [0:0] ctl_b;

    `define PEER_TRANSPORT(side, ctl_s, st_s) \
    peer_aurora_transport #( \
        .RX_FIFO_DEPTH(128), .RX_PAUSE_THRESHOLD(64), .TX_FIFO_DEPTH(64), \
        .COMMIT_DEPTH(256), .MAX_FRAME_BEATS(80), \
        .INIT_PMA_CYCLES(20), .INIT_RESET_CYCLES(40), .RETRAIN_HOLD_CYCLES(64), \
        .OPERATIONAL_DELAY(64), .NFC_REFRESH_CYCLES(16), .VERDICT_DELAY(5) \
    ) inst_transport_``side ( \
        .init_clk(init_clk), .sys_reset(sys_reset), \
        .core_pma_init(side``_pma), .core_reset_pb(side``_rpb), .core_phy_ready(1'b1), \
        .user_clk(uclk_``side), \
        .core_tx_tdata(side``_tx_d), .core_tx_tkeep(side``_tx_k), .core_tx_tlast(side``_tx_l), \
        .core_tx_tvalid(side``_tx_v), .core_tx_tready(side``_tx_r), \
        .core_rx_tdata(side``_rx_d), .core_rx_tkeep(side``_rx_k), .core_rx_tlast(side``_rx_l), \
        .core_rx_tvalid(side``_rx_v), \
        .core_nfc_tdata(side``_nfc_d), .core_nfc_tvalid(side``_nfc_v), .core_nfc_tready(side``_nfc_r), \
        .core_channel_up(side``_ch), .core_lane_up({4{side``_ch}}), .core_hard_err(side``_he), \
        .core_soft_err(side``_se), .core_crc_valid(side``_cv), .core_crc_pass(side``_cp), \
        .aclk(aclk), .aresetn(aresetn), \
        .s_send_tdata(side``_s_d), .s_send_tkeep(side``_s_k), .s_send_tlast(side``_s_l), \
        .s_send_tvalid(side``_s_v), .s_send_tready(side``_s_r), \
        .m_recv_tdata(side``_m_d), .m_recv_tkeep(side``_m_k), .m_recv_tlast(side``_m_l), \
        .m_recv_tvalid(side``_m_v), .m_recv_tready(side``_m_r), \
        .status(st_s), .control(ctl_s) \
    );

    `PEER_TRANSPORT(a, '0, st_a)
    `PEER_TRANSPORT(b, ctl_b[0], st_b[0])

    // ------------------------------------------------------------------
    // QShell service with the slot-0 loopback decoder
    // ------------------------------------------------------------------
    AXI4L control(aclk, aresetn);
    AXI4S host_in_shell[1](aclk, aresetn);
    AXI4S host_in_user[1](aclk, aresetn);
    AXI4S host_out_user[1](aclk, aresetn);
    AXI4S host_out_shell[1](aclk, aresetn);
    AXI4S peer_recv[1](aclk, aresetn);
    AXI4S peer_send[1](aclk, aresetn);
    logic [0:0] slot_decoupled = 1'b0;

    qshell_peer_dynamic_service #(.PEER_ENDPOINT_ID(PEER_ENDPOINT)) dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(host_in_shell),
        .m_axis_host_in(host_in_user),
        .s_axis_host_out(host_out_user),
        .m_axis_host_out(host_out_shell),
        .s_slot_decoupled(slot_decoupled),
        .s_axis_peer_recv(peer_recv),
        .m_axis_peer_send(peer_send),
        .peer_status(st_b),
        .peer_control(ctl_b),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    assign peer_recv[0].tdata = b_m_d;
    assign peer_recv[0].tkeep = b_m_k;
    assign peer_recv[0].tlast = b_m_l;
    assign peer_recv[0].tvalid = b_m_v;
    assign b_m_r = peer_recv[0].tready;
    assign b_s_d = peer_send[0].tdata;
    assign b_s_k = peer_send[0].tkeep;
    assign b_s_l = peer_send[0].tlast;
    assign b_s_v = peer_send[0].tvalid;
    assign peer_send[0].tready = b_s_r;

    // Decoder: loopback with a stall gate.
    logic decoder_stall = 1'b0;
    logic app_s_ready;
    qshell_loopback_service inst_decoder (
        .aclk(aclk), .aresetn(aresetn),
        .s_tdata(host_in_user[0].tdata), .s_tkeep(host_in_user[0].tkeep),
        .s_tlast(host_in_user[0].tlast), .s_tvalid(host_in_user[0].tvalid && !decoder_stall),
        .s_tready(app_s_ready),
        .m_tdata(host_out_user[0].tdata), .m_tkeep(host_out_user[0].tkeep),
        .m_tlast(host_out_user[0].tlast), .m_tvalid(host_out_user[0].tvalid),
        .m_tready(host_out_user[0].tready)
    );
    assign host_in_user[0].tready = app_s_ready && !decoder_stall;

    // ------------------------------------------------------------------
    // Records
    // ------------------------------------------------------------------
    typedef struct {
        logic [7:0] bytes[$];
    } frame_t;

    function automatic frame_t make_record(input logic [7:0] record_class,
                                           input logic [31:0] capability,
                                           input logic [31:0] context_id,
                                           input logic [31:0] source_endpoint,
                                           input logic [31:0] round_id,
                                           input int unsigned payload_bytes,
                                           input int unsigned salt);
        frame_t f;
        logic [383:0] h;
        h = '0;
        h[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
        h[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
        h[QSHELL_RECORD_CLASS_LSB +: 8] = record_class;
        h[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
        h[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
        h[QSHELL_PAYLOAD_BYTES_LSB +: 32] = payload_bytes;
        h[QSHELL_CONTEXT_ID_LSB +: 32] = context_id;
        h[QSHELL_ROUND_ID_LSB +: 32] = round_id;
        h[QSHELL_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        h[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
        h[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        for (int i = 0; i < 48; i++) f.bytes.push_back(h[8*i +: 8]);
        for (int i = 0; i < payload_bytes; i++)
            f.bytes.push_back(8'((salt * 31 + i * 7 + (i >> 5)) & 8'hff));
        return f;
    endfunction

    function automatic logic [31:0] field32(ref logic [7:0] b[$], input int lsb);
        return {b[lsb/8 + 3], b[lsb/8 + 2], b[lsb/8 + 1], b[lsb/8]};
    endfunction

    // ------------------------------------------------------------------
    // Partner driver (transport A send) and host driver
    // ------------------------------------------------------------------
    frame_t partner_queue[$];
    frame_t host_queue[$];

    `define FRAME_DRIVER(prefix, data_s, keep_s, last_s, valid_s, ready_s, queue) \
    frame_t prefix``_frame; \
    int prefix``_offset = 0; \
    logic prefix``_busy = 1'b0; \
    always @(posedge aclk) begin \
        if (prefix``_busy && valid_s && ready_s) begin \
            if (last_s) prefix``_busy <= 1'b0; \
            else prefix``_offset <= prefix``_offset + 64; \
        end else if (!prefix``_busy && queue.size() != 0) begin \
            prefix``_frame <= queue.pop_front(); \
            prefix``_offset <= 0; \
            prefix``_busy <= 1'b1; \
        end \
    end \
    always_comb begin \
        data_s = '0; keep_s = '0; \
        for (int i = 0; i < 64; i++) \
            if (prefix``_busy && prefix``_offset + i < prefix``_frame.bytes.size()) begin \
                data_s[8*i +: 8] = prefix``_frame.bytes[prefix``_offset + i]; \
                keep_s[i] = 1'b1; \
            end \
        last_s = prefix``_offset + 64 >= prefix``_frame.bytes.size(); \
        valid_s = prefix``_busy; \
    end

    `FRAME_DRIVER(partner, a_s_d, a_s_k, a_s_l, a_s_v, a_s_r, partner_queue)
    `FRAME_DRIVER(host, host_in_shell[0].tdata, host_in_shell[0].tkeep, host_in_shell[0].tlast,
                  host_in_shell[0].tvalid, host_in_shell[0].tready, host_queue)

    // ------------------------------------------------------------------
    // Receivers: partner (corrections from the peer) and host return
    // ------------------------------------------------------------------
    frame_t expected[CONTEXTS][$];
    frame_t host_expected[$];
    int errors = 0;
    int corrections = 0;
    int host_corrections = 0;
    int unexpected_corrections = 0;
    logic [31:0] rx_rng = 32'h1357_9bdf;

    function automatic logic [31:0] lfsr(input logic [31:0] s);
        logic [31:0] x;
        x = s;
        x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        return x;
    endfunction

    // Corrections compare to the record the decoder received: same header
    // except class, schema, endpoints and sequence; payload byte-exact.
    task automatic check_correction(ref frame_t got, input frame_t want, input string where);
        logic [31:0] got_dst, got_ctx, got_round, want_ctx, want_round;
        got_dst = field32(got.bytes, QSHELL_DESTINATION_ENDPOINT_ID_LSB);
        got_ctx = field32(got.bytes, QSHELL_CONTEXT_ID_LSB);
        got_round = field32(got.bytes, QSHELL_ROUND_ID_LSB);
        want_ctx = field32(want.bytes, QSHELL_CONTEXT_ID_LSB);
        want_round = field32(want.bytes, QSHELL_ROUND_ID_LSB);
        if (got.bytes.size() != want.bytes.size()) begin
            $display("ERROR %s: correction length %0d, expected %0d", where, got.bytes.size(), want.bytes.size());
            errors++;
            return;
        end
        if (got.bytes[5] != QSHELL_CLASS_CORRECTION || got_ctx != want_ctx || got_round != want_round) begin
            $display("ERROR %s: correction header class=%h ctx=%h/%h round=%0d/%0d", where,
                     got.bytes[5], got_ctx, want_ctx, got_round, want_round);
            errors++;
        end
        for (int i = 48; i < got.bytes.size(); i++)
            if (got.bytes[i] != want.bytes[i]) begin
                $display("ERROR %s: correction ctx %h round %0d payload byte %0d", where, got_ctx, got_round, i);
                errors++;
                break;
            end
    endtask

    frame_t partner_rx;
    always @(posedge aclk) begin
        rx_rng <= lfsr(rx_rng);
        a_m_r <= rx_rng[1:0] != 2'b00;
        if (a_m_v && a_m_r) begin
            for (int i = 0; i < 64; i++)
                if (a_m_k[i]) partner_rx.bytes.push_back(a_m_d[8*i +: 8]);
            if (a_m_l) begin
                logic [31:0] ctx, dst;
                int index;
                ctx = field32(partner_rx.bytes, QSHELL_CONTEXT_ID_LSB);
                dst = field32(partner_rx.bytes, QSHELL_DESTINATION_ENDPOINT_ID_LSB);
                index = int'(ctx) - 32'h10;
                if (dst != PEER_ENDPOINT) begin
                    $display("ERROR partner: correction destination %h", dst);
                    errors++;
                end
                if (index < 0 || index >= CONTEXTS || expected[index].size() == 0) begin
                    $display("ERROR partner: unexpected correction for context %h", ctx);
                    unexpected_corrections++;
                    errors++;
                end else begin
                    check_correction(partner_rx, expected[index].pop_front(), "partner");
                    corrections++;
                end
                partner_rx.bytes.delete();
            end
        end
    end

    frame_t host_rx;
    assign host_out_shell[0].tready = 1'b1;
    always @(posedge aclk) begin
        if (host_out_shell[0].tvalid && host_out_shell[0].tready) begin
            for (int i = 0; i < 64; i++)
                if (host_out_shell[0].tkeep[i]) host_rx.bytes.push_back(host_out_shell[0].tdata[8*i +: 8]);
            if (host_out_shell[0].tlast) begin
                if (host_expected.size() == 0) begin
                    $display("ERROR host: unexpected host return");
                    errors++;
                end else begin
                    check_correction(host_rx, host_expected.pop_front(), "host");
                    host_corrections++;
                end
                host_rx.bytes.delete();
            end
        end
    end

    // ------------------------------------------------------------------
    // Control
    // ------------------------------------------------------------------
    logic [511:0] command;
    logic [63:0] value;

    // Address and data are offered together and each is withdrawn after
    // its own handshake.
    task automatic write64(input logic [63:0] address, input logic [63:0] data);
        logic aw_done, w_done;
        @(negedge aclk);
        control.awaddr = address;
        control.awprot = 3'b000;
        control.awvalid = 1'b1;
        control.wdata = data;
        control.wstrb = 8'hff;
        control.wvalid = 1'b1;
        aw_done = 1'b0;
        w_done = 1'b0;
        while (!(aw_done && w_done)) begin
            @(posedge aclk);
            if (control.awvalid && control.awready) aw_done = 1'b1;
            if (control.wvalid && control.wready) w_done = 1'b1;
            @(negedge aclk);
            if (aw_done) control.awvalid = 1'b0;
            if (w_done) control.wvalid = 1'b0;
        end
        control.bready = 1'b1;
        while (!control.bvalid) @(negedge aclk);
        if (control.bresp != 2'b00)
            $fatal(1, "write failed at %h", address);
        @(posedge aclk);
        @(negedge aclk);
        control.bready = 1'b0;
    endtask

    task automatic read64(input logic [63:0] address, output logic [63:0] data);
        @(negedge aclk);
        control.araddr = address;
        control.arprot = 3'b000;
        control.arvalid = 1'b1;
        while (!control.arready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        control.arvalid = 1'b0;
        control.rready = 1'b1;
        while (!control.rvalid) @(negedge aclk);
        if (control.rresp != 2'b00)
            $fatal(1, "read failed at %h", address);
        data = control.rdata;
        @(posedge aclk);
        @(negedge aclk);
        control.rready = 1'b0;
    endtask

    task automatic initialize_command(input logic [15:0] opcode, input logic [31:0] request_id,
                                      input logic [15:0] body_bytes);
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
    endtask

    task automatic submit(input logic [15:0] bytes, input logic [31:0] request_id,
                          input logic [15:0] expected_result);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes);
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != expected_result || value[63:32] != request_id)
            $fatal(1, "command response mismatch: %h", value);
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
    endtask

    int unsigned request_id = 32'h100;

    task automatic set_service(input logic [31:0] endpoint);
        request_id++;
        initialize_command(16'd16, request_id, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = 8'd1;
        command[168 +: 8] = 8'd0;
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES, request_id, 16'd0);
    endtask

    task automatic set_service_state(input logic [31:0] endpoint, input logic available);
        request_id++;
        initialize_command(16'd16, request_id, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = {7'd0, available};
        command[168 +: 8] = 8'd0;
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES, request_id, 16'd0);
    endtask

    // Bounded shared scheduling so several contexts share the decoder.
    task automatic set_scheduler(input logic [31:0] endpoint);
        request_id++;
        initialize_command(16'd18, request_id, QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = endpoint;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] = QSHELL_SCHEDULER_MODE_BOUNDED;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = CONTEXTS + 1;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 2;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 65;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 1;
        submit(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES, request_id, 16'd0);
    endtask

    task automatic install_route(input logic [31:0] capability, input logic [31:0] context_id,
                                 input logic [31:0] source_endpoint,
                                 input logic [31:0] correction_endpoint,
                                 input logic [31:0] initial_round_id);
        request_id++;
        initialize_command(16'd1, request_id, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = DECODER_ENDPOINT;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = correction_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = initial_round_id;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd2;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd2;
        submit(16 + QSHELL_INSTALL_ROUTE_BYTES, request_id, 16'd0);
    endtask

    // Submit and return the result instead of requiring one.
    task automatic submit_result(input logic [15:0] bytes, input logic [31:0] id,
                                 output logic [15:0] result);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes);
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[63:32] != id)
            $fatal(1, "command response id mismatch: %h", value);
        result = value[15:0];
        write64(64'h020, 64'h8000_0000_0000_0000 | id);
    endtask

    // Remove disables the route; the fence retires it once it is idle.
    task automatic remove_route(input logic [31:0] capability);
        logic [15:0] result;
        request_id++;
        initialize_command(16'd3, request_id, QSHELL_REMOVE_ROUTE_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_REMOVE_ROUTE_BYTES, request_id, 16'd0);
        for (int attempt = 0; attempt < 100; attempt++) begin
            request_id++;
            initialize_command(16'd59, request_id, 16'd4);
            command[128 +: 32] = capability;
            submit_result(16'd20, request_id, result);
            if (result == 16'd0) return;
            repeat (100) @(posedge aclk);
        end
        $fatal(1, "route %h was not retired", capability);
    endtask

    localparam logic [63:0] PEER_REGS = 64'h800;
    logic [63:0] counter_before;

    // The host tool read-modify-writes the control word, so it must read back.
    task automatic peer_ingress_enable(input logic enable);
        logic [63:0] readback;
        write64(PEER_REGS + 64'h080, {55'd0, enable, 8'd0});
        read64(PEER_REGS + 64'h080, readback);
        if (readback != {55'd0, enable, 8'd0})
            $fatal(1, "peer control readback %h after writing ingress %0d", readback, enable);
    endtask

    // ------------------------------------------------------------------
    // Traffic helpers
    // ------------------------------------------------------------------
    int unsigned next_round[CONTEXTS];
    int unsigned salt = 1;
    logic [31:0] rng = 32'h2468_ace1;

    // A peer record for an admitted context. The partner keeps at most
    // WINDOW records per context outstanding (the route's queue limit), the
    // admission contract of a peer producer.
    localparam int WINDOW = 2;
    task automatic partner_record(input int ctx, input logic [31:0] claimed_source,
                                  input int unsigned fixed_payload = 32'hffff_ffff);
        frame_t f, w;
        int unsigned payload;
        int t;
        t = 0;
        while (expected[ctx].size() >= WINDOW) begin
            @(posedge aclk);
            t++;
            if (t > 1000000) begin
                dump("window");
                $fatal(1, "window for context %0d did not open", ctx);
            end
        end
        rng = lfsr(rng);
        payload = rng % 200;
        if (rng[9:8] == 2'b00) payload = rng % 3000;
        if (fixed_payload != 32'hffff_ffff) payload = fixed_payload;
        salt = salt + 1;
        f = make_record(QSHELL_CLASS_SYNDROME, 32'hc0 + ctx, 32'h10 + ctx, claimed_source,
                        next_round[ctx], payload, salt);
        next_round[ctx] = next_round[ctx] + 1;
        w = f;
        expected[ctx].push_back(w);
        partner_queue.push_back(f);
    endtask

    task automatic dump(input string what);
        $display("DUMP %s t=%0t corrections=%0d partner_q=%0d ingress acc/rej=%0d/%0d corr acc/rej=%0d/%0d disp_state=%0d sched_occ=%0d peer_v=%0d peer_r=%0d host_in_user v/r=%0d/%0d host_out_user v/r=%0d/%0d peer_send v/r=%0d/%0d st_b up=%0d fault=%h a_up=%0d",
                 what, $time, corrections, partner_queue.size(),
                 dut.inst_dynamic_service.ingress_accepted, dut.inst_dynamic_service.ingress_rejected,
                 dut.inst_dynamic_service.corrections_accepted, dut.inst_dynamic_service.corrections_rejected,
                 dut.inst_dynamic_service.inst_route_dispatcher.state,
                 dut.inst_dynamic_service.scheduler_route_occupancy[0],
                 peer_recv[0].tvalid, peer_recv[0].tready,
                 host_in_user[0].tvalid, host_in_user[0].tready,
                 host_out_user[0].tvalid, host_out_user[0].tready,
                 peer_send[0].tvalid, peer_send[0].tready, st_b[0].link_up, st_b[0].fault, st_a.link_up);
        $display("DUMP2 validator_state=%0d validation_active=%0d drain=%0d start_fence=%0d capture_allowed=%b raw_v/r=%0d/%0d cut_ready=%b frame_idle=%0d corr_m v/r=%0d/%0d merge v/r=%0d/%0d corr_in v/r=%0d/%0d",
                 dut.inst_dynamic_service.inst_correction_validator.state,
                 dut.inst_dynamic_service.correction_ownership.validation_active,
                 dut.inst_dynamic_service.correction_return_drain_active,
                 dut.inst_dynamic_service.correction_start_fence,
                 dut.inst_dynamic_service.return_capture_allowed,
                 dut.inst_dynamic_service.return_raw_valid[0], dut.inst_dynamic_service.return_raw_ready[0],
                 dut.inst_dynamic_service.return_cut_ready,
                 dut.inst_dynamic_service.frame_idle,
                 dut.inst_dynamic_service.correction_m_valid, dut.inst_dynamic_service.correction_m_ready,
                 dut.inst_dynamic_service.correction_merge_valid, dut.inst_dynamic_service.correction_merge_ready,
                 dut.inst_dynamic_service.correction_input_valid, dut.inst_dynamic_service.correction_s_ready);
        $display("DUMP3 sched s_v/r=%0d/%0d in_route=%0d shared=%0d cap=%b occ=%0d,%0d,%0d,%0d limit=%0d,%0d,%0d,%0d capture=%0d drop=%0d bypass=%0d out_active=%0d sched_tv=%0d sched_tr=%0d adm_occ=%0d,%0d,%0d,%0d",
                 dut.inst_dynamic_service.inst_record_scheduler.s_tvalid,
                 dut.inst_dynamic_service.inst_record_scheduler.s_tready,
                 dut.inst_dynamic_service.inst_record_scheduler.input_route,
                 dut.inst_dynamic_service.inst_record_scheduler.input_shared,
                 dut.inst_dynamic_service.inst_record_scheduler.route_has_capacity,
                 dut.inst_dynamic_service.inst_record_scheduler.total_occupancy[0],
                 dut.inst_dynamic_service.inst_record_scheduler.total_occupancy[1],
                 dut.inst_dynamic_service.inst_record_scheduler.total_occupancy[2],
                 dut.inst_dynamic_service.inst_record_scheduler.total_occupancy[3],
                 dut.inst_dynamic_service.inst_record_scheduler.admission_limit[0],
                 dut.inst_dynamic_service.inst_record_scheduler.admission_limit[1],
                 dut.inst_dynamic_service.inst_record_scheduler.admission_limit[2],
                 dut.inst_dynamic_service.inst_record_scheduler.admission_limit[3],
                 dut.inst_dynamic_service.inst_record_scheduler.capture_active,
                 dut.inst_dynamic_service.inst_record_scheduler.drop_active,
                 dut.inst_dynamic_service.inst_record_scheduler.bypass_active,
                 dut.inst_dynamic_service.inst_record_scheduler.output_active[0],
                 dut.inst_dynamic_service.inst_record_scheduler.scheduler_tvalid[0],
                 dut.inst_dynamic_service.inst_record_scheduler.scheduler_tready[0],
                 dut.inst_dynamic_service.admission_route_occupancy[0],
                 dut.inst_dynamic_service.admission_route_occupancy[1],
                 dut.inst_dynamic_service.admission_route_occupancy[2],
                 dut.inst_dynamic_service.admission_route_occupancy[3]);
    endtask

    task automatic wait_queue(input string what);
        int t;
        t = 0;
        while (partner_queue.size() > 8) begin
            @(posedge aclk);
            t++;
            if (t > 500000) begin
                dump(what);
                $fatal(1, "partner queue stuck (%s)", what);
            end
        end
    endtask

    task automatic wait_corrections(input string what, input int n);
        int t;
        t = 0;
        while (corrections < n) begin
            @(posedge aclk);
            t++;
            if (t > 2000000) begin
                $display("timeout %s: corrections %0d/%0d, ingress accepted %0d rejected %0d, corrections accepted %0d rejected %0d",
                         what, corrections, n, dut.inst_dynamic_service.ingress_accepted,
                         dut.inst_dynamic_service.ingress_rejected,
                         dut.inst_dynamic_service.corrections_accepted,
                         dut.inst_dynamic_service.corrections_rejected);
                $fatal(1, "timeout (%s)", what);
            end
        end
    endtask

    task automatic wait_link(input int unsigned min_epoch);
        int t;
        t = 0;
        while (!(st_a.link_up && st_b[0].link_up && st_b[0].epoch >= min_epoch)) begin
            @(posedge aclk);
            t++;
            if (t > 400000) $fatal(1, "timeout waiting for link epoch %0d", min_epoch);
        end
    endtask

    task automatic expect_quiet(input string what, input int cycles);
        int before_partner, before_host;
        before_partner = corrections + unexpected_corrections;
        before_host = host_corrections;
        repeat (cycles) @(posedge aclk);
        if (corrections + unexpected_corrections != before_partner || host_corrections != before_host) begin
            $display("ERROR %s: unexpected correction", what);
            errors++;
        end
    endtask

    logic [63:0] rejected_before;
    int total;

    // Every rejected record is reported with its reason.
    always @(posedge aclk)
        if (dut.inst_dynamic_service.dispatcher_error_valid)
            $display("REJECT t=%0t code=%h capability=%h observed=%h expected=%h",
                     $time, dut.inst_dynamic_service.dispatcher_error_code,
                     dut.inst_dynamic_service.dispatcher_error_capability,
                     dut.inst_dynamic_service.dispatcher_error_observed,
                     dut.inst_dynamic_service.dispatcher_error_expected);

    initial begin
        control.araddr = '0; control.arprot = '0; control.arqos = '0; control.arregion = '0;
        control.arvalid = 1'b0; control.awaddr = '0; control.awprot = '0; control.awqos = '0;
        control.awregion = '0; control.awvalid = 1'b0; control.bready = 1'b0; control.rready = 1'b0;
        control.wdata = '0; control.wstrb = '0; control.wvalid = 1'b0;
        for (int c = 0; c < CONTEXTS; c++) next_round[c] = 0;

        repeat (20) @(posedge init_clk);
        sys_reset = 1'b0;
        @(negedge aclk);
        aresetn = 1'b1;
        wait_link(1);
        read64(PEER_REGS, value);
        if (value[31:0] != PEER_ENDPOINT || value[47:32] != 16'(PEER_INTERFACE_VERSION))
            $fatal(1, "peer identity register %h", value);
        // Unused offsets next to the registers read as zero without an error
        // (read64 fails on an error response); the access counters count
        // every control transaction the block receives.
        read64(PEER_REGS + 64'h088, counter_before);
        read64(PEER_REGS + 64'h098, value);
        if (value != 0) $fatal(1, "unused peer offset 0x098 reads %h", value);
        read64(PEER_REGS + 64'h7f8, value);
        if (value != 0) $fatal(1, "unused peer offset 0x7f8 reads %h", value);
        read64(PEER_REGS + 64'h088, value);
        if (value != counter_before + 3)
            $fatal(1, "peer control reads %0d after %0d", value, counter_before);
        $display("PHASE link epoch=%0d", st_b[0].epoch);

        // Admission: routes first, then peer ingress. A record sent before
        // the endpoint is enabled is held, not dispatched.
        set_service_state(DECODER_ENDPOINT, 1'b0);
        set_scheduler(DECODER_ENDPOINT);
        set_service_state(DECODER_ENDPOINT, 1'b1);
        partner_record(0, PEER_ENDPOINT);
        repeat (4000) @(posedge aclk);
        if (dut.ingress_records != 0 || dut.ingress_held_cycles == 0)
            $fatal(1, "peer record passed before admission");
        for (int c = 0; c < CONTEXTS; c++)
            install_route(32'hc0 + c, 32'h10 + c, PEER_ENDPOINT, PEER_ENDPOINT, 0);
        peer_ingress_enable(1'b1);
        wait_corrections("first record", 1);
        $display("PHASE admission held=%0d", dut.ingress_held_cycles);

        // Several contexts interleaved over one peer endpoint; producers may
        // claim any source endpoint.
        total = 1;
        for (int n = 0; n < 400; n++) begin
            rng = lfsr(rng);
            partner_record(rng % CONTEXTS, rng[20] ? PEER_ENDPOINT : 32'h0000_0020);
            total++;
            wait_queue("traffic");
        end
        wait_corrections("multi-context", total);
        $display("PHASE multi-context corrections=%0d", corrections);

        // A host-only context replaces context 3: host records keep the host
        // return; the peer can neither use the host context nor an
        // unadmitted one.
        remove_route(32'hc3);
        install_route(32'hd0, 32'h20, HOST_ENDPOINT, HOST_ENDPOINT, 0);
        for (int n = 0; n < 10; n++) begin
            frame_t h;
            salt = salt + 1;
            h = make_record(QSHELL_CLASS_SYNDROME, 32'hd0, 32'h20, HOST_ENDPOINT, n, 64 * n, salt);
            while (host_expected.size() >= WINDOW) @(posedge aclk);
            host_expected.push_back(h);
            host_queue.push_back(h);
            rng = lfsr(rng);
            partner_record(rng % 3, PEER_ENDPOINT);
            total++;
        end
        wait_corrections("host and peer", total);
        wait (host_expected.size() == 0);
        rejected_before = dut.inst_dynamic_service.ingress_rejected;
        begin
            frame_t f;
            salt = salt + 1;
            f = make_record(QSHELL_CLASS_SYNDROME, 32'hc9, 32'h99, PEER_ENDPOINT, 0, 16, salt);
            partner_queue.push_back(f);
            salt = salt + 1;
            f = make_record(QSHELL_CLASS_SYNDROME, 32'hd0, 32'h20, HOST_ENDPOINT, 10, 16, salt);
            partner_queue.push_back(f);
            salt = salt + 1;
            f = make_record(QSHELL_CLASS_SYNDROME, 32'hc3, 32'h13, PEER_ENDPOINT, next_round[3], 16, salt);
            partner_queue.push_back(f);
        end
        expect_quiet("authorization", 6000);
        if (dut.inst_dynamic_service.ingress_rejected != rejected_before + 3) begin
            $display("ERROR authorization: rejected %0d, expected %0d",
                     dut.inst_dynamic_service.ingress_rejected, rejected_before + 3);
            errors++;
        end
        $display("PHASE authorization host=%0d rejected=%0d", host_corrections,
                 dut.inst_dynamic_service.ingress_rejected - rejected_before);
        remove_route(32'hd0);
        install_route(32'hc3, 32'h13, PEER_ENDPOINT, PEER_ENDPOINT, next_round[3]);

        // Maximum backpressure: with peer ingress closed the partner offers
        // full windows of maximum-size records, more than the link and the
        // receive buffers hold, so flow control must pause it losslessly.
        peer_ingress_enable(1'b0);
        for (int c = 0; c < CONTEXTS; c++)
            for (int k = 0; k < WINDOW; k++) begin
                partner_record(c, PEER_ENDPOINT, 4160 - 48);
                total++;
            end
        repeat (40000) @(posedge aclk);
        if (!st_b[0].link_up || st_b[0].fault != 0 || st_b[0].pause_requests == 0 ||
            st_b[0].rx_buffer_high_water >= st_b[0].rx_buffer_capacity) begin
            $display("ERROR backpressure: up=%0d fault=%h pauses=%0d high_water=%0d",
                     st_b[0].link_up, st_b[0].fault, st_b[0].pause_requests, st_b[0].rx_buffer_high_water);
            errors++;
        end
        $display("PHASE backpressure pauses=%0d pause_cycles=%0d high_water=%0d/%0d held=%0d",
                 st_b[0].pause_requests, st_b[0].pause_cycles, st_b[0].rx_buffer_high_water,
                 st_b[0].rx_buffer_capacity, dut.ingress_held_cycles);
        peer_ingress_enable(1'b1);
        wait_corrections("after backpressure", total);

        // Decoder stall with full windows queued in QShell.
        @(negedge aclk);
        decoder_stall = 1'b1;
        for (int c = 0; c < CONTEXTS; c++)
            for (int k = 0; k < WINDOW; k++) begin
                partner_record(c, PEER_ENDPOINT);
                total++;
            end
        repeat (40000) @(posedge aclk);
        @(negedge aclk);
        decoder_stall = 1'b0;
        wait_corrections("after decoder stall", total);
        $display("PHASE stall corrections=%0d rejected=%0d", corrections,
                 dut.inst_dynamic_service.ingress_rejected);

        // Cable cut with traffic in flight. Lost records are re-sent after
        // re-admission; delivered corrections stay byte-exact.
        for (int n = 0; n < 40; n++) begin
            rng = lfsr(rng);
            partner_record(rng % CONTEXTS, PEER_ENDPOINT);
        end
        repeat (300) @(posedge aclk);
        @(negedge aclk);
        cable_cut = 1'b1;
        repeat (2000) @(posedge aclk);
        partner_queue.delete();
        @(negedge aclk);
        cable_cut = 1'b0;
        wait_link(2);
        repeat (2000) @(posedge aclk);
        // Re-admission: the host rebinds each context at the partner's next
        // round; records lost with the epoch are dropped from the
        // expectation.
        peer_ingress_enable(1'b0);
        for (int c = 0; c < CONTEXTS; c++) begin
            expected[c].delete();
            remove_route(32'hc0 + c);
            install_route(32'hc0 + c, 32'h10 + c, PEER_ENDPOINT, PEER_ENDPOINT, next_round[c]);
        end
        peer_ingress_enable(1'b1);
        total = corrections;
        for (int n = 0; n < 200; n++) begin
            rng = lfsr(rng);
            partner_record(rng % CONTEXTS, PEER_ENDPOINT);
            total++;
            wait_queue("traffic");
        end
        wait_corrections("after reconnect", total);
        $display("PHASE reconnect epoch=%0d corrections=%0d egress_discarded=%0d last_fault=%h",
                 st_b[0].epoch, corrections, dut.egress_discarded_records, st_b[0].last_fault);

        repeat (2000) @(posedge aclk);
        for (int c = 0; c < CONTEXTS; c++)
            if (expected[c].size() != 0) begin
                $display("ERROR context %0d: %0d corrections missing", c, expected[c].size());
                errors++;
            end
        $display("SUMMARY corrections=%0d host=%0d ingress_records=%0d egress_records=%0d",
                 corrections, host_corrections, dut.ingress_records, dut.egress_records);
        if (errors != 0)
            $fatal(1, "qshell_peer_path_tb FAILED with %0d errors", errors);
        $display("PASS qshell_peer_path_tb");
        $finish;
    end

    initial begin
        #40ms;
        $fatal(1, "global timeout");
    end
endmodule
