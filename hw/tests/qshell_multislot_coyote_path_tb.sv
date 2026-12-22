`timescale 1ns / 1ps

import lynxTypes::*;

// Multi-slot host path: QShell with three application regions, each behind
// Coyote's real per-application host-stream wrapper modules, fed by a model
// of the shell's host DMA. The host issues every descriptor on gateway
// vFPGA 0, as `qshell mixed-replay --packed-return` does: one aggregate
// destination-0 write, then one read per record. QShell routes the records to
// all three regions and returns the corrections packed into the one write.
//
// Without QSHELL_TEST_FORWARD the wrappers use Coyote's per-vFPGA credits
// (local_credits_host_rd/wr), which only pass data for their own vFPGA's
// descriptors; with it they use the uncredited forwarding modules.
module tb;
    `include "qshell_abi_generated.svh"

    localparam int ROUNDS = 4;
    localparam int WAIT_CYCLES = 20000;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    AXI4S shell_in[N_REGIONS](aclk, aresetn);   // shell host DMA -> QShell
    AXI4S slot_in[N_REGIONS](aclk, aresetn);    // QShell -> application wrapper
    AXI4S slot_out[N_REGIONS](aclk, aresetn);   // application wrapper -> QShell
    AXI4S shell_out[N_REGIONS](aclk, aresetn);  // QShell -> shell host DMA
    logic [N_REGIONS-1:0] slot_decoupled = '0;
    logic [511:0] command;
    logic [63:0] value;

    qshell_dynamic_service #(.PACKED_HOST_RETURN_CAPABLE(1'b1)) dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(shell_in),
        .m_axis_host_in(slot_in),
        .s_axis_host_out(slot_out),
        .m_axis_host_out(shell_out),
        .s_slot_decoupled(slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    // Host memory and per-vFPGA DMA completion counters.
    logic [7:0] host_mem [longint];
    int reads_done [N_REGIONS];
    int writes_done [N_REGIONS];
    initial for (int k = 0; k < N_REGIONS; k++) begin
        reads_done[k] = 0;
        writes_done[k] = 0;
    end

    for (genvar k = 0; k < N_REGIONS; k++) begin : slot
        metaIntf #(.STYPE(req_t)) host_rd(aclk, aresetn);
        metaIntf #(.STYPE(req_t)) host_wr(aclk, aresetn);
        metaIntf #(.STYPE(req_t)) dma_rd(aclk, aresetn);
        metaIntf #(.STYPE(req_t)) dma_wr(aclk, aresetn);
        AXI4SR app_in[1](aclk, aresetn);
        AXI4SR app_out[1](aclk, aresetn);

`ifdef QSHELL_TEST_FORWARD
        local_forward_host_rd #(.N_DESTS(1)) wrapper_rd (
            .s_req(host_rd), .m_req(dma_rd), .s_axis(slot_in[k]),
            .m_axis(app_in), .aclk(aclk), .aresetn(aresetn));
        local_forward_host_wr #(.N_DESTS(1)) wrapper_wr (
            .s_req(host_wr), .m_req(dma_wr), .s_axis(app_out),
            .m_axis(slot_out[k]), .aclk(aclk), .aresetn(aresetn));
`else
        local_credits_host_rd #(.N_DESTS(1)) wrapper_rd (
            .s_req(host_rd), .m_req(dma_rd), .s_axis(slot_in[k]),
            .m_axis(app_in), .aclk(aclk), .aresetn(aresetn));
        local_credits_host_wr #(.N_DESTS(1)) wrapper_wr (
            .s_req(host_wr), .m_req(dma_wr), .s_axis(app_out),
            .m_axis(slot_out[k]), .aclk(aclk), .aresetn(aresetn));
