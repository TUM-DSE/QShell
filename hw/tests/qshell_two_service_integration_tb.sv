`timescale 1ns / 1ps

import lynxTypes::*;

module tb;
    `include "qshell_abi_generated.svh"

    localparam int ROUTE_SLOTS = 2;
    localparam int QUEUE_DEPTH = 2;
    localparam int MAX_RECORD_BEATS = 3;

    localparam logic [31:0] PRIMARY_ENDPOINT = 32'h0000_0030;
    localparam logic [31:0] WARM_ENDPOINT = 32'h0000_0040;
    localparam logic [31:0] ROUTE_A_CAPABILITY = 32'h0000_c001;
    localparam logic [31:0] ROUTE_B_CAPABILITY = 32'h0000_c002;
    localparam logic [31:0] CONTEXT_A = 32'h0000_0011;
    localparam logic [31:0] CONTEXT_B = 32'h0000_0012;
    localparam logic [31:0] SOURCE_A = 32'h0000_0021;
    localparam logic [31:0] SOURCE_B = 32'h0000_0022;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    AXI4S axis_host_in_shell[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_in_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_shell[N_REGIONS](aclk, aresetn);

    logic [N_REGIONS-1:0] slot_decoupled;
    logic [N_REGIONS-1:0] stub_accept_enabled;
    logic [N_REGIONS-1:0][31:0] stub_accepted_records;
    logic [N_REGIONS-1:0][31:0] stub_accepted_beats;
    logic [N_REGIONS-1:0] stub_protocol_error;

    logic [511:0] command;
    logic [63:0] value;

    logic host_output_first;
    logic [31:0] host_output_context;
    logic [31:0] host_output_round;
    logic [31:0] host_output_source;
    logic [31:0] host_output_version;
    logic [31:0] context_a_completion_rounds;
    logic [31:0] context_b_completion_rounds;
    logic host_output_protocol_error;

    qshell_dynamic_service #(
        .ROUTE_SLOTS(ROUTE_SLOTS),
        .QUEUE_DEPTH(QUEUE_DEPTH),
        .MAX_RECORD_BEATS(MAX_RECORD_BEATS),
        .SERVICE_INIT_CYCLES(2)
    ) dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(axis_host_in_shell),
        .m_axis_host_in(axis_host_in_user),
        .s_axis_host_out(axis_host_out_user),
        .m_axis_host_out(axis_host_out_shell),
        .s_slot_decoupled(slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    qshell_two_service_stub #(
        .ENDPOINT_ID(PRIMARY_ENDPOINT)
    ) stub_0 (
        .aclk(aclk),
        .aresetn(aresetn),
        .accept_enabled(stub_accept_enabled[0]),
        .s_tdata(axis_host_in_user[0].tdata),
        .s_tkeep(axis_host_in_user[0].tkeep),
        .s_tlast(axis_host_in_user[0].tlast),
        .s_tvalid(axis_host_in_user[0].tvalid),
        .s_tready(axis_host_in_user[0].tready),
        .m_tdata(axis_host_out_user[0].tdata),
        .m_tkeep(axis_host_out_user[0].tkeep),
        .m_tlast(axis_host_out_user[0].tlast),
        .m_tvalid(axis_host_out_user[0].tvalid),
        .m_tready(axis_host_out_user[0].tready),
        .accepted_records(stub_accepted_records[0]),
        .accepted_beats(stub_accepted_beats[0]),
        .protocol_error(stub_protocol_error[0])
    );

    qshell_two_service_stub #(
        .ENDPOINT_ID(WARM_ENDPOINT)
    ) stub_1 (
        .aclk(aclk),
        .aresetn(aresetn),
        .accept_enabled(stub_accept_enabled[1]),
        .s_tdata(axis_host_in_user[1].tdata),
        .s_tkeep(axis_host_in_user[1].tkeep),
        .s_tlast(axis_host_in_user[1].tlast),
        .s_tvalid(axis_host_in_user[1].tvalid),
        .s_tready(axis_host_in_user[1].tready),
        .m_tdata(axis_host_out_user[1].tdata),
        .m_tkeep(axis_host_out_user[1].tkeep),
        .m_tlast(axis_host_out_user[1].tlast),
        .m_tvalid(axis_host_out_user[1].tvalid),
        .m_tready(axis_host_out_user[1].tready),
        .accepted_records(stub_accepted_records[1]),
        .accepted_beats(stub_accepted_beats[1]),
        .protocol_error(stub_protocol_error[1])
    );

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

    task automatic write64(input logic [63:0] address,
                           input logic [63:0] data);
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

    task automatic read64(input logic [63:0] address,
                          output logic [63:0] data);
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
                                      input logic [31:0] request_id,
                                      input logic [15:0] body_bytes);
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
    endtask

    task automatic submit(input logic [15:0] bytes,
                          input logic [31:0] request_id,
                          input logic [15:0] expected_result);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes);
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != expected_result || value[63:32] != request_id)
            $fatal(1, "command response mismatch request=%h response=%h",
                   request_id, value);
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
    endtask

    task automatic set_service_state(input logic [31:0] endpoint,
                                     input logic available,
                                     input logic quarantined,
                                     input logic [31:0] request_id,
                                     input logic [15:0] expected_result);
        initialize_command(16'd16, request_id,
                           QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = {7'd0, available};
        command[168 +: 8] = {7'd0, quarantined};
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES,
               request_id, expected_result);
    endtask

    task automatic configure_scheduler(input logic [31:0] endpoint,
                                       input logic [31:0] max_streams,
                                       input logic [31:0] request_id);
        initialize_command(16'd18, request_id,
                           QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] =
            endpoint;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
            QSHELL_SCHEDULER_MODE_BOUNDED;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] =
            max_streams;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] =
            QUEUE_DEPTH;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] =
            MAX_RECORD_BEATS;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] =
            MAX_RECORD_BEATS;
        submit(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES,
               request_id, 16'd0);
    endtask

    task automatic install_route(input logic [31:0] capability,
                                 input logic [31:0] context_id,
                                 input logic [31:0] source_endpoint,
                                 input logic [31:0] decoder_endpoint,
                                 input logic [31:0] correction_endpoint,
                                 input logic [31:0] queue_limit,
                                 input logic [31:0] request_id,
                                 input logic [15:0] expected_result);
        initialize_command(16'd1, request_id, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] =
            source_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] =
            decoder_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] =
            correction_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] =
            QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
            QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 32'd0;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] =
            32'd7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] =
            32'd8;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] =
            queue_limit;
        submit(16 + QSHELL_INSTALL_ROUTE_BYTES,
               request_id, expected_result);
    endtask

    task automatic install_fallback(input logic [31:0] capability,
                                    input logic [31:0] endpoint,
                                    input logic [31:0] request_id);
        initialize_command(16'd47, request_id, QSHELL_ROUTE_FALLBACK_BYTES);
        command[128 + QSHELL_ROUTE_FALLBACK_CAPABILITY_ID_LSB +: 32] =
            capability;
        command[128 + QSHELL_ROUTE_FALLBACK_DECODER_ENDPOINT_ID_LSB +: 32] =
            endpoint;
        submit(16 + QSHELL_ROUTE_FALLBACK_BYTES, request_id, 16'd0);
    endtask

    task automatic trigger_fallback(input logic [31:0] capability,
                                    input logic [31:0] request_id);
        initialize_command(16'd49, request_id, QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES, request_id, 16'd0);
    endtask

    function automatic logic [511:0] record_header(
        input logic [31:0] capability,
        input logic [31:0] context_id,
        input logic [31:0] source_endpoint,
        input logic [31:0] round_id,
        input logic [31:0] payload_bytes
    );
        logic [511:0] data;
        begin
            data = '0;
            data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            data[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            data[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            data[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
            data[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            data[QSHELL_CONTEXT_ID_LSB +: 32] = context_id;
            data[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            data[QSHELL_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
            data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
            data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = '0;
            data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
            data[QSHELL_ROUTE_VERSION_LSB +: 32] = '0;
            data[QSHELL_RECORD_SEQUENCE_LSB +: 32] = '0;
            data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = payload_bytes;
            data[511:384] = {round_id, context_id, capability, 32'ha55a_5aa5};
            record_header = data;
        end
    endfunction

    task automatic drive_input_beat(input logic [511:0] data,
                                    input logic [63:0] keep,
                                    input logic last);
        @(negedge aclk);
        axis_host_in_shell[0].tdata = data;
        axis_host_in_shell[0].tkeep = keep;
        axis_host_in_shell[0].tlast = last;
        axis_host_in_shell[0].tvalid = 1'b1;
        for (int cycles = 0; !axis_host_in_shell[0].tready; cycles++) begin
            if (cycles == 100)
                $fatal(1, "gateway input did not become ready");
            @(negedge aclk);
        end
        @(posedge aclk);
    endtask

    task automatic send_syndrome(input logic [31:0] capability,
                                 input logic [31:0] context_id,
                                 input logic [31:0] source_endpoint,
                                 input logic [31:0] round_id,
                                 input logic [31:0] payload_bytes,
                                 input logic expect_accept);
        logic [63:0] accepted_before;
        logic [63:0] rejected_before;
        logic [511:0] first;
        begin
            accepted_before = dut.ingress_accepted;
            rejected_before = dut.ingress_rejected;
            first = record_header(capability, context_id, source_endpoint,
                                  round_id, payload_bytes);
            if (payload_bytes <= 16) begin
                drive_input_beat(first, 64'h0000_ffff_ffff_ffff,
                                 1'b1);
            end else begin
                drive_input_beat(first, 64'hffff_ffff_ffff_ffff,
                                 1'b0);
                drive_input_beat({480'd0, round_id},
                                 64'h0000_0000_0000_0001, 1'b1);
            end
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            axis_host_in_shell[0].tlast = 1'b0;

            for (int cycles = 0; cycles < 100; cycles++) begin
                if (dut.ingress_accepted != accepted_before ||
                    dut.ingress_rejected != rejected_before)
                    break;
                @(posedge aclk);
            end
            if (expect_accept) begin
                if (dut.ingress_accepted != accepted_before + 1 ||
                    dut.ingress_rejected != rejected_before)
                    $fatal(1, "syndrome was not accepted context=%h round=%0d",
                           context_id, round_id);
            end else begin
                if (dut.ingress_rejected != rejected_before + 1 ||
                    dut.ingress_accepted != accepted_before)
                    $fatal(1, "syndrome was not rejected context=%h round=%0d",
                           context_id, round_id);
            end
            repeat (2) @(posedge aclk);
        end
    endtask

    task automatic wait_service_healthy(input int slot);
        for (int cycles = 0; cycles < 32; cycles++) begin
            if (dut.service_available[slot] &&
                dut.service_lifecycle[slot] == 3'd3)
                return;
            @(posedge aclk);
        end
        $fatal(1, "service slot %0d did not become healthy", slot);
    endtask

    task automatic wait_stub_records(input int slot,
                                     input logic [31:0] records);
        for (int cycles = 0; cycles < 200; cycles++) begin
            if (stub_accepted_records[slot] == records)
                return;
            @(posedge aclk);
        end
        $fatal(1, "stub %0d did not reach %0d records (observed %0d)",
               slot, records, stub_accepted_records[slot]);
    endtask

    task automatic wait_route_occupancy(input int route,
                                        input logic [31:0] occupancy);
        for (int cycles = 0; cycles < 200; cycles++) begin
            if (dut.scheduler_route_occupancy[route] == occupancy)
                return;
            @(posedge aclk);
        end
        $fatal(1, "route %0d occupancy did not reach %0d (observed %0d)",
               route, occupancy, dut.scheduler_route_occupancy[route]);
    endtask

    task automatic wait_completion(input logic [31:0] context_id,
                                   input logic [31:0] round_id);
        for (int cycles = 0; cycles < 300; cycles++) begin
            if (round_id < 32 &&
                ((context_id == CONTEXT_A &&
                  context_a_completion_rounds[round_id]) ||
                 (context_id == CONTEXT_B &&
                  context_b_completion_rounds[round_id])))
                return;
            @(posedge aclk);
        end
        $display("correction timeout accepted=%0d rejected=%0d stub_records=%p stub_out_valid=%b service_out_valid=%b host_valid=%b reasons=%p",
                 dut.corrections_accepted, dut.corrections_rejected,
                 stub_accepted_records, axis_host_out_user[0].tvalid,
                 dut.correction_m_valid, axis_host_out_shell[0].tvalid,
                 dut.correction_rejection_reasons);
        $fatal(1, "correction did not complete context=%h round=%0d",
               context_id, round_id);
    endtask

    task automatic check_observed_record(input int slot,
                                         input int record,
                                         input logic [31:0] context_id,
                                         input logic [31:0] round_id,
                                         input logic [31:0] route_version,
                                         input logic [31:0] beats);
        if (slot == 0) begin
            if (stub_0.observed_context[record] != context_id ||
                stub_0.observed_round[record] != round_id ||
                stub_0.observed_route_version[record] != route_version ||
                stub_0.observed_beats[record] != beats)
                $fatal(1, "stub 0 record %0d mismatch", record);
        end else begin
            if (stub_1.observed_context[record] != context_id ||
                stub_1.observed_round[record] != round_id ||
                stub_1.observed_route_version[record] != route_version ||
                stub_1.observed_beats[record] != beats)
                $fatal(1, "stub 1 record %0d mismatch", record);
        end
    endtask

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            host_output_first <= 1'b1;
            host_output_context <= '0;
            host_output_round <= '0;
            host_output_source <= '0;
            host_output_version <= '0;
            context_a_completion_rounds <= '0;
            context_b_completion_rounds <= '0;
            host_output_protocol_error <= 1'b0;
        end else if (axis_host_out_shell[0].tvalid &&
                     axis_host_out_shell[0].tready) begin
            if (host_output_first) begin
                host_output_context <= axis_host_out_shell[0].tdata[
                    QSHELL_CONTEXT_ID_LSB +: 32];
                host_output_round <= axis_host_out_shell[0].tdata[
                    QSHELL_ROUND_ID_LSB +: 32];
                host_output_source <= axis_host_out_shell[0].tdata[
                    QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32];
                host_output_version <= axis_host_out_shell[0].tdata[
                    QSHELL_ROUTE_VERSION_LSB +: 32];
                if (axis_host_out_shell[0].tdata[
                        QSHELL_RECORD_CLASS_LSB +: 8] !=
                        QSHELL_CLASS_CORRECTION)
                    host_output_protocol_error <= 1'b1;
                if (axis_host_out_shell[0].tlast) begin
                    if (axis_host_out_shell[0].tdata[
                            QSHELL_ROUND_ID_LSB +: 32] < 32 &&
                        axis_host_out_shell[0].tdata[
                            QSHELL_CONTEXT_ID_LSB +: 32] == CONTEXT_A)
                        context_a_completion_rounds[
                            axis_host_out_shell[0].tdata[
                                QSHELL_ROUND_ID_LSB +: 32]] <= 1'b1;
                    else if (axis_host_out_shell[0].tdata[
                                 QSHELL_ROUND_ID_LSB +: 32] < 32 &&
                             axis_host_out_shell[0].tdata[
                                 QSHELL_CONTEXT_ID_LSB +: 32] == CONTEXT_B)
                        context_b_completion_rounds[
                            axis_host_out_shell[0].tdata[
                                QSHELL_ROUND_ID_LSB +: 32]] <= 1'b1;
                    else
                        host_output_protocol_error <= 1'b1;
                end
                host_output_first <= axis_host_out_shell[0].tlast;
            end else if (axis_host_out_shell[0].tlast) begin
                if (host_output_round < 32 &&
                    host_output_context == CONTEXT_A)
                    context_a_completion_rounds[host_output_round] <= 1'b1;
                else if (host_output_round < 32 &&
                         host_output_context == CONTEXT_B)
                    context_b_completion_rounds[host_output_round] <= 1'b1;
                else
                    host_output_protocol_error <= 1'b1;
                host_output_first <= 1'b1;
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (aresetn) begin
            for (int route = 0; route < ROUTE_SLOTS; route++) begin
                if (dut.scheduler_route_occupancy[route] > QUEUE_DEPTH)
                    $fatal(1, "route %0d exceeded physical queue depth", route);
            end
        end
    end

    initial begin
        logic [31:0] slot_0_generation;
        logic [31:0] warm_generation;
        logic [31:0] warm_records_before_reroute;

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
        slot_decoupled = '0;
        stub_accept_enabled = '1;
        command = '0;

        axis_host_in_shell[0].tdata = '0;
        axis_host_in_shell[0].tkeep = '0;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_shell[1].tdata = '0;
        axis_host_in_shell[1].tkeep = '0;
        axis_host_in_shell[1].tlast = 1'b0;
        axis_host_in_shell[1].tvalid = 1'b0;
        axis_host_out_shell[0].tready = 1'b1;
        axis_host_out_shell[1].tready = 1'b1;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        // Bind and configure exactly two bounded service slots while they are
        // unavailable, then make both already-loaded stubs healthy.
        set_service_state(PRIMARY_ENDPOINT, 1'b0, 1'b0, 32'h10, 16'd0);
        configure_scheduler(PRIMARY_ENDPOINT, 32'd1, 32'h11);
        set_service_state(WARM_ENDPOINT, 1'b0, 1'b0, 32'h12, 16'd0);
        configure_scheduler(WARM_ENDPOINT, 32'd2, 32'h13);
        set_service_state(32'h0000_0060, 1'b0, 1'b0, 32'h14, 16'd6);
        set_service_state(PRIMARY_ENDPOINT, 1'b1, 1'b0, 32'h15, 16'd0);
        set_service_state(WARM_ENDPOINT, 1'b1, 1'b0, 32'h16, 16'd0);
        wait_service_healthy(0);
        wait_service_healthy(1);

        install_route(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      PRIMARY_ENDPOINT, SOURCE_A, QUEUE_DEPTH,
                      32'h20, 16'd0);

        // Slot 1 can cycle through decouple/reset without disturbing slot 0 or
        // preventing slot-0 request/correction progress.
        slot_0_generation = dut.service_generation[0];
        @(negedge aclk);
        slot_decoupled[1] = 1'b1;
        @(posedge aclk);
        #1;
        if (dut.service_available[1] || !dut.service_available[0] ||
            dut.service_generation[0] != slot_0_generation)
            $fatal(1, "service lifecycle was not slot-local");
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd0, 32'd0, 1'b1);
        wait_stub_records(0, 32'd1);
        wait_completion(CONTEXT_A, 32'd0);
        @(negedge aclk);
        slot_decoupled[1] = 1'b0;
        wait_service_healthy(1);
        if (dut.service_generation[0] != slot_0_generation)
            $fatal(1, "slot-1 recovery changed slot-0 generation");

        // Installed stream and physical queue limits fail before consuming a
        // route slot. The two successful routes then exhaust the route table.
        install_route(32'h0000_c003, 32'h13, 32'h23,
                      PRIMARY_ENDPOINT, 32'h53, QUEUE_DEPTH,
                      32'h21, 16'd6);
        install_route(32'h0000_c004, 32'h14, 32'h24,
                      WARM_ENDPOINT, 32'h54, QUEUE_DEPTH + 1,
                      32'h22, 16'd6);

        warm_generation = dut.service_generation[1];
        install_fallback(ROUTE_A_CAPABILITY, WARM_ENDPOINT, 32'h23);
        install_route(ROUTE_B_CAPABILITY, CONTEXT_B, SOURCE_B,
                      WARM_ENDPOINT, SOURCE_B, QUEUE_DEPTH,
                      32'h24, 16'd0);
        install_route(32'h0000_c005, 32'h15, 32'h25,
                      WARM_ENDPOINT, 32'h55, QUEUE_DEPTH,
                      32'h25, 16'd6);
        if (dut.route_installs != ROUTE_SLOTS ||
            dut.service_state_valid != 2'b11)
            $fatal(1, "service or route topology cap was not enforced");

        // A warm second service progresses while the first service is stalled.
        stub_accept_enabled[0] = 1'b0;
        send_syndrome(ROUTE_B_CAPABILITY, CONTEXT_B, SOURCE_B,
                      32'd0, 32'd0, 1'b1);
        wait_stub_records(1, 32'd1);
        wait_completion(CONTEXT_B, 32'd0);
        if (stub_accepted_records[0] != 1)
            $fatal(1, "stalled service consumed a record");

        // Fill the primary route to its installed and physical record cap.
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd1, 32'd0, 1'b1);
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd2, 32'd0, 1'b1);
        wait_route_occupancy(0, QUEUE_DEPTH);
        if (dut.scheduler_route_high_water_occupancy[0] != QUEUE_DEPTH)
            $fatal(1, "route queue did not reach its hard cap");
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd3, 32'd0, 1'b0);

        // Activate the already-healthy second service without changing its
        // lifecycle or generation. Queued records retain the old owner, and a
        // retry cannot evade the same route-local queue cap.
        warm_records_before_reroute = stub_accepted_records[1];
        trigger_fallback(ROUTE_A_CAPABILITY, 32'h30);
        if (dut.inst_route_dispatcher.route_active_endpoint[0] != WARM_ENDPOINT ||
            dut.inst_route_dispatcher.route_active_version[0] != 32'd8 ||
            dut.service_generation[1] != warm_generation ||
            dut.service_lifecycle[1] != 3'd3 ||
            !dut.service_available[1])
            $fatal(1, "warm service activation changed lifecycle identity");
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd3, 32'd0, 1'b0);
        if (dut.scheduler_route_occupancy[0] != QUEUE_DEPTH ||
            dut.scheduler_route_high_water_occupancy[0] != QUEUE_DEPTH)
            $fatal(1, "route change bypassed the queue cap");

        // Drain exactly one old-owner record, enqueue a complete two-beat
        // future record for the new owner, and prove per-route ordering keeps
        // it behind the remaining old-owner backlog.
        @(negedge aclk);
        stub_accept_enabled[0] = 1'b1;
        wait_stub_records(0, 32'd2);
        @(negedge aclk);
        stub_accept_enabled[0] = 1'b0;
        wait_route_occupancy(0, 32'd1);
        send_syndrome(ROUTE_A_CAPABILITY, CONTEXT_A, SOURCE_A,
                      32'd3, 32'd17, 1'b1);
        wait_route_occupancy(0, QUEUE_DEPTH);
        repeat (8) @(posedge aclk);
        if (stub_accepted_records[1] != warm_records_before_reroute ||
            stub_accepted_records[0] != 2)
            $fatal(1, "future record overtook old-owner backlog");

        @(negedge aclk);
        stub_accept_enabled[0] = 1'b1;
        wait_stub_records(0, 32'd3);
        wait_stub_records(1, warm_records_before_reroute + 1'b1);
        wait_route_occupancy(0, 32'd0);
        wait_completion(CONTEXT_A, 32'd1);
        wait_completion(CONTEXT_A, 32'd2);
        wait_completion(CONTEXT_A, 32'd3);

        check_observed_record(0, 0, CONTEXT_A, 32'd0, 32'd7, 32'd1);
        check_observed_record(0, 1, CONTEXT_A, 32'd1, 32'd7, 32'd1);
        check_observed_record(0, 2, CONTEXT_A, 32'd2, 32'd7, 32'd1);
        check_observed_record(1, 0, CONTEXT_B, 32'd0, 32'd7, 32'd1);
        check_observed_record(1, 1, CONTEXT_A, 32'd3, 32'd8, 32'd2);

        if (dut.scheduler_route_high_water_occupancy[0] != QUEUE_DEPTH ||
            dut.ingress_rejection_reasons[QSHELL_ERROR_QUEUE_OVERFLOW] != 2 ||
            dut.telemetry_route_overflow_attempts[0] != 2 ||
            context_a_completion_rounds[3:0] != 4'b1111 ||
            !context_b_completion_rounds[0] ||
            stub_protocol_error != '0 || host_output_protocol_error)
            $fatal(1, "two-service final safety/accounting mismatch");

        $display("qshell_two_service_integration_tb: PASS");
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "qshell_two_service_integration_tb timeout");
    end
endmodule
