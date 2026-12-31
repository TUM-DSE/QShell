`timescale 1ns / 1ps

// Force and release targets need a constant index (IEEE 1800-2023 10.6.2), so
// these select the route dispatcher's health inputs of a slot with a case.
`define TB_FORCE_ROUTE_HEALTH_AT(I, VALID, VERSION, GENERATION) \
    begin \
        force dut.inst_route_dispatcher.route_health_event_valid[I] = VALID; \
        force dut.inst_route_dispatcher.health_payload_route_version[I] = VERSION; \
        force dut.inst_route_dispatcher.health_payload_service_generation[I] = GENERATION; \
    end
`define TB_FORCE_ROUTE_HEALTH(SLOT, VALID, VERSION, GENERATION) \
    case (SLOT) \
        0: `TB_FORCE_ROUTE_HEALTH_AT(0, VALID, VERSION, GENERATION) \
        1: `TB_FORCE_ROUTE_HEALTH_AT(1, VALID, VERSION, GENERATION) \
        2: `TB_FORCE_ROUTE_HEALTH_AT(2, VALID, VERSION, GENERATION) \
        3: `TB_FORCE_ROUTE_HEALTH_AT(3, VALID, VERSION, GENERATION) \
        default: $fatal(1, "route slot out of range"); \
    endcase
`define TB_RELEASE_ROUTE_HEALTH_AT(I) \
    begin \
        release dut.inst_route_dispatcher.route_health_event_valid[I]; \
        release dut.inst_route_dispatcher.health_payload_route_version[I]; \
        release dut.inst_route_dispatcher.health_payload_service_generation[I]; \
    end
`define TB_RELEASE_ROUTE_HEALTH(SLOT) \
    case (SLOT) \
        0: `TB_RELEASE_ROUTE_HEALTH_AT(0) \
        1: `TB_RELEASE_ROUTE_HEALTH_AT(1) \
        2: `TB_RELEASE_ROUTE_HEALTH_AT(2) \
        3: `TB_RELEASE_ROUTE_HEALTH_AT(3) \
        default: $fatal(1, "route slot out of range"); \
    endcase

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
    logic first_install_done;
    int test_phase = 0;
    // Slot 0's raw return handshake: where configuration fences hold a new
    // correction start. The slot edge in front of it is a credit buffer, so
    // a slot hands its beat over once and the fence holds it behind the link.
    wire slot0_raw_accept = dut.return_raw_valid[0] && dut.return_raw_ready[0];
    logic epoch_probe_active = 0, epoch_probe_seen = 0, epoch_terminal_seen = 0;
    logic lifecycle_probe = 0;
    // Directed safety check for the registered scheduler idle view: the
    // dispatcher may only see a route idle while the scheduler is idle for
    // it and no record of it is in the dispatch token cut.
    always @(posedge aclk) begin
        if (dut.service_aresetn && !dut.scheduler_flush)
            for (int route = 0; route < 4; route++)
                if (dut.scheduler_route_idle[route] &&
                    (!dut.scheduler_route_idle_raw[route] ||
                     dut.dispatch_token_route_busy[route]))
                    $fatal(1, "route %0d reported idle with a record in flight", route);
    end
    always @(posedge aclk) begin
        if (lifecycle_probe) begin
            if (axis_host_out_user[1].tvalid && axis_host_out_user[1].tready)
                $display("LIFECYCLE_PHYSICAL cycle=%0d last=%b live_generation=%0d keep=%h",
                    dut.telemetry_cycle, axis_host_out_user[1].tlast,
                    dut.service_generation[1], axis_host_out_user[1].tkeep);
            if (dut.correction_ownership.response_valid)
                $display("LIFECYCLE_OWNER cycle=%0d found=%b/%b version=%0d generation=%0d endpoint=%h",
                    dut.telemetry_cycle, dut.correction_ownership.route_found,
                    dut.correction_ownership.owner_found, dut.correction_ownership.route_version,
                    dut.correction_ownership.service_generation,
                    dut.correction_ownership.producer_endpoint_id);
        end
    end
    int epoch_local_terminals = 0, epoch_shared_terminals = 0, epoch_raw_tails = 0;
    int epoch_probe_offset = 0;
    always @(posedge aclk) begin
        if (epoch_probe_active) begin
            if (dut.scheduler_flush && !epoch_probe_seen) begin
                epoch_probe_seen = 1;
                $display("EPOCH_FLUSH t=%0t offset=%0d terminal_seen=%b local_empty=%b shared_empty=%b validator_idle=%b",
                    $time, epoch_probe_offset, epoch_terminal_seen, dut.return_empty[1],
                    dut.correction_merge_empty, dut.correction_router_idle);
                if (!epoch_terminal_seen) epoch_raw_tails++;
                else if (!dut.return_empty[1]) epoch_local_terminals++;
                else if (!dut.correction_merge_empty) epoch_shared_terminals++;
            end
            if (axis_host_out_user[1].tvalid && axis_host_out_user[1].tready &&
                axis_host_out_user[1].tlast)
                epoch_terminal_seen = 1;
            if (epoch_probe_seen &&
                (axis_host_out_shell[0].tvalid || dut.correction_ownership.accept_valid))
                $fatal(1, "reset-aborted return reached legacy/trusted output");
        end
    end
    logic [511:0] ingress_first_beat;
    logic trace_sequence_override = 1'b0;
    logic [31:0] trace_sequence_value = '0;
    logic [31:0] trace_epoch;
    logic [31:0] trace_count;
    logic [31:0] trace_flags;
    logic [31:0] trace_slot;
    logic [31:0] trace_endpoint;
    logic [31:0] trace_context;
    logic [31:0] trace_round;
    logic [31:0] trace_schema;
    logic [31:0] trace_capability;
    logic [31:0] trace_route_version;
    logic [31:0] trace_generation;
    logic [31:0] trace_sequence;
    integer babe_route_index = 0;
    integer d00d_route_index = 0;
    logic [511:0] last_syndrome_output_data;
    logic [63:0] last_syndrome_handshake_cycles;
    logic [511:0] disabled_syndrome_output_data;
    logic [63:0] disabled_syndrome_handshake_cycles;
    logic [511:0] output_compare_mask;
    logic [63:0] trace_start_cycle;
    logic [63:0] trace_end_cycle;
    logic trace_observe = 1'b0;
    logic [63:0] observed_start_cycle [N_REGIONS];
    logic [63:0] observed_end_cycle [N_REGIONS];
    qshell_dynamic_service #(.SLOT_TRACE_ENABLE(1'b1)) dut (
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
        if (lifecycle_probe)
            $display("LIFECYCLE_COMMAND id=%h opcode=%0d result=%0d generation1=%0d",
                request_id, command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16],
                value[15:0], dut.service_generation[1]);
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

    task automatic slot_trace_command(input logic [15:0] opcode,
                                      input logic [31:0] request_id);
        initialize_command(opcode, request_id, 16'd0);
        submit(16'd16, request_id, 16'd0);
    endtask

    task automatic read_slot_trace_status(output logic [31:0] epoch_out,
                                          output logic [31:0] count_out,
                                          output logic [31:0] flags_out);
        initialize_command(16'd63, 32'h700, 16'd0);
        submit(16'd16, 32'h700, 16'd0);
        read64(64'h190, value);
        epoch_out = value[31:0];
        read64(64'h198, value);
        count_out = value[31:0];
        flags_out = value[63:32];
    endtask

    always @(posedge aclk) begin
        if (trace_observe) begin
            for (int slot = 0; slot < N_REGIONS; slot++) begin
                if (dut.slot_trace_request_accept[slot])
                    observed_start_cycle[slot] <= dut.telemetry_cycle;
                if (dut.slot_trace_correction_last_accept[slot])
                    observed_end_cycle[slot] <= dut.telemetry_cycle;
            end
        end
    end

    task automatic read_slot_trace_record(input logic [31:0] epoch_in,
                                          input logic [31:0] index,
                                          output logic [31:0] slot_out,
                                          output logic [31:0] endpoint_out,
                                          output logic [31:0] context_out,
                                          output logic [31:0] round_out,
                                          output logic [31:0] schema_out,
                                          output logic [31:0] capability_out,
                                          output logic [31:0] route_version_out,
                                          output logic [31:0] generation_out,
                                          output logic [31:0] sequence_out,
                                          output logic [63:0] start_cycle_out,
                                          output logic [63:0] end_cycle_out);
        initialize_command(16'd64, 32'h701 + index,
                           QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES);
        command[128 +: 32] = epoch_in;
        command[160 +: 32] = index;
        command[192 +: 32] = 0;
        submit(16 + QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES,
               32'h701 + index, 16'd0);
        read64(64'h190, value);
        slot_out = value[31:0];
        endpoint_out = value[63:32];
        read64(64'h198, value);
        context_out = value[31:0];
        round_out = value[63:32];
        read64(64'h1a0, value);
        schema_out = value[31:0];
        capability_out = value[63:32];
        read64(64'h1a8, value);
        route_version_out = value[31:0];
        generation_out = value[63:32];
        read64(64'h1b0, value);
        start_cycle_out = value;
        read64(64'h1b8, value);
        end_cycle_out = value;
        initialize_command(16'd64, 32'h711 + index,
                           QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES);
        command[128 +: 32] = epoch_in;
        command[160 +: 32] = index;
        command[192 +: 32] = 1;
        submit(16 + QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES,
               32'h711 + index, 16'd0);
        read64(64'h190, value);
        sequence_out = value[31:0];
    endtask

    task automatic read_slot_trace_with_concurrent_clear(
        input logic [31:0] expected_epoch
    );
        begin
            initialize_command(16'd64, 32'h720,
                               QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES);
            command[128 +: 32] = expected_epoch;
            command[160 +: 32] = 0;
            command[192 +: 32] = 0;
            fork
                begin
                    wait (dut.slot_trace_read_request);
                    @(negedge aclk);
                    force dut.slot_trace_clear_effective = 1'b1;
                    @(posedge aclk);
                    @(negedge aclk);
                    release dut.slot_trace_clear_effective;
                end
                submit(16 + QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES,
                       32'h720, 16'd6);
            join
        end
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

    task automatic remove_fallback(input logic [31:0] capability,
                                   input logic [31:0] request_id);
        initialize_command(16'd48, request_id,
                           QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 + QSHELL_ROUTE_FALLBACK_CAPABILITY_ID_LSB +: 32] =
            capability;
        submit(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES, request_id, 16'd0);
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

    task automatic read_route_binding(input logic [31:0] capability,
                                      input logic [31:0] request_id);
        initialize_command(16'd51, request_id,
                           QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES, request_id, 16'd0);
    endtask

    task automatic read_route_binding_with_held_correction_start;
        int timeout;
        logic [63:0] rejected_before;
        begin
            fork
                read_route_binding(32'hcafe, 32'h12c);
                begin
                    wait (dut.control_route_config.valid);
                    rejected_before = dut.corrections_rejected;
                    @(negedge aclk);
                    axis_host_out_user[0].tdata = '0;
                    axis_host_out_user[0].tkeep = '0;
                    axis_host_out_user[0].tlast = 1'b1;
                    axis_host_out_user[0].tvalid = 1'b1;
                    do @(posedge aclk); while (!axis_host_out_user[0].tready);
                    @(negedge aclk);
                    axis_host_out_user[0].tvalid = 1'b0;

                    timeout = 0;
                    while (!(dut.dispatcher_route_config.valid &&
                             dut.dispatcher_route_config.ready) &&
                           timeout < 64) begin
                        @(posedge aclk);
                        if (slot0_raw_accept)
                            $fatal(1, "correction start handshook before READ_BINDING capture");
                        @(negedge aclk);
                        timeout++;
                    end
                    if (!(dut.dispatcher_route_config.valid &&
                          dut.dispatcher_route_config.ready))
                        $fatal(1, "READ_BINDING request capture timed out");

                    // The config request is captured first; afterward the
                    // held start completes its raw handshake and the
                    // malformed correction is rejected without output.
                    @(posedge aclk);
                    if (slot0_raw_accept)
                        $fatal(1, "correction start handshook on READ_BINDING capture edge");
                    timeout = 0;
                    while (!slot0_raw_accept && timeout < 64) begin
                        @(posedge aclk);
                        timeout++;
                    end
                    if (!slot0_raw_accept)
                        $fatal(1, "held correction start did not resume after READ_BINDING capture");
                    @(negedge aclk);
                    timeout = 0;
                    while (dut.corrections_rejected == rejected_before &&
                           timeout < 64) begin
                        @(posedge aclk);
                        timeout++;
                    end
                    if (dut.corrections_rejected != rejected_before + 1 ||
                        axis_host_out_shell[0].tvalid)
                        $fatal(1, "post-READ_BINDING malformed correction did not fail closed");
                end
                begin
                    int response_timeout;
                    response_timeout = 0;
                    while (!(dut.control_route_config.response_valid &&
                             dut.control_route_config.response_ready) &&
                           response_timeout < 8192) begin
                        @(posedge aclk);
                        response_timeout++;
                    end
                    if (!(dut.control_route_config.response_valid &&
                          dut.control_route_config.response_ready))
                        $fatal(1, "READ_BINDING response handshake timed out");
                    if (dut.control_route_config.read_decoder_endpoint_id !=
                        32'h40)
                        $fatal(1, "READ_BINDING returned a stale active endpoint");
                end
            join
        end
    endtask

    task automatic remove_route(input logic [31:0] capability,
                                input logic [31:0] request_id);
        initialize_command(16'd3, request_id,
                           QSHELL_REMOVE_ROUTE_BYTES);
        command[128 +: 32] = capability;
        submit(16 + QSHELL_REMOVE_ROUTE_BYTES,
               request_id, 16'd0);
    endtask

    task automatic fence_route(input logic [31:0] capability,
                               input logic [31:0] request_id);
        initialize_command(16'd59, request_id, 16'd4);
        command[128 +: 32] = capability;
        submit(16'd20, request_id, 16'd0);
    endtask

    task automatic stage_route(input logic [31:0] capability,
                               input logic [31:0] endpoint,
                               input logic [31:0] request_id);
        initialize_command(16'd2, request_id, QSHELL_STAGE_ROUTE_BYTES);
        command[128 + QSHELL_STAGE_ROUTE_CAPABILITY_ID_LSB +: 32] =
            capability;
        command[128 + QSHELL_STAGE_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] =
            endpoint;
        submit(16 + QSHELL_STAGE_ROUTE_BYTES, request_id, 16'd0);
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
        logic [63:0] request_start_cycle;
        begin
            request_start_cycle = dut.telemetry_cycle;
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
            if (expect_accept) begin
                case (expected_slot)
                    0: while (!axis_host_in_user[0].tvalid) @(negedge aclk);
                    1: while (!axis_host_in_user[1].tvalid) @(negedge aclk);
`ifdef TEST_REGIONS_3
                    2: while (!axis_host_in_user[2].tvalid) @(negedge aclk);
