`timescale 1ns / 1ps

import lynxTypes::*;

// Sliding-window decoding through the resident QShell service.
//
// The default run checks residual-syndrome forwarding with directed records.
// With +PEER the testbench instead serves an external peer process (see
// tools/windowed-decoding): the peer produces syndrome windows and runs the
// software decoder behind the decoder-slot interface, while syndrome routing,
// the residual hold/XOR, correction validation and the Pauli frame are the
// RTL under test. A peer run also returns the applied correction records
// the host receives, so it can serve as the reference of a hardware run.
// With one region (N_REGIONS=1, the single-region shell) the decoder is in
// slot 0 and only the peer run is available.
module tb;
    `include "qshell_abi_generated.svh"

`ifndef RESIDUAL_FORWARDING
    `define RESIDUAL_FORWARDING 1
`endif
    localparam bit FORWARDING_BUILT = `RESIDUAL_FORWARDING;

    import "DPI-C" function void peer_begin(input int kind);
    import "DPI-C" function void peer_put(input int value);
    import "DPI-C" function int peer_call();
    import "DPI-C" function int peer_kind();
    import "DPI-C" function int peer_get(input int index);

    localparam logic [31:0] CAPABILITY = 32'hcafe;
    localparam logic [31:0] CONTEXT = 32'h10;
    // A second stream whose frame context does not forward residuals.
    localparam logic [31:0] PLAIN_CAPABILITY = 32'hbeef;
    localparam logic [31:0] PLAIN_CONTEXT = 32'h11;
    localparam logic [31:0] PLAIN_SOURCE = 32'h21;
    localparam logic [31:0] PLAIN_DECODER = 32'h30;
    localparam logic [31:0] SOURCE = 32'h20;
    localparam logic [31:0] DECODER = 32'h40;
    // A peer decoder may name its own correction endpoint and window
    // request schema (+CORRECTION_ENDPOINT=<hex>, +SYNDROME_SCHEMA=<hex>).
    logic [31:0] CORRECTION = 32'h50;
    logic [31:0] SYNDROME_SCHEMA = 32'h7f01_0001;
    localparam int DECODER_SLOT = N_REGIONS - 1;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    AXI4S axis_host_in_shell[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_in_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_shell[N_REGIONS](aclk, aresetn);
    logic [N_REGIONS-1:0] slot_decoupled = '0;
    logic [511:0] command;
    logic [511:0] response;
    logic [63:0] value;
    logic [31:0] next_request_id = 32'h100;

`ifdef HELIOS_WINDOW_ADAPTER
    // The decoder slot is helios_qshell_window_adapter itself (Helios RTL),
    // cycle by cycle, instead of the pipe peer. Its streams replace the
    // testbench-driven user streams, which then stay unconnected.
    AXI4S axis_decoder_in[N_REGIONS](aclk, aresetn);
    AXI4S axis_decoder_out[N_REGIONS](aclk, aresetn);
    helios_qshell_window_adapter #(
        .GRID_WIDTH_X(6),
        .GRID_WIDTH_Z(2),
        .GRID_WIDTH_U(`HELIOS_WINDOW_LAYERS),
        .COMMIT_LAYERS(`HELIOS_COMMIT_LAYERS),
        .DATA_W(512)
    ) helios (
        .aclk(aclk),
        .aresetn(aresetn),
        .in_tdata(axis_decoder_in[DECODER_SLOT].tdata),
        .in_tkeep(axis_decoder_in[DECODER_SLOT].tkeep),
        .in_tlast(axis_decoder_in[DECODER_SLOT].tlast),
        .in_tvalid(axis_decoder_in[DECODER_SLOT].tvalid),
        .in_tready(axis_decoder_in[DECODER_SLOT].tready),
        .out_tdata(axis_decoder_out[DECODER_SLOT].tdata),
        .out_tkeep(axis_decoder_out[DECODER_SLOT].tkeep),
        .out_tlast(axis_decoder_out[DECODER_SLOT].tlast),
        .out_tvalid(axis_decoder_out[DECODER_SLOT].tvalid),
        .out_tready(axis_decoder_out[DECODER_SLOT].tready),
        .stage(),
        .native_response()
    );
    `define TB_DECODER_IN axis_decoder_in
    `define TB_DECODER_OUT axis_decoder_out
`else
    `define TB_DECODER_IN axis_host_in_user
    `define TB_DECODER_OUT axis_host_out_user
`endif

    qshell_dynamic_service #(.RESIDUAL_FORWARDING(FORWARDING_BUILT)) dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(axis_host_in_shell),
        .m_axis_host_in(`TB_DECODER_IN),
        .s_axis_host_out(`TB_DECODER_OUT),
        .m_axis_host_out(axis_host_out_shell),
        .s_slot_decoupled(slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    typedef byte unsigned bytes_t[$];

    // ------------------------------------------------------------------
    // Control mailbox
    // ------------------------------------------------------------------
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

    task automatic initialize_command(input logic [15:0] opcode,
                                      input logic [15:0] body_bytes);
        next_request_id++;
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = next_request_id;
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
    endtask

    task automatic submit(input logic [15:0] body_bytes,
                          input logic [15:0] expected_result);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | (16 + body_bytes));
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != expected_result || value[63:32] != next_request_id)
            $fatal(1, "command %0d response mismatch: %h",
                   command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16], value);
        for (int word = 0; word < 8; word++) begin
            read64(64'h180 + word * 8, value);
            response[word * 64 +: 64] = value;
        end
        write64(64'h020, 64'h8000_0000_0000_0000 | next_request_id);
    endtask

    task automatic set_service(input logic [31:0] endpoint);
        initialize_command(16'd16, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = 8'd1;
        submit(QSHELL_SET_SERVICE_STATE_BYTES, 16'd0);
    endtask

    // The scheduler policy of qshell windowed-replay: exclusive, one stream
    // of up to four records of up to 16 beats.
    task automatic configure_scheduler(input logic [31:0] endpoint);
        initialize_command(16'd16, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        submit(QSHELL_SET_SERVICE_STATE_BYTES, 16'd0);
        initialize_command(16'd18, QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = endpoint;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] = 8'd0;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = 32'd1;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 32'd4;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 32'd16;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 32'd1;
        submit(QSHELL_SERVICE_SCHEDULER_POLICY_BYTES, 16'd0);
    endtask

    task automatic install_route(input logic [31:0] capability,
                                 input logic [31:0] context_id);
        initialize_command(16'd1, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] =
            capability == PLAIN_CAPABILITY ? PLAIN_SOURCE : SOURCE;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] =
            capability == PLAIN_CAPABILITY ? PLAIN_DECODER : DECODER;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = CORRECTION;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = SYNDROME_SCHEMA;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
            QSHELL_SCHEMA_PAULI_FRAME_XOR;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 32'd0;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd4;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        submit(QSHELL_INSTALL_ROUTE_BYTES, 16'd0);
    endtask

    // Returns the frame generation.
    task automatic initialize_frame(input logic [31:0] context_id,
                                    input logic forwarding,
                                    input logic [15:0] expected_result,
                                    output logic [31:0] generation);
        initialize_command(16'd53, QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] = 16'd64;
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_FLAGS_LSB +: 16] = {15'd0, forwarding};
        submit(QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES, expected_result);
        generation = response[128 + QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32];
    endtask

    task automatic frame_key_command(input logic [15:0] opcode,
                                     input logic [31:0] context_id,
                                     input logic [31:0] generation);
        initialize_command(opcode, QSHELL_FRAME_CONTEXT_KEY_BYTES);
        command[128 +: 32] = context_id;
        command[160 +: 32] = generation;
        submit(QSHELL_FRAME_CONTEXT_KEY_BYTES, 16'd0);
    endtask

    task automatic read_frame_x(input logic [31:0] context_id,
                                input logic [31:0] generation,
                                output logic [63:0] x_value);
        initialize_command(16'd55, QSHELL_FRAME_WORD_REQUEST_BYTES);
        command[128 +: 32] = context_id;
        command[160 +: 32] = generation;
        submit(QSHELL_FRAME_WORD_REQUEST_BYTES, 16'd0);
        x_value = response[128 + QSHELL_FRAME_WORD_X_VALUE_LSB +: 64];
    endtask

    // ------------------------------------------------------------------
    // Records
    // ------------------------------------------------------------------
    function automatic void put32(ref bytes_t data, input int offset,
                                  input logic [31:0] field);
        for (int index = 0; index < 4; index++)
            data[offset + index] = field[index * 8 +: 8];
    endfunction

    function automatic void put64(ref bytes_t data, input int offset,
                                  input logic [63:0] field);
        for (int index = 0; index < 8; index++)
            data[offset + index] = field[index * 8 +: 8];
    endfunction

    function automatic bytes_t make_record(input logic [31:0] capability,
                                           input logic [31:0] context_id,
                                           input logic [31:0] record_sequence,
                                           input logic [7:0] record_class,
                                           input logic [15:0] flags,
                                           input logic [31:0] round_id,
                                           input logic [31:0] schema,
                                           input logic [31:0] source,
                                           input logic [31:0] destination,
                                           input logic [31:0] version,
                                           input int payload_bytes);
        bytes_t data;
        // Start empty: a simulator may keep the queue across loop calls.
        data = {};
        for (int index = 0; index < QSHELL_HEADER_BYTES + payload_bytes; index++)
            data.push_back(8'd0);
        put32(data, 0, QSHELL_MAGIC);
        data[4] = QSHELL_ABI_VERSION[7:0];
        data[5] = record_class;
        data[6] = flags[7:0];
        data[7] = flags[15:8];
        data[8] = QSHELL_HEADER_BYTES[7:0];
        put32(data, 12, payload_bytes);
        put32(data, 16, context_id);
        put32(data, 20, round_id);
        put32(data, 24, schema);
        put32(data, 28, source);
        put32(data, 32, destination);
        put32(data, 36, capability);
        put32(data, 40, version);
        put32(data, 44, record_sequence);
        return data;
    endfunction

    // Streams a record on the syndrome ingress (port 0) or on the decoder
    // slot's correction return; continuation beats start at lane 0.
    task automatic drive_record(input bytes_t data, input logic syndrome_ingress,
                                input logic plain_slot = 1'b0);
        int offset;
        offset = 0;
        while (offset < data.size()) begin
            logic [511:0] beat;
            logic [63:0] keep;
            logic last;
            beat = '0;
            keep = '0;
            for (int lane = 0; lane < 64 && offset + lane < data.size(); lane++) begin
                beat[lane * 8 +: 8] = data[offset + lane];
                keep[lane] = 1'b1;
            end
            last = offset + 64 >= data.size();
            @(negedge aclk);
            if (syndrome_ingress) begin
                axis_host_in_shell[0].tdata = beat;
                axis_host_in_shell[0].tkeep = keep;
                axis_host_in_shell[0].tlast = last;
                axis_host_in_shell[0].tvalid = 1'b1;
                do @(posedge aclk); while (!axis_host_in_shell[0].tready);
                @(negedge aclk);
                axis_host_in_shell[0].tvalid = 1'b0;
            end else if (plain_slot) begin
                axis_host_out_user[0].tdata = beat;
                axis_host_out_user[0].tkeep = keep;
                axis_host_out_user[0].tlast = last;
                axis_host_out_user[0].tvalid = 1'b1;
                do @(posedge aclk); while (!axis_host_out_user[0].tready);
                @(negedge aclk);
                axis_host_out_user[0].tvalid = 1'b0;
            end else begin
                axis_host_out_user[DECODER_SLOT].tdata = beat;
                axis_host_out_user[DECODER_SLOT].tkeep = keep;
                axis_host_out_user[DECODER_SLOT].tlast = last;
                axis_host_out_user[DECODER_SLOT].tvalid = 1'b1;
                do @(posedge aclk); while (!axis_host_out_user[DECODER_SLOT].tready);
                @(negedge aclk);
                axis_host_out_user[DECODER_SLOT].tvalid = 1'b0;
            end
            offset += 64;
        end
    endtask

    task automatic send_syndrome(input bytes_t data);
        drive_record(data, 1'b1);
    endtask

    // Sends in the background from a private copy of the record.
    task automatic send_syndrome_async(input bytes_t data);
        fork
            begin
                automatic bytes_t copy = data;
                send_syndrome(copy);
            end
        join_none
    endtask

    task automatic send_return(input bytes_t data);
        drive_record(data, 1'b0);
    endtask

    // The plain stream's decoder (slot 0) only consumes its windows.
    task automatic receive_plain_request;
        int waited;
        waited = 0;
        axis_host_in_user[0].tready = 1'b1;
        do begin
            @(posedge aclk);
            waited++;
            if (waited == 1000)
                $fatal(1, "plain window lost: ingress rejected %0d", dut.ingress_rejected);
        end while (!(axis_host_in_user[0].tvalid && axis_host_in_user[0].tlast));
        @(negedge aclk);
        axis_host_in_user[0].tready = 1'b0;
    endtask

    // Collects one record presented to the decoder slot.
    logic [63:0] request_first_cycle;
    task automatic receive_request(output bytes_t data);
        data = {};
        axis_host_in_user[DECODER_SLOT].tready = 1'b1;
        forever begin
            @(posedge aclk);
            if (axis_host_in_user[DECODER_SLOT].tvalid) begin
                if (data.size() == 0)
                    request_first_cycle = dut.telemetry_cycle;
                for (int lane = 0; lane < 64; lane++)
                    if (axis_host_in_user[DECODER_SLOT].tkeep[lane])
                        data.push_back(axis_host_in_user[DECODER_SLOT].tdata[lane * 8 +: 8]);
                if (axis_host_in_user[DECODER_SLOT].tlast)
                    break;
            end
        end
        @(negedge aclk);
        axis_host_in_user[DECODER_SLOT].tready = 1'b0;
    endtask

    always @(posedge aclk)
        if (dut.dispatcher_error_valid)
            $display("ingress rejected capability %h: error %0d observed %h expected %h",
                     dut.dispatcher_error_capability, dut.dispatcher_error_code,
                     dut.dispatcher_error_observed, dut.dispatcher_error_expected);

    always @(posedge aclk)
        if ($test$plusargs("TRACE_INGRESS") && axis_host_in_shell[0].tvalid && axis_host_in_shell[0].tready)
            $display("ingress beat keep=%h last=%b cap=%h payload=%0d",
                     axis_host_in_shell[0].tkeep, axis_host_in_shell[0].tlast,
                     axis_host_in_shell[0].tdata[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32],
                     axis_host_in_shell[0].tdata[QSHELL_PAYLOAD_BYTES_LSB +: 32]);

    // Applied frame updates leave on the trusted correction output.
    int applied_updates = 0;
    // Last correction beat accepted from the decoder slot, and the return
    // latency to the first beat of the resulting applied update.
    logic [63:0] return_last_cycle = '0;
    logic applied_record_open = 1'b0;
    logic [63:0] last_return_latency = '0;
    always @(posedge aclk) begin
        if (`TB_DECODER_OUT[DECODER_SLOT].tvalid &&
            `TB_DECODER_OUT[DECODER_SLOT].tready &&
            `TB_DECODER_OUT[DECODER_SLOT].tlast)
            return_last_cycle = dut.telemetry_cycle;
        if (axis_host_out_shell[0].tvalid && !applied_record_open) begin
            last_return_latency = dut.telemetry_cycle - return_last_cycle;
            applied_record_open = 1'b1;
        end
        if (axis_host_out_shell[0].tvalid && axis_host_out_shell[0].tready &&
            axis_host_out_shell[0].tlast)
            applied_record_open = 1'b0;
    end
    logic [63:0] residual_commit_cycle;
    always @(posedge aclk)
        if (dut.residual_commit_valid)
            residual_commit_cycle = dut.telemetry_cycle;
    // The host output is always ready unless +HOST_CREDITS=<n> models a host
    // that keeps n one-beat receives outstanding and reposts each one
    // +HOST_CREDIT_DELAY=<cycles> after its beat arrived.
    int host_credits = 0;
    int host_credit_delay = 0;
    logic [63:0] credit_return_cycles[$];
    initial begin
        void'($value$plusargs("HOST_CREDITS=%d", host_credits));
        void'($value$plusargs("HOST_CREDIT_DELAY=%d", host_credit_delay));
        axis_host_out_shell[0].tready = 1'b1;
        if (host_credits > 0) begin
            axis_host_out_shell[0].tready = 1'b0;
            forever begin
                @(posedge aclk);
                if (axis_host_out_shell[0].tvalid && axis_host_out_shell[0].tready) begin
                    host_credits--;
                    credit_return_cycles.push_back(dut.telemetry_cycle + host_credit_delay);
                end
                while (credit_return_cycles.size() != 0 &&
                       credit_return_cycles[0] <= dut.telemetry_cycle) begin
                    void'(credit_return_cycles.pop_front());
                    host_credits++;
                end
                @(negedge aclk);
                axis_host_out_shell[0].tready = host_credits > 0;
            end
        end
    end
    for (genvar slot = 0; slot < N_REGIONS; slot++) begin : g_idle
        initial begin
            axis_host_in_shell[slot].tvalid = 1'b0;
            axis_host_in_user[slot].tready = 1'b0;
            axis_host_out_user[slot].tvalid = 1'b0;
            if (slot != 0)
                axis_host_out_shell[slot].tready = 1'b0;
        end
    end
    always @(posedge aclk)
        if (axis_host_out_shell[0].tvalid && axis_host_out_shell[0].tready &&
            axis_host_out_shell[0].tlast)
            applied_updates++;
    // Applied records as the host receives them, since the last frame
    // readout of a peer run.
    bytes_t applied_bytes;
    int applied_lengths[$];
    int applied_open_bytes = 0;
    always @(posedge aclk)
        if (axis_host_out_shell[0].tvalid && axis_host_out_shell[0].tready) begin
            for (int lane = 0; lane < 64; lane++)
                if (axis_host_out_shell[0].tkeep[lane]) begin
                    applied_bytes.push_back(axis_host_out_shell[0].tdata[lane * 8 +: 8]);
                    applied_open_bytes++;
                end
            if (axis_host_out_shell[0].tlast) begin
                applied_lengths.push_back(applied_open_bytes);
                applied_open_bytes = 0;
            end
        end

    function automatic bytes_t window_commit(input logic [31:0] capability,
                                             input logic [31:0] context_id,
                                             input logic [31:0] record_sequence,
                                             input logic [31:0] round_id,
                                             input logic [31:0] generation,
                                             input logic [15:0] flags,
                                             input logic [63:0] frame_x,
                                             input int residuals,
                                             input logic [31:0] index0,
                                             input logic [63:0] mask0,
                                             input logic [31:0] index1,
                                             input logic [63:0] mask1);
        bytes_t data;
        int entries;
        int offset;
        entries = frame_x != 0;
        data = make_record(capability, context_id, record_sequence,
                           QSHELL_CLASS_CORRECTION, flags, round_id,
                           QSHELL_SCHEMA_PAULI_FRAME_XOR,
                           capability == PLAIN_CAPABILITY ? PLAIN_DECODER : DECODER,
                           CORRECTION,
                           32'd7, 8 + 20 * entries + 12 * residuals);
        put32(data, 48, generation);
        data[52] = entries;
        data[54] = residuals;
        offset = 56;
        if (entries != 0) begin
            put32(data, offset, 0);
            put64(data, offset + 4, frame_x);
            offset += 20;
        end
        if (residuals > 0) begin
            put32(data, offset, index0);
            put64(data, offset + 4, mask0);
            offset += 12;
        end
        if (residuals > 1) begin
            put32(data, offset, index1);
            put64(data, offset + 4, mask1);
        end
        return data;
    endfunction

    function automatic bytes_t window_request(input logic [31:0] capability,
                                              input logic [31:0] context_id,
                                              input logic [31:0] round_id,
                                              input int payload_bytes,
                                              input byte unsigned fill);
        bytes_t data;
        data = make_record(capability, context_id, 32'd0,
                           QSHELL_CLASS_SYNDROME, QSHELL_FLAG_END_OF_ROUND,
                           round_id, SYNDROME_SCHEMA,
                           capability == PLAIN_CAPABILITY ? PLAIN_SOURCE : SOURCE,
                           32'd0, 32'd0,
                           payload_bytes);
        for (int index = 0; index < payload_bytes; index++)
            data[48 + index] = fill + index[7:0];
        return data;
    endfunction

    // +APPLIED_TIMEOUT=<cycles> widens the wait for runs with slow
    // decoders or a throttled host output.
    task automatic expect_applied(input int count);
        int timeout, limit;
        timeout = 0;
        limit = 2000;
        void'($value$plusargs("APPLIED_TIMEOUT=%d", limit));
        while (applied_updates != count) begin
            @(posedge aclk);
            timeout++;
            if (timeout > limit)
                $fatal(1, "applied updates %0d, expected %0d", applied_updates, count);
        end
    endtask

    // ------------------------------------------------------------------
    // Directed checks
    // ------------------------------------------------------------------
    // Commit of window `round_id` of the forwarding stream.
    function automatic bytes_t commit(input logic [31:0] round_id,
                                      input logic [31:0] generation,
                                      input logic [31:0] record_sequence,
                                      input logic [15:0] flags,
                                      input logic [63:0] frame_x,
                                      input int residuals,
                                      input logic [31:0] index0,
                                      input logic [63:0] mask0,
                                      input logic [31:0] index1,
                                      input logic [63:0] mask1);
        return window_commit(CAPABILITY, CONTEXT, record_sequence, round_id, generation,
                             flags, frame_x, residuals, index0, mask0, index1, mask1);
    endfunction

    task automatic expect_frame_rejection(input logic [63:0] baseline,
                                          input string what);
        repeat (40) @(posedge aclk);
        if (dut.frame_rejected_records != baseline + 1)
            $fatal(1, "%s was not rejected", what);
    endtask

    task automatic directed;
        bytes_t request, expected, request_out;
        logic [31:0] generation, plain_generation;
        logic [63:0] frame_x;
        logic [63:0] rejected_before;
        logic [63:0] dispatch_cycles;
        int held_cycles;

        if (!FORWARDING_BUILT) begin
            // A shell without forwarding refuses contexts that ask for it.
            initialize_frame(CONTEXT, 1'b1, 16'd4, generation);
            initialize_frame(CONTEXT, 1'b0, 16'd0, generation);
            request = window_request(CAPABILITY, CONTEXT, 0, 40, 8'h10);
            send_syndrome_async(request);
            dispatch_cycles = dut.telemetry_cycle;
            receive_request(request_out);
            dispatch_cycles = request_first_cycle - dispatch_cycles;
            $display("WINDOW_DISPATCH_CYCLES forwarding=0 cycles=%0d", dispatch_cycles);
            send_return(commit(0, generation, 0, QSHELL_FLAG_END_OF_ROUND, 64'h1, 0, 0, 0, 0, 0));
            expect_applied(1);
            $display("RETURN_TO_APPLIED_CYCLES forwarding=0 residuals=0 cycles=%0d",
                     last_return_latency);
            send_syndrome_async(window_request(CAPABILITY, CONTEXT, 1, 40, 8'h20));
            receive_request(request_out);
            rejected_before = dut.frame_rejected_records;
            send_return(commit(1, generation, 0, QSHELL_FLAG_END_OF_ROUND, 0, 1, 1, 1, 0, 0));
            expect_frame_rejection(rejected_before, "residual on a shell without forwarding");
            $display("QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=0");
            return;
        end

        initialize_frame(CONTEXT, 1'b1, 16'd0, generation);
        initialize_frame(PLAIN_CONTEXT, 1'b0, 16'd0, plain_generation);
        $display("frame contexts bound: generations %0d %0d", generation, plain_generation);

        // Window 0 opens the stream and passes unchanged.
        request = window_request(CAPABILITY, CONTEXT, 0, 200, 8'h10);
        send_syndrome_async(request);
        dispatch_cycles = dut.telemetry_cycle;
        receive_request(request_out);
        dispatch_cycles = request_first_cycle - dispatch_cycles;
        $display("WINDOW_DISPATCH_CYCLES forwarding=1 cycles=%0d", dispatch_cycles);
        for (int index = 48; index < request.size(); index++)
            if (request_out[index] != request[index])
                $fatal(1, "first window payload changed at byte %0d", index);

        // Window 1 must wait for window 0's commit.
        request = window_request(CAPABILITY, CONTEXT, 1, 200, 8'h40);
        send_syndrome_async(request);
        held_cycles = 0;
        repeat (60) begin
            @(posedge aclk);
            if (axis_host_in_user[DECODER_SLOT].tvalid)
                $fatal(1, "next window reached the decoder before the commit");
            held_cycles += dut.residual_held[DECODER_SLOT];
        end
        if (held_cycles == 0)
            $fatal(1, "next window was never held");

        // Residual syndromes on a correction that is not the window's final
        // record are rejected without effect.
        rejected_before = dut.frame_rejected_records;
        send_return(commit(0, generation, 0, 16'd0, 0, 1, 1, 64'h1, 0, 0));
        expect_frame_rejection(rejected_before, "residual on a non-final correction");
        if (axis_host_in_user[DECODER_SLOT].tvalid)
            $fatal(1, "a rejected correction released the next window");

        // The commit carries residual words in the first beat (word 1,
        // payload bytes 8..15) and in a continuation beat (word 20, payload
        // bytes 160..167).
        send_return(commit(0, generation, 1, QSHELL_FLAG_END_OF_ROUND, 64'h1,
                           2, 1, 64'hff00_0000_0000_00ff, 20, 64'h8000_0000_0000_0001));
        receive_request(request_out);
        $display("WINDOW_HANDOFF_CYCLES commit_to_request=%0d return_to_request=%0d",
                 request_first_cycle - residual_commit_cycle,
                 request_first_cycle - return_last_cycle);
        expected = request;
        expected[48 + 8] ^= 8'hff;
        expected[48 + 15] ^= 8'hff;
        expected[48 + 160] ^= 8'h01;
        expected[48 + 167] ^= 8'h80;
        for (int index = 48; index < request.size(); index++)
            if (request_out[index] != expected[index])
                $fatal(1, "residual XOR mismatch at payload byte %0d: %h != %h",
                       index - 48, request_out[index], expected[index]);
        expect_applied(1);
        $display("RETURN_TO_APPLIED_CYCLES forwarding=1 residuals=2 cycles=%0d",
                 last_return_latency);
        read_frame_x(CONTEXT, generation, frame_x);
        if (frame_x != 1)
            $fatal(1, "window commit did not update the frame");

        // An empty commit releases window 2 without modifying it.
        send_return(commit(1, generation, 0, QSHELL_FLAG_END_OF_ROUND, 0, 0, 0, 0, 0, 0));
        request = window_request(CAPABILITY, CONTEXT, 2, 24, 8'h70);
        send_syndrome_async(request);
        receive_request(request_out);
        for (int index = 48; index < request.size(); index++)
            if (request_out[index] != request[index])
                $fatal(1, "empty commit modified the next window");
        expect_applied(2);
        $display("RETURN_TO_APPLIED_CYCLES forwarding=1 residuals=0 cycles=%0d",
                 last_return_latency);

        // Clearing the frame releases a held window and drops residuals.
        send_return(commit(2, generation, 0, QSHELL_FLAG_END_OF_ROUND, 0, 1, 0, 64'h1, 0, 0));
        expect_applied(3);
        frame_key_command(16'd56, CONTEXT, generation);
        request = window_request(CAPABILITY, CONTEXT, 3, 24, 8'h80);
        send_syndrome_async(request);
        receive_request(request_out);
        for (int index = 48; index < request.size(); index++)
            if (request_out[index] != request[index])
                $fatal(1, "window after clear received stale residuals");
        request = window_request(CAPABILITY, CONTEXT, 4, 24, 8'h90);
        send_syndrome_async(request);
        repeat (40) @(posedge aclk);
        if (axis_host_in_user[DECODER_SLOT].tvalid)
            $fatal(1, "window 4 was not held");
        frame_key_command(16'd56, CONTEXT, generation);
        receive_request(request_out);
        read_frame_x(CONTEXT, generation, frame_x);
        if (frame_x != 0)
            $fatal(1, "clear left frame state");

        // A stream without forwarding is never held and cannot commit
        // residual syndromes.
        for (int round_id = 0; round_id < 2; round_id++) begin
            request = window_request(PLAIN_CAPABILITY, PLAIN_CONTEXT, round_id, 16, 8'ha0);
            send_syndrome_async(request);
            receive_plain_request();
        end
        rejected_before = dut.frame_rejected_records;
        drive_record(window_commit(PLAIN_CAPABILITY, PLAIN_CONTEXT, 0, 0, plain_generation,
                                   QSHELL_FLAG_END_OF_ROUND, 0, 1, 0, 1, 0, 0), 1'b0, 1'b1);
        expect_frame_rejection(rejected_before, "residual for a context without forwarding");
        $display("QSHELL_WINDOWED_DECODING_DIRECTED_PASS forwarding=1");
    endtask

    // ------------------------------------------------------------------
    // External peer: producer, software decoder and frame readout
    // ------------------------------------------------------------------
    function automatic bytes_t reply_bytes(input int length);
        bytes_t data;
        data = {};
        for (int index = 0; index < length; index++)
            data.push_back(peer_get(index));
        return data;
    endfunction

    function automatic void put_u64(input logic [63:0] field);
        for (int index = 0; index < 8; index++)
            peer_put(field[index * 8 +: 8]);
    endfunction

    int windows_sent = 0;
    logic peer_done = 1'b0;

    // +DECODE_DELAY_MIN/MAX=<cycles>: a decoder that takes that many cycles
    // per window instead of answering at once.
    task automatic peer_decoder;
        bytes_t request, correction;
        int length;
        int delay_min = 0, delay_max = 0;
        void'($value$plusargs("DECODE_DELAY_MIN=%d", delay_min));
        void'($value$plusargs("DECODE_DELAY_MAX=%d", delay_max));
        if (delay_max < delay_min) delay_max = delay_min;
        forever begin
            receive_request(request);
            peer_begin("Q");
            put_u64(request_first_cycle);
            put_u64(return_last_cycle);
            foreach (request[index])
                peer_put(request[index]);
            length = peer_call();
            if (peer_kind() != "C")
                $fatal(1, "peer did not return a correction");
            correction = reply_bytes(length);
            if (delay_max > 0)
                repeat ($urandom_range(delay_max, delay_min)) @(posedge aclk);
            send_return(correction);
        end
    endtask

    task automatic peer_run;
        logic [31:0] generation;
        logic [63:0] frame_x;
        bytes_t record;
        int length;
        int forwarding;
        peer_begin("H");
        length = peer_call();
        forwarding = peer_get(0);
        initialize_frame(CONTEXT, forwarding[0], 16'd0, generation);
`ifndef HELIOS_WINDOW_ADAPTER
        fork peer_decoder(); join_none
`endif
        forever begin
            peer_begin("N");
            put_u64(dut.telemetry_cycle);
            put_u64(applied_updates);
            length = peer_call();
            case (peer_kind())
                "S": begin
                    record = reply_bytes(length);
                    send_syndrome(record);
                    windows_sent++;
                end
                "W": begin
                    // The peer limits windows in flight: wait for a commit.
                    automatic int seen = applied_updates;
                    while (applied_updates == seen) @(posedge aclk);
                end
                "F": begin
                    automatic int offset = 0;
                    expect_applied(windows_sent);
                    read_frame_x(CONTEXT, generation, frame_x);
                    peer_begin("R");
                    put_u64(frame_x);
                    put_u64(dut.telemetry_cycle);
                    foreach (applied_lengths[record]) begin
                        for (int index = 0; index < 4; index++)
                            peer_put(applied_lengths[record] >> (8 * index));
                        for (int index = 0; index < applied_lengths[record]; index++)
                            peer_put(applied_bytes[offset + index]);
                        offset += applied_lengths[record];
                    end
                    applied_lengths = {};
                    applied_bytes = {};
                    length = peer_call();
                    frame_key_command(16'd56, CONTEXT, generation);
                end
                "D": break;
                default: $fatal(1, "unexpected peer message %0d", peer_kind());
            endcase
        end
        if (dut.frame_rejected_records != 0 || dut.corrections_rejected != 0)
            $fatal(1, "the shell rejected %0d frame and %0d correction records",
                   dut.frame_rejected_records, dut.corrections_rejected);
        // Teardown as qshell windowed-replay does it: the frame context is
        // released only after its route is removed and fenced.
        initialize_command(16'd3, QSHELL_REMOVE_ROUTE_BYTES);
        command[128 +: 32] = CAPABILITY;
        submit(QSHELL_REMOVE_ROUTE_BYTES, 16'd0);
        initialize_command(16'd59, 16'd4);
        command[128 +: 32] = CAPABILITY;
        submit(16'd4, 16'd0);
        frame_key_command(16'd57, CONTEXT, generation);
        $display("QSHELL_WINDOWED_DECODING_PEER_PASS windows=%0d", windows_sent);
    endtask

    // Directed runs end well within this bound; peer runs pass +PEER and
    // have none.
    initial begin
        if (!$test$plusargs("PEER")) begin
            #2ms;
            $fatal(1, "directed test timed out");
        end
    end

    initial begin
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
        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;
        repeat (8) @(posedge aclk);

        if ($test$plusargs("PEER")) begin
            void'($value$plusargs("CORRECTION_ENDPOINT=%h", CORRECTION));
            void'($value$plusargs("SYNDROME_SCHEMA=%h", SYNDROME_SCHEMA));
        end
        if (N_REGIONS > 1)
            set_service(PLAIN_DECODER);
        else
            configure_scheduler(DECODER);
        set_service(DECODER);
        install_route(CAPABILITY, CONTEXT);
        if (N_REGIONS > 1)
            install_route(PLAIN_CAPABILITY, PLAIN_CONTEXT);
        $display("services and routes installed");
        if ($test$plusargs("PEER"))
            peer_run();
        else if (N_REGIONS > 1)
            directed();
        else
            $fatal(1, "the directed test needs two regions");
        $finish;
    end
endmodule
