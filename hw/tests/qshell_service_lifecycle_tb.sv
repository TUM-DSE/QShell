`timescale 1ns / 1ps

import lynxTypes::*;

module tb #(
    parameter int SERVICE_SLOTS = 2
);
    `include "qshell_abi_generated.svh"

    localparam logic [2:0] SERVICE_EMPTY = 3'd0;
    localparam logic [2:0] SERVICE_LOADING = 3'd1;
    localparam logic [2:0] SERVICE_RESETTING = 3'd2;
    localparam logic [2:0] SERVICE_HEALTHY = 3'd3;
    localparam logic [2:0] SERVICE_QUIESCING = 3'd4;
    localparam logic [2:0] SERVICE_FAULTY = 3'd5;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    qshell_route_config route_config();
    qshell_frame_config frame_config();

    assign frame_config.ready = 1'b0;
    assign frame_config.response_valid = 1'b0;
    assign frame_config.result = '0;
    assign frame_config.physical_slot = '0;
    assign frame_config.read_qubit_count = '0;
    assign frame_config.read_generation = '0;
    assign frame_config.read_x = '0;
    assign frame_config.read_z = '0;

    logic [SERVICE_SLOTS-1:0] slot_decoupled;
    logic [SERVICE_SLOTS-1:0] service_state_valid;
    logic [SERVICE_SLOTS-1:0] delivery_service_state_valid;
    logic [SERVICE_SLOTS-1:0] delivery_service_healthy;
    logic [SERVICE_SLOTS-1:0] delivery_quiesced;
    logic service_directory_nonempty;
    logic [SERVICE_SLOTS-1:0][31:0] service_endpoint_id;
    logic [SERVICE_SLOTS-1:0] service_available;
    logic [SERVICE_SLOTS-1:0] service_quarantined;
    logic [SERVICE_SLOTS-1:0][31:0] service_generation;
    logic [SERVICE_SLOTS-1:0][2:0] service_lifecycle;
    logic [SERVICE_SLOTS-1:0] service_scheduler_configured;
    logic [SERVICE_SLOTS-1:0] service_scheduler_shared;
    logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_streams;
    logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_records;
    logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_max_record_beats;
    logic [SERVICE_SLOTS-1:0][31:0] service_scheduler_interval_cycles;
    logic quiesced;
    logic [31:0] reset_generation;
    logic epoch_reset_pulse;
    logic [SERVICE_SLOTS-1:0] service_binding_changed;
    logic [SERVICE_SLOTS-1:0] service_generation_changed;
    logic [SERVICE_SLOTS-1:0] previous_binding_valid;
    logic [SERVICE_SLOTS-1:0][31:0] previous_binding_generation;
    logic check_binding_transition = 1'b1;
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            previous_binding_valid <= '0;
            previous_binding_generation <= '0;
        end else begin
            previous_binding_valid <= service_state_valid;
            previous_binding_generation <= service_generation;
        end
    end
    always @(negedge aclk) begin
        if (aresetn && check_binding_transition)
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                assert (service_binding_changed[slot] ==
                    ((service_state_valid[slot] != previous_binding_valid[slot]) ||
                     (service_generation[slot] != previous_binding_generation[slot])))
                    else $fatal(1, "binding event differs from generation/valid transition for slot %0d", slot);
                assert (service_generation_changed[slot] ==
                    (service_generation[slot] != previous_binding_generation[slot]))
                    else $fatal(1, "generation event differs from directory transition for slot %0d", slot);
            end
        if (aresetn) begin
            assert (service_directory_nonempty == (|service_state_valid))
                else $fatal(1, "registered directory-nonempty differs from valid reduction");
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                assert (delivery_service_state_valid[slot] ===
                        service_state_valid[slot])
                    else $fatal(1, "delivery valid replica differs for slot %0d", slot);
                assert (delivery_service_healthy[slot] ===
                        dut.service_lifecycle_healthy[slot])
                    else $fatal(1, "delivery healthy replica differs for slot %0d", slot);
                assert (delivery_quiesced[slot] === quiesced)
                    else $fatal(1, "delivery quiesce replica differs for slot %0d", slot);
                assert (service_available[slot] ===
                        (service_state_valid[slot] &&
                         dut.service_lifecycle_healthy[slot] &&
                         !slot_decoupled[slot]))
                    else $fatal(1, "authoritative delivery availability differs for slot %0d", slot);
            end
        end
    end
    logic [31:0] previous_reset_generation;
    always_ff @(posedge aclk) begin
        if (!aresetn) previous_reset_generation <= '0;
        else previous_reset_generation <= reset_generation;
    end
    always @(negedge aclk) begin
        if (aresetn)
            assert (epoch_reset_pulse == (reset_generation != previous_reset_generation))
                else $fatal(1, "epoch event must match the public generation transition");
    end
    logic route_response_pending;
    logic [511:0] command;
    logic [511:0] response;
    logic [63:0] value;

    qshell_control_target #(
        .SERVICE_SLOTS(SERVICE_SLOTS),
        .SERVICE_INIT_CYCLES(2)
    ) dut (
        .s_axi_ctrl(control),
        .route_config(route_config),
        .frame_config(frame_config),
        .slot_decoupled(slot_decoupled),
        .service_state_valid(service_state_valid),
        .delivery_service_state_valid(delivery_service_state_valid),
        .delivery_service_healthy(delivery_service_healthy),
        .delivery_quiesced(delivery_quiesced),
        .service_directory_nonempty(service_directory_nonempty),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(service_generation),
        .service_lifecycle(service_lifecycle),
        .service_scheduler_configured(service_scheduler_configured),
        .service_scheduler_shared(service_scheduler_shared),
        .service_scheduler_max_streams(service_scheduler_max_streams),
        .service_scheduler_max_records(service_scheduler_max_records),
        .service_scheduler_max_record_beats(service_scheduler_max_record_beats),
        .service_scheduler_interval_cycles(service_scheduler_interval_cycles),
        .quiesced(quiesced),
        .reset_generation(reset_generation),
        .epoch_reset_pulse(epoch_reset_pulse),
        .service_binding_changed(service_binding_changed),
        .service_generation_changed(service_generation_changed),
        .datapath_shell_cycles(),
        .datapath_ingress_accepted(64'd0),
        .datapath_ingress_rejected(64'd0),
        .datapath_corrections_accepted(64'd0),
        .datapath_corrections_rejected(64'd0),
        .telemetry_snapshot_ready(1'b1),
        .telemetry_rejection_read_index(),
        .telemetry_ingress_rejection_read_data('0),
        .telemetry_correction_rejection_read_data('0),
        .datapath_route_installs(64'd0),
        .datapath_route_commits(64'd0),
        .datapath_route_removals(64'd0),
        .datapath_threshold_crossings(64'd0),
        .datapath_route_change_reason_commits('0),
        .datapath_route_capability_id('0),
        .datapath_route_occupancy('0),
        .datapath_route_high_water_occupancy('0),
        .datapath_route_enqueued_records('0),
        .datapath_route_dequeued_records('0),
        .datapath_route_overflow_attempts('0),
        .datapath_route_backpressure_cycles('0),
        .datapath_service_request_records('0),
        .datapath_service_output_beats('0),
        .datapath_service_backpressure_cycles('0),
        .datapath_service_invalidated_records('0),
        .datapath_route_dispatch_latency_samples('0),
        .datapath_route_dispatch_latency_minimum('0),
        .datapath_route_dispatch_latency_maximum('0),
        .datapath_route_dispatch_latency_total('0),
        .datapath_route_queue_latency_samples('0),
        .datapath_route_queue_latency_minimum('0),
        .datapath_route_queue_latency_maximum('0),
        .datapath_route_queue_latency_total('0),
        .datapath_route_return_latency_samples('0),
        .datapath_route_return_latency_minimum('0),
        .datapath_route_return_latency_maximum('0),
        .datapath_route_return_latency_total('0),
        .datapath_service_round_trip_latency_samples('0),
        .datapath_service_round_trip_latency_minimum('0),
        .datapath_service_round_trip_latency_maximum('0),
        .datapath_service_round_trip_latency_total('0),
        .datapath_route_health_event_valid('0),
        .datapath_route_health_event_route_version('0),
        .datapath_route_health_event_service_generation('0),
        .datapath_route_health_event_observed_cycles('0),
        .datapath_route_health_event_threshold_cycles('0),
        .datapath_route_health_event_cycle('0),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    assign route_config.ready = !route_response_pending;
    assign route_config.response_valid = route_response_pending;
    assign route_config.result = 16'd0;
    assign route_config.read_context_id = '0;
    assign route_config.read_source_endpoint_id = '0;
    assign route_config.read_decoder_endpoint_id = '0;
    assign route_config.read_correction_endpoint_id = '0;
    assign route_config.read_syndrome_schema_id = '0;
    assign route_config.read_correction_schema_id = '0;
    assign route_config.read_expected_round_id = '0;
    assign route_config.read_active_route_version = '0;
    assign route_config.read_output_window_rounds = '0;
    assign route_config.read_queue_limit_records = '0;
    assign route_config.read_pending_valid = 1'b0;
    assign route_config.read_pending_endpoint_id = '0;
    assign route_config.read_threshold_enabled = 1'b0;
    assign route_config.read_maximum_round_trip_cycles = '0;
    assign route_config.table_nonempty = 1'b0;
    assign route_config.summary_capability_id = '0;
    assign route_config.summary_route_version = '0;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            route_response_pending <= 1'b0;
        end else begin
            if (route_config.valid && route_config.ready)
                route_response_pending <= 1'b1;
            if (route_config.response_valid && route_config.response_ready)
                route_response_pending <= 1'b0;
        end
    end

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

    task automatic read_response;
        for (int word = 0; word < 8; word++) begin
            read64(64'h180 + word * 8, value);
            response[word * 64 +: 64] = value;
        end
    endtask

    task automatic submit_and_hold(input logic [15:0] bytes,
                                   input logic [31:0] request_id,
                                   input logic [15:0] expected_result);
        for (int word = 0; word < 8; word++)
            write64(64'h100 + word * 8, command[word * 64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes);
        do begin
            read64(64'h010, value);
        end while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != expected_result || value[63:32] != request_id)
            $fatal(1, "command response mismatch: %h", value);
    endtask

    task automatic submit(input logic [15:0] bytes,
                          input logic [31:0] request_id,
                          input logic [15:0] expected_result);
        submit_and_hold(bytes, request_id, expected_result);
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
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

    task automatic set_service(input logic [31:0] endpoint,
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

    task automatic read_service_binding(
        input logic [31:0] endpoint,
        input logic [15:0] expected_slot,
        input logic [31:0] expected_generation,
        input logic [7:0] expected_lifecycle,
        input logic expected_available,
        input logic expected_quarantined,
        input logic expected_scheduler_configured,
        input logic expected_decoupled,
        input logic [31:0] request_id
    );
        initialize_command(16'd58, request_id,
                           QSHELL_READ_SERVICE_BINDING_BYTES);
        command[128 +: 32] = endpoint;
        submit_and_hold(16 + QSHELL_READ_SERVICE_BINDING_BYTES,
                        request_id, 16'd0);
        read_response();
        if (response[128 + QSHELL_SERVICE_BINDING_ENDPOINT_ID_LSB +: 32] != endpoint ||
            response[128 + QSHELL_SERVICE_BINDING_SERVICE_GENERATION_LSB +: 32] != expected_generation ||
            response[128 + QSHELL_SERVICE_BINDING_PHYSICAL_SLOT_LSB +: 16] != expected_slot ||
            response[128 + QSHELL_SERVICE_BINDING_LIFECYCLE_LSB +: 8] != expected_lifecycle ||
            response[128 + QSHELL_SERVICE_BINDING_AVAILABLE_LSB +: 8] != {7'd0, expected_available} ||
            response[128 + QSHELL_SERVICE_BINDING_QUARANTINED_LSB +: 8] != {7'd0, expected_quarantined} ||
            response[128 + QSHELL_SERVICE_BINDING_SCHEDULER_CONFIGURED_LSB +: 8] != {7'd0, expected_scheduler_configured} ||
            response[128 + QSHELL_SERVICE_BINDING_DECOUPLED_LSB +: 8] != {7'd0, expected_decoupled})
            $fatal(1, "service binding readback mismatch");
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id);
    endtask

    task automatic wait_healthy(input int slot);
        for (int cycle = 0; cycle < 8; cycle++) begin
            if (service_available[slot] &&
                service_lifecycle[slot] == SERVICE_HEALTHY)
                return;
            @(posedge aclk);
        end
        $fatal(1, "slot %0d did not become healthy", slot);
    endtask

    always @(posedge aclk) begin
        #1;
        if (aresetn) for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            assert (service_available[slot] ===
                    (service_state_valid[slot] &&
                     service_lifecycle[slot] == SERVICE_HEALTHY &&
                     !slot_decoupled[slot]))
                else $fatal(1, "available expression mismatch at slot %0d", slot);
            assert (service_quarantined[slot] ===
                    (service_state_valid[slot] &&
                     service_lifecycle[slot] == SERVICE_FAULTY))
                else $fatal(1, "quarantined expression mismatch at slot %0d", slot);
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
        slot_decoupled = '0;
        command = '0;
        response = '0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        set_service(32'h30, 1'b1, 1'b0, 32'h10, 16'd0);
        if (!service_state_valid[0] || service_endpoint_id[0] != 32'h30 ||
            service_generation[0] != 1 || !service_available[0] ||
            service_lifecycle[0] != SERVICE_HEALTHY)
            $fatal(1, "first slot binding mismatch");

        set_service(32'h40, 1'b1, 1'b0, 32'h11, 16'd0);
        if (!service_state_valid[1] || service_endpoint_id[1] != 32'h40 ||
            service_generation[1] != 1 || !service_available[1])
            $fatal(1, "second slot binding mismatch");

        slot_decoupled[1] = 1'b1;
        @(posedge aclk);
        #1;
        if (service_available[1] || service_generation[1] != 2 ||
            service_lifecycle[1] != SERVICE_QUIESCING)
            $fatal(1, "decouple did not invalidate slot 1");
        if (!service_available[0] || service_generation[0] != 1)
            $fatal(1, "slot 1 decouple corrupted slot 0");
        @(posedge aclk);
        #1;
        if (service_lifecycle[1] != SERVICE_LOADING)
            $fatal(1, "decoupled available slot did not enter loading");
        read_service_binding(32'h40, 16'd1, 32'd2, SERVICE_LOADING,
                             1'b1, 1'b0, 1'b0, 1'b1, 32'h50);

        set_service(32'h40, 1'b0, 1'b0, 32'h12, 16'd0);
        if (service_lifecycle[1] != SERVICE_EMPTY || service_available[1])
            $fatal(1, "slot 1 did not become empty");
        set_service(32'h40, 1'b1, 1'b0, 32'h13, 16'd0);
        if (service_lifecycle[1] != SERVICE_LOADING)
            $fatal(1, "slot 1 did not return to loading");
        slot_decoupled[1] = 1'b0;
        @(posedge aclk);
        #1;
        if (service_available[1] ||
            service_lifecycle[1] != SERVICE_RESETTING)
            $fatal(1, "recoupled slot did not enter resetting");
        wait_healthy(1);

        set_service(32'h30, 1'b0, 1'b1, 32'h14, 16'd0);
        if (!service_quarantined[0] || service_available[0] ||
            service_lifecycle[0] != SERVICE_FAULTY)
            $fatal(1, "slot 0 quarantine mismatch");
        if (!service_available[1])
            $fatal(1, "slot 0 quarantine corrupted slot 1");

        initialize_command(16'd35, 32'h17, 16'd0);
        submit_and_hold(16, 32'h17, 16'd0);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 1)
            $fatal(1, "service-health fixture snapshot failed");
        write64(64'h020, 64'h8000_0000_0000_0000 | 32'h17);

        initialize_command(16'd38, 32'h18,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd2;
        submit_and_hold(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES,
                        32'h18, 16'd0);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_LSB +: 8] != SERVICE_FAULTY ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_CHANGES_LSB +: 64] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_GENERATION_CHANGES_LSB +: 64] != 2 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_HEALTHY_ENTRIES_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_FAULT_ENTRIES_LSB +: 64] != 1)
            $fatal(1, "service lifecycle telemetry mismatch");
        write64(64'h020, 64'h8000_0000_0000_0000 | 32'h18);

        set_service(32'h30, 1'b0, 1'b0, 32'h19, 16'd0);
        force dut.service_fault_entries[0] = 64'hffff_ffff_ffff_ffff;
        @(posedge aclk);
        release dut.service_fault_entries[0];
        set_service(32'h30, 1'b0, 1'b1, 32'h1a, 16'd0);
        if (dut.service_fault_entries[0] != 64'hffff_ffff_ffff_ffff)
            $fatal(1, "service fault telemetry did not saturate");

        if (SERVICE_SLOTS == 3) begin
            logic [31:0] saved_generation_0;
            logic [31:0] saved_generation_1;
            saved_generation_0 = service_generation[0];
            saved_generation_1 = service_generation[1];
            set_service(32'h50, 1'b1, 1'b0, 32'h60, 16'd0);
            wait_healthy(2);
            read_service_binding(32'h50, 16'd2, 32'd1, SERVICE_HEALTHY,
                                 1'b1, 1'b0, 1'b0, 1'b0, 32'h61);
            @(negedge aclk);
            slot_decoupled[2] = 1'b1;
            @(posedge aclk);
            #1;
            if (service_available[2] || service_generation[2] != 2 ||
                service_generation[0] != saved_generation_0 ||
                service_generation[1] != saved_generation_1 || !service_available[1])
                $fatal(1, "last-slot decouple corrupted a sibling or failed isolation");
            @(posedge aclk);
            #1;
            read_service_binding(32'h50, 16'd2, 32'd2, SERVICE_LOADING,
                                 1'b1, 1'b0, 1'b0, 1'b1, 32'h62);
            @(negedge aclk);
            slot_decoupled[2] = 1'b0;
            wait_healthy(2);
            read_service_binding(32'h50, 16'd2, 32'd2, SERVICE_HEALTHY,
                                 1'b1, 1'b0, 1'b0, 1'b0, 32'h63);
            set_service(32'h60, 1'b1, 1'b0, 32'h64, 16'd6);
        end else begin
            set_service(32'h50, 1'b1, 1'b0, 32'h15, 16'd6);
        end

        // The force changes state outside the control target's mutation interface.
        check_binding_transition = 1'b0;
        force dut.service_generation[1] = 32'hffff_ffff;
        slot_decoupled[1] = 1'b1;
        @(posedge aclk);
        #1;
        if (service_lifecycle[1] != SERVICE_FAULTY ||
            service_available[1] || service_generation[1] != 32'hffff_ffff ||
            service_binding_changed[1] || service_generation_changed[1])
            $fatal(1, "generation exhaustion did not fail closed");
        release dut.service_generation[1];
        repeat (2) @(negedge aclk);
        check_binding_transition = 1'b1;

        initialize_command(16'd255, 32'h16, 16'd0);
        submit(16, 32'h16, 16'd0);
        if (service_state_valid != '0 || service_lifecycle != '0 ||
            service_generation[0] != 1 || service_generation[1] != 1 ||
            dut.service_lifecycle_changes != '0 ||
            dut.service_generation_changes != '0 ||
            dut.service_healthy_entries != '0 ||
            dut.service_fault_entries != '0)
            $fatal(1, "epoch reset did not clear service directory or telemetry");

        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            if (service_generation[slot] != 1)
                $fatal(1, "epoch reset missed slot %0d", slot);
        end
        $display("qshell_service_lifecycle_tb: PASS slots=%0d", SERVICE_SLOTS);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "qshell_service_lifecycle_tb timeout");
    end
endmodule
