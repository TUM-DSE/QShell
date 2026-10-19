`timescale 1ns / 1ps

import lynxTypes::*;

module tb;
    `include "qshell_abi_generated.svh"

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    AXI4S axis_host_in_shell[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_in_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_shell[N_REGIONS](aclk, aresetn);
    logic [N_REGIONS-1:0] slot_decoupled;
    logic [511:0] command;
    logic [63:0] value;

    qshell_dynamic_service dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(axis_host_in_shell),
        .m_axis_host_in(axis_host_in_user),
        .s_axis_host_out(axis_host_out_user),
        .m_axis_host_out(axis_host_out_shell),
        .s_slot_decoupled(slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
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
            $fatal(1, "command response mismatch: %h", value);
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
    endtask

    task automatic set_service_state(input logic [31:0] endpoint,
                                     input logic available,
                                     input logic quarantined,
                                     input logic [31:0] request_id);
        initialize_command(16'd16, request_id,
                           QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = endpoint;
        command[160 +: 8] = {7'd0, available};
        command[168 +: 8] = {7'd0, quarantined};
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES,
               request_id, 16'd0);
    endtask

    task automatic set_service(input logic [31:0] endpoint,
                               input logic [31:0] request_id);
        set_service_state(endpoint, 1'b1, 1'b0, request_id);
    endtask

    task automatic install_route(input logic [31:0] capability,
                                 input logic [31:0] context_id,
                                 input logic [31:0] source_endpoint,
                                 input logic [31:0] decoder_endpoint,
                                 input logic [31:0] correction_endpoint,
                                 input logic [31:0] initial_round_id,
                                 input logic [31:0] request_id);
        initialize_command(16'd1, request_id,
                           QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = context_id;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = decoder_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = correction_endpoint;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h10001;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = 32'h10002;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = initial_round_id;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd2;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        submit(16 + QSHELL_INSTALL_ROUTE_BYTES,
               request_id, 16'd0);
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
                                    input logic [31:0] request_id,
                                    input logic [15:0] expected_result);
        initialize_command(16'd49, request_id, QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES, request_id,
               expected_result);
    endtask

    task automatic cancel_route_change(input logic [31:0] capability,
                                       input logic [31:0] request_id);
        initialize_command(16'd50, request_id, QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES, request_id, 16'd0);
    endtask

    task automatic remove_route(input logic [31:0] capability,
                                input logic [31:0] request_id);
        initialize_command(16'd3, request_id,
                           QSHELL_REMOVE_ROUTE_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_REMOVE_ROUTE_BYTES,
               request_id, 16'd0);
    endtask

    function automatic logic [511:0] record_header(
        input logic [7:0] record_class,
        input logic [31:0] capability,
        input logic [31:0] context_id,
        input logic [31:0] source_endpoint,
        input logic [31:0] destination_endpoint,
        input logic [31:0] schema_id,
        input logic [31:0] round_id,
        input logic [31:0] route_version
    );
        logic [511:0] record_data;
        begin
            record_data = '0;
            record_data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            record_data[QSHELL_ABI_VERSION_LSB +: 8] =
                QSHELL_ABI_VERSION[7:0];
            record_data[QSHELL_RECORD_CLASS_LSB +: 8] = record_class;
            record_data[QSHELL_FLAGS_LSB +: 16] =
                QSHELL_FLAG_END_OF_ROUND;
            record_data[QSHELL_HEADER_BYTES_LSB +: 16] =
                QSHELL_HEADER_BYTES[15:0];
            record_data[QSHELL_CONTEXT_ID_LSB +: 32] = context_id;
            record_data[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            record_data[QSHELL_SCHEMA_ID_LSB +: 32] = schema_id;
            record_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
            record_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] =
                destination_endpoint;
            record_data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
            record_data[QSHELL_ROUTE_VERSION_LSB +: 32] = route_version;
            record_header = record_data;
        end
    endfunction

    task automatic send_syndrome_record(
        input logic [31:0] capability,
        input logic [31:0] context_id,
        input logic [31:0] source_endpoint,
        input logic [31:0] round_id,
        input logic [31:0] record_sequence,
        input logic end_of_round,
        input int expected_slot,
        input logic expect_accept
    );
        logic [511:0] record_data;
        logic [63:0] rejected_before;
        begin
            record_data = record_header(QSHELL_CLASS_SYNDROME,
                capability, context_id, source_endpoint, 0,
                32'h10001, round_id, 0);
            record_data[QSHELL_FLAGS_LSB +: 16] =
                end_of_round ? QSHELL_FLAG_END_OF_ROUND : 16'd0;
            record_data[QSHELL_RECORD_SEQUENCE_LSB +: 32] = record_sequence;
            rejected_before = dut.ingress_rejected;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = record_data;
            axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            if (expect_accept && expected_slot == 0) begin
                while (!axis_host_in_user[0].tvalid) @(negedge aclk);
                if (axis_host_in_user[1].tvalid ||
                    axis_host_in_user[0].tdata[
                        QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                    dut.service_endpoint_id[0])
                    $fatal(1, "slot 0 syndrome steering mismatch");
                axis_host_in_user[0].tready = 1'b1;
                @(posedge aclk);
                @(negedge aclk);
                axis_host_in_user[0].tready = 1'b0;
            end else if (expect_accept) begin
                while (!axis_host_in_user[1].tvalid) @(negedge aclk);
                if (axis_host_in_user[0].tvalid ||
                    axis_host_in_user[1].tdata[
                        QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                    dut.service_endpoint_id[1])
                    $fatal(1, "slot 1 syndrome steering mismatch");
                axis_host_in_user[1].tready = 1'b1;
                @(posedge aclk);
                @(negedge aclk);
                axis_host_in_user[1].tready = 1'b0;
            end else begin
                int timeout;
                timeout = 0;
                while (dut.ingress_rejected == rejected_before && timeout < 32) begin
                    @(posedge aclk);
                    timeout++;
                end
                if (dut.ingress_rejected != rejected_before + 1 ||
                    axis_host_in_user[0].tvalid || axis_host_in_user[1].tvalid)
                    $fatal(1, "unavailable slot did not reject syndrome");
            end
        end
    endtask

    task automatic send_syndrome(input logic [31:0] capability,
                                 input logic [31:0] context_id,
                                 input logic [31:0] source_endpoint,
                                 input logic [31:0] round_id,
                                 input int expected_slot,
                                 input logic expect_accept);
        send_syndrome_record(capability, context_id, source_endpoint,
                             round_id, 32'd0, 1'b1, expected_slot,
                             expect_accept);
    endtask

    task automatic send_multibeat_eor_with_latency_trigger(
        input int route_slot
    );
        logic [511:0] first;
        int output_beats;
        begin
            first = record_header(QSHELL_CLASS_SYNDROME,
                32'hd00d, 32'h13, 32'h23, 0,
                32'h10001, 32'd0, 0);
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd17;
            first[QSHELL_RECORD_SEQUENCE_LSB +: 32] = 32'd1;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = first;
            axis_host_in_shell[0].tkeep = 64'hffff_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b0;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;

            force dut.inst_route_dispatcher.route_health_event_valid[
                route_slot] = 1'b1;
            force dut.inst_route_dispatcher.route_health_event_route_version[
                route_slot] = 32'd7;
            force dut.inst_route_dispatcher.route_health_event_service_generation[
                route_slot] = dut.service_generation[0];

            axis_host_in_user[0].tready = 1'b1;
            axis_host_in_shell[0].tdata = 512'h5a;
            axis_host_in_shell[0].tkeep = 64'h1;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            output_beats = 0;
            while (output_beats != 2) begin
                @(posedge aclk);
                if (axis_host_in_user[0].tvalid &&
                    axis_host_in_user[0].tready) begin
                    if (output_beats == 0 &&
                        (axis_host_in_user[0].tdata[
                             QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                             32'h30 ||
                         axis_host_in_user[0].tdata[
                             QSHELL_ROUTE_VERSION_LSB +: 32] != 32'd7))
                        $fatal(1, "multi-beat EOR changed owner prematurely");
                    output_beats++;
                end
            end
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b0;
            release dut.inst_route_dispatcher.route_health_event_valid[
                route_slot];
            release dut.inst_route_dispatcher.route_health_event_route_version[
                route_slot];
            release dut.inst_route_dispatcher.route_health_event_service_generation[
                route_slot];
        end
    endtask

    task automatic send_correction(input int physical_slot,
                                   input logic [31:0] capability,
                                   input logic [31:0] context_id,
                                   input logic [31:0] producer_endpoint,
                                   input logic [31:0] destination_endpoint,
                                   input logic [31:0] round_id,
                                   input logic [31:0] route_version,
                                   input logic expect_accept);
        logic [511:0] record_data;
        logic [63:0] rejected_before;
        logic [63:0] producer_accept_cycle;
        logic ready_before_valid;
        begin
            record_data = record_header(QSHELL_CLASS_CORRECTION,
                capability, context_id, producer_endpoint,
                destination_endpoint, 32'h10002, round_id, route_version);
            rejected_before = dut.corrections_rejected;
            @(negedge aclk);
            if (physical_slot == 0) begin
                ready_before_valid = axis_host_out_user[0].tready;
                axis_host_out_user[0].tdata = record_data;
                axis_host_out_user[0].tkeep = 64'h0000_ffff_ffff_ffff;
                axis_host_out_user[0].tlast = 1'b1;
                axis_host_out_user[0].tvalid = 1'b1;
                #1;
                if (axis_host_out_user[0].tready !== ready_before_valid)
                    $fatal(1, "slot valid fed combinationally back into ready");
                do @(posedge aclk); while (!axis_host_out_user[0].tready);
                producer_accept_cycle = dut.telemetry_cycle;
                @(negedge aclk);
                axis_host_out_user[0].tvalid = 1'b0;
            end else begin
                ready_before_valid = axis_host_out_user[1].tready;
                axis_host_out_user[1].tdata = record_data;
                axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
                axis_host_out_user[1].tlast = 1'b1;
                axis_host_out_user[1].tvalid = 1'b1;
                #1;
                if (axis_host_out_user[1].tready !== ready_before_valid)
                    $fatal(1, "slot valid fed combinationally back into ready");
                do @(posedge aclk); while (!axis_host_out_user[1].tready);
                producer_accept_cycle = dut.telemetry_cycle;
                @(negedge aclk);
                axis_host_out_user[1].tvalid = 1'b0;
            end
            if (expect_accept) begin
                while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
                if (axis_host_out_shell[0].tdata !== record_data)
                    $fatal(1, "validated correction changed");
                axis_host_out_shell[0].tready = 1'b1;
                @(posedge aclk);
                @(negedge aclk);
                axis_host_out_shell[0].tready = 1'b0;
            end else begin
                for (int wait_cycles = 0;
                     wait_cycles < 64 &&
                     dut.corrections_rejected == rejected_before;
                     wait_cycles++)
                    @(posedge aclk);
                if (dut.corrections_rejected != rejected_before + 1 ||
                    axis_host_out_shell[0].tvalid)
                    $fatal(1, "invalid correction producer or generation was not rejected");
            end
            if (dut.correction_input_complete_cycle <=
                producer_accept_cycle + 64'd1)
                $fatal(1, "two-stage return capture latency was not observed");
            repeat (3) @(posedge aclk);
        end
    endtask

    task automatic contend_correction_slots(
        input logic [31:0] round_id
    );
        logic [511:0] correction_data;
        logic [63:0] accepted_before;
        logic [63:0] rejected_before;
        begin
            while (dut.correction_source_active ||
                   !dut.correction_router_idle ||
                   !(&dut.correction_buffer_idle))
                @(negedge aclk);
            correction_data = record_header(QSHELL_CLASS_CORRECTION,
                32'hcafe, 32'h10, 32'h40, 32'h50,
                32'h10002, round_id, 32'd7);
            accepted_before = dut.corrections_accepted;
            rejected_before = dut.corrections_rejected;
            @(negedge aclk);
            axis_host_out_user[0].tdata = correction_data;
            axis_host_out_user[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_out_user[0].tlast = 1'b1;
            axis_host_out_user[0].tvalid = 1'b1;
            axis_host_out_user[1].tdata = correction_data;
            axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_out_user[1].tlast = 1'b1;
            axis_host_out_user[1].tvalid = 1'b1;

            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
            if (dut.correction_source_slot != 0 ||
                !dut.correction_source_active ||
                !dut.correction_buffer_idle[1] ||
                axis_host_out_user[1].tready)
                $fatal(1, "unselected correction producer was granted/captured");

            while (dut.corrections_rejected == rejected_before) begin
                if (dut.correction_source_active &&
                    dut.correction_source_slot == 0 &&
                    (!dut.correction_buffer_idle[1] ||
                     axis_host_out_user[1].tready))
                    $fatal(1, "non-owner correction slot entered return buffer");
                @(posedge aclk);
            end
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk);
            axis_host_out_user[1].tvalid = 1'b0;
            while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
            if (axis_host_out_shell[0].tdata !== correction_data ||
                dut.corrections_rejected != rejected_before + 1 ||
                dut.corrections_accepted != accepted_before + 1)
                $fatal(1, "contended correction ownership/data mismatch");
            axis_host_out_shell[0].tready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            axis_host_out_shell[0].tready = 1'b0;
            repeat (3) @(posedge aclk);
        end
    endtask

    task automatic queue_correction_across_generation_change(
        input logic [31:0] round_id
    );
        logic [511:0] correction_first;
        logic [63:0] accepted_before;
        logic [63:0] rejected_before;
        int timeout;
        begin
            correction_first = record_header(QSHELL_CLASS_CORRECTION,
                32'hcafe, 32'h10, 32'h40, 32'h50,
                32'h10002, round_id, 32'd7);
            correction_first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd80;
            accepted_before = dut.corrections_accepted;
            rejected_before = dut.corrections_rejected;
            force dut.inst_correction_validator.s_tready = 1'b0;
            @(negedge aclk);
            axis_host_out_user[1].tdata = correction_first;
            axis_host_out_user[1].tkeep = '1;
            axis_host_out_user[1].tlast = 1'b0;
            axis_host_out_user[1].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk);
            axis_host_out_user[1].tvalid = 1'b0;
            timeout = 0;
            while (dut.correction_ingress_idle && timeout < 16) begin
                @(posedge aclk);
                timeout++;
            end
            if (dut.correction_ingress_idle ||
                !dut.correction_buffer_idle[1])
                $fatal(1, "return beat did not reach shared core FIFO");

            // This live service-state update is allowed while the shared FIFO
            // owns a partial response. Keep the producer connected and send
            // the last beat under the new push-time generation.
            set_service_state(32'h40, 1'b0, 1'b0, 32'h2b);
            if (dut.service_generation[1] != 2 || dut.service_available[1])
                $fatal(1, "interleaved service update did not advance generation");
            @(negedge aclk);
            axis_host_out_user[1].tdata = 512'h8877_6655_4433_2211;
            axis_host_out_user[1].tkeep = '1;
            axis_host_out_user[1].tlast = 1'b1;
            axis_host_out_user[1].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk);
            axis_host_out_user[1].tvalid = 1'b0;
            timeout = 0;
            while (dut.correction_ingress_idle && timeout < 16) begin
                @(posedge aclk);
                timeout++;
            end
            if (dut.correction_ingress_idle ||
                dut.correction_buffer_idle[1])
                $fatal(1, "continuation did not populate regional FIFO behind core FIFO");
            release dut.inst_correction_validator.s_tready;

            timeout = 0;
            while (dut.corrections_rejected == rejected_before &&
                   timeout < 128) begin
                @(posedge aclk);
                timeout++;
            end
            if (dut.corrections_rejected != rejected_before + 1 ||
                dut.corrections_accepted != accepted_before ||
                axis_host_out_shell[0].tvalid)
                $fatal(1, "queued old-generation return was not rejected once");
            timeout = 0;
            while ((dut.correction_source_active ||
                    !dut.correction_buffer_idle[1] ||
                    !dut.correction_ingress_idle ||
                    !dut.correction_router_idle) && timeout < 128) begin
                @(posedge aclk);
                timeout++;
            end
            if (dut.correction_source_active ||
                !dut.correction_buffer_idle[1] ||
                !dut.correction_ingress_idle ||
                !dut.correction_router_idle)
                $fatal(1, "stale queued return did not drain after rejection");
        end
    endtask

    task automatic reset_with_partial_correction();
        logic [511:0] first;
        logic [63:0] rejected_before;
        int timeout;
        begin
            first = record_header(QSHELL_CLASS_CORRECTION,
                32'hd00d, 32'h13, 32'h30, 32'h53,
                32'h10002, 32'd0, 32'd8);
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd272;
            rejected_before = dut.corrections_rejected;
            @(negedge aclk);
            axis_host_out_user[0].tdata = first;
            axis_host_out_user[0].tkeep = '1;
            axis_host_out_user[0].tlast = 1'b0;
            axis_host_out_user[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
            timeout = 0;
            while ((!dut.inst_correction_validator.s_tready ||
                    dut.correction_router_idle ||
                    dut.corrections_rejected != rejected_before) &&
                   timeout < 64) begin
                @(posedge aclk);
                timeout++;
            end
            if (!dut.inst_correction_validator.s_tready ||
                dut.correction_router_idle ||
                dut.corrections_rejected != rejected_before)
                $fatal(1, "validator did not expose continuation-ready for partial record");

            force dut.inst_correction_validator.s_tready = 1'b0;
            for (int continuation = 0; continuation < 4; continuation++) begin
                @(negedge aclk);
                axis_host_out_user[0].tdata =
                    512'(64'h8877_6655_4433_2200 + continuation);
                axis_host_out_user[0].tkeep = '1;
                axis_host_out_user[0].tlast = continuation == 3;
                axis_host_out_user[0].tvalid = 1'b1;
                do @(posedge aclk); while (!axis_host_out_user[0].tready);
                @(negedge aclk);
                axis_host_out_user[0].tvalid = 1'b0;
            end
            #1;
            if (dut.correction_buffer_idle[0] ||
                dut.correction_ingress_idle ||
                dut.correction_router_idle ||
                dut.corrections_rejected != rejected_before ||
                axis_host_out_user[0].tready)
                $fatal(1, "partial return did not fill both stages under stall");

            aresetn = 1'b0;
            @(posedge aclk);
            @(negedge aclk);
            release dut.inst_correction_validator.s_tready;
            aresetn = 1'b1;
            repeat (3) @(posedge aclk);
            if (!(&dut.correction_buffer_idle) ||
                dut.correction_source_active ||
                !dut.correction_router_idle ||
                axis_host_out_shell[0].tvalid)
                $fatal(1, "global reset failed to cancel partial/queued return");
        end
    endtask

    task automatic legacy_enqueue(input logic [511:0] payload,
                                  input logic last);
        @(negedge aclk);
        axis_host_in_shell[0].tdata = payload;
        axis_host_in_shell[0].tkeep = 64'h0fff;
        axis_host_in_shell[0].tlast = last;
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_out_user[0].tdata = ~payload;
        axis_host_out_user[0].tkeep = 64'h00ff;
        axis_host_out_user[0].tlast = last;
        axis_host_out_user[0].tvalid = 1'b1;
        fork
            begin
                do @(posedge aclk); while (!axis_host_in_shell[0].tready);
                @(negedge aclk);
                axis_host_in_shell[0].tvalid = 1'b0;
            end
            begin
                do @(posedge aclk); while (!axis_host_out_user[0].tready);
                @(negedge aclk);
                axis_host_out_user[0].tvalid = 1'b0;
            end
        join
    endtask

    task automatic legacy_ingress_enqueue(input logic [511:0] payload,
                                          input logic last);
        @(negedge aclk);
        axis_host_in_shell[0].tdata = payload;
        axis_host_in_shell[0].tkeep = 64'h0fff;
        axis_host_in_shell[0].tlast = last;
        axis_host_in_shell[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
    endtask

    task automatic legacy_ingress_drain(input logic [511:0] payload,
                                        input logic last);
        @(negedge aclk);
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata !== payload ||
            axis_host_in_user[0].tkeep !== 64'h0fff ||
            axis_host_in_user[0].tlast !== last)
            $fatal(1, "registered legacy ingress lost or reordered a beat");
        axis_host_in_user[0].tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_user[0].tready = 1'b0;
    endtask

    task automatic legacy_ingress_throughput;
        integer accepted;
        integer delivered;
        integer cycles;
        logic did_push;
        logic did_pop;
        logic output_started;
        begin
            accepted = 0;
            delivered = 0;
            cycles = 0;
            output_started = 1'b0;
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b1;
            while (delivered < 32 && cycles < 48) begin
                axis_host_in_shell[0].tvalid = accepted < 32;
                axis_host_in_shell[0].tdata = 512'(64'hd00d_0000 + accepted);
                axis_host_in_shell[0].tkeep = 64'hffff_ffff_ffff_fffe ^ 64'(accepted);
                axis_host_in_shell[0].tlast = (accepted % 4) == 3;
                #1;
                did_push = axis_host_in_shell[0].tvalid && axis_host_in_shell[0].tready;
                did_pop = axis_host_in_user[0].tvalid && axis_host_in_user[0].tready;
                if (output_started && !axis_host_in_user[0].tvalid)
                    $fatal(1, "registered legacy ingress pipeline inserted a steady-state bubble");
                if (did_pop) begin
                    if (axis_host_in_user[0].tdata !== 512'(64'hd00d_0000 + delivered) ||
                        axis_host_in_user[0].tkeep !== (64'hffff_ffff_ffff_fffe ^ 64'(delivered)) ||
                        axis_host_in_user[0].tlast !== ((delivered % 4) == 3))
                        $fatal(1, "registered legacy ingress pipeline reordered/corrupted data or packet boundary");
                    output_started = 1'b1;
                end
                @(posedge aclk);
                if (did_push) accepted++;
                if (did_pop) delivered++;
                cycles++;
                @(negedge aclk);
            end
            axis_host_in_shell[0].tvalid = 1'b0;
            axis_host_in_user[0].tready = 1'b0;
            if (accepted != 32 || delivered != 32 || cycles >= 48)
                $fatal(1, "registered legacy ingress did not sustain its source/consumer stream");
        end
    endtask

    task automatic legacy_drain(input logic [511:0] payload,
                                input logic last);
        @(negedge aclk);
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata !== payload ||
            axis_host_in_user[0].tkeep !== 64'h0fff ||
            axis_host_in_user[0].tlast !== last ||
            !axis_host_out_shell[0].tvalid ||
            axis_host_out_shell[0].tdata !== ~payload ||
            axis_host_out_shell[0].tkeep !== 64'h00ff ||
            axis_host_out_shell[0].tlast !== last)
            $fatal(1, "legacy boundary lost or relabeled a beat");
        axis_host_in_user[0].tready = 1'b1;
        axis_host_out_shell[0].tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_user[0].tready = 1'b0;
        axis_host_out_shell[0].tready = 1'b0;
    endtask

    logic legacy_install_done;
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
        slot_decoupled = '0;
        command = '0;

        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_shell[1].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;
        axis_host_in_user[1].tready = 1'b0;
        axis_host_out_user[0].tvalid = 1'b0;
        axis_host_out_user[1].tvalid = 1'b0;
        axis_host_out_shell[0].tready = 1'b0;
        axis_host_out_shell[1].tready = 1'b0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        // Physical isolation flushes the legacy ingress and final per-slot
        // output queue atomically before the slot can be reused.
        for (int beat = 0; beat < 4; beat++)
            legacy_ingress_enqueue(512'hdead + beat, 1'b1);
        @(negedge aclk);
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata !== 512'hdead ||
            axis_host_in_shell[0].tready)
            $fatal(1, "legacy flush fixture did not fill both queues");
        slot_decoupled[0] = 1'b1;
        #1;
        if (axis_host_in_user[0].tvalid || axis_host_out_shell[0].tvalid ||
            axis_host_in_shell[0].tready || axis_host_out_user[0].tready)
            $fatal(1, "decouple acknowledged or exposed legacy traffic");
        repeat (2) @(posedge aclk);
        @(negedge aclk);
        slot_decoupled[0] = 1'b0;
        repeat (2) @(posedge aclk);
        if (axis_host_in_user[0].tvalid || axis_host_out_shell[0].tvalid)
            $fatal(1, "cancelled legacy data survived recouple");
        // The final per-slot output bank is after the legacy/scheduler source
        // selection: ingress acceptance reaches its valid one cycle later.
        axis_host_in_user[0].tready = 1'b0;
        legacy_ingress_enqueue(512'hf00d, 1'b1);
        if (axis_host_in_user[0].tvalid)
            $fatal(1, "legacy output cut did not add exactly one cycle");
        @(posedge aclk);
        #1;
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata !== 512'hf00d ||
            axis_host_in_user[0].tkeep !== 64'h0fff ||
            !axis_host_in_user[0].tlast)
            $fatal(1, "legacy output cut did not preserve its full tuple");
        axis_host_in_user[0].tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_user[0].tready = 1'b0;
        legacy_ingress_throughput();

        set_service(32'h30, 32'h10);
        set_service(32'h40, 32'h11);

        // Fill both two-entry registered legacy ingress stages with ordered
        // complete records, then hold another beat at the full upstream edge.
        for (int beat = 0; beat < 4; beat++)
            legacy_ingress_enqueue(512'h9000 + beat, 1'b1);
        @(negedge aclk);
        axis_host_in_shell[0].tdata = 512'h9004;
        axis_host_in_shell[0].tkeep = 64'h0fff;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tvalid = 1'b1;
        repeat (4) begin
            @(posedge aclk);
            @(negedge aclk);
            if (axis_host_in_shell[0].tready ||
                !axis_host_in_user[0].tvalid ||
                axis_host_in_user[0].tdata !== 512'h9000)
                $fatal(1, "full staged legacy ingress failed to hold backpressure/head beat");
        end
        initialize_command(16'd34, 32'h70, QSHELL_SET_QUIESCE_BYTES);
        command[128 +: 8] = 8'd1;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h70, 16'd0);
        repeat (4) begin
            @(posedge aclk);
            #1;
            if (axis_host_in_shell[0].tready || axis_host_in_user[0].tvalid)
                $fatal(1, "global quiesce did not pause the full ingress pipeline");
        end
        initialize_command(16'd34, 32'h71, QSHELL_SET_QUIESCE_BYTES);
        command[128 +: 8] = 8'd0;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h71, 16'd0);
        fork
            begin
                for (int beat = 0; beat < 4; beat++)
                    legacy_ingress_drain(512'h9000 + beat, 1'b1);
            end
            begin
                do @(posedge aclk); while (!axis_host_in_shell[0].tready);
                @(negedge aclk);
                axis_host_in_shell[0].tvalid = 1'b0;
            end
        join
        legacy_ingress_drain(512'h9004, 1'b1);

        legacy_enqueue(512'h1234, 1'b0);
        initialize_command(16'd34, 32'h80, QSHELL_SET_QUIESCE_BYTES);
        command[128 +: 8] = 8'd1;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h80, 16'd0);
        if (axis_host_in_user[0].tvalid || axis_host_out_shell[0].tvalid)
            $fatal(1, "legacy pause leaked buffered traffic");
        if (axis_host_in_user[0].tdata !== 512'h1234 ||
            axis_host_in_user[0].tkeep !== 64'h0fff ||
            axis_host_out_shell[0].tdata !== ~512'h1234 ||
            axis_host_out_shell[0].tkeep !== 64'h00ff ||
            axis_host_out_shell[0].tlast)
            $fatal(1, "legacy pause changed a stalled payload tuple");
        initialize_command(16'd34, 32'h81, QSHELL_SET_QUIESCE_BYTES);
        command[128 +: 8] = 8'd0;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h81, 16'd0);
        legacy_install_done = 1'b0;
        fork
            begin
                install_route(32'hcafe, 32'h10, 32'h20,
                              32'h40, 32'h50, 32'd0, 32'h12);
                legacy_install_done = 1'b1;
            end
            begin
                repeat (500) @(posedge aclk);
                if (legacy_install_done)
                    $fatal(1, "route configured over queued legacy data");
                legacy_drain(512'h1234, 1'b0);
                repeat (100) @(posedge aclk);
                if (legacy_install_done)
                    $fatal(1, "route configured inside an empty partial record");
                legacy_enqueue(512'h5678, 1'b1);
                repeat (4) @(posedge aclk);
                if (legacy_install_done)
                    $fatal(1, "route configured before physical legacy last");
                legacy_drain(512'h5678, 1'b1);
            end
            begin
                // Arrive after boundary reservation but BEFORE the request
                // handshake. The fence must remain continuous through request
                // acceptance and first-route publication, even though these
                // new valid signals make the raw idle predicate false.
                do @(negedge aclk);
                while (!dut.configuration_reserved);
                axis_host_in_shell[0].tdata = '0;
                axis_host_in_shell[0].tkeep = '0;
                axis_host_in_shell[0].tlast = 1'b1;
                axis_host_in_shell[0].tvalid = 1'b1;
                axis_host_out_user[0].tdata = '0;
                axis_host_out_user[0].tkeep = '0;
                axis_host_out_user[0].tlast = 1'b1;
                axis_host_out_user[0].tvalid = 1'b1;
                #1;
                while (!dut.correction_ownership.validation_active) begin
                    if (axis_host_in_shell[0].tready ||
                        axis_host_out_user[0].tready)
                        $fatal(1, "pending install accepted late legacy traffic");
                    @(negedge aclk);
                end
                fork
                    begin
                        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
                        @(negedge aclk);
                        axis_host_in_shell[0].tvalid = 1'b0;
                    end
                    begin
                        do @(posedge aclk); while (!axis_host_out_user[0].tready);
                        @(negedge aclk);
                        axis_host_out_user[0].tvalid = 1'b0;
                    end
                join
            end
        join
        repeat (40) @(posedge aclk);
        if (axis_host_in_user[0].tvalid || axis_host_out_shell[0].tvalid)
            $fatal(1, "late malformed traffic escaped mode transition");

        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd0, 1, 1'b1);
        send_correction(1, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd0, 32'd7, 1'b1);

        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd1, 1, 1'b1);
        contend_correction_slots(32'd1);
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b1);
        queue_correction_across_generation_change(32'd2);

        slot_decoupled[1] = 1'b1;
        @(posedge aclk);
        #1;
        if (dut.service_available[1] || dut.service_generation[1] != 3 ||
            !dut.service_available[0])
            $fatal(1, "slot decouple isolation mismatch");
        send_correction(1, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd1, 32'd7, 1'b0);
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b0);

        set_service_state(32'h40, 1'b0, 1'b0, 32'h13);
        if (dut.service_lifecycle[1] != 3'd0 || dut.service_available[1])
            $fatal(1, "empty slot remained available");
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b0);

        set_service_state(32'h40, 1'b1, 1'b0, 32'h14);
        if (dut.service_lifecycle[1] != 3'd1 || dut.service_available[1])
            $fatal(1, "decoupled slot did not enter loading");
        slot_decoupled[1] = 1'b0;
        @(posedge aclk);
        #1;
        if (dut.service_lifecycle[1] != 3'd2 || dut.service_available[1])
            $fatal(1, "recoupled slot did not enter resetting");
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b0);
        while (!dut.service_available[1]) @(posedge aclk);
        remove_route(32'hcafe, 32'h15);
        install_route(32'hcafe, 32'h10, 32'h20,
                      32'h40, 32'h50, 32'd2, 32'h16);
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b1);
        send_correction(1, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd2, 32'd7, 1'b1);

        set_service_state(32'h40, 1'b0, 1'b1, 32'h17);
        if (dut.service_lifecycle[1] != 3'd5 ||
            !dut.service_quarantined[1] || dut.service_available[1])
            $fatal(1, "faulty slot remained available");
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd3, 1, 1'b0);

        remove_route(32'hcafe, 32'h18);
        set_service_state(32'h40, 1'b1, 1'b0, 32'h19);
        while (!dut.service_available[1]) @(posedge aclk);
        install_route(32'hbeef, 32'h11, 32'h21,
                      32'h30, 32'h51, 32'd0, 32'h1a);
        send_syndrome(32'hbeef, 32'h11, 32'h21, 32'd0, 0, 1'b1);
        install_fallback(32'hbeef, 32'h40, 32'h1b);
        if (!dut.inst_route_dispatcher.route_fallback_valid[1] ||
            dut.inst_route_dispatcher.route_active_endpoint[1] != 32'h30)
            $fatal(1, "fallback installation changed the active owner");
        set_service_state(32'h40, 1'b0, 1'b0, 32'h25);
        trigger_fallback(32'hbeef, 32'h26, 16'd6);
        set_service_state(32'h40, 1'b1, 1'b0, 32'h27);
        while (!dut.service_available[1]) @(posedge aclk);
        trigger_fallback(32'hbeef, 32'h28, 16'd6);
        install_fallback(32'hbeef, 32'h40, 32'h29);
        force dut.inst_route_dispatcher.route_change_reason_commits[
            QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK] =
            64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.inst_route_dispatcher.route_change_reason_commits[
            QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK];
        trigger_fallback(32'hbeef, 32'h1c, 16'd0);
        if (dut.route_change_reason_commits[
                QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK] !=
                64'hffff_ffff_ffff_ffff)
            $fatal(1, "route-change reason count did not saturate");
        if (dut.inst_route_dispatcher.route_active_endpoint[1] != 32'h40 ||
            dut.inst_route_dispatcher.route_active_version[1] != 32'd8 ||
            dut.inst_route_dispatcher.route_fallback_valid[1] ||
            dut.inst_route_dispatcher.route_last_commit_reason[1] !=
                QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK)
            $fatal(1, "idle fallback did not commit atomically");
        send_correction(0, 32'hbeef, 32'h11, 32'h30, 32'h51,
                        32'd0, 32'd7, 1'b1);
        send_syndrome(32'hbeef, 32'h11, 32'h21, 32'd1, 1, 1'b1);

        // An idle active-service fault uses the same commit operation without
        // software participation.
        remove_route(32'hbeef, 32'h1d);
        install_route(32'hbabe, 32'h12, 32'h22,
                      32'h30, 32'h52, 32'd0, 32'h1e);
        install_fallback(32'hbabe, 32'h40, 32'h1f);
        // A live global quiesce must suppress automatic ownership changes,
        // even if the primary becomes unavailable while fallback is qualified.
        initialize_command(16'd34, 32'h30, QSHELL_SET_QUIESCE_BYTES);
        command[128] = 1'b1;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h30, 16'd0);
        set_service_state(32'h30, 1'b0, 1'b0, 32'h20);
        repeat (16) @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_endpoint[2] != 32'h30 ||
            dut.inst_route_dispatcher.route_pending_valid[2] ||
            !dut.inst_route_dispatcher.route_fallback_valid[2])
            $fatal(1, "quiesce permitted an automatic fallback");
        initialize_command(16'd34, 32'h31, QSHELL_SET_QUIESCE_BYTES);
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h31, 16'd0);
        while (dut.inst_route_dispatcher.route_active_endpoint[2] != 32'h40)
            @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_version[2] != 32'd8 ||
            dut.inst_route_dispatcher.route_last_commit_reason[2] !=
                QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE)
            $fatal(1, "service fault did not trigger fallback");

        // A route-qualified sticky latency level also commits at an idle
        // boundary and records its distinct reason.
        set_service_state(32'h30, 1'b1, 1'b0, 32'h21);
        while (!dut.service_available[0]) @(posedge aclk);
        remove_route(32'hbabe, 32'h22);
        install_route(32'hd00d, 32'h13, 32'h23,
                      32'h30, 32'h53, 32'd0, 32'h23);
        install_fallback(32'hd00d, 32'h40, 32'h24);
        send_syndrome_record(32'hd00d, 32'h13, 32'h23, 32'd0,
                             32'd0, 1'b0, 0, 1'b1);
        force dut.inst_route_dispatcher.route_health_event_valid[3] = 1'b1;
        force dut.inst_route_dispatcher.route_health_event_route_version[3] =
            32'd7;
        force dut.inst_route_dispatcher.route_health_event_service_generation[3] =
            dut.service_generation[0];
        while (!dut.inst_route_dispatcher.route_pending_valid[3])
            @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_endpoint[3] != 32'h30 ||
            dut.inst_route_dispatcher.route_pending_reason[3] !=
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD)
            $fatal(1, "open-round latency trigger changed ownership early");
        cancel_route_change(32'hd00d, 32'h2a);
        if (dut.inst_route_dispatcher.route_pending_valid[3] ||
            dut.inst_route_dispatcher.route_active_endpoint[3] != 32'h30)
            $fatal(1, "route-change cancellation changed active ownership");
        force dut.inst_route_dispatcher.route_health_event_valid[3] = 1'b0;
        force dut.inst_route_dispatcher.route_health_event_route_version[3] =
            32'd0;
        force dut.inst_route_dispatcher.route_health_event_service_generation[3] =
            32'd0;
        repeat (2) begin
            @(posedge aclk);
            #1;
        end
        send_multibeat_eor_with_latency_trigger(3);
        if (dut.inst_route_dispatcher.route_active_version[3] != 32'd8 ||
            dut.inst_route_dispatcher.route_last_commit_reason[3] !=
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD ||
            dut.route_change_reason_commits[
                QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE] != 1 ||
            dut.route_change_reason_commits[
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD] != 1)
            $fatal(1, "automatic route-change reason accounting mismatch");

        reset_with_partial_correction();
        if (axis_host_in_shell[1].tready)
            $fatal(1, "non-gateway host ingress was enabled");

        $display("qshell_slot_routing_tb: PASS");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "qshell_slot_routing_tb timeout");
    end
endmodule