`endif
`ifdef TEST_REGIONS_5
                    2: while (!axis_host_in_user[2].tvalid) @(negedge aclk);
                    3: while (!axis_host_in_user[3].tvalid) @(negedge aclk);
                    4: while (!axis_host_in_user[4].tvalid) @(negedge aclk);
`endif
                    default: $fatal(1, "unexpected expected slot %0d",
                                    expected_slot);
                endcase
                if ((expected_slot != 0 && axis_host_in_user[0].tvalid) ||
                    (N_REGIONS > 1 && expected_slot != 1 &&
                     axis_host_in_user[1].tvalid) ||
`ifdef TEST_REGIONS_3
                    (expected_slot != 2 && axis_host_in_user[2].tvalid) ||
`endif
`ifdef TEST_REGIONS_5
                    (expected_slot != 2 && axis_host_in_user[2].tvalid) ||
                    (expected_slot != 3 && axis_host_in_user[3].tvalid) ||
                    (expected_slot != 4 && axis_host_in_user[4].tvalid) ||
`endif
                    1'b0)
                    $fatal(1, "syndrome leaked to an unintended slot");
                case (expected_slot)
                    0: begin
                        if (axis_host_in_user[0].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[0])
                            $fatal(1, "slot 0 syndrome binding mismatch");
                        axis_host_in_user[0].tready = 1'b1;
                    end
                    1: begin
                        if (axis_host_in_user[1].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[1])
                            $fatal(1, "slot 1 syndrome binding mismatch");
                        axis_host_in_user[1].tready = 1'b1;
                    end
`ifdef TEST_REGIONS_3
                    2: begin
                        if (axis_host_in_user[2].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[2])
                            $fatal(1, "slot 2 syndrome binding mismatch");
                        axis_host_in_user[2].tready = 1'b1;
                    end
