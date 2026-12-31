`timescale 1ns / 1ps

import lynxTypes::*;

// Single-region host path with legacy (unpacked) host return: QShell with one
// application region behind Coyote's real host-stream wrapper modules, fed by
// a model of the shell's host DMA. As `qshell replay` does, the host posts one
// write (exact correction length) and one read (the syndrome record) per
// round on vFPGA 0, whose wrapper is the application's own.
//
// Without QSHELL_TEST_FORWARD the wrapper uses Coyote's per-vFPGA credits
// (local_credits_host_rd/wr); with it, the uncredited forwarding modules, so
// QShell's own ready/valid is the only flow control. The application and the
// shell's write engine stall at random, and half the rounds post the read
// before the write. Every correction must arrive byte-exact. The cycles from
// the first accepted request beat to the last accepted correction beat are
// reported per round (not checked).
module tb;
    `include "qshell_abi_generated.svh"

    localparam int ROUNDS = 24;
    localparam int WAIT_CYCLES = 20000;
    localparam int PAYLOAD_BYTES = 180;  // d9-sized: a 228-byte record, 4 beats

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;
    int cycle = 0;
    always @(posedge aclk) cycle++;

    AXI4L control(aclk, aresetn);
    AXI4S shell_in[1](aclk, aresetn);   // shell host DMA -> QShell
    AXI4S slot_in[1](aclk, aresetn);    // QShell -> application wrapper
    AXI4S slot_out[1](aclk, aresetn);   // application wrapper -> QShell
    AXI4S shell_out[1](aclk, aresetn);  // QShell -> shell host DMA
    logic [0:0] slot_decoupled = '0;
    logic [511:0] command;
    logic [63:0] value;

    qshell_dynamic_service dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(shell_in),
        .m_axis_host_in(slot_in),
        .s_axis_host_out(slot_out),
        .m_axis_host_out(shell_out),
        .s_slot_decoupled(slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    logic [7:0] host_mem [longint];
    int reads_done = 0, writes_done = 0;
    int first_in_cycle = -1, last_out_cycle = -1;
    int slot_in_cycle = -1, app_in_cycle = -1, app_out_cycle = -1, slot_out_cycle = -1;
    int app_stall_cycles = 0, drain_stall_cycles = 0;
    logic app_stall = 1'b0, drain_stall = 1'b0;
    // +stall_pct=0 measures the unstalled path (no backpressure check then).
    int stall_pct = 30;
    initial void'($value$plusargs("stall_pct=%d", stall_pct));
    always @(posedge aclk) begin
        app_stall <= $urandom_range(99) < stall_pct;
        drain_stall <= $urandom_range(99) < stall_pct;
        if (shell_in[0].tvalid && shell_in[0].tready && first_in_cycle < 0)
            first_in_cycle <= cycle;
        if (shell_out[0].tvalid && shell_out[0].tready && shell_out[0].tlast)
            last_out_cycle <= cycle;
        // First beat of the round at each wrapper boundary.
        if (slot_in[0].tvalid && slot_in[0].tready && slot_in_cycle < 0)
            slot_in_cycle <= cycle;
        if (app_in[0].tvalid && app_in[0].tready && app_in_cycle < 0)
            app_in_cycle <= cycle;
        if (app_out[0].tvalid && app_out[0].tready && app_out_cycle < 0)
            app_out_cycle <= cycle;
        if (slot_out[0].tvalid && slot_out[0].tready && slot_out_cycle < 0)
            slot_out_cycle <= cycle;
    end

    metaIntf #(.STYPE(req_t)) host_rd(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) host_wr(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) dma_rd(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) dma_wr(aclk, aresetn);
    AXI4SR app_in[1](aclk, aresetn);
    AXI4SR app_out[1](aclk, aresetn);

`ifdef QSHELL_TEST_FORWARD
    local_forward_host_rd #(.N_DESTS(1)) wrapper_rd (
        .s_req(host_rd), .m_req(dma_rd), .s_axis(slot_in[0]),
        .m_axis(app_in), .aclk(aclk), .aresetn(aresetn));
    local_forward_host_wr #(.N_DESTS(1)) wrapper_wr (
        .s_req(host_wr), .m_req(dma_wr), .s_axis(app_out),
        .m_axis(slot_out[0]), .aclk(aclk), .aresetn(aresetn));
`else
    local_credits_host_rd #(.N_DESTS(1)) wrapper_rd (
        .s_req(host_rd), .m_req(dma_rd), .s_axis(slot_in[0]),
        .m_axis(app_in), .aclk(aclk), .aresetn(aresetn));
    local_credits_host_wr #(.N_DESTS(1)) wrapper_wr (
        .s_req(host_wr), .m_req(dma_wr), .s_axis(app_out),
        .m_axis(slot_out[0]), .aclk(aclk), .aresetn(aresetn));