`endif

        qshell_loopback_service application (
            .aclk(aclk), .aresetn(aresetn),
            .s_tdata(app_in[0].tdata), .s_tkeep(app_in[0].tkeep),
            .s_tlast(app_in[0].tlast), .s_tvalid(app_in[0].tvalid),
            .s_tready(app_in[0].tready),
            .m_tdata(app_out[0].tdata), .m_tkeep(app_out[0].tkeep),
            .m_tlast(app_out[0].tlast), .m_tvalid(app_out[0].tvalid),
            .m_tready(app_out[0].tready));
        assign app_out[0].tid = '0;

        // Shell read engine for this vFPGA: one host-stream packet per
        // (PMTU-parsed) read request, delivered on this region's stream.
        initial begin : h2c
            req_t request;
            int beats;
            dma_rd.ready = 1'b0;
            shell_in[k].tvalid = 1'b0;
            shell_in[k].tdata = '0;
            shell_in[k].tkeep = '0;
            shell_in[k].tlast = 1'b0;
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
                    shell_in[k].tdata = '0;
                    shell_in[k].tkeep = '0;
                    for (int lane = 0; lane < 64; lane++)
                        if (beat * 64 + lane < int'(request.len)) begin
                            shell_in[k].tdata[lane * 8 +: 8] =
                                host_mem[longint'(request.vaddr) + beat * 64 + lane];
                            shell_in[k].tkeep[lane] = 1'b1;
                        end
                    shell_in[k].tlast = beat == beats - 1;
                    shell_in[k].tvalid = 1'b1;
                    while (!shell_in[k].tready) @(negedge aclk);
                    @(posedge aclk);
                    @(negedge aclk);
                end
                shell_in[k].tvalid = 1'b0;
                shell_in[k].tlast = 1'b0;
                reads_done[k]++;
            end
        end

        // Shell write engine for this vFPGA: drains this region's output
        // stream only while one of its write requests is being served.
        initial begin : c2h
            req_t request;
            int beats;
            dma_wr.ready = 1'b0;
            shell_out[k].tready = 1'b0;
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
                    shell_out[k].tready = 1'b1;
                    while (!shell_out[k].tvalid) @(negedge aclk);
                    for (int lane = 0; lane < 64; lane++)
                        if (beat * 64 + lane < int'(request.len) &&
                            shell_out[k].tkeep[lane])
                            host_mem[longint'(request.vaddr) + beat * 64 + lane] =
                                shell_out[k].tdata[lane * 8 +: 8];
                    @(posedge aclk);
                    @(negedge aclk);
                    shell_out[k].tready = 1'b0;
                end
                writes_done[k]++;
            end
        end

        initial begin
            host_rd.valid = 1'b0;
            host_wr.valid = 1'b0;
            host_rd.data = '0;
            host_wr.data = '0;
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
                                 input logic [31:0] decoder_endpoint,
                                 input logic [31:0] request_id);
        initialize_command(16'd1, request_id, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'd100;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = decoder_endpoint;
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

    // One syndrome record (header and payload) in host memory.
    task automatic write_record(input longint address, input int payload_bytes,
                                input logic [31:0] capability,
                                input logic [31:0] context_id,
                                input logic [31:0] round_id);
        for (int i = 0; i < QSHELL_HEADER_BYTES; i++) host_mem[address + i] = 8'h00;
        put32(address + 0, QSHELL_MAGIC);
        host_mem[address + 4] = 8'(QSHELL_ABI_VERSION);
        host_mem[address + 5] = QSHELL_CLASS_SYNDROME;
        host_mem[address + 6] = QSHELL_FLAG_END_OF_ROUND[7:0];
        host_mem[address + 8] = 8'(QSHELL_HEADER_BYTES);
        put32(address + 12, 32'(payload_bytes));
        put32(address + 16, context_id);
        put32(address + 20, round_id);
        put32(address + 24, QSHELL_SCHEMA_OPAQUE_LOOPBACK);
        put32(address + 28, 32'd100);
        put32(address + 36, capability);
        for (int i = 0; i < payload_bytes; i++)
            host_mem[address + QSHELL_HEADER_BYTES + i] =
                8'(capability * 7 + round_id * 13 + i * 31);
    endtask

    task automatic post_request(input int k, input bit write, input longint address,
                                input int length);
        req_t request;
        request = '0;
        request.opcode = write ? 5'd2 : 5'd1;
        request.strm = 2'd1;
        request.vfid = N_REGIONS_BITS'(k);
        request.dest = '0;
        request.last = 1'b1;
        request.host = 1'b1;
        request.vaddr = VADDR_BITS'(address);
        request.len = LEN_BITS'(length);
        @(negedge aclk);
        if (write) begin
            slot[0].host_wr.data = request;
            slot[0].host_wr.valid = 1'b1;
            while (!slot[0].host_wr.ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            slot[0].host_wr.valid = 1'b0;
        end else begin
            slot[0].host_rd.data = request;
            slot[0].host_rd.valid = 1'b1;
            while (!slot[0].host_rd.ready) @(negedge aclk);
            @(posedge aclk);
            @(negedge aclk);
            slot[0].host_rd.valid = 1'b0;
        end
    endtask

    task automatic report_stall(input int round);
        $display("MULTISLOT_HOST_PATH stall round=%0d reads_done=%0d writes_done=%0d ingress=%0d corrections=%0d/%0d",
            round, reads_done[0], writes_done[0], dut.ingress_accepted,
            dut.corrections_accepted, dut.corrections_rejected);
        $display("MULTISLOT_HOST_PATH slot_in valid=%b%b%b ready=%b%b%b slot_out valid=%b%b%b ready=%b%b%b",
            slot_in[2].tvalid, slot_in[1].tvalid, slot_in[0].tvalid,
            slot_in[2].tready, slot_in[1].tready, slot_in[0].tready,
            slot_out[2].tvalid, slot_out[1].tvalid, slot_out[0].tvalid,
            slot_out[2].tready, slot_out[1].tready, slot_out[0].tready);
        $display("MULTISLOT_HOST_PATH last correction error code=%h capability=%0d observed=%h expected=%h",
            dut.correction_error_code, dut.correction_error_capability,
            dut.correction_error_observed, dut.correction_error_expected);
    endtask

    int payload_bytes [N_REGIONS] = '{5, 64, 64};
    logic [31:0] capability [N_REGIONS] = '{32'd301, 32'd302, 32'd303};
    logic [31:0] context_id [N_REGIONS] = '{32'd401, 32'd402, 32'd403};

    initial begin
        int total, waited, offset, found, length;
        int seen [N_REGIONS];
        longint source [N_REGIONS];
        longint receive;
        logic [31:0] got_capability;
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
        repeat (4) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;
        repeat (8) @(posedge aclk);

        // Endpoints bind to the first unbound slot: endpoint k+1 -> slot k.
        for (int k = 0; k < N_REGIONS; k++) set_service(32'(k + 1), 32'h10 + k);
        repeat (8) @(posedge aclk);
        for (int k = 0; k < N_REGIONS; k++)
            if (dut.service_endpoint_id[k] != 32'(k + 1) || !dut.service_available[k])
                $fatal(1, "slot %0d not bound to endpoint %0d", k, k + 1);
        for (int k = 0; k < N_REGIONS; k++)
            install_route(capability[k], context_id[k], 32'(k + 1), 32'h20 + k);

        for (int round = 0; round < ROUNDS; round++) begin
            total = 0;
            for (int k = 0; k < N_REGIONS; k++) begin
                source[k] = 64'h1000_0000 + k * 64'h1000 + round * 64'h10000;
                write_record(source[k], payload_bytes[k], capability[k],
                             context_id[k], 32'(round));
                total += ((QSHELL_HEADER_BYTES + payload_bytes[k] + 63) / 64) * 64;
            end
            receive = 64'h2000_0000 + round * 64'h1000;
            for (int i = 0; i < total; i++) host_mem[receive + i] = 8'ha5;

            // As the host tool: aggregate write first, then one read per
            // record, all on gateway vFPGA 0.
            post_request(0, 1'b1, receive, total);
            for (int k = 0; k < N_REGIONS; k++)
                post_request(0, 1'b0, source[k], QSHELL_HEADER_BYTES + payload_bytes[k]);

            waited = 0;
            while (writes_done[0] != round + 1 && waited < WAIT_CYCLES) begin
                @(posedge aclk);
                waited++;
            end
            if (writes_done[0] != round + 1) begin
                report_stall(round);
                if (!$test$plusargs("EXPECT_STALL"))
                    $fatal(1, "packed host-return write did not complete");
                $display("qshell_multislot_coyote_path_tb: stalled as expected");
                $finish;
                break;
            end
            if (reads_done[0] != (round + 1) * N_REGIONS)
                $fatal(1, "read requests not all served: %0d", reads_done[0]);

            for (int k = 0; k < N_REGIONS; k++) seen[k] = 0;
            offset = 0;
            while (offset < total) begin
                if (get32(receive + offset) != QSHELL_MAGIC ||
                    host_mem[receive + offset + 5] != QSHELL_CLASS_CORRECTION)
                    $fatal(1, "round %0d: no correction header at offset %0d", round, offset);
                length = int'(get32(receive + offset + 12));
                got_capability = get32(receive + offset + 36);
                found = -1;
                for (int k = 0; k < N_REGIONS; k++)
                    if (capability[k] == got_capability) found = k;
                if (found < 0 || seen[found] != 0 || length != payload_bytes[found] ||
                    get32(receive + offset + 16) != context_id[found] ||
                    get32(receive + offset + 20) != 32'(round))
                    $fatal(1, "round %0d: unexpected correction at offset %0d", round, offset);
                for (int i = 0; i < length; i++)
                    if (host_mem[receive + offset + QSHELL_HEADER_BYTES + i] !=
                        host_mem[source[found] + QSHELL_HEADER_BYTES + i])
                        $fatal(1, "round %0d slot %0d: payload byte %0d differs", round, found, i);
                seen[found] = 1;
                offset += ((QSHELL_HEADER_BYTES + length + 63) / 64) * 64;
            end
            for (int k = 0; k < N_REGIONS; k++)
                if (seen[k] != 1) $fatal(1, "round %0d: slot %0d correction missing", round, k);
            $display("MULTISLOT_HOST_PATH round=%0d corrections=%0d bytes=%0d PASS",
                round, N_REGIONS, total);
        end
        if (writes_done[0] == ROUNDS) begin
            if ($test$plusargs("EXPECT_STALL"))
                $fatal(1, "expected the credited wrappers to stall");
            $display("qshell_multislot_coyote_path_tb: PASS");
        end
        $finish;
    end

    initial begin
        #5000000;
        $fatal(1, "qshell_multislot_coyote_path_tb timeout");
    end
endmodule