`endif
`ifdef TEST_REGIONS_5
                    2: begin
                        if (axis_host_in_user[2].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[2])
                            $fatal(1, "slot 2 syndrome binding mismatch");
                        axis_host_in_user[2].tready = 1'b1;
                    end
                    3: begin
                        if (axis_host_in_user[3].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[3])
                            $fatal(1, "slot 3 syndrome binding mismatch");
                        axis_host_in_user[3].tready = 1'b1;
                    end
                    4: begin
                        if (axis_host_in_user[4].tdata[
                                QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                            dut.service_endpoint_id[4])
                            $fatal(1, "slot 4 syndrome binding mismatch");
                        axis_host_in_user[4].tready = 1'b1;
                    end
`endif
                    default: $fatal(1, "unexpected expected slot %0d",
                                    expected_slot);
                endcase
                @(posedge aclk);
                case (expected_slot)
                    0: last_syndrome_output_data = axis_host_in_user[0].tdata;
                    1: last_syndrome_output_data = axis_host_in_user[1].tdata;
`ifdef TEST_REGIONS_3
                    2: last_syndrome_output_data = axis_host_in_user[2].tdata;
`endif
`ifdef TEST_REGIONS_5
                    2: last_syndrome_output_data = axis_host_in_user[2].tdata;
                    3: last_syndrome_output_data = axis_host_in_user[3].tdata;
                    4: last_syndrome_output_data = axis_host_in_user[4].tdata;
`endif
                    default: $fatal(1, "unexpected measured service slot");
                endcase
                last_syndrome_handshake_cycles =
                    dut.telemetry_cycle - request_start_cycle;
                @(negedge aclk);
                case (expected_slot)
                    0: axis_host_in_user[0].tready = 1'b0;
                    1: axis_host_in_user[1].tready = 1'b0;
`ifdef TEST_REGIONS_3
                    2: axis_host_in_user[2].tready = 1'b0;
`endif
`ifdef TEST_REGIONS_5
                    2: axis_host_in_user[2].tready = 1'b0;
                    3: axis_host_in_user[3].tready = 1'b0;
                    4: axis_host_in_user[4].tready = 1'b0;
`endif
                endcase
            end else begin
                int timeout;
                timeout = 0;
                while (dut.ingress_rejected == rejected_before && timeout < 32) begin
                    @(posedge aclk);
                    timeout++;
                end
                if (dut.ingress_rejected != rejected_before + 1)
                    $fatal(1, "unavailable slot did not reject syndrome");
                if (axis_host_in_user[0].tvalid ||
                    (N_REGIONS > 1 && axis_host_in_user[1].tvalid)
`ifdef TEST_REGIONS_3
                    || axis_host_in_user[2].tvalid
`endif
`ifdef TEST_REGIONS_5
                    || axis_host_in_user[2].tvalid ||
                    axis_host_in_user[3].tvalid || axis_host_in_user[4].tvalid
`endif
                    )
                    $fatal(1, "rejected syndrome leaked to an output slot");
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

            `TB_FORCE_ROUTE_HEALTH(route_slot, 1'b1, 32'd7, dut.service_generation[0])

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
            `TB_RELEASE_ROUTE_HEALTH(route_slot)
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
        logic [63:0] record_keep;
        logic [63:0] rejected_before;
        begin
            record_data = record_header(QSHELL_CLASS_CORRECTION,
                capability, context_id, producer_endpoint,
                destination_endpoint, 32'h10002, round_id, route_version);
            if (trace_sequence_override)
                record_data[QSHELL_RECORD_SEQUENCE_LSB +: 32] =
                    trace_sequence_value;
            record_keep = 64'h0000_ffff_ffff_ffff;
            if (physical_slot >= 2) begin
                record_data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd8;
                record_data[384 +: 64] = 64'h5a5a_cafe_1234_beef;
                record_keep = 64'h00ff_ffff_ffff_ffff;
            end
            rejected_before = dut.corrections_rejected;
            @(negedge aclk);
            case (physical_slot)
                0: begin
                    axis_host_out_user[0].tdata = record_data;
                    axis_host_out_user[0].tkeep = record_keep;
                    axis_host_out_user[0].tlast = 1'b1;
                    axis_host_out_user[0].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[0].tready);
                    @(negedge aclk);
                    axis_host_out_user[0].tvalid = 1'b0;
                end
                1: begin
                    axis_host_out_user[1].tdata = record_data;
                    axis_host_out_user[1].tkeep = record_keep;
                    axis_host_out_user[1].tlast = 1'b1;
                    axis_host_out_user[1].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[1].tready);
                    @(negedge aclk);
                    axis_host_out_user[1].tvalid = 1'b0;
                end
`ifdef TEST_REGIONS_3
                2: begin
                    axis_host_out_user[2].tdata = record_data;
                    axis_host_out_user[2].tkeep = record_keep;
                    axis_host_out_user[2].tlast = 1'b1;
                    axis_host_out_user[2].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[2].tready);
                    @(negedge aclk);
                    axis_host_out_user[2].tvalid = 1'b0;
                end
`endif
`ifdef TEST_REGIONS_5
                2: begin
                    axis_host_out_user[2].tdata = record_data;
                    axis_host_out_user[2].tkeep = record_keep;
                    axis_host_out_user[2].tlast = 1'b1;
                    axis_host_out_user[2].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[2].tready);
                    @(negedge aclk);
                    axis_host_out_user[2].tvalid = 1'b0;
                end
                3: begin
                    axis_host_out_user[3].tdata = record_data;
                    axis_host_out_user[3].tkeep = record_keep;
                    axis_host_out_user[3].tlast = 1'b1;
                    axis_host_out_user[3].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[3].tready);
                    @(negedge aclk);
                    axis_host_out_user[3].tvalid = 1'b0;
                end
                4: begin
                    axis_host_out_user[4].tdata = record_data;
                    axis_host_out_user[4].tkeep = record_keep;
                    axis_host_out_user[4].tlast = 1'b1;
                    axis_host_out_user[4].tvalid = 1'b1;
                    do @(posedge aclk);
                    while (!axis_host_out_user[4].tready);
                    @(negedge aclk);
                    axis_host_out_user[4].tvalid = 1'b0;
                end
`endif
                default: $fatal(1, "unexpected correction physical slot %0d",
                                physical_slot);
            endcase
            if (expect_accept) begin
                while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
                if (axis_host_out_shell[0].tdata !== record_data ||
                    axis_host_out_shell[0].tkeep !== record_keep ||
                    !axis_host_out_shell[0].tlast)
                    $fatal(1, "validated correction identity or payload changed");
                if ((N_REGIONS > 1 && axis_host_out_shell[1].tvalid)
`ifdef TEST_REGIONS_3
                    || axis_host_out_shell[2].tvalid
`endif
`ifdef TEST_REGIONS_5
                    || axis_host_out_shell[2].tvalid ||
                    axis_host_out_shell[3].tvalid || axis_host_out_shell[4].tvalid