`endif

    // The application accepts input only when it is not stalling.
    logic app_s_tready;
    qshell_loopback_service application (
        .aclk(aclk), .aresetn(aresetn),
        .s_tdata(app_in[0].tdata), .s_tkeep(app_in[0].tkeep),
        .s_tlast(app_in[0].tlast), .s_tvalid(app_in[0].tvalid && !app_stall),
        .s_tready(app_s_tready),
        .m_tdata(app_out[0].tdata), .m_tkeep(app_out[0].tkeep),
        .m_tlast(app_out[0].tlast), .m_tvalid(app_out[0].tvalid),
        .m_tready(app_out[0].tready));
    assign app_in[0].tready = app_s_tready && !app_stall;
    assign app_out[0].tid = '0;
    always @(posedge aclk) if (app_in[0].tvalid && app_stall) app_stall_cycles++;

    // Shell read engine: one host-stream packet per (PMTU-parsed) request.
    initial begin : h2c
        req_t request;
        int beats;
        dma_rd.ready = 1'b0;
        shell_in[0].tvalid = 1'b0;
        shell_in[0].tdata = '0;
        shell_in[0].tkeep = '0;
        shell_in[0].tlast = 1'b0;
        wait (aresetn);
        forever begin
            @(negedge aclk);
            dma_rd.ready = 1'b1;
            while (!dma_rd.valid) @(negedge aclk);
            request = dma_rd.data;
            @(posedge aclk);
            @(negedge aclk);
            dma_rd.ready = 1'b0;
            beats = (int'(request.len) + 63) / 64;
            for (int beat = 0; beat < beats; beat++) begin
                shell_in[0].tdata = '0;
                shell_in[0].tkeep = '0;
                for (int lane = 0; lane < 64; lane++)
                    if (beat * 64 + lane < int'(request.len)) begin
                        shell_in[0].tdata[lane * 8 +: 8] =
                            host_mem[longint'(request.vaddr) + beat * 64 + lane];
                        shell_in[0].tkeep[lane] = 1'b1;
                    end
                shell_in[0].tlast = beat == beats - 1;
                shell_in[0].tvalid = 1'b1;
                while (!shell_in[0].tready) @(negedge aclk);
                @(posedge aclk);
                @(negedge aclk);
            end
            shell_in[0].tvalid = 1'b0;
            shell_in[0].tlast = 1'b0;
            reads_done++;
        end
    end

    // Shell write engine: drains the output stream only while one of its
    // write requests is being served, writing at most the requested length
    // (as the QDMA C2H path does), and stalls at random on any beat.
    initial begin : c2h
        req_t request;
        int beats;
        dma_wr.ready = 1'b0;
        shell_out[0].tready = 1'b0;
        wait (aresetn);
        forever begin
            @(negedge aclk);
            dma_wr.ready = 1'b1;
            while (!dma_wr.valid) @(negedge aclk);
            request = dma_wr.data;
            @(posedge aclk);
            @(negedge aclk);
            dma_wr.ready = 1'b0;
            beats = (int'(request.len) + 63) / 64;
            for (int beat = 0; beat < beats; beat++) begin
                shell_out[0].tready = !drain_stall;
                while (!(shell_out[0].tvalid && shell_out[0].tready)) begin
                    if (shell_out[0].tvalid) drain_stall_cycles++;
                    @(negedge aclk);
                    shell_out[0].tready = !drain_stall;
                end
                if (shell_out[0].tlast != (beat == beats - 1))
                    $fatal(1, "correction TLAST at beat %0d of a %0d-beat write", beat, beats);
                for (int lane = 0; lane < 64; lane++)
                    if (beat * 64 + lane < int'(request.len) &&
                        shell_out[0].tkeep[lane])
                        host_mem[longint'(request.vaddr) + beat * 64 + lane] =
                            shell_out[0].tdata[lane * 8 +: 8];
                @(posedge aclk);
                @(negedge aclk);
            end
            shell_out[0].tready = 1'b0;
            writes_done++;
        end
    end

    // ------------------------------------------------------------ control
    task automatic send_aw(input logic [63:0] address);
        @(negedge aclk);
        control.awaddr = address;
        control.awprot = 3'b000;
        control.awvalid = 1'b1;
        while (!control.awready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        control.awvalid = 1'b0;
    endtask

    task automatic send_w(input logic [63:0] data);
        @(negedge aclk);
        control.wdata = data;
        control.wstrb = 8'hff;
        control.wvalid = 1'b1;
        while (!control.wready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        control.wvalid = 1'b0;
    endtask

    task automatic write64(input logic [63:0] address, input logic [63:0] data);
        fork
            send_aw(address);
            send_w(data);
        join
        @(negedge aclk);
        control.bready = 1'b1;
        while (!control.bvalid) @(negedge aclk);
        if (control.bresp != 2'b00) $fatal(1, "write failed at %h", address);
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
        if (control.rresp != 2'b00) $fatal(1, "read failed at %h", address);
        data = control.rdata;
        @(posedge aclk);
        @(negedge aclk);
        control.rready = 1'b0;
    endtask

    task automatic initialize_command(input logic [15:0] opcode,
                                      input logic [31:0] request_id,
                                      input logic [15:0] body_bytes);
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
    endtask

    task automatic submit(input logic [15:0] bytes, input logic [31:0] request_id);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes);
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != 16'd0 || value[63:32] != request_id)
            $fatal(1, "command %h failed: %h", request_id, value);
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
    endtask

    task automatic set_service(input logic [31:0] endpoint, input logic [31:0] request_id);
        initialize_command(16'd16, request_id, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = 8'd1;
        command[168 +: 8] = 8'd0;
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES, request_id);
    endtask

    task automatic install_route(input logic [31:0] capability,
                                 input logic [31:0] context_id,
                                 input logic [31:0] request_id);
        initialize_command(16'd1, request_id, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'd100;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'd1;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = 32'd100;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 32'd0;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd0;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        submit(16 + QSHELL_INSTALL_ROUTE_BYTES, request_id);
    endtask

    // ------------------------------------------------------------ host
    task automatic put32(input longint address, input logic [31:0] word);
        for (int i = 0; i < 4; i++) host_mem[address + i] = word[i * 8 +: 8];
    endtask

    function automatic logic [31:0] get32(input longint address);
        logic [31:0] word;
        for (int i = 0; i < 4; i++) word[i * 8 +: 8] = host_mem[address + i];
        return word;
    endfunction

    task automatic write_record(input longint address, input logic [31:0] round_id);
        for (int i = 0; i < QSHELL_HEADER_BYTES; i++) host_mem[address + i] = 8'h00;
        put32(address + 0, QSHELL_MAGIC);
        host_mem[address + 4] = 8'(QSHELL_ABI_VERSION);
        host_mem[address + 5] = QSHELL_CLASS_SYNDROME;
        host_mem[address + 6] = QSHELL_FLAG_END_OF_ROUND[7:0];
        host_mem[address + 8] = 8'(QSHELL_HEADER_BYTES);
        put32(address + 12, 32'(PAYLOAD_BYTES));
        put32(address + 16, 32'd401);
        put32(address + 20, round_id);
        put32(address + 24, QSHELL_SCHEMA_OPAQUE_LOOPBACK);
        put32(address + 28, 32'd100);
        put32(address + 36, 32'd301);
        for (int i = 0; i < PAYLOAD_BYTES; i++)
            host_mem[address + QSHELL_HEADER_BYTES + i] = 8'(round_id * 13 + i * 31);
    endtask

    task automatic post_request(input bit write, input longint address, input int length);
        req_t request;
        request = '0;
        request.opcode = write ? 5'd2 : 5'd1;
        request.strm = 2'd1;
        request.vfid = '0;
        request.dest = '0;
        request.last = 1'b1;
        request.host = 1'b1;
        request.vaddr = VADDR_BITS'(address);
        request.len = LEN_BITS'(length);
        @(negedge aclk);
        if (write) begin
            host_wr.data = request;
            host_wr.valid = 1'b1;
            while (!host_wr.ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            host_wr.valid = 1'b0;
        end else begin
            host_rd.data = request;
            host_rd.valid = 1'b1;
            while (!host_rd.ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            host_rd.valid = 1'b0;
        end
    endtask

    initial begin
        int waited, length;
        longint source, receive;
        control.araddr = '0;
        control.arprot = '0;
        control.arqos = '0;
        control.arregion = '0;
        control.arvalid = 1'b0;
        control.awaddr = '0;
        control.awprot = '0;
        control.awqos = '0;
        control.awregion = '0;
        control.awvalid = 1'b0;
        control.bready = 1'b0;
        control.rready = 1'b0;
        control.wdata = '0;
        control.wstrb = '0;
        control.wvalid = 1'b0;
        host_rd.valid = 1'b0;
        host_wr.valid = 1'b0;
        host_rd.data = '0;
        host_wr.data = '0;
        repeat (4) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;
        repeat (8) @(posedge aclk);

        set_service(32'd1, 32'h10);
        repeat (8) @(posedge aclk);
        if (dut.service_endpoint_id[0] != 32'd1 || !dut.service_available[0])
            $fatal(1, "slot 0 not bound to endpoint 1");
        install_route(32'd301, 32'd401, 32'h20);

        length = QSHELL_HEADER_BYTES + PAYLOAD_BYTES;
        for (int round = 0; round < ROUNDS; round++) begin
            source = 64'h1000_0000 + round * 64'h1000;
            receive = 64'h2000_0000 + round * 64'h1000;
            write_record(source, 32'(round));
            for (int i = 0; i < 4 * 64; i++) host_mem[receive + i] = 8'ha5;
            first_in_cycle = -1;
            slot_in_cycle = -1;
            app_in_cycle = -1;
            app_out_cycle = -1;
            slot_out_cycle = -1;
            // The exact correction length, as `qshell replay` posts it; the
            // write first in even rounds, the read first in odd ones.
            if (round % 2 == 0) begin
                post_request(1'b1, receive, length);
                post_request(1'b0, source, length);
            end else begin
                post_request(1'b0, source, length);
                post_request(1'b1, receive, length);
            end
            waited = 0;
            while (writes_done != round + 1 && waited < WAIT_CYCLES) begin
                @(posedge aclk);
                waited++;
            end
            if (writes_done != round + 1 || reads_done != round + 1)
                $fatal(1, "round %0d stalled: reads %0d writes %0d", round, reads_done, writes_done);
            @(posedge aclk);
            if (get32(receive) != QSHELL_MAGIC ||
                host_mem[receive + 5] != QSHELL_CLASS_CORRECTION ||
                get32(receive + 12) != 32'(PAYLOAD_BYTES) ||
                get32(receive + 16) != 32'd401 || get32(receive + 20) != 32'(round) ||
                get32(receive + 36) != 32'd301)
                $fatal(1, "round %0d: unexpected correction header", round);
            for (int i = 0; i < PAYLOAD_BYTES; i++)
                if (host_mem[receive + QSHELL_HEADER_BYTES + i] !=
                    host_mem[source + QSHELL_HEADER_BYTES + i])
                    $fatal(1, "round %0d: payload byte %0d differs", round, i);
            for (int i = length; i < 4 * 64; i++)
                if (host_mem[receive + i] != 8'ha5)
                    $fatal(1, "round %0d: byte %0d past the correction was written", round, i);
            // cycles: first request beat into QShell to last correction beat
            // out; rd/wr: first beat through the wrapper's read (QShell to
            // application) and write (application to QShell) side.
            $display("SINGLE_REGION_HOST_PATH round=%0d order=%s cycles=%0d rd=%0d wr=%0d",
                round, round % 2 == 0 ? "write-first" : "read-first",
                last_out_cycle - first_in_cycle + 1, app_in_cycle - slot_in_cycle,
                slot_out_cycle - app_out_cycle);
        end
        if (stall_pct != 0 && (app_stall_cycles == 0 || drain_stall_cycles == 0))
            $fatal(1, "no backpressure exercised: application %0d, drain %0d",
                app_stall_cycles, drain_stall_cycles);
        $display("qshell_single_region_coyote_path_tb: PASS (application stalled %0d, drain stalled %0d cycles)",
            app_stall_cycles, drain_stall_cycles);
        $finish;
    end

    initial begin
        #5000000;
        $fatal(1, "qshell_single_region_coyote_path_tb timeout");
    end
endmodule
