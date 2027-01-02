`timescale 1ns / 1ps

import lynxTypes::*;

`ifndef QSHELL_SHELL_IDENTITY
`define QSHELL_SHELL_IDENTITY 0
`endif

module tb #(parameter bit PACKED_RETURN = 1'b0);
    `include "qshell_abi_generated.svh"

    // The build-time identity the shell under test was compiled with.
    localparam logic [255:0] TB_SHELL_IDENTITY = 256'h `QSHELL_SHELL_IDENTITY;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L control(aclk, aresetn);
    AXI4S axis_host_in_shell[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_in_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_shell[N_REGIONS](aclk, aresetn);
    logic [511:0] command;
    logic [511:0] response;
    logic [351:0] installed_route;
    logic [63:0] value;
    logic [63:0] aligned_value;
    logic [31:0] reset_test_frame_generation;
    logic [N_REGIONS-1:0] slot_decoupled = '0;
    int cycle_counter = 0;
    always @(posedge aclk) cycle_counter++;

    qshell_dynamic_service #(
        .PACKED_HOST_RETURN_CAPABLE(PACKED_RETURN)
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

    logic counter_clear = 0;
    logic counter_event_valid = 0;
    logic [1:0] counter_event_index = 0;
    logic [2:0][2:0] small_counters;
    qshell_small_event_counter_bank #(
        .COUNTERS(3), .INDEX_W(2), .COUNTER_W(3)
    ) counter_fixture (
        .aclk(aclk), .aresetn(aresetn), .clear(counter_clear),
        .event_valid(counter_event_valid), .event_index(counter_event_index),
        .counters(small_counters)
    );

    initial begin : check_small_counters
        int expected[3];
        expected = '{default: 0};
        wait (aresetn);
        for (int step = 0; step < 96; step++) begin
            @(negedge aclk);
            counter_clear = step == 48;
            counter_event_valid = step % 9 != 0;
            counter_event_index = 2'(step % 4);
            if (counter_clear) expected = '{default: 0};
            else if (counter_event_valid && counter_event_index < 3 &&
                     expected[counter_event_index] < 7)
                expected[counter_event_index]++;
            @(posedge aclk);
            #1;
            for (int index = 0; index < 3; index++)
                if (small_counters[index] != 3'(expected[index]))
                    $fatal(1, "event counter saturation/clear/selection mismatch");
        end
        @(negedge aclk);
        counter_event_valid = 0;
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

    task automatic send_w(input logic [63:0] data, input logic [7:0] strb);
        @(negedge aclk);
        control.wdata = data;
        control.wstrb = strb;
        control.wvalid = 1'b1;
        while (!control.wready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        control.wvalid = 1'b0;
    endtask

    task automatic write64(
        input logic [63:0] address,
        input logic [63:0] data,
        input logic [7:0] strb,
        input logic address_first,
        input logic [1:0] expected_resp
    );
        if (address_first) begin
            send_aw(address);
            send_w(data, strb);
        end else begin
            send_w(data, strb);
            send_aw(address);
        end
        @(negedge aclk);
        control.bready = 1'b1;
        while (!control.bvalid) @(negedge aclk);
        if (control.bresp !== expected_resp)
            $fatal(1, "write response mismatch at %h: got %0b expected %0b",
                   address, control.bresp, expected_resp);
        @(posedge aclk);
        @(negedge aclk);
        control.bready = 1'b0;
    endtask

    task automatic read64(
        input logic [63:0] address,
        input logic [1:0] expected_resp,
        output logic [63:0] data
    );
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
        data = control.rdata;
        if (control.rresp !== expected_resp)
            $fatal(1, "read response mismatch at %h: got %0b expected %0b",
                   address, control.rresp, expected_resp);
        @(posedge aclk);
        @(negedge aclk);
        control.rready = 1'b0;
    endtask

    task automatic stage_command(input logic [511:0] payload);
        for (int word_index = 0; word_index < 8; word_index++)
            write64(64'h100 + word_index * 8,
                    payload[word_index * 64 +: 64], 8'hff,
                    word_index[0], 2'b00);
    endtask

    task automatic submit_command(input logic [15:0] bytes);
        int status_reads;
        write64(64'h018, 64'h8000_0000_0000_0000 | bytes,
                8'hff, 1'b1, 2'b00);
        status_reads = 0;
        do begin
            read64(64'h010, 2'b00, value);
            status_reads++;
            if (status_reads == 256 && !value[2])
                $fatal(1, "control command did not complete within 256 status reads");
        end while (!value[2]);
    endtask

    task automatic read_response;
        for (int word_index = 0; word_index < 8; word_index++) begin
            read64(64'h180 + word_index * 8, 2'b00, value);
            response[word_index * 64 +: 64] = value;
        end
    endtask

    task automatic acknowledge(input logic [31:0] request_id,
                               input logic [1:0] expected_resp);
        logic [63:0] status_before, status_after, action_value;
        read64(64'h010, 2'b00, status_before);
        read64(64'h018, 2'b00, action_value);
        if (action_value != 0) $fatal(1, "doorbell read returned data");
        read64(64'h020, 2'b00, action_value);
        if (action_value != 0) $fatal(1, "ack read returned data");
        read64(64'h010, 2'b00, status_after);
        if (status_before != status_after)
            $fatal(1, "action read changed command status");
        write64(64'h020, 64'h8000_0000_0000_0000 | request_id,
                8'hff, 1'b0, expected_resp);
    endtask

    task automatic exercise_ingress_stream;
        for (int beat = 0; beat < 16; beat++) begin
            @(negedge aclk);
            axis_host_in_shell[0].tdata = 512'h1000 + beat;
            axis_host_in_shell[0].tkeep = '1;
            axis_host_in_shell[0].tlast = beat == 15;
            axis_host_in_shell[0].tvalid = 1'b1;
            axis_host_in_user[0].tready = 1'b0;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            repeat (beat % 3) @(negedge aclk);
            while (!axis_host_in_user[0].tvalid) @(negedge aclk);
            axis_host_in_user[0].tready = 1'b1;
            #1;
            if (axis_host_in_user[0].tdata !== 512'h1000 + beat ||
                !axis_host_in_user[0].tvalid ||
                axis_host_in_user[0].tlast !== (beat == 15))
                $fatal(1, "ingress stream changed during control traffic");
            @(posedge aclk);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            axis_host_in_user[0].tready = 1'b0;
        end
    endtask

    task automatic exercise_egress_stream;
        for (int beat = 0; beat < 16; beat++) begin
            @(negedge aclk);
            axis_host_out_user[0].tdata = 512'h2000 + beat;
            axis_host_out_user[0].tkeep = '1;
            axis_host_out_user[0].tlast = beat == 15;
            axis_host_out_user[0].tvalid = 1'b1;
            axis_host_out_shell[0].tready = 1'b0;
            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
            repeat ((beat + 1) % 3) @(negedge aclk);
            while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
            axis_host_out_shell[0].tready = 1'b1;
            #1;
            if (axis_host_out_shell[0].tdata !== 512'h2000 + beat ||
                !axis_host_out_shell[0].tvalid ||
                axis_host_out_shell[0].tlast !== (beat == 15))
                $fatal(1, "egress stream changed during control traffic");
            @(posedge aclk);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
            axis_host_out_shell[0].tready = 1'b0;
        end
    endtask

    task automatic send_routed_record(
        input logic [31:0] round_id,
        input logic [31:0] record_sequence,
        input logic [15:0] flags,
        input logic [31:0] expected_endpoint,
        input logic [31:0] expected_version
    );
        logic [511:0] record_data;
        logic [511:0] expected_data;
        begin
            record_data = '0;
            record_data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            record_data[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            record_data[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            record_data[QSHELL_FLAGS_LSB +: 16] = flags;
            record_data[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            record_data[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            record_data[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            record_data[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            record_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            record_data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            record_data[QSHELL_RECORD_SEQUENCE_LSB +: 32] = record_sequence;
            expected_data = record_data;
            expected_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = expected_endpoint;
            expected_data[QSHELL_ROUTE_VERSION_LSB +: 32] = expected_version;

            @(negedge aclk);
            axis_host_in_shell[0].tdata = record_data;
            axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            while (!axis_host_in_user[0].tvalid) @(negedge aclk);
            repeat (2) begin
                @(posedge aclk);
                if (!axis_host_in_user[0].tvalid ||
                    axis_host_in_user[0].tdata !== expected_data)
                    $fatal(1, "routed record changed under backpressure");
            end
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b1;
            if (axis_host_in_user[0].tdata !== expected_data ||
                axis_host_in_user[0].tkeep !== 64'h0000_ffff_ffff_ffff ||
                !axis_host_in_user[0].tlast)
                $fatal(1, "routed record mismatch");
            @(posedge aclk);
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b0;
        end
    endtask

    task automatic enqueue_routed_record(
        input logic [31:0] capability,
        input logic [31:0] context_id,
        input logic [31:0] source_endpoint,
        input logic [31:0] round_id,
        input logic [31:0] record_sequence,
        input logic [15:0] flags,
        input logic [31:0] expected_version,
        output logic [511:0] expected_data
    );
        logic [511:0] record_data;
        begin
            record_data = '0;
            record_data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            record_data[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            record_data[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            record_data[QSHELL_FLAGS_LSB +: 16] = flags;
            record_data[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            record_data[QSHELL_CONTEXT_ID_LSB +: 32] = context_id;
            record_data[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            record_data[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            record_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = source_endpoint;
            record_data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = capability;
            record_data[QSHELL_RECORD_SEQUENCE_LSB +: 32] = record_sequence;
            expected_data = record_data;
            expected_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h30;
            expected_data[QSHELL_ROUTE_VERSION_LSB +: 32] = expected_version;

            @(negedge aclk);
            axis_host_in_shell[0].tdata = record_data;
            axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
        end
    endtask

    task automatic receive_scheduled_record(input logic [511:0] expected_data);
        begin
            while (!axis_host_in_user[0].tvalid) @(negedge aclk);
            repeat (2) begin
                @(posedge aclk);
                if (!axis_host_in_user[0].tvalid ||
                    axis_host_in_user[0].tdata !== expected_data)
                    $fatal(1, "scheduled record changed under backpressure");
            end
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b1;
            if (axis_host_in_user[0].tdata !== expected_data ||
                axis_host_in_user[0].tkeep !== 64'h0000_ffff_ffff_ffff ||
                !axis_host_in_user[0].tlast)
                $fatal(1, "scheduled record mismatch");
            @(posedge aclk);
            @(negedge aclk);
            axis_host_in_user[0].tready = 1'b0;
        end
    endtask

    task automatic send_rejected_routed_version(
        input logic [31:0] version,
        input logic [31:0] round_id
    );
        logic [511:0] record_data;
        int rejected_before;
        begin
            record_data = '0;
            record_data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            record_data[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            record_data[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            record_data[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            record_data[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            record_data[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            record_data[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            record_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            record_data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            record_data[QSHELL_ROUTE_VERSION_LSB +: 32] = version;
            rejected_before = dut.ingress_rejected;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = record_data;
            axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            for (int timeout = 0; dut.ingress_rejected == rejected_before; timeout++) begin
                if (timeout > 64)
                    $fatal(1, "nonzero ingress route-version rejection timed out");
                @(negedge aclk);
            end
            if (axis_host_in_user[0].tvalid)
                $fatal(1, "rejected nonzero-version record reached service");
        end
    endtask

    task automatic send_packed_invalid_length(input logic [31:0] round_id);
        logic [511:0] first_record;
        logic [511:0] second_record;
        logic [511:0] first_beat;
        logic [511:0] final_beat;
        int rejected_before;
        begin
            first_record = '0;
            first_record[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            first_record[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            first_record[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            first_record[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            first_record[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 4;
            first_record[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            first_record[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            first_record[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            first_record[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            first_record[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            first_record[QSHELL_RECORD_SEQUENCE_LSB +: 32] = 0;
            first_record[48 * 8 +: 32] = 32'h4433_2211;
            second_record = first_record;
            second_record[QSHELL_RECORD_SEQUENCE_LSB +: 32] = 1;
            second_record[48 * 8 +: 32] = 32'h8877_6655;
            first_beat = first_record;
            first_beat[52 * 8 +: 12 * 8] = second_record[0 +: 12 * 8];
            final_beat = second_record >> (12 * 8);
            rejected_before = dut.ingress_rejected;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = first_beat;
            axis_host_in_shell[0].tkeep = '1;
            axis_host_in_shell[0].tlast = 1'b0;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tdata = final_beat;
            axis_host_in_shell[0].tkeep = 64'h0000_00ff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            for (int timeout = 0; dut.ingress_rejected == rejected_before; timeout++) begin
                if (timeout > 64)
                    $fatal(1, "canonical packed-record INVALID_LENGTH timed out");
                @(negedge aclk);
            end
            if (axis_host_in_user[0].tvalid)
                $fatal(1, "packed invalid-length input reached service");
        end
    endtask

    task automatic begin_partial_ingress_before_reset(input logic [31:0] round_id);
        logic [511:0] first;
        begin
            first = '0;
            first[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            first[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            first[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            first[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 80;
            first[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            first[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            first[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = first;
            axis_host_in_shell[0].tkeep = '1;
            axis_host_in_shell[0].tlast = 1'b0;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
        end
    endtask

    task automatic finish_reset_discarded_ingress_tail;
        logic [511:0] tail;
        begin
            tail = '0;
            tail[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            tail[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            tail[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            tail[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            tail[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            tail[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            tail[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            tail[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            @(negedge aclk);
            axis_host_in_shell[0].tdata = tail;
            axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            axis_host_in_user[0].tready = 1'b1;
            #1;
            if (axis_host_in_user[0].tvalid)
                $fatal(1, "pre-reset ingress tail escaped through pass-through");
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
            axis_host_in_user[0].tready = 1'b0;
            repeat (2) @(posedge aclk);
            if (axis_host_in_user[0].tvalid)
                $fatal(1, "discarded ingress tail became a late output beat");
        end
    endtask

    task automatic prepare_reset_test_route(input logic [31:0] route_version);
        begin
            initialize_command(16'd53, 32'h70,
                               QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
            command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] = 32'h10;
            command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] = 130;
            stage_command(command);
            submit_command(16 + QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
            read_response();
            reset_test_frame_generation =
                response[128 + QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32];
            if (reset_test_frame_generation == 0)
                $fatal(1, "reset recovery frame generation was zero");
            acknowledge(32'h70, 2'b00);

            initialize_command(16'd16, 32'h71,
                               QSHELL_SET_SERVICE_STATE_BYTES);
            command[128 +: 32] = 32'h30;
            stage_command(command);
            submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
            acknowledge(32'h71, 2'b00);

            initialize_command(16'd18, 32'h72,
                               QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = 32'h30;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
                QSHELL_SCHEDULER_MODE_BOUNDED;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = 2;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 4;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 65;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 100;
            stage_command(command);
            submit_command(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
            acknowledge(32'h72, 2'b00);

            initialize_command(16'd16, 32'h73,
                               QSHELL_SET_SERVICE_STATE_BYTES);
            command[128 +: 32] = 32'h30;
            command[160 +: 8] = 8'd1;
            stage_command(command);
            submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
            acknowledge(32'h73, 2'b00);

            initialize_command(16'd1, 32'h74, QSHELL_INSTALL_ROUTE_BYTES);
            command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = 32'h10;
            command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
            command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'h30;
            command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = 32'h40;
            command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h10001;
            command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
                QSHELL_SCHEMA_PAULI_FRAME_XOR;
            command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 0;
            command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] =
                route_version;
            command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 8;
            command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 4;
            stage_command(command);
            submit_command(16 + QSHELL_INSTALL_ROUTE_BYTES);
            read64(64'h028, 2'b00, value);
            if (value[15:0] != 0)
                $fatal(1, "reset recovery route install failed: %h", value);
            acknowledge(32'h74, 2'b00);
        end
    endtask

    task automatic reset_epoch_bounded(
        input logic [31:0] request_id,
        input logic [31:0] expected_generation,
        input logic require_return_idle
    );
        begin
            $display("reset_epoch request %0d -> generation %0d", request_id,
                     expected_generation);
            initialize_command(16'd255, request_id, 16'd0);
            stage_command(command);
            submit_command(16);
            $display("reset_epoch request %0d completed", request_id);
            read64(64'h028, 2'b00, value);
            if (value[15:0] != 0 || value[63:32] != request_id)
                $fatal(1, "reset_epoch mailbox command failed: %h", value);
            read_response();
            if (response[128 +: 32] != expected_generation)
                $fatal(1, "reset_epoch generation mismatch: got %0d expected %0d",
                       response[128 +: 32], expected_generation);
            acknowledge(request_id, 2'b00);
            read64(64'h010, 2'b00, value);
            if (value[63:32] != expected_generation)
                $fatal(1, "reset_epoch status generation mismatch");
            repeat (3) @(posedge aclk);
            if (axis_host_out_shell[0].tvalid || axis_host_in_user[0].tvalid)
                $fatal(1, "reset_epoch leaked a stale host stream beat");
            if (require_return_idle &&
                (!dut.correction_router_idle || !dut.frame_idle ||
                 dut.correction_source_active))
                $fatal(1, "reset_epoch did not flush return, frame, and source-lock state");
        end
    endtask

    task automatic send_partial_correction(
        input logic [31:0] round_id,
        input logic [31:0] route_version,
        input logic [31:0] frame_generation,
        output logic [511:0] continuation
    );
        logic [511:0] first;
        logic [383:0] payload;
        begin
            payload = '0;
            payload[0 +: 32] = frame_generation;
            payload[32 +: 16] = 2;
            payload[96 +: 64] = 64'h5;
            payload[160 +: 64] = 64'ha;
            payload[224 +: 32] = 2;
            payload[256 +: 64] = 64'h2;
            payload[320 +: 64] = 64'h1;
            first = '0;
            first[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            first[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            first[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_CORRECTION;
            first[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
            first[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 48;
            first[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            first[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            first[QSHELL_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_PAULI_FRAME_XOR;
            first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h30;
            first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h40;
            first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            first[QSHELL_ROUTE_VERSION_LSB +: 32] = route_version;
            first[384 +: 128] = payload[0 +: 128];
            continuation = '0;
            continuation[0 +: 256] = payload[128 +: 256];

            @(negedge aclk);
            axis_host_out_user[0].tdata = first;
            axis_host_out_user[0].tkeep = '1;
            axis_host_out_user[0].tlast = 1'b0;
            axis_host_out_user[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
        end
    endtask

    task automatic send_valid_correction(
        input logic [31:0] round_id,
        input logic [31:0] route_version,
        input logic [31:0] frame_generation,
        input logic leave_output_stalled
    );
        logic [511:0] first;
        logic [511:0] continuation;
        logic [511:0] expected_continuation;
        logic [383:0] payload;
        int input_complete_cycle;
        int output_present_cycle;
        begin
            payload = '0;
            payload[0 +: 32] = frame_generation;
            payload[32 +: 16] = 2;
            payload[64 +: 32] = 0;
            payload[96 +: 64] = 64'h5;
            payload[160 +: 64] = 64'ha;
            payload[224 +: 32] = 2;
            payload[256 +: 64] = 64'h2;
            payload[320 +: 64] = 64'h1;
            first = '0;
            first[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            first[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            first[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_CORRECTION;
            first[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
            first[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 48;
            first[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            first[QSHELL_ROUND_ID_LSB +: 32] = round_id;
            first[QSHELL_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_PAULI_FRAME_XOR;
            first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h30;
            first[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = 32'h40;
            first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            first[QSHELL_ROUTE_VERSION_LSB +: 32] = route_version;
            first[384 +: 128] = payload[0 +: 128];
            continuation = '0;
            continuation[0 +: 256] = payload[128 +: 256];
            continuation[256 +: 256] =
                256'hdecafbad_decafbad_decafbad_decafbad_decafbad_decafbad_decafbad_decafbad;
            expected_continuation = PACKED_RETURN
                                        ? {256'd0, continuation[0 +: 256]}
                                        : continuation;

            @(negedge aclk);
            axis_host_out_user[0].tdata = first;
            axis_host_out_user[0].tkeep = '1;
            axis_host_out_user[0].tlast = 1'b0;
            axis_host_out_user[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tdata = continuation;
            axis_host_out_user[0].tkeep = 64'h0000_0000_ffff_ffff;
            axis_host_out_user[0].tlast = 1'b1;
            do @(posedge aclk); while (!axis_host_out_user[0].tready);
            @(negedge aclk);
            axis_host_out_user[0].tvalid = 1'b0;
            input_complete_cycle = cycle_counter;

            while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
            output_present_cycle = cycle_counter;
            $display("QSH_RETURN_LATENCY round=%0d cycles=%0d",
                     round_id, output_present_cycle - input_complete_cycle);
            repeat (2) begin
                @(posedge aclk);
                if (!axis_host_out_shell[0].tvalid ||
                    axis_host_out_shell[0].tdata !== first)
                    $fatal(1, "applied correction changed under backpressure");
            end
            if (leave_output_stalled)
                return;
            @(negedge aclk);
            axis_host_out_shell[0].tready = 1'b1;
            @(posedge aclk);
            @(negedge aclk);
            if (!axis_host_out_shell[0].tvalid ||
                axis_host_out_shell[0].tdata !== expected_continuation ||
                axis_host_out_shell[0].tkeep !=
                    (PACKED_RETURN ? 64'hffff_ffff_ffff_ffff :
                                     64'h0000_0000_ffff_ffff) ||
                !axis_host_out_shell[0].tlast)
                $fatal(1, "applied correction continuation mismatch");
            @(posedge aclk);
            @(negedge aclk);
            axis_host_out_shell[0].tready = 1'b0;
        end
    endtask

    task automatic initialize_command(
        input logic [15:0] opcode,
        input logic [31:0] request_id,
        input logic [15:0] body_bytes
    );
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
    endtask

    task automatic read_binding_while_partial(
        input logic [31:0] capability_id,
        input logic [31:0] request_id,
        input logic [15:0] expected_result,
        input logic [31:0] expected_endpoint,
        input logic [31:0] expected_route_version,
        input logic [31:0] expected_service_generation
    );
        initialize_command(16'd51, request_id,
                           QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = capability_id;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != expected_result || value[63:32] != request_id)
            $fatal(1, "partial-record route-binding response mismatch");
        if (expected_result == 0) begin
            read_response();
            if (response[128 + QSHELL_ROUTE_BINDING_CAPABILITY_ID_LSB +: 32] !=
                    capability_id ||
                response[128 + QSHELL_ROUTE_BINDING_ACTIVE_ENDPOINT_ID_LSB +: 32] !=
                    expected_endpoint ||
                response[128 + QSHELL_ROUTE_BINDING_ACTIVE_ROUTE_VERSION_LSB +: 32] !=
                    expected_route_version ||
                response[128 + QSHELL_ROUTE_BINDING_ACTIVE_SERVICE_GENERATION_LSB +: 32] !=
                    expected_service_generation)
                $fatal(1, "partial-record route binding was incoherent");
        end
        acknowledge(request_id, 2'b00);
    endtask

    task automatic enqueue_partial_routed_record_with_binding_read;
        logic [511:0] first;
        logic [511:0] continuation;
        begin
            first = '0;
            first[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            first[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
            first[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
            first[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
            first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'd24;
            first[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h11;
            first[QSHELL_ROUND_ID_LSB +: 32] = 32'd0;
            first[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
            first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h21;
            first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
            first[QSHELL_RECORD_SEQUENCE_LSB +: 32] = 32'd4;
            first[384 +: 128] = 128'h01234567_89abcdef_fedcba98_76543210;
            continuation = '0;
            continuation[0 +: 64] = 64'h55aa00ff_aa5500ff;

            @(negedge aclk);
            axis_host_in_shell[0].tdata = first;
            axis_host_in_shell[0].tkeep = '1;
            axis_host_in_shell[0].tlast = 1'b0;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;

            if (dut.scheduler_route_occupancy[1] != 0)
                $fatal(1, "partial routed record became scheduler-visible");
            read_binding_while_partial(32'hbeef, 32'h64, 16'd0,
                                       32'h30, 32'd3, 32'd3);
            if (dut.scheduler_route_occupancy[1] != 0)
                $fatal(1, "route-binding read exposed a partial record");

            @(negedge aclk);
            axis_host_in_shell[0].tdata = continuation;
            axis_host_in_shell[0].tkeep = 64'hff;
            axis_host_in_shell[0].tlast = 1'b1;
            axis_host_in_shell[0].tvalid = 1'b1;
            do @(posedge aclk); while (!axis_host_in_shell[0].tready);
            @(negedge aclk);
            axis_host_in_shell[0].tvalid = 1'b0;
        end
    endtask

    initial begin
        logic [576:0] quiesced_output;
        logic quiesced_output_valid;
        logic [511:0] shared_a0;
        logic [511:0] shared_b0;
        logic [511:0] shared_a1;
        logic [511:0] snapshot_response;
        logic [511:0] snapshot_traffic;
        logic [511:0] reset_tail;
        logic [511:0] reset_first;
        logic [511:0] reset_correction_tail;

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
        response = '0;
        installed_route = '0;
        reset_test_frame_generation = '0;
        axis_host_in_shell[0].tdata = '0;
        axis_host_in_shell[0].tkeep = '0;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;
        axis_host_out_user[0].tdata = '0;
        axis_host_out_user[0].tkeep = '0;
        axis_host_out_user[0].tlast = 1'b0;
        axis_host_out_user[0].tvalid = 1'b0;
        axis_host_out_shell[0].tready = 1'b0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;
        repeat (2) @(posedge aclk);

        read64(64'h000, 2'b00, value);
        if (value != 64'h0000_0000_3143_5351)
            $fatal(1, "control identity mismatch");
        aligned_value = value;
        for (int byte_lane = 1; byte_lane < 8; byte_lane++) begin
            read64(byte_lane, 2'b00, value);
            if (value != aligned_value)
                $fatal(1, "subword identity read changed the containing word");
        end

        read64(64'h008, 2'b00, value);
        if (value[15:0] != 16'd1 || value[31:16] != 16'd64 ||
            value[47:32] != 16'd64 ||
            value[63:56] != (PACKED_RETURN ? 8'hc1 : 8'h41))
            $fatal(1, "control version/dimensions mismatch");
        aligned_value = value;
        for (int byte_lane = 1; byte_lane < 8; byte_lane++) begin
            read64(64'h008 + byte_lane, 2'b00, value);
            if (value != aligned_value)
                $fatal(1, "subword version read changed the containing word");
        end

        read64(64'h010, 2'b00, aligned_value);
        for (int byte_lane = 1; byte_lane < 8; byte_lane++) begin
            read64(64'h010 + byte_lane, 2'b00, value);
            if (value != aligned_value)
                $fatal(1, "subword status read changed the containing word");
        end
        for (int byte_offset = 0; byte_offset < 8; byte_offset++) begin
            read64(64'h018 + byte_offset, 2'b00, value);
            if (value != 0) $fatal(1, "doorbell read was not inert");
            read64(64'h020 + byte_offset, 2'b00, value);
            if (value != 0) $fatal(1, "acknowledgement read was not inert");
        end
        read64(64'h010, 2'b00, value);
        if (value[2:0] != 0)
            $fatal(1, "action read submitted an idle command");
        // The shell identity (defined at build time), least significant
        // word first; writes to it fail and leave it unchanged.
        for (int word = 0; word < 4; word++) begin
            read64(64'h040 + 8 * word, 2'b00, value);
            if (value != TB_SHELL_IDENTITY[64 * word +: 64])
                $fatal(1, "shell identity word %0d mismatch: %h", word, value);
            read64(64'h040 + 8 * word + 3, 2'b00, aligned_value);
            if (aligned_value != value)
                $fatal(1, "subword identity read changed the containing word");
        end
        write64(64'h048, 64'h0, 8'hff, 1'b1, 2'b10);
        read64(64'h048, 2'b00, value);
        if (value != TB_SHELL_IDENTITY[127:64])
            $fatal(1, "a write changed the shell identity");
        // A host bridge may read the identity's whole 64-byte block for one
        // 64-bit load: every word of it reads successfully, the rest as zero.
        for (int half = 0; half < 8; half++) begin
            read64(64'h060 + 4 * half, 2'b00, value);
            if (value != 0)
                $fatal(1, "reserved identity-block read %0d is not zero: %h",
                       half, value);
        end
        read64(64'h080, 2'b10, value);

        // A non-mutating binding query must remain live while an empty-table
        // pass-through record is incomplete. Mutating route commands remain
        // fenced until the record boundary.
        @(negedge aclk);
        axis_host_in_shell[0].tdata = 512'h1122;
        axis_host_in_shell[0].tkeep = '1;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_in_user[0].tready = 1'b0;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk); axis_host_in_shell[0].tvalid = 1'b0;
        while (!axis_host_in_user[0].tvalid) @(negedge aclk);
        axis_host_in_user[0].tready = 1'b1;
        #1;
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata != 512'h1122 ||
            axis_host_in_user[0].tlast)
            $fatal(1, "partial pass-through first beat mismatch");
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;
        if (!dut.passthrough_record_active || dut.configuration_safe)
            $fatal(1, "partial pass-through did not fence configuration");

        read_binding_while_partial(32'hface, 32'h63, 16'd5,
                                   32'd0, 32'd0, 32'd0);
        if (!dut.passthrough_record_active)
            $fatal(1, "binding read changed partial pass-through state");

        @(negedge aclk);
        axis_host_in_shell[0].tdata = 512'h3344;
        axis_host_in_shell[0].tkeep = 64'hff;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_in_user[0].tready = 1'b0;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk); axis_host_in_shell[0].tvalid = 1'b0;
        while (!axis_host_in_user[0].tvalid) @(negedge aclk);
        axis_host_in_user[0].tready = 1'b1;
        #1;
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata != 512'h3344 ||
            !axis_host_in_user[0].tlast)
            $fatal(1, "partial pass-through final beat mismatch");
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;
        if (dut.passthrough_record_active)
            $fatal(1, "completed pass-through record remained active");

        // Exercise the typed resident-frame lifecycle before routes can retain
        // correction authority.
        initialize_command(16'd53, 32'h1, QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] = 32'h44;
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] = 16'd130;
        stage_command(command);
        submit_command(16 + QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
        read_response();
        if (response[128 + QSHELL_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] != 32'h44 ||
            response[128 + QSHELL_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] != 130 ||
            response[128 + QSHELL_FRAME_CONTEXT_PHYSICAL_SLOT_LSB +: 16] != 0 ||
            response[128 + QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32] != 1)
            $fatal(1, "frame initialization response mismatch");
        acknowledge(32'h1, 2'b00);

        initialize_command(16'd54, 32'h2, QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        command[128 +: 32] = 32'h44;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        read_response();
        if (response[128 + QSHELL_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] != 130 ||
            response[128 + QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32] != 1)
            $fatal(1, "frame context readback mismatch");
        acknowledge(32'h2, 2'b00);

        initialize_command(16'd55, 32'h3, QSHELL_FRAME_WORD_REQUEST_BYTES);
        command[128 + QSHELL_FRAME_WORD_REQUEST_CONTEXT_ID_LSB +: 32] = 32'h44;
        command[128 + QSHELL_FRAME_WORD_REQUEST_FRAME_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_FRAME_WORD_REQUEST_WORD_INDEX_LSB +: 16] = 2;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_WORD_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_FRAME_WORD_WORD_INDEX_LSB +: 16] != 2 ||
            response[128 + QSHELL_FRAME_WORD_X_VALUE_LSB +: 64] != 0 ||
            response[128 + QSHELL_FRAME_WORD_Z_VALUE_LSB +: 64] != 0)
            $fatal(1, "initial frame word was not scrubbed");
        acknowledge(32'h3, 2'b00);

        initialize_command(16'd56, 32'h4, QSHELL_FRAME_CONTEXT_KEY_BYTES);
        command[128 +: 32] = 32'h44;
        command[160 +: 32] = 1;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_KEY_BYTES);
        acknowledge(32'h4, 2'b00);

        initialize_command(16'd57, 32'h5, QSHELL_FRAME_CONTEXT_KEY_BYTES);
        command[128 +: 32] = 32'h44;
        command[160 +: 32] = 1;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_KEY_BYTES);
        acknowledge(32'h5, 2'b00);

        initialize_command(16'd54, 32'h6, QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        command[128 +: 32] = 32'h44;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 5)
            $fatal(1, "released frame context remained readable");
        acknowledge(32'h6, 2'b00);

        initialize_command(16'd53, 32'h7, QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_CONTEXT_ID_LSB +: 32] = 32'h10;
        command[128 + QSHELL_INITIALIZE_FRAME_CONTEXT_QUBIT_COUNT_LSB +: 16] = 130;
        stage_command(command);
        submit_command(16 + QSHELL_INITIALIZE_FRAME_CONTEXT_BYTES);
        read_response();
        if (response[128 + QSHELL_FRAME_CONTEXT_FRAME_GENERATION_LSB +: 32] != 2)
            $fatal(1, "reused frame generation did not advance");
        acknowledge(32'h7, 2'b00);

        // Interrupted staging must not change live state.
        write64(64'h100, 64'hdead_beef, 8'h0f, 1'b1, 2'b00);
        read64(64'h010, 2'b00, value);
        if (value[5] || value[1:0] != 2'd0)
            $fatal(1, "interrupted command became visible");

        // Bind an unavailable decoder, install explicit bounded scheduling
        // policy, and verify typed readback before making the slot healthy.
        initialize_command(16'd16, 32'h10, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = 32'h30;
        stage_command(command);
        submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
        acknowledge(32'h10, 2'b00);

        initialize_command(16'd18, 32'h20,
                           QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
            QSHELL_SCHEDULER_MODE_BOUNDED;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = 32'd2;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 32'd4;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 32'd65;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 32'd100;
        stage_command(command);
        submit_command(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 40 ||
            !dut.service_scheduler_configured[0] ||
            !dut.service_scheduler_shared[0] ||
            dut.service_generation[0] != 2)
            $fatal(1, "scheduler policy was not committed atomically");
        acknowledge(32'h20, 2'b00);

        initialize_command(16'd19, 32'h21,
                           QSHELL_READ_SERVICE_SCHEDULER_BYTES);
        command[128 +: 32] = 32'h30;
        stage_command(command);
        submit_command(16 + QSHELL_READ_SERVICE_SCHEDULER_BYTES);
        read_response();
        if (response[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] !=
                QSHELL_SCHEDULER_MODE_BOUNDED ||
            response[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] != 32'd2 ||
            response[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] != 32'd4 ||
            response[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] != 32'd65 ||
            response[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] != 32'd100)
            $fatal(1, "scheduler policy readback mismatch");
        acknowledge(32'h21, 2'b00);

        initialize_command(16'd58, 32'h24,
                           QSHELL_READ_SERVICE_BINDING_BYTES);
        command[128 +: 32] = 32'h30;
        stage_command(command);
        submit_command(16 + QSHELL_READ_SERVICE_BINDING_BYTES);
        read_response();
        if (response[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] !=
                QSHELL_SERVICE_BINDING_BYTES ||
            response[128 + QSHELL_SERVICE_BINDING_ENDPOINT_ID_LSB +: 32] != 32'h30 ||
            response[128 + QSHELL_SERVICE_BINDING_SERVICE_GENERATION_LSB +: 32] != 32'd2 ||
            response[128 + QSHELL_SERVICE_BINDING_PHYSICAL_SLOT_LSB +: 16] != 16'd0 ||
            response[128 + QSHELL_SERVICE_BINDING_LIFECYCLE_LSB +: 8] != 8'd0 ||
            response[128 + QSHELL_SERVICE_BINDING_AVAILABLE_LSB +: 8] != 8'd0 ||
            response[128 + QSHELL_SERVICE_BINDING_QUARANTINED_LSB +: 8] != 8'd0 ||
            response[128 + QSHELL_SERVICE_BINDING_SCHEDULER_CONFIGURED_LSB +: 8] != 8'd1 ||
            response[128 + QSHELL_SERVICE_BINDING_DECOUPLED_LSB +: 8] != 8'd0 ||
            response[128 + QSHELL_SERVICE_BINDING_RESERVED_LSB +: 8] != 8'd0)
            $fatal(1, "complete service binding readback mismatch");
        acknowledge(32'h24, 2'b00);

        initialize_command(16'd16, 32'h22, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = 32'h30;
        command[160 +: 8] = 8'd1;
        stage_command(command);
        submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
        acknowledge(32'h22, 2'b00);

        // Install one complete route atomically.
        initialize_command(16'd1, 32'h11, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = 32'h10;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = 32'h40;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h10001;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] =
            QSHELL_SCHEMA_PAULI_FRAME_XOR;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 32'h5;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'h7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'h8;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        installed_route = command[128 +: 352];
        fork
            begin
                repeat (4) @(posedge aclk);
                stage_command(command);
                submit_command(16 + QSHELL_INSTALL_ROUTE_BYTES);
            end
            exercise_ingress_stream();
            exercise_egress_stream();
        join

        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 60 || value[63:32] != 32'h11)
            $fatal(1, "install response info mismatch: %h", value);
        read_response();
        if (response[QSHELL_CONTROL_HEADER_FLAGS_LSB +: 16] != 16'h1 ||
            response[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] != 32'h11 ||
            response[128 +: 352] != command[128 +: 352])
            $fatal(1, "install response/readback mismatch");
        read64(64'h030, 2'b00, value);
        if (value != {32'h7, 32'hcafe})
            $fatal(1, "route was not committed atomically");

        // DONE owns the mailbox until a matching acknowledgement.
        write64(64'h100, 64'h0, 8'hff, 1'b0, 2'b10);
        acknowledge(32'h12, 2'b10);
        read64(64'h010, 2'b00, value);
        if (!value[2])
            $fatal(1, "mismatched acknowledgement released response");
        acknowledge(32'h11, 2'b00);

        initialize_command(16'd57, 32'h60, QSHELL_FRAME_CONTEXT_KEY_BYTES);
        command[128 +: 32] = 32'h10;
        command[160 +: 32] = 2;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_KEY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 6)
            $fatal(1, "active route did not protect resident frame release");
        acknowledge(32'h60, 2'b00);

        initialize_command(16'd41, 32'h39, QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES);
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] =
            32'hcafe;
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] = 1;
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] =
            64'd10;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES);
        read_response();
        if (response[128 +: 128] != command[128 +: 128])
            $fatal(1, "route health threshold configure response mismatch");
        acknowledge(32'h39, 2'b00);

        initialize_command(16'd42, 32'h3a,
                           QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES);
        command[128 +: 32] = 32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES);
        read_response();
        if (response[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] != 1 ||
            response[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] != 10)
            $fatal(1, "route health threshold readback mismatch");
        acknowledge(32'h3a, 2'b00);

        initialize_command(16'd41, 32'h3e, QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES);
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_CAPABILITY_ID_LSB +: 32] =
            32'hcafe;
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_ENABLED_LSB +: 8] = 2;
        command[128 + QSHELL_ROUTE_HEALTH_THRESHOLD_MAXIMUM_ROUND_TRIP_CYCLES_LSB +: 64] =
            64'd10;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_THRESHOLD_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd4)
            $fatal(1, "non-boolean route health threshold was accepted");
        acknowledge(32'h3e, 2'b00);

        // Admit a second context to the bounded shared service, enqueue both
        // routes while the region is backpressured, and observe record-round-
        // robin service with per-route ordering at the physical boundary.
        initialize_command(16'd1, 32'h24, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = 32'h11;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h21;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = 32'h41;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h10001;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = 32'h10002;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] = 32'd0;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd3;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd2;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        stage_command(command);
        submit_command(16 + QSHELL_INSTALL_ROUTE_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0)
            $fatal(1, "second bounded route was not admitted");
        acknowledge(32'h24, 2'b00);

        enqueue_routed_record(32'hcafe, 32'h10, 32'h20, 32'd5, 32'd0,
                              16'd0, 32'd7, shared_a0);
        enqueue_routed_record(32'hbeef, 32'h11, 32'h21, 32'd0, 32'd0,
                              16'd0, 32'd3, shared_b0);
        enqueue_routed_record(32'hcafe, 32'h10, 32'h20, 32'd5, 32'd1,
                              16'd0, 32'd7, shared_a1);
        for (int timeout = 0;
             dut.scheduler_route_occupancy[0] != 2 ||
             dut.scheduler_route_occupancy[1] != 1; timeout++) begin
            if (timeout > 32)
                $fatal(1, "integrated scheduler occupancy mismatch: route0=%0d route1=%0d",
                       dut.scheduler_route_occupancy[0],
                       dut.scheduler_route_occupancy[1]);
            @(posedge aclk);
        end
        receive_scheduled_record(shared_a0);
        receive_scheduled_record(shared_b0);
        receive_scheduled_record(shared_a1);

        // Readback uses a separate typed command and returns the exact object.
        initialize_command(16'd4, 32'h12, QSHELL_READ_ROUTE_BYTES);
        command[128 +: 32] = 32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_READ_ROUTE_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 60 || value[63:32] != 32'h12)
            $fatal(1, "read-route response info mismatch");
        read_response();
        if (response[128 +: 352] != installed_route)
            $fatal(1, "read-route returned incoherent state");
        acknowledge(32'h12, 2'b00);

        // Route traffic through the configured table and stage the next owner.
        send_routed_record(32'd5, 32'd2, 16'd0, 32'h30, 32'd7);
        initialize_command(16'd2, 32'h1c, QSHELL_STAGE_ROUTE_BYTES);
        command[128 + QSHELL_STAGE_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        command[128 + QSHELL_STAGE_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'h30;
        stage_command(command);
        fork
            begin
                submit_command(16 + QSHELL_STAGE_ROUTE_BYTES);
                read64(64'h028, 2'b00, value);
                if (value[15:0] != 0)
                    $fatal(1, "stage-route command failed");
                acknowledge(32'h1c, 2'b00);
            end
            begin
                send_routed_record(32'd5, 32'd3, 16'd0, 32'h30, 32'd7);
            end
        join

        send_routed_record(32'd5, 32'd4, QSHELL_FLAG_END_OF_ROUND,
                           32'h30, 32'd7);
        send_valid_correction(32'd5, 32'd7, 32'd2, 1'b0);
        initialize_command(16'd55, 32'h62, QSHELL_FRAME_WORD_REQUEST_BYTES);
        command[128 + QSHELL_FRAME_WORD_REQUEST_CONTEXT_ID_LSB +: 32] = 32'h10;
        command[128 + QSHELL_FRAME_WORD_REQUEST_FRAME_GENERATION_LSB +: 32] = 2;
        command[128 + QSHELL_FRAME_WORD_REQUEST_WORD_INDEX_LSB +: 16] = 0;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_WORD_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_FRAME_WORD_X_VALUE_LSB +: 64] != 5 ||
            response[128 + QSHELL_FRAME_WORD_Z_VALUE_LSB +: 64] != 10)
            $fatal(1, "routed correction did not commit resident frame");
        acknowledge(32'h62, 2'b00);

        initialize_command(16'd4, 32'h1d, QSHELL_READ_ROUTE_BYTES);
        command[128 +: 32] = 32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_READ_ROUTE_BYTES);
        read_response();
        if (response[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] != 32'h30 ||
            response[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] != 32'd8 ||
            response[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUND_ID_LSB +: 32] != 32'd6)
            $fatal(1, "route promotion was not visible through readback");
        acknowledge(32'h1d, 2'b00);

        initialize_command(16'd51, 32'h43, QSHELL_ROUTE_CHANGE_KEY_BYTES);
        command[128 +: 32] = 32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_CHANGE_KEY_BYTES);
        read_response();
        if (response[128 + QSHELL_ROUTE_BINDING_ACTIVE_ENDPOINT_ID_LSB +: 32] != 32'h30 ||
            response[128 + QSHELL_ROUTE_BINDING_ACTIVE_ROUTE_VERSION_LSB +: 32] != 32'd8 ||
            response[128 + QSHELL_ROUTE_BINDING_ACTIVE_SERVICE_GENERATION_LSB +: 32] != 32'd3 ||
            response[128 + QSHELL_ROUTE_BINDING_PENDING_VALID_LSB +: 8] != 0 ||
            response[128 + QSHELL_ROUTE_BINDING_FALLBACK_VALID_LSB +: 8] != 0 ||
            response[128 + QSHELL_ROUTE_BINDING_LAST_COMMIT_REASON_LSB +: 8] !=
                QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND ||
            response[128 + QSHELL_ROUTE_BINDING_LAST_COMMIT_ROUTE_VERSION_LSB +: 32] != 32'd8 ||
            response[128 + QSHELL_ROUTE_BINDING_LAST_COMMIT_ENDPOINT_ID_LSB +: 32] != 32'h30)
            $fatal(1, "route binding readback mismatch");
        acknowledge(32'h43, 2'b00);

        // One edge captures a coherent global datapath bank. The response
        // remains immutable while admitted traffic advances the live counters.
        force dut.route_health_event_valid[0] = 1'b1;
        force dut.route_health_event_route_version[0] = 32'd8;
        force dut.route_health_event_service_generation[0] = 32'd3;
        force dut.route_health_event_observed_cycles[0] = 64'd11;
        force dut.route_health_event_threshold_cycles[0] = 64'd10;
        force dut.route_health_event_cycle[0] = 64'd123;
        force dut.threshold_crossings = 64'd4;
        initialize_command(16'd35, 32'h25, 16'd0);
        stage_command(command);
        submit_command(16);
        release dut.route_health_event_valid[0];
        release dut.route_health_event_route_version[0];
        release dut.route_health_event_service_generation[0];
        release dut.route_health_event_observed_cycles[0];
        release dut.route_health_event_threshold_cycles[0];
        release dut.route_health_event_cycle[0];
        release dut.threshold_crossings;
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 64)
            $fatal(1, "datapath snapshot response info mismatch");
        read_response();
        snapshot_response = response;
        if (response[128 + QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_RESET_GENERATION_LSB +: 32] != 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_SHELL_CYCLES_LSB +: 64] == 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_INGRESS_ACCEPTED_LSB +: 64] != 6 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_INGRESS_REJECTED_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_ACCEPTED_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_REJECTED_LSB +: 64] != 0)
            $fatal(1, "coherent datapath snapshot mismatch");
        enqueue_routed_record(32'hbeef, 32'h11, 32'h21, 32'd0, 32'd1,
                              16'd0, 32'd3, snapshot_traffic);
        receive_scheduled_record(snapshot_traffic);
        read_response();
        if (response !== snapshot_response)
            $fatal(1, "datapath snapshot changed with live traffic");
        acknowledge(32'h25, 2'b00);

        initialize_command(16'd43, 32'h3b,
                           QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB +: 32] = 0;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] =
            32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        read_response();
        snapshot_response = response;
        if (response[128 + QSHELL_ROUTE_HEALTH_EVENT_EVENT_VALID_LSB +: 8] != 1 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_ROUTE_VERSION_LSB +: 32] != 8 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_SERVICE_GENERATION_LSB +: 32] != 3 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_ROUTE_SLOT_LSB +: 16] != 0 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_OBSERVED_ROUND_TRIP_CYCLES_LSB +: 64] != 11 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_THRESHOLD_CYCLES_LSB +: 64] != 10 ||
            response[128 + QSHELL_ROUTE_HEALTH_EVENT_EVENT_CYCLE_LSB +: 64] != 123)
            $fatal(1, "frozen route health event mismatch");
        acknowledge(32'h3b, 2'b00);

        initialize_command(16'd43, 32'h3f,
                           QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB +: 32] = 0;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] =
            32'hbeef;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "route health event capability mismatch did not fail closed");
        acknowledge(32'h3f, 2'b00);

        initialize_command(16'd44, 32'h3c,
                           QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES);
        command[128 +: 32] = 32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_THRESHOLD_KEY_BYTES);
        acknowledge(32'h3c, 2'b00);

        initialize_command(16'd43, 32'h3d,
                           QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_SLOT_LSB +: 32] = 0;
        command[128 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] =
            32'hcafe;
        stage_command(command);
        submit_command(16 + QSHELL_ROUTE_HEALTH_EVENT_REQUEST_BYTES);
        read_response();
        if (response[128 +: 384] !== snapshot_response[128 +: 384])
            $fatal(1, "clearing live event changed frozen health snapshot");
        acknowledge(32'h3d, 2'b00);

        force dut.ingress_rejection_snapshot_read_data = 64'd2;
        initialize_command(16'd45, 32'h40,
                           QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_PATH_LSB +: 8] =
            QSHELL_TELEMETRY_PATH_INGRESS;
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 16] =
            QSHELL_ERROR_SEQUENCE_MISMATCH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_REJECTION_REASON_COUNT_LSB +: 64] != 2)
            $fatal(1, "frozen ingress rejection reason mismatch");
        acknowledge(32'h40, 2'b00);
        release dut.ingress_rejection_snapshot_read_data;

        force dut.correction_rejection_snapshot_read_data = 64'd3;
        initialize_command(16'd45, 32'h41,
                           QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_PATH_LSB +: 8] =
            QSHELL_TELEMETRY_PATH_CORRECTION;
        command[128 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_ERROR_CODE_LSB +: 16] =
            QSHELL_ERROR_STALE_CORRECTION;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_REJECTION_REASON_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_REJECTION_REASON_COUNT_LSB +: 64] != 3)
            $fatal(1, "frozen correction rejection reason mismatch");
        acknowledge(32'h41, 2'b00);
        release dut.correction_rejection_snapshot_read_data;

        initialize_command(16'd46, 32'h42,
                           QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_CONTROL_EVENT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_INSTALLS_LSB +: 64] != 2 ||
            response[128 + QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_COMMITS_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_ROUTE_REMOVALS_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_QUIESCE_CHANGES_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_CONTROL_EVENT_SNAPSHOT_THRESHOLD_CROSSINGS_LSB +: 64] != 4)
            $fatal(1, "frozen route/control event snapshot mismatch");
        acknowledge(32'h42, 2'b00);

        initialize_command(
            16'd52, 32'h44,
            QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 1;
        command[128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_REASON_LSB +: 8] =
            QSHELL_ROUTE_CHANGE_REASON_PLANNED_REBIND;
        stage_command(command);
        submit_command(
            16 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_ROUTE_CHANGE_REASON_COMMITS_LSB +: 64] != 1)
            $fatal(1, "frozen route-change reason count mismatch");
        acknowledge(32'h44, 2'b00);

        initialize_command(16'd36, 32'h29,
                           QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        read_response();
        snapshot_response = response;
        if (response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] != 32'hbeef ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_CURRENT_OCCUPANCY_LSB +: 32] != 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_HIGH_WATER_OCCUPANCY_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_ENQUEUED_RECORDS_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_DEQUEUED_RECORDS_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_OVERFLOW_ATTEMPTS_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] != 0)
            $fatal(1, "frozen route snapshot mismatch");
        enqueue_routed_record(32'hbeef, 32'h11, 32'h21, 32'd0, 32'd2,
                              16'd0, 32'd3, snapshot_traffic);
        receive_scheduled_record(snapshot_traffic);
        read_response();
        if (response !== snapshot_response)
            $fatal(1, "route snapshot changed with live queue traffic");
        acknowledge(32'h29, 2'b00);

        initialize_command(16'd39, 32'h31,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_DISPATCH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_SLOT_LSB +: 16] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_METRIC_LSB +: 8] !=
                QSHELL_LATENCY_METRIC_DISPATCH ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_ROUTE_CAPABILITY_ID_LSB +: 32] != 32'hbeef ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_dispatch_latency_samples[1] ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] == 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_dispatch_latency_minimum[1] ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_dispatch_latency_maximum[1] ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_dispatch_latency_total[1])
            $fatal(1, "frozen route dispatch latency mismatch");
        acknowledge(32'h31, 2'b00);

        initialize_command(16'd39, 32'h32,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_QUEUE;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_queue_latency_samples[1] ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] == 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_queue_latency_total[1])
            $fatal(1, "frozen route queue latency mismatch");
        acknowledge(32'h32, 2'b00);

        initialize_command(16'd39, 32'h33,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_RETURN_PATH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_route_return_latency_total[0])
            $fatal(1, "frozen route return latency mismatch");
        acknowledge(32'h33, 2'b00);

        initialize_command(16'd40, 32'h34,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd3;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_LIFECYCLE_LSB +: 8] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_SERVICE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] !=
                dut.inst_control_target.snapshot_service_round_trip_latency_total[0])
            $fatal(1, "frozen service round-trip latency mismatch");
        acknowledge(32'h34, 2'b00);

        initialize_command(16'd39, 32'h35,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_DISPATCH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "route latency capability mismatch did not fail closed");
        acknowledge(32'h35, 2'b00);

        initialize_command(16'd39, 32'h36,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] = 8'hff;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd4)
            $fatal(1, "invalid route latency metric was accepted");
        acknowledge(32'h36, 2'b00);

        initialize_command(16'd39, 32'h38,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd2;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_DISPATCH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_SAMPLES_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MINIMUM_CYCLES_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_MAXIMUM_CYCLES_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_TOTAL_CYCLES_LSB +: 64] != 0)
            $fatal(1, "empty latency summary was not encoded as zero");
        acknowledge(32'h38, 2'b00);

        initialize_command(16'd37, 32'h2c,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd3;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read_response();
        snapshot_response = response;
        if (response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_SLOT_LSB +: 16] != 0 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_LIFECYCLE_LSB +: 8] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_ENDPOINT_ID_LSB +: 32] != 32'h30 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_SERVICE_GENERATION_LSB +: 32] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_RECORDS_LSB +: 64] != 6 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_OUTPUT_BEATS_LSB +: 64] != 6 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_BACKPRESSURE_CYCLES_LSB +: 64] == 0 ||
            response[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_INVALIDATED_RECORDS_LSB +: 64] != 0)
            $fatal(1, "frozen service traffic snapshot mismatch");
        enqueue_routed_record(32'hbeef, 32'h11, 32'h21, 32'd0, 32'd3,
                              16'd0, 32'd3, snapshot_traffic);
        receive_scheduled_record(snapshot_traffic);
        read_response();
        if (response !== snapshot_response)
            $fatal(1, "service snapshot changed with live service traffic");
        acknowledge(32'h2c, 2'b00);

        initialize_command(16'd38, 32'h2d,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd3;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_LSB +: 8] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_LIFECYCLE_CHANGES_LSB +: 64] != 2 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_GENERATION_CHANGES_LSB +: 64] != 3 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_HEALTHY_ENTRIES_LSB +: 64] != 1 ||
            response[128 + QSHELL_DATAPATH_SERVICE_HEALTH_SNAPSHOT_FAULT_ENTRIES_LSB +: 64] != 0)
            $fatal(1, "frozen service health snapshot mismatch");
        acknowledge(32'h2d, 2'b00);

        initialize_command(16'd37, 32'h2e,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h31;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd3;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "service snapshot endpoint mismatch did not fail closed");
        acknowledge(32'h2e, 2'b00);

        initialize_command(16'd37, 32'h2f,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd0;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd4;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "service snapshot generation mismatch did not fail closed");
        acknowledge(32'h2f, 2'b00);

        initialize_command(16'd37, 32'h30,
                           QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_SLOT_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_SERVICE_GENERATION_LSB +: 32] = 32'd3;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_SERVICE_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd5)
            $fatal(1, "service snapshot physical slot mismatch did not fail closed");
        acknowledge(32'h30, 2'b00);

        force dut.inst_control_target.shell_cycles = 64'hffff_ffff_ffff_fffe;
        @(posedge aclk);
        release dut.inst_control_target.shell_cycles;
        repeat (2) @(posedge aclk);
        initialize_command(16'd35, 32'h28, 16'd0);
        stage_command(command);
        submit_command(16);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 2 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_SHELL_CYCLES_LSB +: 64] !=
                64'hffff_ffff_ffff_ffff)
            $fatal(1, "shell-cycle telemetry did not saturate");
        acknowledge(32'h28, 2'b00);

        initialize_command(16'd36, 32'h2a,
                           QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd1;
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd1;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "stale route snapshot generation did not fail closed");
        acknowledge(32'h2a, 2'b00);

        initialize_command(16'd36, 32'h2b,
                           QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd2;
        command[128 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd4;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd5)
            $fatal(1, "invalid route snapshot slot did not fail closed");
        acknowledge(32'h2b, 2'b00);

        initialize_command(16'd39, 32'h37,
                           QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_SNAPSHOT_GENERATION_LSB +: 32] = 32'd2;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_ROUTE_SLOT_LSB +: 32] = 32'd4;
        command[128 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_METRIC_LSB +: 8] =
            QSHELL_LATENCY_METRIC_DISPATCH;
        stage_command(command);
        submit_command(16 + QSHELL_DATAPATH_ROUTE_LATENCY_SNAPSHOT_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd5)
            $fatal(1, "invalid route latency slot did not fail closed");
        acknowledge(32'h37, 2'b00);

        // An invalid typed replacement fails closed and preserves the live route.
        initialize_command(16'd1, 32'h13, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hbeef;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h1;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = 32'h2;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'h1;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'h1;
        // initial_route_version remains zero
        stage_command(command);
        submit_command(16 + QSHELL_INSTALL_ROUTE_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd4)
            $fatal(1, "malformed route did not report invalid body");
        read64(64'h030, 2'b00, value);
        if (value != {32'h8, 32'hcafe})
            $fatal(1, "malformed route changed live state");
        acknowledge(32'h13, 2'b00);

        // Snapshot words are latched coherently under one generation.
        initialize_command(16'd32, 32'h14, 16'd0);
        stage_command(command);
        submit_command(16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 48)
            $fatal(1, "snapshot response info mismatch");
        read_response();
        if (response[128 +: 32] != 32'd1 ||
            response[192 +: 64] == 64'd0 ||
            response[256 +: 64] == 64'd0)
            $fatal(1, "snapshot counters/generation mismatch");
        acknowledge(32'h14, 2'b00);

        // Service-state updates are typed and cannot silently replace a
        // differently keyed object in the single control slot.
        initialize_command(16'd16, 32'h15, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = 32'h30;
        command[160 +: 8] = 8'd1;
        stage_command(command);
        submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 0 || value[31:16] != 24)
            $fatal(1, "service-state response mismatch");
        acknowledge(32'h15, 2'b00);

        initialize_command(16'd16, 32'h16, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = 32'h31;
        command[160 +: 8] = 8'd1;
        stage_command(command);
        submit_command(16 + QSHELL_SET_SERVICE_STATE_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "different service key did not conflict");
        acknowledge(32'h16, 2'b00);

        // Policy cannot change while the service is requested available or
        // while routes remain installed.
        initialize_command(16'd18, 32'h23,
                           QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] =
            QSHELL_SCHEDULER_MODE_EXCLUSIVE;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = 32'd1;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 32'd1;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 32'd65;
        command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 32'd65;
        stage_command(command);
        submit_command(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6 || !dut.service_scheduler_shared[0])
            $fatal(1, "live scheduler policy change did not fail closed");
        acknowledge(32'h23, 2'b00);

        // Both actual resident ingress rejection triggers must leave the
        // correction path usable. Rejection diagnostics are internal (the
        // resident ties their ready inputs high); they are not host-out records.
        $display("repro: nonzero route-version ingress rejection");
        send_rejected_routed_version(32'd8, 32'd6);
        $display("repro: packed-record INVALID_LENGTH ingress rejection");
        send_packed_invalid_length(32'd6);
        send_routed_record(32'd6, 32'd0, QSHELL_FLAG_END_OF_ROUND,
                           32'h30, 32'd8);
        send_valid_correction(32'd6, 32'd8, 32'd2, 1'b0);

        // A read-only binding query completes while a routed record is held
        // incomplete, without admitting any prefix. The finished record then
        // supplies the occupied queue used by the lifecycle/reset regression.
        enqueue_partial_routed_record_with_binding_read();

        // Quiesce blocks new scheduling without erasing a record already in
        // the local boundary. Epoch reset must flush all retained occupancy.
        for (int timeout = 0; dut.scheduler_route_occupancy[1] != 1; timeout++) begin
            if (timeout > 32)
                $fatal(1, "quiesce fixture did not reach scheduler");
            @(posedge aclk);
        end

        // Quiesce and coherent typed status are independent of stream flow.
        initialize_command(16'd34, 32'h17, QSHELL_SET_QUIESCE_BYTES);
        command[128 +: 8] = 8'd1;
        stage_command(command);
        submit_command(16 + QSHELL_SET_QUIESCE_BYTES);
        acknowledge(32'h17, 2'b00);
        read64(64'h010, 2'b00, value);
        if (!value[3] ||
            dut.scheduler_route_occupancy[1] != 1 ||
            dut.inst_control_target.quiesce_changes != 1)
            $fatal(1, "quiesce did not hold occupied scheduler state");
        quiesced_output_valid = axis_host_in_user[0].tvalid;
        quiesced_output = {axis_host_in_user[0].tlast, axis_host_in_user[0].tkeep,
                           axis_host_in_user[0].tdata};

        initialize_command(16'd33, 32'h18, 16'd0);
        stage_command(command);
        submit_command(16);
        read_response();
        if (response[128 + 32 +: 8] != 8'd1 ||
            response[128 + 40 +: 8] != 8'd1 ||
            response[128 + 48 +: 8] != 8'd1 ||
            response[128 + 64 +: 32] != 32'd1)
            $fatal(1, "typed control status was not coherent");
        acknowledge(32'h18, 2'b00);
        if (quiesced_output_valid &&
            (!axis_host_in_user[0].tvalid ||
             {axis_host_in_user[0].tlast, axis_host_in_user[0].tkeep,
              axis_host_in_user[0].tdata} != quiesced_output))
            $fatal(1, "quiesce changed or hid an already held boundary beat");

        // Framing and unsupported-opcode errors leave all live objects intact.
        initialize_command(16'd33, 32'h19, 16'd0);
        command[QSHELL_CONTROL_HEADER_RESERVED_LSB +: 32] = 32'd1;
        stage_command(command);
        submit_command(16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd2)
            $fatal(1, "malformed header did not fail closed");
        acknowledge(32'h19, 2'b00);

        initialize_command(16'h7777, 32'h1a, 16'd0);
        stage_command(command);
        submit_command(16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd3)
            $fatal(1, "unsupported opcode did not report its typed error");
        acknowledge(32'h1a, 2'b00);
        read64(64'h010, 2'b00, value);
        if (!value[5] || !value[6] || !value[3])
            $fatal(1, "control errors changed live state");

        force dut.inst_control_target.datapath_snapshot_generation = 32'hffff_ffff;
        initialize_command(16'd35, 32'h27, 16'd0);
        stage_command(command);
        submit_command(16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd6)
            $fatal(1, "snapshot generation exhaustion did not fail closed");
        acknowledge(32'h27, 2'b00);
        release dut.inst_control_target.datapath_snapshot_generation;

        // Software reset clears volatile live and staged state and advances
        // the epoch exposed in both the response and direct status register.
        initialize_command(16'd255, 32'h1b, 16'd0);
        stage_command(command);
        submit_command(16);
        read_response();
        if (response[128 +: 32] != 32'd1)
            $fatal(1, "reset response generation mismatch");
        acknowledge(32'h1b, 2'b00);
        read64(64'h010, 2'b00, value);
        if (value[6:3] != 4'd0 || value[63:32] != 32'd1 ||
            dut.service_scheduler_configured != '0 ||
            dut.service_scheduler_shared != '0 ||
            dut.scheduler_route_occupancy != '0 ||
            dut.route_health_event_valid != '0 ||
            dut.route_installs != 0 || dut.route_commits != 0 ||
            dut.route_removals != 0 || dut.threshold_crossings != 0 ||
            dut.route_change_reason_commits != '0 ||
            dut.inst_control_target.datapath_snapshot_generation != 0)
            $fatal(1, "reset did not clear state or scheduler policy");
        // Reset invalidates staged bytes and execution state. Payload storage
        // is deliberately not reset because it is inaccessible until a new
        // command length is submitted.

        initialize_command(16'd54, 32'h61, QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        command[128 +: 32] = 32'h10;
        stage_command(command);
        submit_command(16 + QSHELL_FRAME_CONTEXT_ID_KEY_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 5)
            $fatal(1, "epoch reset did not scrub frame binding");
        acknowledge(32'h61, 2'b00);

        initialize_command(16'd35, 32'h26, 16'd0);
        stage_command(command);
        submit_command(16);
        read_response();
        if (response[128 + QSHELL_DATAPATH_SNAPSHOT_SNAPSHOT_GENERATION_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_RESET_GENERATION_LSB +: 32] != 1 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_INGRESS_ACCEPTED_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_INGRESS_REJECTED_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_ACCEPTED_LSB +: 64] != 0 ||
            response[128 + QSHELL_DATAPATH_SNAPSHOT_CORRECTIONS_REJECTED_LSB +: 64] != 0)
            $fatal(1, "epoch reset did not clear datapath telemetry");
        acknowledge(32'h26, 2'b00);

        // Reset must cancel a valid correction stalled at the real host-output
        // boundary after a rejected nonzero ingress route-version record.
        if (!$test$plusargs("packed_reset_only")) begin
            prepare_reset_test_route(32'd1);
            $display("integrated reset repro: nonzero route-version rejection then stalled correction");
            send_rejected_routed_version(32'd1, 32'd0);
            send_routed_record(32'd0, 32'd0, QSHELL_FLAG_END_OF_ROUND,
                               32'h30, 32'd1);
            send_valid_correction(32'd0, 32'd1,
                                  reset_test_frame_generation, 1'b1);
            begin_partial_ingress_before_reset(32'd1);
            reset_epoch_bounded(32'h75, 32'd2, 1'b1);
            finish_reset_discarded_ingress_tail();
        end

        // Repeat after a canonical 52-byte record pair packed into one 104-byte
        // AXI transfer. The reset drops its stalled return and advances epoch.
        if (!$test$plusargs("version_reset_only")) begin
            prepare_reset_test_route(32'd2);
            $display("integrated reset repro: packed canonical INVALID_LENGTH then stalled correction");
            send_packed_invalid_length(32'd0);
            $display("integrated packed rejection observed");
            send_routed_record(32'd0, 32'd0, QSHELL_FLAG_END_OF_ROUND,
                               32'h30, 32'd2);
            $display("integrated post-rejection syndrome dispatched");
            send_valid_correction(32'd0, 32'd2,
                                  reset_test_frame_generation, 1'b1);
            $display("integrated packed rejection correction stalled at host output");
            begin_partial_ingress_before_reset(32'd1);
            reset_epoch_bounded(32'h76, 32'd3, 1'b1);
            finish_reset_discarded_ingress_tail();
        end

        // A fresh epoch is usable after cancellation; its return is delivered
        // normally before exercising partial-ingress tail isolation.
        prepare_reset_test_route(32'd3);
        send_routed_record(32'd0, 32'd0, QSHELL_FLAG_END_OF_ROUND,
                           32'h30, 32'd3);
        send_valid_correction(32'd0, 32'd3,
                              reset_test_frame_generation, 1'b0);

        // Reset between ingress beats must route the old packet tail through
        // discard even though enforcement has dropped and pass-through is open.
        reset_first = '0;
        reset_first[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
        reset_first[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
        reset_first[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
        reset_first[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
        reset_first[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 80;
        reset_first[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
        reset_first[QSHELL_ROUND_ID_LSB +: 32] = 32'd1;
        reset_first[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
        reset_first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
        reset_first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        @(negedge aclk);
        axis_host_in_shell[0].tdata = reset_first;
        axis_host_in_shell[0].tkeep = '1;
        axis_host_in_shell[0].tlast = 1'b0;
        axis_host_in_shell[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        reset_epoch_bounded(32'h77, 32'd4, 1'b1);

        reset_tail = '0;
        reset_tail[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
        reset_tail[QSHELL_ABI_VERSION_LSB +: 8] = QSHELL_ABI_VERSION[7:0];
        reset_tail[QSHELL_RECORD_CLASS_LSB +: 8] = QSHELL_CLASS_SYNDROME;
        reset_tail[QSHELL_HEADER_BYTES_LSB +: 16] = QSHELL_HEADER_BYTES[15:0];
        reset_tail[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
        reset_tail[QSHELL_SCHEMA_ID_LSB +: 32] = 32'h10001;
        reset_tail[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
        reset_tail[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        @(negedge aclk);
        axis_host_in_shell[0].tdata = reset_tail;
        axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tvalid = 1'b1;
        axis_host_in_user[0].tready = 1'b1;
        #1;
        if (axis_host_in_user[0].tvalid)
            $fatal(1, "pre-reset ingress tail escaped through pass-through");
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;
        repeat (2) @(posedge aclk);
        if (axis_host_in_user[0].tvalid)
            $fatal(1, "discarded ingress tail became a late output beat");

        // Pass-through resumes for a fresh record after the old packet tail.
        @(negedge aclk);
        axis_host_in_shell[0].tdata = 512'hfeed_1234;
        axis_host_in_shell[0].tkeep = 64'h0000_ffff_ffff_ffff;
        axis_host_in_shell[0].tlast = 1'b1;
        axis_host_in_shell[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_in_shell[0].tready);
        @(negedge aclk); axis_host_in_shell[0].tvalid = 1'b0;
        while (!axis_host_in_user[0].tvalid) @(negedge aclk);
        #1;
        if (!axis_host_in_user[0].tvalid ||
            axis_host_in_user[0].tdata != 512'hfeed_1234)
            $fatal(1, "fresh pass-through stream did not resume after reset tail");
        axis_host_in_user[0].tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        axis_host_in_shell[0].tvalid = 1'b0;
        axis_host_in_user[0].tready = 1'b0;

        // Return-source arbitration likewise retains the chosen producer until
        // the reset-aborted packet tail is discarded, then reopens pass-through.
        prepare_reset_test_route(32'd4);
        send_routed_record(32'd0, 32'd0, QSHELL_FLAG_END_OF_ROUND,
                           32'h30, 32'd4);
        send_partial_correction(32'd0, 32'd4,
                                reset_test_frame_generation,
                                reset_correction_tail);
        reset_epoch_bounded(32'h78, 32'd5, 1'b0);
        @(negedge aclk);
        axis_host_out_user[0].tdata = reset_correction_tail;
        axis_host_out_user[0].tkeep = 64'h0000_0000_ffff_ffff;
        axis_host_out_user[0].tlast = 1'b1;
        axis_host_out_user[0].tvalid = 1'b1;
        #1;
        if (axis_host_out_shell[0].tvalid)
            $fatal(1, "pre-reset correction tail escaped through pass-through");
        begin
            int timeout;
            timeout = 0;
            while (!axis_host_out_user[0].tready && timeout < 64) begin
                @(negedge aclk);
                timeout++;
                if (axis_host_out_shell[0].tvalid)
                    $fatal(1, "stale correction tail appeared at host output");
            end
            if (!axis_host_out_user[0].tready)
                $fatal(1, "reset correction tail was not drained");
        end
        @(posedge aclk);
        @(negedge aclk);
        axis_host_out_user[0].tvalid = 1'b0;
        begin
            int timeout;
            timeout = 0;
            while ((!dut.correction_router_idle || dut.correction_source_active) && timeout < 64) begin
                @(negedge aclk); timeout++;
                if (axis_host_out_shell[0].tvalid)
                    $fatal(1, "discarded correction tail became a late output beat");
            end
            if (!dut.correction_router_idle || dut.correction_source_active ||
                axis_host_out_shell[0].tvalid)
                $fatal(1, "return discard tail did not release its source lock");
        end

        @(negedge aclk);
        axis_host_out_user[0].tdata = 512'hbeef_5678;
        axis_host_out_user[0].tkeep = 64'h0000_ffff_ffff_ffff;
        axis_host_out_user[0].tlast = 1'b1;
        axis_host_out_user[0].tvalid = 1'b1;
        do @(posedge aclk); while (!axis_host_out_user[0].tready);
        @(negedge aclk); axis_host_out_user[0].tvalid = 1'b0;
        while (!axis_host_out_shell[0].tvalid) @(negedge aclk);
        #1;
        if (!axis_host_out_shell[0].tvalid ||
            axis_host_out_shell[0].tdata != 512'hbeef_5678)
            $fatal(1, "fresh correction pass-through did not resume after tail");
        axis_host_out_shell[0].tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        axis_host_out_user[0].tvalid = 1'b0;
        axis_host_out_shell[0].tready = 1'b0;

        fork
            exercise_ingress_stream();
            exercise_egress_stream();
        join

        initialize_command(16'd60, 32'h80, 16'd0);
        stage_command(command);
        submit_command(16'd16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd3)
            $fatal(1, "disabled slot-trace clear was not reported unsupported");
        read_response();
        acknowledge(32'h80, 2'b00);
        initialize_command(16'd61, 32'h81, 16'd0);
        stage_command(command);
        submit_command(16'd16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd3)
            $fatal(1, "disabled slot-trace arm was not reported unsupported");
        read_response();
        acknowledge(32'h81, 2'b00);
        initialize_command(16'd62, 32'h82, 16'd0);
        stage_command(command);
        submit_command(16'd16);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd3)
            $fatal(1, "disabled slot-trace freeze was not reported unsupported");
        read_response();
        acknowledge(32'h82, 2'b00);
        initialize_command(16'd63, 32'h83, 16'd0);
        stage_command(command);
        submit_command(16'd16);
        read_response();
        if (response[128 + QSHELL_SLOT_TRACE_STATUS_CAPACITY_LSB +: 32] != 0 ||
            response[128 + QSHELL_SLOT_TRACE_STATUS_COUNT_LSB +: 32] != 0 ||
            response[128 + QSHELL_SLOT_TRACE_STATUS_FLAGS_LSB +: 32] != 0 ||
            response[128 + QSHELL_SLOT_TRACE_STATUS_EPOCH_LSB +: 32] != 0)
            $fatal(1, "disabled slot-trace CSR status was not safely zeroed");
        acknowledge(32'h83, 2'b00);

        // A disabled trace record read must reject synchronously, not wait for
        // a read_valid pulse from the absent observer.
        initialize_command(16'd64, 32'h84,
                           QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES);
        command[128 + QSHELL_SLOT_TRACE_RECORD_REQUEST_EXPECTED_EPOCH_LSB +: 32] = 0;
        command[128 + QSHELL_SLOT_TRACE_RECORD_REQUEST_INDEX_LSB +: 32] = 0;
        command[128 + QSHELL_SLOT_TRACE_RECORD_REQUEST_PART_LSB +: 32] = 0;
        stage_command(command);
        submit_command(16 + QSHELL_SLOT_TRACE_RECORD_REQUEST_BYTES);
        read64(64'h028, 2'b00, value);
        if (value[15:0] != 16'd4)
            $fatal(1, "disabled slot-trace record read was not rejected");
        read_response();
        if (response[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] != 0)
            $fatal(1, "disabled slot-trace record read returned unexpected data");
        acknowledge(32'h84, 2'b00);

        // Unmapped accesses fail rather than aliasing state.
        read64(64'h080, 2'b10, value);
        write64(64'h080, 64'h0, 8'hff, 1'b1, 2'b10);

        $display("qshell_control_target_tb: PASS");
        $finish;
    end

    initial begin
        #300000;
        $fatal(1, "timeout");
    end
endmodule