`endif
                    )
                    $fatal(1, "validated correction leaked to another shell slot");
                axis_host_out_shell[0].tready = 1'b1;
                @(posedge aclk);
                @(negedge aclk);
                axis_host_out_shell[0].tready = 1'b0;
                if (dut.corrections_rejected != rejected_before)
                    $fatal(1, "valid correction was also rejected");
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
            repeat (3) @(posedge aclk);
        end
    endtask

    // Directed regression for the reset lost-tail case. Slot 1 opens a
    // correction return record (header accepted, no TLAST); an epoch reset
    // then races the record's terminal beat. For every relative timing the
    // reset must leave the return path usable: the terminal is either
    // drained with its destroyed prefix or arrives after reset and is
    // dropped, and a fresh record on a newly installed route is accepted.
    // Only external ports and the public correction counters are observed.
    task automatic check_reset_lost_tail;
        logic [511:0] data;
        logic [31:0] base;
        logic tail_done, reset_done, recovered;
        time fork_time;
        int first_offset, last_offset;
        // The reset command's epoch flush lands about 40 cycles after its
        // first register write; sweep the terminal across that point.
        first_offset = 24; last_offset = 56;
        void'($value$plusargs("RESET_TAIL_FIRST=%d", first_offset));
        void'($value$plusargs("RESET_TAIL_LAST=%d", last_offset));
        for (int offset = first_offset; offset <= last_offset; offset++) begin
            base = 32'h2000 + 32'(offset * 32);
            initialize_command(16'd34, base, QSHELL_SET_QUIESCE_BYTES);
            command[128] = 1'b1;
            submit(16 + QSHELL_SET_QUIESCE_BYTES, base, 16'd0);
            initialize_command(16'd255, base + 1, 16'd0);
            submit(16'd16, base + 1, 16'd0);
            set_service(32'h30, base + 2);
            set_service(32'h40, base + 3);
            initialize_command(16'd34, base + 4, QSHELL_SET_QUIESCE_BYTES);
            command[128] = 1'b0;
            submit(16 + QSHELL_SET_QUIESCE_BYTES, base + 4, 16'd0);
            install_route(32'hc005, 32'h14, 32'h24, 32'h40, 32'h54, 0, base + 5);
            send_syndrome(32'hc005, 32'h14, 32'h24, 0, 1, 1);
            data = record_header(QSHELL_CLASS_CORRECTION, 32'hc005,
                32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
            data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 64;
            @(negedge aclk);
            axis_host_out_user[1].tdata = data;
            axis_host_out_user[1].tkeep = '1;
            axis_host_out_user[1].tlast = 0;
            axis_host_out_user[1].tvalid = 1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk); axis_host_out_user[1].tvalid = 0;
            repeat (24) @(negedge aclk);
            initialize_command(16'd34, base + 6, QSHELL_SET_QUIESCE_BYTES);
            command[128] = 1'b1;
            submit(16 + QSHELL_SET_QUIESCE_BYTES, base + 6, 16'd0);
            tail_done = 0; reset_done = 0;
            fork_time = $time;
            fork
                begin
                    initialize_command(16'd255, base + 7, 16'd0);
                    submit(16'd16, base + 7, 16'd0);
                    reset_done = 1;
                    $display("RESET_TAIL offset=%0d reset command returned after %0t", offset, $time - fork_time);
                end
                begin
                    repeat (offset) @(negedge aclk);
                    axis_host_out_user[1].tdata = 512'hf00d;
                    axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
                    axis_host_out_user[1].tlast = 1;
                    axis_host_out_user[1].tvalid = 1;
                    for (int wait_cycles = 0; wait_cycles < 4096; wait_cycles++) begin
                        @(posedge aclk);
                        if (axis_host_out_user[1].tready) begin
                            tail_done = 1;
                            $display("RESET_TAIL offset=%0d terminal accepted after %0t", offset, $time - fork_time);
                            break;
                        end
                    end
                    @(negedge aclk); axis_host_out_user[1].tvalid = 0;
                    if (!tail_done)
                        $fatal(1, "RESET_TAIL offset=%0d terminal beat never accepted", offset);
                end
            join
            repeat (8) @(negedge aclk);
            if (axis_host_out_shell[0].tvalid)
                $fatal(1, "RESET_TAIL offset=%0d reset-aborted record reached the host", offset);
            recovered = 0;
            fork
                begin
                    set_service(32'h30, base + 11);
                    set_service(32'h40, base + 8);
                    initialize_command(16'd34, base + 9, QSHELL_SET_QUIESCE_BYTES);
                    command[128] = 1'b0;
                    submit(16 + QSHELL_SET_QUIESCE_BYTES, base + 9, 16'd0);
                    install_route(32'hc005, 32'h14, 32'h24, 32'h40, 32'h54, 0, base + 10);
                    send_syndrome(32'hc005, 32'h14, 32'h24, 0, 1, 1);
                    send_correction(1, 32'hc005, 32'h14, 32'h40, 32'h54, 0, 7, 1);
                    recovered = 1;
                end
                begin
                    for (int cycles = 0; cycles < 20000 && !recovered; cycles++)
                        @(negedge aclk);
                    if (!recovered)
                        $fatal(1, "RESET_TAIL offset=%0d return path stuck after reset (lost terminal)", offset);
                end
            join
            $display("RESET_TAIL slots=%0d offset=%0d fresh-record-accepted PASS", N_REGIONS, offset);
        end
    endtask

    // Directed regression: a return packet opened by the previous image, whose
    // acknowledged prefix is destroyed before validation, must not have its
    // delayed header-shaped tail accepted under the reinstalled generation.
    // Raw framing keeps the authority captured with the packet's first beat,
    // so the tail is rejected and the next record is accepted normally.
    task automatic check_stale_tail_after_reinstall;
        logic [511:0] data;
        logic [31:0] old_generation;
        logic [63:0] accepted_before, rejected_before;
        lifecycle_probe = 1;
        set_service(32'h30, 32'h900);
        set_service(32'h40, 32'h901);
        install_route(32'hc007, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h902);
        send_syndrome(32'hc007, 32'h14, 32'h24, 0, 1, 1);
        old_generation = dut.service_generation[1];
        data = record_header(QSHELL_CLASS_CORRECTION, 32'hc007,
            32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
        data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 64;
        @(negedge aclk);
        axis_host_out_user[1].tdata = data;
        axis_host_out_user[1].tkeep = '1;
        axis_host_out_user[1].tlast = 0;
        axis_host_out_user[1].tvalid = 1;
        do @(posedge aclk); while (!axis_host_out_user[1].tready);
        @(negedge aclk);
        axis_host_out_user[1].tvalid = 0; // legal gap before the old suffix.
        $display("LIFECYCLE_PREFIX local_empty=%b validator_idle=%b old_generation=%0d",
            dut.return_empty[1], dut.correction_router_idle, old_generation);
        // Reinstall the slot's service: decouple edge plus a fresh service
        // record both advance the generation before the old suffix arrives.
        slot_decoupled[1] = 1;
        repeat (3) @(negedge aclk);
        slot_decoupled[1] = 0;
        set_service(32'h40, 32'h903);
        if (dut.service_generation[1] == old_generation)
            $fatal(1, "reinstall did not advance the slot generation");
        data = record_header(QSHELL_CLASS_CORRECTION, 32'hc007,
            32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
        accepted_before = dut.corrections_accepted;
        rejected_before = dut.corrections_rejected;
        @(negedge aclk);
        axis_host_out_user[1].tdata = data;
        axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
        axis_host_out_user[1].tlast = 1;
        axis_host_out_user[1].tvalid = 1;
        do @(posedge aclk); while (!axis_host_out_user[1].tready);
        @(negedge aclk); axis_host_out_user[1].tvalid = 0;
        for (int timeout = 0; timeout < 128 && !axis_host_out_shell[0].tvalid &&
             dut.corrections_rejected == rejected_before; timeout++) @(negedge aclk);
        $display("LIFECYCLE_RESULT old_generation=%0d live_generation=%0d accepted_delta=%0d rejected_delta=%0d host_valid=%b",
            old_generation, dut.service_generation[1],
            dut.corrections_accepted - accepted_before,
            dut.corrections_rejected - rejected_before, axis_host_out_shell[0].tvalid);
        if (axis_host_out_shell[0].tvalid ||
            dut.corrections_accepted != accepted_before ||
            dut.corrections_rejected != rejected_before + 1)
            $fatal(1, "old delayed header-shaped tail was not rejected after reinstall");
        if (!dut.correction_router_idle || dut.return_packet_open[1])
            $fatal(1, "stale tail left the return path open");
        // Framing closed at the tail's TLAST: after the route is rebound to
        // the reinstalled service, its first record is accepted normally.
        remove_route(32'hc007, 32'h904);
        install_route(32'hc007, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h905);
        send_syndrome(32'hc007, 32'h14, 32'h24, 0, 1, 1);
        send_correction(1, 32'hc007, 32'h14, 32'h40, 32'h54, 0, 7, 1);
        $display("STALE_TAIL slots=%0d old_generation=%0d live_generation=%0d rejected-then-fresh-accepted PASS",
            N_REGIONS, old_generation, dut.service_generation[1]);
        lifecycle_probe = 0;
    endtask

    task automatic exercise_epoch_return_boundaries;
        logic [511:0] data;
        // Tails are sent RESET_LEAD cycles before the reset command's route
        // handshake up to after it, so they cover every holding boundary of
        // the return path, whose length grows with the relay stages. The
        // no-tail case (RESET_NO_TAIL) runs first and measures the handshake
        // time from the command's start; the sequence is deterministic.
        int RESET_LEAD = 3;
        int RESET_NO_TAIL = 6;
        int handshake_cycles = -1;
        int first_offset, last_offset, offset;
        first_offset = 0; last_offset = RESET_NO_TAIL;
        if ($value$plusargs("RESET_CASE_OFFSET=%d", first_offset))
            last_offset = first_offset;
        for (int step = first_offset - 1; step <= last_offset; step++) begin
            if (step == last_offset && last_offset == RESET_NO_TAIL) break;
            offset = step < first_offset ? RESET_NO_TAIL : step;
            set_quiesce(1, 32'h800 + 32'(offset * 16));
            initialize_command(16'd255, 32'h801 + 32'(offset * 16), 16'd0);
            submit(16'd16, 32'h801 + 32'(offset * 16), 16'd0);
            @(negedge aclk); slot_decoupled[1] = 0;
            set_service(32'h30, 32'h802 + 32'(offset * 16));
            set_service(32'h40, 32'h803 + 32'(offset * 16));
            set_quiesce(0, 32'h804 + 32'(offset * 16));
            install_route(32'hc005, 32'h14, 32'h24, 32'h40, 32'h54,
                          0, 32'h805 + 32'(offset * 16));
            send_syndrome(32'hc005, 32'h14, 32'h24, 0, 1, 1);
            data = record_header(QSHELL_CLASS_CORRECTION, 32'hc005,
                32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
            data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 64;
            @(negedge aclk);
            axis_host_out_user[1].tdata = data;
            axis_host_out_user[1].tkeep = '1;
            axis_host_out_user[1].tlast = 0;
            axis_host_out_user[1].tvalid = 1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk); axis_host_out_user[1].tvalid = 0;
            repeat (24) @(negedge aclk);
            if (!dut.return_empty[1] || !dut.correction_merge_empty || dut.correction_router_idle)
                $fatal(1, "reset fixture did not establish empty FIFOs/open validator");
            set_quiesce(1, 32'h806 + 32'(offset * 16));
            epoch_probe_offset = offset;
            epoch_probe_seen = 0; epoch_terminal_seen = 0; epoch_probe_active = 1;
            first_install_done = 0;
            fork
                begin
                    initialize_command(16'd255, 32'h807 + 32'(offset * 16), 16'd0);
                    submit(16'd16, 32'h807 + 32'(offset * 16), 16'd0);
                    first_install_done = 1;
                end
            join_none
            if (offset == RESET_NO_TAIL) begin
                handshake_cycles = 0;
                @(negedge aclk);
                while (!(dut.dispatcher_route_config.valid &&
                         dut.dispatcher_route_config.ready)) begin
                    @(negedge aclk);
                    handshake_cycles++;
                end
            end else begin
                repeat (handshake_cycles + 1 + offset - RESET_LEAD) @(negedge aclk);
                axis_host_out_user[1].tdata = 512'hf00d;
                axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
                axis_host_out_user[1].tlast = 1;
                axis_host_out_user[1].tvalid = 1;
                do @(posedge aclk); while (!axis_host_out_user[1].tready);
                @(negedge aclk); axis_host_out_user[1].tvalid = 0;
            end
            wait (first_install_done);
            repeat (8) @(negedge aclk);
            if (!epoch_probe_seen || !dut.correction_router_idle || dut.correction_source_active)
                $fatal(1, "acknowledged terminal lost at reset: offset=%0d idle=%b source=%b",
                       offset, dut.correction_router_idle, dut.correction_source_active);
            epoch_probe_active = 0;
            if (offset == RESET_NO_TAIL) begin
                // No physical tail yet: repeat reset, then prove another slot
                // works before the old suffix finally arrives and is dropped.
                set_quiesce(1, 32'h808 + 32'(offset * 16));
                initialize_command(16'd255, 32'h809 + 32'(offset * 16), 16'd0);
                submit(16'd16, 32'h809 + 32'(offset * 16), 16'd0);
                set_service(32'h30, 32'h80a + 32'(offset * 16));
                install_route(32'hc006, 32'h16, 32'h26, 32'h30, 32'h56,
                              0, 32'h80b + 32'(offset * 16));
                send_syndrome(32'hc006, 32'h16, 32'h26, 0, 0, 1);
                send_correction(0, 32'hc006, 32'h16, 32'h30, 32'h56, 0, 7, 1);
                epoch_probe_active = 1; epoch_probe_seen = 1;
                axis_host_out_user[1].tdata = record_header(QSHELL_CLASS_CORRECTION,
                    32'hc006, 32'h16, 32'h30, 32'h56, 32'h10002, 0, 7);
                axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
                axis_host_out_user[1].tlast = 1;
                axis_host_out_user[1].tvalid = 1;
                do @(posedge aclk); while (!axis_host_out_user[1].tready);
                @(negedge aclk); axis_host_out_user[1].tvalid = 0;
                repeat (16) @(negedge aclk);
                epoch_probe_active = 0;
            end
            if (offset < RESET_NO_TAIL)
                set_service(32'h30, 32'h80e + 32'(offset * 16));
            set_service(32'h40, 32'h80c + 32'(offset * 16));
            install_route(32'hc005, 32'h14, 32'h24, 32'h40, 32'h54,
                          0, 32'h80d + 32'(offset * 16));
            send_syndrome(32'hc005, 32'h14, 32'h24, 0, 1, 1);
            send_correction(1, 32'hc005, 32'h14, 32'h40, 32'h54, 0, 7, 1);
            $display("EPOCH_RETURN slots=%0d offset=%0d fresh-replacement PASS", N_REGIONS, offset);
        end
        if (first_offset == 0 && last_offset == RESET_NO_TAIL &&
            (epoch_local_terminals == 0 || epoch_shared_terminals == 0 || epoch_raw_tails == 0))
            $fatal(1, "reset sweep missed a holding boundary: local=%0d shared=%0d raw=%0d",
                   epoch_local_terminals, epoch_shared_terminals, epoch_raw_tails);
        $display("EPOCH_COVERAGE slots=%0d local=%0d shared=%0d raw=%0d PASS",
                 N_REGIONS, epoch_local_terminals, epoch_shared_terminals, epoch_raw_tails);
    endtask

    task automatic hold_boundary_request(input logic [31:0] capability);
        logic [511:0] data;
        data = record_header(QSHELL_CLASS_SYNDROME, capability, 32'h14,
                             32'h24, 0, 32'h10001, 0, 0);
        data[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
        axis_host_in_user[1].tready = 0;
        @(negedge aclk);
        axis_host_in_shell[0].tdata = data;
        axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
        axis_host_in_shell[0].tlast = 1;
        axis_host_in_shell[0].tvalid = 1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 0;
        while (!axis_host_in_user[1].tvalid) @(negedge aclk);
    endtask

    task automatic set_quiesce(input logic enable, input logic [31:0] request_id);
        initialize_command(16'd34, request_id, QSHELL_SET_QUIESCE_BYTES);
        command[128] = enable;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, request_id, 16'd0);
    endtask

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
        if ($test$plusargs("STALE_TAIL_ONLY")) begin
            check_stale_tail_after_reinstall();
            $display("qshell_slot_routing_tb stale-tail: PASS");
            $finish;
        end
        if ($test$plusargs("RESET_TAIL_ONLY")) begin
            check_reset_lost_tail();
            $display("qshell_slot_routing_tb reset-tail: PASS");
            $finish;
        end
        if ($test$plusargs("RESET_BOUNDARY_ONLY")) begin
            exercise_epoch_return_boundaries();
            $display("qshell_slot_routing_tb reset-only: PASS");
            $finish;
        end

        set_service(32'h30, 32'h10);
        set_service(32'h40, 32'h11);
        if (N_REGIONS > 2) begin
            for (int slot = 2; slot < N_REGIONS; slot++)
                set_service(32'h60 + (slot - 2) * 16,
                            32'h32 + slot);
            repeat (8) @(posedge aclk);
            if (!dut.service_available[N_REGIONS-1] ||
                !dut.service_state_valid[N_REGIONS-1] ||
                dut.service_endpoint_id[N_REGIONS-1] !=
                    32'h60 + (N_REGIONS - 3) * 16)
                $fatal(1, "last service not ready: regions=%0d valid=%b endpoint=%h lifecycle=%0d generation=%0d",
                       N_REGIONS, dut.service_state_valid[N_REGIONS-1],
                       dut.service_endpoint_id[N_REGIONS-1],
                       dut.service_lifecycle[N_REGIONS-1],
                       dut.service_generation[N_REGIONS-1]);
        end
        // A held first return beat is fenced while a first install is pending;
        // it must neither leak through the legacy path nor block registered
        // configuration acceptance.
        axis_host_in_user[0].tready = 1'b1;
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tkeep = '1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;

        axis_host_out_user[0].tvalid = 1'b1;
        axis_host_out_user[0].tlast = 1'b1;
        axis_host_out_user[0].tdata = '0;
        axis_host_out_shell[0].tready = 1'b1;
        do @(posedge aclk); while (!axis_host_out_user[0].tready);
        @(negedge aclk);
        axis_host_out_user[0].tvalid = 1'b0;
        first_install_done = 1'b0;
        fork
            begin
                install_route(32'hcafe, 32'h10, 32'h20,
                              32'h40, 32'h50, 32'd0, 32'h12);
                first_install_done = 1'b1;
            end
        join_none
        wait (dut.dispatcher_route_config.valid);
        @(negedge aclk);
        if (dut.dispatcher_route_config.ready)
            $fatal(1, "configuration grant did not wait for an open passthrough tail");
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tkeep = '1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        do @(negedge aclk);
        while (!(dut.dispatcher_route_config.valid &&
                 dut.dispatcher_route_config.ready));
        @(posedge aclk);
        do begin
            @(negedge aclk);
            if (slot0_raw_accept ||
                axis_host_out_shell[0].tvalid)
                $fatal(1, "held return start escaped before config response");
        end while (!(dut.control_route_config.response_valid &&
                     dut.control_route_config.response_ready));
        @(posedge aclk);
        wait (first_install_done);
        test_phase = 1;
        axis_host_out_shell[0].tready = 1'b0;

        // Enforcement is now active. A mutation arriving between the beats
        // of an accepted record must not block its tail or strand the config.
        ingress_first_beat = record_header(QSHELL_CLASS_SYNDROME,
            32'hcafe, 32'h10, 32'h20, 32'd0, 32'h10001, 32'd0, 32'd0);
        ingress_first_beat[QSHELL_FLAGS_LSB +: 16] = 16'd0;
        ingress_first_beat[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd17;
        ingress_first_beat[QSHELL_RECORD_SEQUENCE_LSB +: 32] = 32'd1;
        @(negedge aclk);
        axis_host_in_shell[0].tdata = ingress_first_beat;
        axis_host_in_shell[0].tkeep = '1;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b1;

        // Also assert a new slot return precisely in the reserved-grant cycle:
        // it must be held off while config acceptance captures the request.
        first_install_done = 1'b0;
        fork
            begin
                install_fallback(32'hcafe, 32'h30, 32'h12a);
                first_install_done = 1'b1;
            end
        join_none
        wait (dut.dispatcher_route_config.valid);
        @(negedge aclk);
        if (dut.dispatcher_route_config.ready)
            $fatal(1, "configuration grant stranded an open enforced record");
        axis_host_in_shell[0].tdata = 512'h5a;
        axis_host_in_shell[0].tkeep = 64'h1;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        do @(negedge aclk);
        while (!(dut.dispatcher_route_config.valid &&
                 dut.dispatcher_route_config.ready));
        axis_host_out_user[0].tvalid = 1'b1;
        axis_host_out_user[0].tlast = 1'b1;
        axis_host_out_user[0].tdata = '0;
        if (slot0_raw_accept ||
            axis_host_out_shell[0].tvalid)
            $fatal(1, "reserved config grant did not fence a new correction start");
        @(posedge aclk);
        @(negedge aclk);
        axis_host_out_user[0].tvalid = 1'b0;
        do begin
            @(negedge aclk);
            if (slot0_raw_accept ||
                axis_host_out_shell[0].tvalid)
                $fatal(1, "reserved-grant correction start escaped before response");
        end while (!(dut.control_route_config.response_valid &&
                     dut.control_route_config.response_ready));
        @(posedge aclk);
        wait (first_install_done);
        axis_host_in_user[0].tready = 1'b0;
        remove_fallback(32'hcafe, 32'h12b);
        read_route_binding_with_held_correction_start();
        test_phase = 2;

        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd0, 1, 1'b1);
        disabled_syndrome_output_data = last_syndrome_output_data;
        disabled_syndrome_handshake_cycles = last_syndrome_handshake_cycles;
        send_correction(1, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd0, 32'd7, 1'b1);

        test_phase = 3;
        // The dynamic-service path is armed while several physical-slot
        // windows overlap, then the returns complete out of order.
        install_route(32'hbeef, 32'h11, 32'h21, 32'h30,
                      32'h51, 32'd0, 32'h130);
        if (N_REGIONS > 2)
            install_route(32'hdead, 32'h12, 32'h22, 32'h60,
                          32'h61, 32'd0, 32'h131);
        slot_trace_command(16'd60, 32'h132);
        slot_trace_command(16'd61, 32'h133);
        for (int i = 0; i < N_REGIONS; i++) begin
            observed_start_cycle[i] = '0;
            observed_end_cycle[i] = '0;
        end
        trace_observe = 1'b1;
        send_syndrome_record(32'hcafe, 32'h10, 32'h20, 32'd1,
                             32'd0, 1'b1, 1, 1'b1);
        output_compare_mask = '1;
        output_compare_mask[QSHELL_ROUND_ID_LSB +: 32] = '0;
        if (((disabled_syndrome_output_data ^ last_syndrome_output_data) &
             output_compare_mask) != '0 ||
            disabled_syndrome_handshake_cycles !=
                last_syndrome_handshake_cycles)
            $fatal(1, "trace capture changed routed payload or handshake cycles");
        send_syndrome_record(32'hbeef, 32'h11, 32'h21, 32'd0,
                             32'd0, 1'b1, 0, 1'b1);
        if (N_REGIONS > 2) begin
            send_syndrome_record(32'hdead, 32'h12, 32'h22, 32'd0,
                                 32'd0, 1'b1, 2, 1'b1);
            trace_sequence_override = 1'b1;
            trace_sequence_value = 32'd0;
            send_correction(2, 32'hdead, 32'h12, 32'h60, 32'h61,
                            32'd0, 32'd7, 1'b1);
        end
        trace_sequence_override = 1'b1;
        trace_sequence_value = 32'd0;
        send_correction(0, 32'hbeef, 32'h11, 32'h30, 32'h51,
                        32'd0, 32'd7, 1'b1);
        trace_sequence_value = 32'd0;
        send_correction(1, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd1, 32'd7, 1'b1);
        trace_sequence_override = 1'b0;
        slot_trace_command(16'd62, 32'h134);
        read_slot_trace_status(trace_epoch, trace_count, trace_flags);
        if (trace_epoch != 1 || trace_count != (N_REGIONS > 2 ? 3 : 2) ||
            trace_flags != 2)
            $fatal(1, "dynamic-service trace did not freeze a coherent snapshot");
        read_slot_trace_record(trace_epoch, 0, trace_slot, trace_endpoint,
                               trace_context, trace_round, trace_schema,
                               trace_capability, trace_route_version,
                               trace_generation, trace_sequence, trace_start_cycle,
                               trace_end_cycle);
        if (trace_slot != (N_REGIONS > 2 ? 2 : 0) ||
            trace_endpoint != (N_REGIONS > 2 ? 32'h60 : 32'h30) ||
            trace_context != (N_REGIONS > 2 ? 32'h12 : 32'h11) ||
            trace_round != 0 || trace_schema != 32'h10001 ||
            trace_capability != (N_REGIONS > 2 ? 32'hdead : 32'hbeef) ||
            trace_route_version != 7 ||
            trace_generation != dut.service_generation[N_REGIONS > 2 ? 2 : 0] ||
            trace_sequence != 0 ||
            trace_start_cycle != observed_start_cycle[N_REGIONS > 2 ? 2 : 0] ||
            trace_end_cycle != observed_end_cycle[N_REGIONS > 2 ? 2 : 0])
            $fatal(1, "dynamic-service first trace identity/timestamp mismatch");
        read_slot_trace_record(trace_epoch, 1, trace_slot, trace_endpoint,
                               trace_context, trace_round, trace_schema,
                               trace_capability, trace_route_version,
                               trace_generation, trace_sequence, trace_start_cycle,
                               trace_end_cycle);
        if (trace_slot != (N_REGIONS > 2 ? 0 : 1) ||
            trace_endpoint != (N_REGIONS > 2 ? 32'h30 : 32'h40) ||
            trace_context != (N_REGIONS > 2 ? 32'h11 : 32'h10) ||
            trace_round != (N_REGIONS > 2 ? 0 : 1) ||
            trace_schema != 32'h10001 ||
            trace_capability != (N_REGIONS > 2 ? 32'hbeef : 32'hcafe) ||
            trace_route_version != 7 ||
            trace_generation != dut.service_generation[N_REGIONS > 2 ? 0 : 1] ||
            trace_sequence != 0 ||
            trace_start_cycle != observed_start_cycle[N_REGIONS > 2 ? 0 : 1] ||
            trace_end_cycle != observed_end_cycle[N_REGIONS > 2 ? 0 : 1])
            $fatal(1, "dynamic-service reordered slot identity/timestamp mismatch");
        if (N_REGIONS > 2) begin
            read_slot_trace_record(trace_epoch, 2, trace_slot, trace_endpoint,
                                   trace_context, trace_round, trace_schema,
                                   trace_capability, trace_route_version,
                                   trace_generation, trace_sequence,
                                   trace_start_cycle, trace_end_cycle);
            if (trace_slot != 1 || trace_endpoint != 32'h40 ||
                trace_context != 32'h10 || trace_round != 1 ||
                trace_schema != 32'h10001 || trace_capability != 32'hcafe ||
                trace_route_version != 7 ||
                trace_generation != dut.service_generation[1] ||
                trace_sequence != 0 ||
                trace_start_cycle != observed_start_cycle[1] ||
                trace_end_cycle != observed_end_cycle[1])
                $fatal(1, "dynamic-service third slot identity/timestamp mismatch");
        end else begin
            read_slot_trace_record(trace_epoch, 1, trace_slot, trace_endpoint,
                                   trace_context, trace_round, trace_schema,
                                   trace_capability, trace_route_version,
                                   trace_generation, trace_sequence,
                                   trace_start_cycle, trace_end_cycle);
            if (trace_slot != 1 || trace_endpoint != 32'h40 ||
                trace_context != 32'h10 || trace_round != 1 ||
                trace_schema != 32'h10001 || trace_capability != 32'hcafe ||
                trace_route_version != 7 ||
                trace_generation != dut.service_generation[1] ||
                trace_sequence != 0 ||
                trace_start_cycle != observed_start_cycle[1] ||
                trace_end_cycle != observed_end_cycle[1])
                $fatal(1, "dynamic-service second record identity/timestamp mismatch");
        end
        trace_observe = 1'b0;
        read_slot_trace_with_concurrent_clear(trace_epoch);
        read_slot_trace_status(trace_epoch, trace_count, trace_flags);
        if (trace_epoch != 2 || trace_count != 0 || trace_flags != 0)
            $fatal(1, "concurrent clear did not invalidate in-flight trace read");
        slot_trace_command(16'd60, 32'h135);
        if (N_REGIONS > 2) begin
            remove_route(32'hdead, 32'h13c);
            fence_route(32'hdead, 32'h13e);
        end
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd2, 1, 1'b1);
        send_correction(0, 32'hcafe, 32'h10, 32'h40, 32'h50,
                        32'd1, 32'd7, 1'b0);

        slot_decoupled[1] = 1'b1;
        @(posedge aclk);
        #1;
        if (dut.service_available[1] || dut.service_generation[1] != 2 ||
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
        send_syndrome(32'hcafe, 32'h10, 32'h20, 32'd3, 1, 1'b0);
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
        for (int wait_cycle = 0; wait_cycle < 64; wait_cycle++) begin
            if (dut.service_available[1]) break;
            @(posedge aclk);
        end
        if (!dut.service_available[1])
            $fatal(1, "slot 1 did not recover: lifecycle=%0d generation=%0d decoupled=%b",
                   dut.service_lifecycle[1], dut.service_generation[1],
                   slot_decoupled[1]);
        send_syndrome(32'hbeef, 32'h11, 32'h21, 32'd1, 0, 1'b1);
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
        // The counter state lives in the bank's count_q; its output is a
        // masked view of it.
        force dut.inst_route_dispatcher.inst_route_change_counters.count_q[
            QSHELL_ROUTE_CHANGE_REASON_EXPLICIT_FALLBACK] =
            64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.inst_route_dispatcher.inst_route_change_counters.count_q[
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
                        32'd1, 32'd7, 1'b1);
        send_syndrome(32'hbeef, 32'h11, 32'h21, 32'd2, 1, 1'b1);
        send_correction(1, 32'hbeef, 32'h11, 32'h40, 32'h51,
                        32'd2, 32'd8, 1'b1);

        // An idle active-service fault uses the same commit operation without
        // software participation.
        remove_route(32'hbeef, 32'h1d);
        while (!(dut.correction_router_idle && dut.frame_idle &&
                 dut.scheduler_route_idle[1] &&
                 dut.inst_route_dispatcher.state == 0))
            @(posedge aclk);
        fence_route(32'hbeef, 32'h1d1);
        install_route(32'hbabe, 32'h12, 32'h22,
                      32'h30, 32'h52, 32'd0, 32'h1e);
        for (int route_slot = 0; route_slot < 4; route_slot++)
            if (dut.inst_route_dispatcher.route_capability[route_slot] ==
                32'hbabe)
                babe_route_index = route_slot;
        install_fallback(32'hbabe, 32'h40, 32'h1f);
        // A live global quiesce must suppress automatic ownership changes,
        // even if the primary becomes unavailable while fallback is qualified.
        initialize_command(16'd34, 32'h30, QSHELL_SET_QUIESCE_BYTES);
        command[128] = 1'b1;
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h30, 16'd0);
        set_service_state(32'h30, 1'b0, 1'b0, 32'h20);
        repeat (16) @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_endpoint[babe_route_index] != 32'h30 ||
            dut.inst_route_dispatcher.route_pending_valid[babe_route_index] ||
            !dut.inst_route_dispatcher.route_fallback_valid[babe_route_index])
            $fatal(1, "quiesce permitted an automatic fallback");
        initialize_command(16'd34, 32'h31, QSHELL_SET_QUIESCE_BYTES);
        submit(16 + QSHELL_SET_QUIESCE_BYTES, 32'h31, 16'd0);
        while (dut.inst_route_dispatcher.route_active_endpoint[babe_route_index] != 32'h40)
            @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_version[babe_route_index] != 32'd8 ||
            dut.inst_route_dispatcher.route_last_commit_reason[babe_route_index] !=
                QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE)
            $fatal(1, "service fault did not trigger fallback");

        // A route-qualified sticky latency level also commits at an idle
        // boundary and records its distinct reason.
        set_service_state(32'h30, 1'b1, 1'b0, 32'h21);
        while (!dut.service_available[0]) @(posedge aclk);
        remove_route(32'hbabe, 32'h22);
        while (!(dut.correction_router_idle && dut.frame_idle &&
                 dut.scheduler_route_idle[babe_route_index]))
            @(posedge aclk);
        fence_route(32'hbabe, 32'h221);
        while (!(dut.correction_router_idle && dut.frame_idle &&
                 dut.scheduler_route_idle[0]))
            @(posedge aclk);
        fence_route(32'hcafe, 32'h181);
        install_route(32'hd00d, 32'h13, 32'h23,
                      32'h30, 32'h53, 32'd0, 32'h23);
        for (int route_slot = 0; route_slot < 4; route_slot++)
            if (dut.inst_route_dispatcher.route_capability[route_slot] ==
                32'hd00d)
                d00d_route_index = route_slot;
        install_fallback(32'hd00d, 32'h40, 32'h24);
        send_syndrome_record(32'hd00d, 32'h13, 32'h23, 32'd0,
                             32'd0, 1'b0, 0, 1'b1);
        `TB_FORCE_ROUTE_HEALTH(d00d_route_index, 1'b1, 32'd7, dut.service_generation[0])
        while (!dut.inst_route_dispatcher.route_pending_valid[d00d_route_index])
            @(posedge aclk);
        if (dut.inst_route_dispatcher.route_active_endpoint[d00d_route_index] != 32'h30 ||
            dut.inst_route_dispatcher.route_pending_reason[d00d_route_index] !=
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD)
            $fatal(1, "open-round latency trigger changed ownership early");
        cancel_route_change(32'hd00d, 32'h2a);
        if (dut.inst_route_dispatcher.route_pending_valid[d00d_route_index] ||
            dut.inst_route_dispatcher.route_active_endpoint[d00d_route_index] != 32'h30)
            $fatal(1, "route-change cancellation changed active ownership");
        `TB_FORCE_ROUTE_HEALTH(d00d_route_index, 1'b0, 32'd0, 32'd0)
        repeat (2) begin
            @(posedge aclk);
            #1;
        end
        send_multibeat_eor_with_latency_trigger(d00d_route_index);
        if (dut.inst_route_dispatcher.route_active_version[d00d_route_index] != 32'd8 ||
            dut.inst_route_dispatcher.route_last_commit_reason[d00d_route_index] !=
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD ||
            dut.route_change_reason_commits[
                QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE] != 1 ||
            dut.route_change_reason_commits[
                QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD] != 1)
            $fatal(1, "automatic route-change reason accounting mismatch");

        if (axis_host_in_shell[1].tready)
            $fatal(1, "non-gateway host ingress was enabled");

        if (N_REGIONS > 2) begin
            logic [31:0] last_endpoint;
            logic [31:0] last_generation;
            int reload_cycles;
            last_endpoint = 32'h60 + (N_REGIONS - 3) * 16;
            stage_route(32'hd00d, last_endpoint, 32'h35);
            send_syndrome_record(32'hd00d, 32'h13, 32'h23, 32'd1,
                                 32'd0, 1'b1, 1, 1'b1);
            send_syndrome(32'hd00d, 32'h13, 32'h23, 32'd2,
                          N_REGIONS-1, 1'b1);
            send_correction(N_REGIONS-1, 32'hd00d, 32'h13,
                            last_endpoint, 32'h53, 32'd2,
                            32'd9, 1'b1);

            last_generation = dut.service_generation[N_REGIONS-1];
            slot_decoupled[0] = 1'b1;
            @(posedge aclk);
            #1;
            if (dut.service_available[0] ||
                !dut.service_available[N_REGIONS-1])
                $fatal(1, "sibling decouple isolation mismatch");
            send_syndrome(32'hd00d, 32'h13, 32'h23, 32'd3,
                          N_REGIONS-1, 1'b1);
            send_correction(N_REGIONS-1, 32'hd00d, 32'h13,
                            last_endpoint, 32'h53, 32'd3,
                            32'd9, 1'b1);

            slot_decoupled[0] = 1'b0;
            reload_cycles = 0;
            while (!dut.service_available[0] && reload_cycles < 32) begin
                @(posedge aclk);
                reload_cycles++;
            end
            if (!dut.service_available[0] ||
                dut.service_endpoint_id[0] != 32'h30 ||
                dut.service_generation[N_REGIONS-1] != last_generation)
                $fatal(1, "sibling reload changed service state");
            send_syndrome(32'hd00d, 32'h13, 32'h23, 32'd4,
                          N_REGIONS-1, 1'b1);
            send_correction(N_REGIONS-1, 32'hd00d, 32'h13,
                            last_endpoint, 32'h53, 32'd4,
                            32'd9, 1'b1);
        end

        test_phase = 4;
        begin : held_boundary_lifecycle
            logic [511:0] held;
            // Start an independent epoch for the new boundary cases.
            set_quiesce(1, 32'h500);
            initialize_command(16'd255, 32'h501, 16'd0);
            submit(16'd16, 32'h501, 16'd0);
            set_service(32'h30, 32'h502);
            set_service(32'h40, 32'h503);
            set_quiesce(0, 32'h504);
            install_route(32'hc001, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h505);
            hold_boundary_request(32'hc001);
            held = axis_host_in_user[1].tdata;
            set_quiesce(1, 32'h506);
            repeat (3) begin
                @(negedge aclk);
                if (!axis_host_in_user[1].tvalid || axis_host_in_user[1].tdata != held)
                    $fatal(1, "same-epoch quiesce hid or changed buffered request");
            end
            remove_route(32'hc001, 32'h507);
            initialize_command(16'd59, 32'h508, 16'd4);
            command[128 +: 32] = 32'hc001;
            submit(16'd20, 32'h508, 16'd6);
            if (!axis_host_in_user[1].tvalid || axis_host_in_user[1].tdata != held)
                $fatal(1, "REMOVE/retirement disturbed held boundary request");
            axis_host_in_user[1].tready = 1;
            @(negedge aclk);
            axis_host_in_user[1].tready = 0;
            if (axis_host_in_user[1].tvalid)
                $fatal(1, "buffered request did not drain once");
            set_quiesce(0, 32'h509);
            send_correction(1, 32'hc001, 32'h14, 32'h40, 32'h54, 0, 7, 1);
            initialize_command(16'd59, 32'h50a, 16'd4);
            command[128 +: 32] = 32'hc001;
            submit(16'd20, 32'h50a, 16'd0);

            install_route(32'hc002, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h510);
            hold_boundary_request(32'hc002);
            set_service_state(32'h40, 0, 0, 32'h511);
            axis_host_in_user[1].tready = 1;
            repeat (3) begin
                @(negedge aclk);
                if (axis_host_in_user[1].tvalid)
                    $fatal(1, "held request survived management generation change");
            end
            remove_route(32'hc002, 32'h511a);
            set_service(32'h40, 32'h512);
            install_route(32'hc002, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h513);
            hold_boundary_request(32'hc002);
            // Coyote's AXIS decoupler masks the slot handshake while
            // decoupled; the shell boundary registers decouple locally and
            // invalidates the held request one cycle later.
            @(negedge aclk); slot_decoupled[1] = 1;
            @(negedge aclk);
            if (axis_host_in_user[1].tvalid)
                $fatal(1, "decouple did not invalidate held request");
            repeat (2) @(negedge aclk);
            slot_decoupled[1] = 0;
            axis_host_in_user[1].tready = 1;
            repeat (3) begin
                @(negedge aclk);
                if (axis_host_in_user[1].tvalid)
                    $fatal(1, "held request survived decouple");
            end
            remove_route(32'hc002, 32'h513a);
            set_service(32'h40, 32'h514);
            install_route(32'hc002, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h515);
            hold_boundary_request(32'hc002);
            set_quiesce(1, 32'h516);
            initialize_command(16'd255, 32'h517, 16'd0);
            submit(16'd16, 32'h517, 16'd0);
            axis_host_in_user[1].tready = 1;
            repeat (3) begin
                @(negedge aclk);
                if (axis_host_in_user[1].tvalid)
                    $fatal(1, "stale boundary traffic crossed epoch reset");
            end
        end
        begin : return_revocation_offsets
            logic [511:0] data;
            logic [63:0] accepted_before;
            logic committed;
            for (int offset = 0; offset <= 8; offset++) begin
                // Recreate authority through the real mailbox, then revoke at
                // successive external-cycle offsets. No internal state/ready
                // force is used to manufacture a particular pipeline layout.
                set_quiesce(1, 32'h600 + 32'(offset * 8));
                initialize_command(16'd255, 32'h601 + 32'(offset * 8), 16'd0);
                submit(16'd16, 32'h601 + 32'(offset * 8), 16'd0);
                @(negedge aclk); slot_decoupled[1] = 0;
                set_service(32'h30, 32'h602 + 32'(offset * 8));
                set_service(32'h40, 32'h603 + 32'(offset * 8));
                set_quiesce(0, 32'h604 + 32'(offset * 8));
                install_route(32'hc003, 32'h14, 32'h24, 32'h40, 32'h54,
                              0, 32'h605 + 32'(offset * 8));
                send_syndrome(32'hc003, 32'h14, 32'h24, 0, 1, 1);
                data = record_header(QSHELL_CLASS_CORRECTION, 32'hc003,
                    32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
                accepted_before = dut.corrections_accepted;
                axis_host_out_shell[0].tready = 1;
                @(negedge aclk);
                axis_host_out_user[1].tdata = data;
                axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
                axis_host_out_user[1].tlast = 1;
                axis_host_out_user[1].tvalid = 1;
                do @(posedge aclk); while (!axis_host_out_user[1].tready);
                @(negedge aclk); axis_host_out_user[1].tvalid = 0;
                repeat (offset) @(negedge aclk);
                committed = dut.corrections_accepted != accepted_before;
                slot_decoupled[1] = 1;
                #1;
                if (!committed && dut.correction_ownership.accept_valid)
                    $fatal(1, "revoked held return retained commit authority: offset=%0d", offset);
                repeat (24) begin
                    @(negedge aclk);
                    if (!committed &&
                        (dut.corrections_accepted != accepted_before || axis_host_out_shell[0].tvalid))
                        $fatal(1, "uncommitted held return escaped revocation: offset=%0d", offset);
                end
                $display("RETURN_REVOCATION slots=%0d offset=%0d previously_committed=%b PASS",
                         N_REGIONS, offset, committed);
                axis_host_out_shell[0].tready = 0;
            end
        end
        begin : empty_open_return_epoch
            logic [511:0] data;
            logic [63:0] accepted_before;
            set_quiesce(1, 32'h700);
            initialize_command(16'd255, 32'h701, 16'd0);
            submit(16'd16, 32'h701, 16'd0);
            @(negedge aclk); slot_decoupled[1] = 0;
            set_service(32'h30, 32'h702);
            set_service(32'h40, 32'h703);
            set_quiesce(0, 32'h704);
            install_route(32'hc004, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h705);
            send_syndrome(32'hc004, 32'h14, 32'h24, 0, 1, 1);
            data = record_header(QSHELL_CLASS_CORRECTION, 32'hc004,
                32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
            data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 64;
            accepted_before = dut.corrections_accepted;
            @(negedge aclk);
            axis_host_out_user[1].tdata = data;
            axis_host_out_user[1].tkeep = '1;
            axis_host_out_user[1].tlast = 0;
            axis_host_out_user[1].tvalid = 1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk); axis_host_out_user[1].tvalid = 0;
            repeat (24) @(negedge aclk);
            if (!dut.return_empty[1] || !dut.correction_merge_empty || dut.correction_router_idle)
                $fatal(1, "empty/open return setup did not drain its first beat");
            slot_decoupled[1] = 1;
            repeat (3) @(negedge aclk);
            slot_decoupled[1] = 0;
            set_service(32'h40, 32'h706);
            first_install_done = 0;
            fork
                begin
                    remove_route(32'hc004, 32'h707);
                    first_install_done = 1;
                end
            join_none
            wait (dut.dispatcher_route_config.valid);
            repeat (16) begin
                @(negedge aclk);
                if (first_install_done || dut.dispatcher_route_config.ready)
                    $fatal(1, "no-tail swap falsely reported a drained validator");
            end
            // The held old tail deliberately resembles a valid new first
            // header. It is still an old continuation, never retagged authority.
            data = record_header(QSHELL_CLASS_CORRECTION, 32'hc004,
                32'h14, 32'h40, 32'h54, 32'h10002, 0, 7);
            axis_host_out_user[1].tdata = data;
            axis_host_out_user[1].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_out_user[1].tlast = 1;
            axis_host_out_user[1].tvalid = 1;
            do @(posedge aclk); while (!axis_host_out_user[1].tready);
            @(negedge aclk); axis_host_out_user[1].tvalid = 0;
            wait (first_install_done);
            if (dut.corrections_accepted != accepted_before || axis_host_out_shell[0].tvalid)
                $fatal(1, "header-shaped old tail escaped epoch revocation");
            install_route(32'hc004, 32'h14, 32'h24, 32'h40, 32'h54, 0, 32'h708);
            send_syndrome(32'hc004, 32'h14, 32'h24, 0, 1, 1);
            send_correction(1, 32'hc004, 32'h14, 32'h40, 32'h54, 0, 7, 1);
            $display("EMPTY_OPEN_RETURN slots=%0d old-tail-rejected replacement-first-accepted PASS", N_REGIONS);
        end
        exercise_epoch_return_boundaries();
        $display("qshell_slot_routing_tb: PASS");
        $finish;
    end

    initial begin
        if ($test$plusargs("RESET_TAIL_ONLY")) #800000;
        #200000;
        $display("timeout test_phase=%0d ingress accepted/rejected=%0d/%0d corrections=%0d/%0d command=%h",
            test_phase, dut.ingress_accepted, dut.ingress_rejected,
            dut.corrections_accepted, dut.corrections_rejected, command);
        $display("timeout: validation=%b cfg=%0d/%b/%b ingress=%0d correction=%0d source=%b/%0d ended=%b returns=%b raw_open=%b legacy_busy=%b safe=%b",
            dut.correction_ownership.validation_active,
            dut.inst_route_dispatcher.config_phase,
            dut.dispatcher_route_config.valid, dut.dispatcher_route_config.ready,
            dut.inst_route_dispatcher.state, dut.inst_correction_validator.state,
            dut.correction_source_active, dut.correction_source_slot,
            dut.correction_source_record_ended, dut.return_empty,
            dut.return_packet_open, dut.legacy_boundary_busy,
            dut.configuration_safe_registered);
        $fatal(1, "qshell_slot_routing_tb timeout");
    end
endmodule
