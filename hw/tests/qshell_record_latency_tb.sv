`timescale 1ns / 1ps

import lynxTypes::*;

// ADMISSION_LATENCY and ADMISSION_GAP are the host admission model's
// scheduler latency and record gap for this scheduler mode (reference_model.hpp);
// the test fails if the RTL exceeds them. Negative: measured and reported only.
module tb #(parameter bit PACKED_RETURN = 1'b0,
            parameter bit SHARED_SCHEDULER = 1'b0,
            parameter int ADMISSION_LATENCY = -1,
            parameter int ADMISSION_GAP = -1);
    `include "qshell_abi_generated.svh"
    `include "qshell_record_latency_baseline.svh"
    logic aclk = 0;
    logic aresetn = 0;
    always #5 aclk = ~aclk;
    AXI4L control(aclk, aresetn);
    // Added shell pipeline cycles are a constant, independent of slot count:
    // selection is a registered grant over a parallel request vector, and
    // each slot link adds a fixed number of cycles per direction.
    // The relay stages of every shipped shell (qshell_dynamic_service's
    // default).
    localparam int SLOT_RELAY_STAGES = 2;
    localparam int HOST_INGRESS_CYCLES = qshell_slot_link_pkg::host_ingress_added_cycles();
    localparam int SLOT_PIPELINE_ALLOWANCE = 7 +
        qshell_slot_link_pkg::output_queue_added_cycles() +
        qshell_slot_link_pkg::request_added_cycles(SLOT_RELAY_STAGES) +
        qshell_slot_link_pkg::return_added_cycles(SLOT_RELAY_STAGES);
    AXI4S ingress[N_REGIONS](aclk, aresetn);
    AXI4S to_slot[N_REGIONS](aclk, aresetn);
    AXI4S from_slot[N_REGIONS](aclk, aresetn);
    AXI4S egress[N_REGIONS](aclk, aresetn);
    logic [N_REGIONS-1:0] decoupled = '0;
    logic [511:0] command;
    logic [63:0] value;
    int cycle = 0;
    int payload_bytes, round_id, output_index;
    int ingress_first, ingress_last, slot_first, slot_last;
    int return_first, return_last, egress_first, egress_last;
    int owner_accept_cycle;
    int previous_ingress, previous_return;
    int return_credit_stalls;
    longint unsigned event_latency, minimum_latency = 64'hffff_ffff_ffff_ffff;
    longint unsigned maximum_latency = 0;
    bit record_active = 0, output_done = 0, event_seen = 0;
    // Admission timing as the host model bounds it: a record is admitted when
    // its last beat enters the record scheduler and presented when its first
    // beat is valid at the region boundary.
    bit burst_active = 0, slot_in_record = 0, scheduler_in_record = 0;
    int admitted[$], presented[$], offered[$];
    int admission_startup_max = 0;
    // Records of 1, 2 (d9 request), 4, 5 (d9 response) and 13 beats.
    int burst_bytes[5] = '{0, 47, 200, 228, 731};
    bit ingress_complete = 0, return_complete = 0;
    bit random_backpressure = 0;
    logic [31:0] random_state = 32'h7a19c5e3;
    bit output_stalled = 0;
    logic [576:0] stalled_output;
    logic [3:0] handshake_mask;
    logic [63:0] handshake_hash;

    qshell_dynamic_service #(
        .PACKED_HOST_RETURN_CAPABLE(PACKED_RETURN),
        .SLOT_RELAY_STAGES(SLOT_RELAY_STAGES)
    ) dut (
        .s_axi_ctrl(control), .s_axis_host_in(ingress),
        .m_axis_host_in(to_slot), .s_axis_host_out(from_slot),
        .m_axis_host_out(egress), .s_slot_decoupled(decoupled),
        .aclk(aclk), .aresetn(aresetn)
    );
    for (genvar slot = 2; slot < N_REGIONS; slot++) begin : unused_slots
        assign ingress[slot].tvalid = 1'b0;
        assign to_slot[slot].tready = 1'b0;
        assign from_slot[slot].tvalid = 1'b0;
        assign egress[slot].tready = 1'b0;
    end
    qshell_loopback_service loopback (
        .aclk(aclk), .aresetn(aresetn),
        .s_tdata(to_slot[0].tdata), .s_tkeep(to_slot[0].tkeep),
        .s_tlast(to_slot[0].tlast), .s_tvalid(to_slot[0].tvalid),
        .s_tready(to_slot[0].tready),
        .m_tdata(from_slot[0].tdata), .m_tkeep(from_slot[0].tkeep),
        .m_tlast(from_slot[0].tlast), .m_tvalid(from_slot[0].tvalid),
        .m_tready(from_slot[0].tready)
    );

    task automatic write64(input logic [63:0] address, data);
        bit aw_done, w_done;
        aw_done = 0;
        w_done = 0;
        @(negedge aclk);
        control.awaddr = address;
        control.awvalid = 1;
        control.wdata = data;
        control.wvalid = 1;
        control.bready = 1;
        while (!aw_done || !w_done) begin
            @(posedge aclk);
            aw_done |= control.awvalid && control.awready;
            w_done |= control.wvalid && control.wready;
            @(negedge aclk);
            control.awvalid = !aw_done;
            control.wvalid = !w_done;
        end
        while (!control.bvalid) @(negedge aclk);
        if (control.bresp != 0) $fatal(1, "MMIO write failed");
        @(posedge aclk);
        @(negedge aclk);
        control.bready = 0;
    endtask

    task automatic read64(input logic [63:0] address, output logic [63:0] data);
        @(negedge aclk);
        control.araddr = address;
        control.arvalid = 1;
        do @(posedge aclk); while (!control.arready);
        @(negedge aclk);
        control.arvalid = 0;
        control.rready = 1;
        while (!control.rvalid) @(negedge aclk);
        if (control.rresp != 0) $fatal(1, "MMIO read failed");
        data = control.rdata;
        @(posedge aclk);
        @(negedge aclk);
        control.rready = 0;
    endtask

    task automatic initialize_command(input int opcode, request_id, body_bytes);
        command = '0;
        command[QSHELL_CONTROL_HEADER_OPCODE_LSB +: 16] = 16'(opcode);
        command[QSHELL_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = 32'(request_id);
        command[QSHELL_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
        command[QSHELL_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = 16'(body_bytes);
    endtask

    task automatic submit(input int bytes, request_id);
        for (int word_index = 0; word_index < 8; word_index++)
            write64(64'h100 + word_index * 8, command[word_index*64 +: 64]);
        write64(64'h018, 64'h8000_0000_0000_0000 | 64'(bytes));
        do read64(64'h010, value); while (!value[2]);
        read64(64'h028, value);
        if (value[15:0] != 0 || value[63:32] != 32'(request_id))
            $fatal(1, "command %0d failed: %h", request_id, value);
        write64(64'h020, 64'h8000_0000_0000_0000 | 64'(request_id));
    endtask

    function automatic logic [511:0] beat(input int index, input bit correction);
        logic [511:0] data;
        for (int lane = 0; lane < 64; lane++)
            data[lane*8 +: 8] = 8'(index * 17 + lane * 37 + round_id * 13);
        if (index == 0) begin
            data[383:0] = '0;
            data[QSHELL_MAGIC_LSB +: 32] = QSHELL_MAGIC;
            data[QSHELL_ABI_VERSION_LSB +: 8] = 8'(QSHELL_ABI_VERSION);
            data[QSHELL_RECORD_CLASS_LSB +: 8] = correction ?
                QSHELL_CLASS_CORRECTION : QSHELL_CLASS_SYNDROME;
            data[QSHELL_FLAGS_LSB +: 16] = QSHELL_FLAG_END_OF_ROUND;
            data[QSHELL_HEADER_BYTES_LSB +: 16] = 16'(QSHELL_HEADER_BYTES);
            data[QSHELL_PAYLOAD_BYTES_LSB +: 32] = 32'(payload_bytes);
            data[QSHELL_CONTEXT_ID_LSB +: 32] = 32'h10;
            data[QSHELL_ROUND_ID_LSB +: 32] = 32'(round_id);
            data[QSHELL_SCHEMA_ID_LSB +: 32] = correction ?
                QSHELL_SCHEMA_OPAQUE_LOOPBACK : 32'h10001;
            data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = correction ? 32'h30 : 32'h20;
            data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = correction ? 32'h20 : 32'd0;
            data[QSHELL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
            data[QSHELL_ROUTE_VERSION_LSB +: 32] = correction ? 32'd7 : 32'd0;
        end
        return data;
    endfunction

    function automatic logic [63:0] keep(input int index);
        int bytes_left;
        bytes_left = QSHELL_HEADER_BYTES + payload_bytes - index * 64;
        return bytes_left >= 64 ? '1 : (64'h1 << bytes_left) - 1;
    endfunction

    always @(negedge aclk) begin
        if (aresetn) begin
            random_state = {random_state[30:0], random_state[31] ^
                            random_state[21] ^ random_state[1] ^ random_state[0]};
            egress[0].tready = !random_backpressure || random_state[2:0] == 0;
        end
    end

    always @(posedge aclk) begin
        cycle = cycle + 1;
        handshake_mask = '0;
        // Keep protocol observations in one clocked writer. The driver only
        // changes record_active between edges, never resets sampled endpoints.
        if (!aresetn || !record_active) begin
            ingress_first = -1; ingress_last = -1;
            slot_first = -1; slot_last = -1;
            return_first = -1; return_last = -1;
            egress_first = -1; egress_last = -1;
            owner_accept_cycle = -1;
            previous_ingress = -1; previous_return = -1;
            return_credit_stalls = 0;
            output_index = 0; output_done = 0; event_seen = 0;
            ingress_complete = 0; return_complete = 0;
            event_latency = 0;
            output_stalled = 0;
            handshake_hash = 64'hcbf29ce484222325;
        end
        if (aresetn && (record_active || burst_active)) begin
            if (dut.dispatch_token_valid && !scheduler_in_record) begin
                offered.push_back(cycle);
                scheduler_in_record = 1;
            end
            if (dut.dispatch_token_valid && dut.dispatch_token_ready &&
                dut.dispatch_token_out.last) begin
                admitted.push_back(cycle);
                scheduler_in_record = 0;
            end
            if (to_slot[0].tvalid && !slot_in_record) begin
                presented.push_back(cycle);
                slot_in_record = 1;
            end
            if (to_slot[0].tvalid && to_slot[0].tready && to_slot[0].tlast)
                slot_in_record = 0;
        end
        if (aresetn && !record_active && !burst_active &&
            (egress[0].tvalid || dut.round_trip_event_valid))
            $fatal(1, "unexpected output or latency event outside a record");
        if (aresetn && record_active) begin
            if (!random_backpressure && payload_bytes == 731) begin
                if (ingress[0].tvalid)
                    $display("BEAT ingress cycle=%0d valid=1 ready=%0b last=%0b",
                             cycle, ingress[0].tready, ingress[0].tlast);
                if (from_slot[0].tvalid)
                    $display("BEAT correction cycle=%0d valid=1 ready=%0b last=%0b",
                             cycle, from_slot[0].tready, from_slot[0].tlast);
            end
            if (ingress[0].tvalid && ingress[0].tready) begin
                handshake_mask[0] = 1'b1;
                if (ingress_first < 0) ingress_first = cycle;
                if (!random_backpressure && previous_ingress >= 0 &&
                    cycle != previous_ingress + 1)
                    $fatal(1, "dispatcher input bubble: payload=%0d previous=%0d now=%0d",
                           payload_bytes, previous_ingress, cycle);
                previous_ingress = cycle;
                ingress_last = cycle;
                if (ingress[0].tlast) ingress_complete = 1;
            end
            if (to_slot[0].tvalid && !ingress_complete)
                $fatal(1, "dispatcher exposed an incomplete record");
            if (to_slot[0].tvalid && to_slot[0].tready) begin
                handshake_mask[1] = 1'b1;
                if (slot_first < 0) slot_first = cycle;
                slot_last = cycle;
            end
            if (from_slot[0].tvalid && from_slot[0].tready) begin
                handshake_mask[2] = 1'b1;
                if (return_first < 0) return_first = cycle;
                if (!random_backpressure && previous_return >= 0) begin
                    return_credit_stalls += cycle - previous_return - 1;
                    // Registered ready cannot consume a just-freed full FIFO
                    // credit. Bound acquisition/full-recovery stalls instead
                    // of requiring the former combinational-ready behavior.
                    if (return_credit_stalls > 3)
                        $fatal(1, "return credit stall budget exceeded: payload=%0d stalls=%0d",
                               payload_bytes, return_credit_stalls);
                end
                previous_return = cycle;
                return_last = cycle;
                if (from_slot[0].tlast) return_complete = 1;
            end
            if (dut.correction_ownership.accept_valid &&
                dut.correction_ownership.accept_ready) begin
                if (!return_complete || owner_accept_cycle >= 0)
                    $fatal(1, "premature or duplicate ownership acceptance");
                owner_accept_cycle = cycle;
            end
            if (dut.round_trip_event_valid) begin
                if (event_seen) $fatal(1, "duplicate latency event");
                event_seen = 1;
                event_latency = dut.round_trip_event_latency;
            end
            if (output_stalled && (!egress[0].tvalid ||
                {egress[0].tlast, egress[0].tkeep, egress[0].tdata} !== stalled_output))
                $fatal(1, "output changed under backpressure");
            output_stalled = egress[0].tvalid && !egress[0].tready;
            stalled_output = {egress[0].tlast, egress[0].tkeep, egress[0].tdata};
            if (egress[0].tvalid && !return_complete)
                $fatal(1, "correction exposed before complete record capture");
            if (egress[0].tvalid && egress[0].tready) begin
                handshake_mask[3] = 1'b1;
                if (output_done) $fatal(1, "extra output beat");
                if (egress_first < 0) egress_first = cycle;
                if (egress[0].tkeep !== (PACKED_RETURN ? '1 : keep(output_index)) ||
                    egress[0].tlast !== (output_index == (48 + payload_bytes - 1) / 64))
                    $fatal(1, "output framing mismatch payload=%0d beat=%0d", payload_bytes, output_index);
                begin
                    logic [63:0] expected_keep;
                    expected_keep = keep(output_index);
                    for (int lane = 0; lane < 64; lane++) begin
                        logic [511:0] expected;
                        expected = beat(output_index, 1);
                        if (expected_keep[lane]) begin
                            if (egress[0].tdata[lane*8 +: 8] !== expected[lane*8 +: 8])
                                $fatal(1, "output byte mismatch payload=%0d beat=%0d lane=%0d",
                                       payload_bytes, output_index, lane);
                        end else if (PACKED_RETURN &&
                                     egress[0].tdata[lane*8 +: 8] !== 8'd0) begin
                            $fatal(1, "packed tail was not zero padded payload=%0d beat=%0d lane=%0d",
                                   payload_bytes, output_index, lane);
                        end
                    end
                end
                output_index++;
                egress_last = cycle;
                output_done = egress[0].tlast;
            end
            if (handshake_mask != 0)
                handshake_hash = (handshake_hash ^
                                  {60'd0, handshake_mask}) * 64'h100000001b3 ^
                                 64'(cycle);
        end
    end

    task automatic run_record(input int bytes, input bit stall);
        @(negedge aclk);
        payload_bytes = bytes;
        random_backpressure = stall;
        record_active = 1;
        for (int index = 0; index < (48 + bytes + 63) / 64; index++) begin
            ingress[0].tdata = beat(index, 0);
            ingress[0].tkeep = keep(index);
            ingress[0].tlast = index == (48 + bytes - 1) / 64;
            ingress[0].tvalid = 1;
            do @(posedge aclk); while (!ingress[0].tready);
            @(negedge aclk);
        end
        ingress[0].tvalid = 0;
        while (!output_done || !event_seen) @(negedge aclk);
        if (ingress_first < 0 || ingress_last < ingress_first ||
            slot_first < 0 || slot_last < slot_first ||
            return_first < 0 || return_last < return_first ||
            egress_first < 0 || egress_last < egress_first)
            $fatal(1, "missing or reversed raw record endpoints");
        // Preserve the measured telemetry endpoints, not just its numeric cap.
        // The original one-beat request timestamp is one edge after ingress.
        // Telemetry starts at the dispatcher, behind the registered host
        // ingress cut (HOST_INGRESS_CYCLES after the host handshake).
        if (owner_accept_cycle < 0 || event_latency !=
            64'(owner_accept_cycle - ingress_last - HOST_INGRESS_CYCLES -
                (output_index == 1 ? 1 : 0)))
            $fatal(1, "latency timestamp boundary changed: payload=%0d event=%0d ingress_last=%0d accept=%0d",
                   bytes, event_latency, ingress_last, owner_accept_cycle);
        if (admitted.size() != 1 || presented.size() != 1)
            $fatal(1, "admission/presentation of one record not observed: %0d/%0d",
                   admitted.size(), presented.size());
        if (!stall && presented[0] - admitted[0] > admission_startup_max)
            admission_startup_max = presented[0] - admitted[0];
        admitted.delete();
        presented.delete();
        offered.delete();
        if (!stall) begin
            // Request-start to correction-acceptance telemetry is distinct
            // from raw ingress-first to egress-last elapsed time.
            if (event_latency > 18 + SLOT_PIPELINE_ALLOWANCE +
                (SHARED_SCHEDULER ? output_index + 6 : 0))
                $fatal(1, "shell event latency grew beyond the fast-path budget: payload=%0d cycles=%0d",
                       bytes, event_latency);
            if (event_latency > RECORDED_BASELINE_LATENCY[bytes] + SLOT_PIPELINE_ALLOWANCE +
                (SHARED_SCHEDULER ? output_index + 6 : 0))
                $fatal(1, "shell event latency regressed: payload=%0d cycles=%0d baseline=%0d",
                       bytes, event_latency, RECORDED_BASELINE_LATENCY[bytes]);
            if ((bytes == 47 || bytes == 228) && event_latency > 16 + SLOT_PIPELINE_ALLOWANCE +
                (SHARED_SCHEDULER ? output_index + 6 : 0))
                $fatal(1, "short-record shell budget exceeded: payload=%0d cycles=%0d",
                       bytes, event_latency);
            if (event_latency < minimum_latency) minimum_latency = event_latency;
            if (event_latency > maximum_latency) maximum_latency = event_latency;
            if (bytes == 47 || bytes == 228 || bytes == 731)
                $display("LATENCY payload=%0d beats=%0d event=%0d raw=%0d ingress=%0d..%0d slot=%0d..%0d return=%0d..%0d egress=%0d..%0d",
                         bytes, output_index, event_latency, egress_last - ingress_first,
                         ingress_first, ingress_last, slot_first, slot_last,
                         return_first, return_last, egress_first, egress_last);
        end
        $display("RETURN_HANDSHAKES payload=%0d beats=%0d hash=%016h ingress=%0d..%0d return=%0d..%0d egress=%0d..%0d",
                 bytes, output_index, handshake_hash, ingress_first, ingress_last,
                 return_first, return_last, egress_first, egress_last);
        record_active = 0;
        round_id++;
        repeat (8) @(negedge aclk);
    endtask

    // Two records of the same length wait at the scheduler (its output held
    // back) and leave back to back: the interval between their first beats
    // at the region boundary is the scheduler's record interval for that
    // length.
    task automatic run_burst(input int bytes, output int interval, output bit back_to_back);
        int beats, returned;
        beats = (48 + bytes + 63) / 64;
        @(negedge aclk);
        payload_bytes = bytes;
        random_backpressure = 0;
        burst_active = 1;
        force dut.slot_request_valid = '0;
        force dut.scheduler_m_ready = '0;
        fork
            for (int record = 0; record < 2; record++) begin
                for (int index = 0; index < beats; index++) begin
                    ingress[0].tdata = beat(index, 0);
                    ingress[0].tkeep = keep(index);
                    ingress[0].tlast = index == beats - 1;
                    ingress[0].tvalid = 1;
                    do @(posedge aclk); while (!ingress[0].tready);
                    @(negedge aclk);
                end
                ingress[0].tvalid = 0;
                round_id++;
            end
        join_none
        // Long records cannot all enter while the output is held: release
        // once the first record waits (a shared scheduler has queued it
        // whole; an exclusive one holds it at its bypass).
        repeat (64) @(negedge aclk);
        if (presented.size() != 0)
            $fatal(1, "a held record reached the region");
        release dut.slot_request_valid;
        release dut.scheduler_m_ready;
        returned = 0;
        while (returned != 2) begin
            @(posedge aclk);
            if (egress[0].tvalid && egress[0].tready && egress[0].tlast) returned++;
        end
        wait fork;
        @(negedge aclk);
        if (presented.size() != 2) $fatal(1, "burst records not presented");
        interval = presented[1] - presented[0];
        // The second record was waiting at the scheduler before the first
        // one's last beat left; otherwise the interval is its own arrival.
        back_to_back = offered[1] < presented[0] + beats;
        admitted.delete();
        presented.delete();
        offered.delete();
        burst_active = 0;
        repeat (8) @(negedge aclk);
    endtask

    initial begin
        control.araddr = '0; control.arprot = '0; control.arqos = '0; control.arregion = '0;
        control.arvalid = 0; control.awaddr = '0; control.awprot = '0; control.awqos = '0;
        control.awregion = '0; control.awvalid = 0; control.bready = 0; control.rready = 0;
        control.wdata = '0; control.wstrb = '1; control.wvalid = 0;
        ingress[0].tvalid = 0; ingress[1].tvalid = 0;
        to_slot[1].tready = 0; from_slot[1].tvalid = 0;
        egress[0].tready = 1; egress[1].tready = 1;
        command = '0; round_id = 0;
        repeat (3) @(negedge aclk);
        aresetn = 1;
        initialize_command(16, 1, QSHELL_SET_SERVICE_STATE_BYTES);
        command[128 +: 32] = 32'h30;
        command[160 +: 8] = SHARED_SCHEDULER ? 8'd0 : 8'd1;
        submit(16 + QSHELL_SET_SERVICE_STATE_BYTES, 1);
        if (SHARED_SCHEDULER) begin
            initialize_command(18, 3, QSHELL_SERVICE_SCHEDULER_POLICY_BYTES);
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_ENDPOINT_ID_LSB +: 32] = 32'h30;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MODE_LSB +: 8] = QSHELL_SCHEDULER_MODE_BOUNDED;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_STREAMS_LSB +: 32] = 2;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORDS_PER_STREAM_LSB +: 32] = 4;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_MAX_RECORD_BEATS_LSB +: 32] = 65;
            command[128 + QSHELL_SERVICE_SCHEDULER_POLICY_SERVICE_INTERVAL_CYCLES_LSB +: 32] = 1;
            submit(16 + QSHELL_SERVICE_SCHEDULER_POLICY_BYTES, 3);
            initialize_command(16, 4, QSHELL_SET_SERVICE_STATE_BYTES);
            command[128 +: 32] = 32'h30;
            command[160 +: 8] = 1;
            submit(16 + QSHELL_SET_SERVICE_STATE_BYTES, 4);
        end
        initialize_command(1, 2, QSHELL_INSTALL_ROUTE_BYTES);
        command[128 + QSHELL_INSTALL_ROUTE_CAPABILITY_ID_LSB +: 32] = 32'hcafe;
        command[128 + QSHELL_INSTALL_ROUTE_CONTEXT_ID_LSB +: 32] = 32'h10;
        command[128 + QSHELL_INSTALL_ROUTE_SOURCE_ENDPOINT_ID_LSB +: 32] = 32'h20;
        command[128 + QSHELL_INSTALL_ROUTE_DECODER_ENDPOINT_ID_LSB +: 32] = 32'h30;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_ENDPOINT_ID_LSB +: 32] = 32'h20;
        command[128 + QSHELL_INSTALL_ROUTE_SYNDROME_SCHEMA_ID_LSB +: 32] = 32'h10001;
        command[128 + QSHELL_INSTALL_ROUTE_CORRECTION_SCHEMA_ID_LSB +: 32] = QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        command[128 + QSHELL_INSTALL_ROUTE_INITIAL_ROUTE_VERSION_LSB +: 32] = 32'd7;
        command[128 + QSHELL_INSTALL_ROUTE_OUTPUT_WINDOW_ROUNDS_LSB +: 32] = 32'd2;
        command[128 + QSHELL_INSTALL_ROUTE_QUEUE_LIMIT_RECORDS_LSB +: 32] = 32'd4;
        submit(16 + QSHELL_INSTALL_ROUTE_BYTES, 2);
        repeat (20) @(negedge aclk);
        run_record(47, 0);
        run_record(228, 0);
        run_record(731, 0);
        for (int bytes = 0; bytes <= 731; bytes++) run_record(bytes, 0);
        for (int sample_index = 0; sample_index < 128; sample_index++)
            run_record(int'(random_state % 732), 1);
        $display("ADMISSION shared=%0d relay_stages=%0d startup=%0d bound=%0d",
                 SHARED_SCHEDULER, SLOT_RELAY_STAGES, admission_startup_max,
                 ADMISSION_LATENCY);
        if (ADMISSION_LATENCY >= 0 && admission_startup_max > ADMISSION_LATENCY)
            $fatal(1, "admission startup %0d exceeds the host model's %0d cycles",
                   admission_startup_max, ADMISSION_LATENCY);
        foreach (burst_bytes[i]) begin
            int interval, beats;
            bit back_to_back;
            beats = (48 + burst_bytes[i] + 63) / 64;
            run_burst(burst_bytes[i], interval, back_to_back);
            if (back_to_back)
                $display("ADMISSION shared=%0d beats=%0d interval=%0d bound=%0d",
                         SHARED_SCHEDULER, beats, interval, beats + ADMISSION_GAP);
            else
                $display("ADMISSION shared=%0d beats=%0d interval=%0d (the second record arrived later; not checked)",
                         SHARED_SCHEDULER, beats, interval);
            if (ADMISSION_GAP >= 0 && back_to_back && interval > beats + ADMISSION_GAP)
                $fatal(1, "record interval %0d for %0d beats exceeds the host model's %0d + %0d",
                       interval, beats, beats, ADMISSION_GAP);
        end
        $display("qshell_record_latency_tb PASS: regions=%0d shared=%0d all payload lengths0..731; event range=%0d..%0d; randomized backpressure128 records",
                 N_REGIONS, SHARED_SCHEDULER, minimum_latency, maximum_latency);
        $finish;
    end
    initial begin
        #20000000;
        $fatal(1, "qshell_record_latency_tb timeout");
    end
endmodule
