`timescale 1ns / 1ps

module tb;
    logic clk = 1'b0;
    logic resetn = 1'b0;
    logic [2:0] request_accept = '0;
    logic [2:0] request_last = '0;
    logic [2:0][511:0] request_data = '0;
    logic [2:0][63:0] request_keep = '0;
    logic [2:0] correction_accept = '0;
    logic [2:0] correction_last_accept = '0;
    logic [2:0][511:0] correction_data = '0;
    logic [2:0][63:0] correction_keep = '0;
    logic [2:0][31:0] endpoint_id = {32'd103, 32'd102, 32'd101};
    logic [2:0][31:0] owner_generation = {32'd3, 32'd2, 32'd1};
    logic [63:0] telemetry_cycle = 0;
    logic clear = 0;
    logic arm = 0;
    logic freeze = 0;
    logic read_request = 0;
    logic [3:0] read_index = 0;
    logic enabled, frozen, overflow, invalid, read_valid;
    logic [31:0] epoch;
    logic [4:0] count;
    logic [415:0] read_record;
    logic [63:0] expected_slot1_start;
    logic [63:0] expected_multibeat_end;
    logic [63:0] expected_slot1_end;
    logic [63:0] expected_adjacent_start;

    always #5 clk = ~clk;
    always @(posedge clk) begin
        if (!resetn) telemetry_cycle <= 0;
        else telemetry_cycle <= telemetry_cycle + 1;
    end

    qshell_slot_boundary_trace #(.SLOT_COUNT(3), .CAPACITY(16)) dut (
        .aclk(clk), .aresetn(resetn),
        .request_accept(request_accept), .request_last(request_last),
        .request_data(request_data), .request_keep(request_keep),
        .correction_accept(correction_accept),
        .correction_last_accept(correction_last_accept),
        .correction_data(correction_data), .correction_keep(correction_keep),
        .endpoint_id(endpoint_id), .owner_generation(owner_generation),
        .telemetry_cycle(telemetry_cycle), .clear(clear), .arm(arm),
        .freeze(freeze), .read_request(read_request), .read_index(read_index),
        .enabled(enabled), .frozen(frozen), .epoch(epoch), .count(count),
        .overflow(overflow), .invalid(invalid), .read_valid(read_valid),
        .read_record(read_record)
    );

    task automatic tick;
        @(posedge clk); #1;
    endtask

    task automatic pulse_clear;
        clear = 1; tick(); clear = 0; tick();
    endtask

    task automatic pulse_arm;
        arm = 1; tick(); arm = 0; tick();
    endtask

    task automatic put_header(input int slot, input bit correction,
                              input int context_id, input int round_id,
                              input int sequence_id);
        if (correction) begin
            correction_data[slot] = '0;
            correction_data[slot][31:0] = 32'h3248_5351;
            correction_data[slot][39:32] = 8'd2;
            correction_data[slot][79:64] = 16'd48;
            correction_data[slot][47:40] = 8'd2;
            correction_data[slot][16*8 +: 32] = context_id;
            correction_data[slot][20*8 +: 32] = round_id;
            correction_data[slot][24*8 +: 32] = 32'h2222;
            correction_data[slot][28*8 +: 32] = endpoint_id[slot];
            correction_data[slot][32*8 +: 32] = 32'd900;
            correction_data[slot][36*8 +: 32] = 32'habc;
            correction_data[slot][40*8 +: 32] = 32'd7;
            correction_data[slot][44*8 +: 32] = sequence_id;
            correction_keep[slot] = 64'h0000_ffff_ffff_ffff;
        end else begin
            request_data[slot] = '0;
            request_data[slot][31:0] = 32'h3248_5351;
            request_data[slot][39:32] = 8'd2;
            request_data[slot][79:64] = 16'd48;
            request_data[slot][47:40] = 8'd1;
            request_data[slot][16*8 +: 32] = context_id;
            request_data[slot][20*8 +: 32] = round_id;
            request_data[slot][24*8 +: 32] = 32'h1111;
            request_data[slot][28*8 +: 32] = 32'd900;
            request_data[slot][32*8 +: 32] = endpoint_id[slot];
            request_data[slot][36*8 +: 32] = 32'habc;
            request_data[slot][40*8 +: 32] = 32'd7;
            request_data[slot][44*8 +: 32] = sequence_id;
            request_keep[slot] = 64'h0000_ffff_ffff_ffff;
        end
    endtask

    task automatic send_request(input int slot, input int context_id,
                                input int round_id, input int sequence_id,
                                input bit multi);
        put_header(slot, 0, context_id, round_id, sequence_id);
        request_accept[slot] = 1;
        request_last[slot] = !multi;
        if (slot == 1) expected_slot1_start = telemetry_cycle;
        tick();
        if (multi) begin
            request_data[slot] = '0;
            request_keep[slot] = '1;
            request_last[slot] = 1;
            tick();
        end
        request_accept[slot] = 0;
        request_last[slot] = 0;
    endtask

    task automatic send_correction(input int slot, input int context_id,
                                   input int round_id, input int sequence_id,
                                   input bit multi);
        put_header(slot, 1, context_id, round_id, sequence_id);
        if (multi) begin
            correction_data[slot][127:96] = 17;
            correction_keep[slot] = '1;
        end
        correction_accept[slot] = 1;
        correction_last_accept[slot] = !multi;
        if (!multi) expected_multibeat_end = telemetry_cycle;
        tick();
        if (multi) begin
            correction_accept[slot] = 0;
            correction_last_accept[slot] = 0;
            correction_data[slot] = '0;
            correction_keep[slot] = 64'd1;
            tick(); // arbitrary backpressure gap; no trace event
            correction_accept[slot] = 1;
            correction_last_accept[slot] = 1;
            expected_multibeat_end = telemetry_cycle;
            tick();
        end
        correction_accept[slot] = 0;
        correction_last_accept[slot] = 0;
        tick(); // let the registered final beat drain through the observer
    endtask

    task automatic change_owner_mid_correction(input bit change_endpoint);
        pulse_clear();
        pulse_arm();
        send_request(1, 54, 64, 12, 0);
        put_header(1, 1, 54, 64, 12);
        correction_data[1][127:96] = 17;
        correction_keep[1] = '1;
        correction_accept[1] = 1;
        correction_last_accept[1] = 0;
        tick();
        correction_accept[1] = 0;
        if (change_endpoint) endpoint_id[1] = endpoint_id[1] + 10;
        else owner_generation[1] = owner_generation[1] + 1;
        tick();
        correction_data[1] = '0;
        correction_keep[1] = 64'd1;
        correction_accept[1] = 1;
        correction_last_accept[1] = 1;
        tick();
        correction_accept[1] = 0;
        correction_last_accept[1] = 0;
        freeze = 1; tick(); freeze = 0; tick();
        if (!invalid)
            $fatal(1, "ownership change during correction left trace evidence valid");
    endtask

    task automatic read_record_at(input int index);
        read_index = 4'(index);
        read_request = 1;
        tick();
        read_request = 0;
    endtask

    initial begin
        tick(); resetn = 1; tick();
        // Default-disabled capture is passive and records nothing.
        send_request(0, 10, 20, 1, 0);
        if (count != 0 || enabled) $fatal(1, "trace was not disabled by default");
        pulse_clear();
        pulse_arm();
        put_header(0, 0, 10, 20, 1);
        put_header(1, 0, 11, 21, 2);
        request_accept = 3'b011;
        request_last = 3'b010;
        expected_slot1_start = telemetry_cycle;
        tick();
        request_accept = 3'b001;
        request_last = 3'b001;
        request_keep[0] = '1;
        tick();
        request_accept = '0;
        request_last = '0;
        send_correction(1, 11, 21, 2, 1);
        expected_slot1_end = expected_multibeat_end;
        send_correction(0, 10, 20, 1, 0);
        if (count != 2 || invalid || overflow)
            $fatal(1, "overlapping/reordered windows failed: count=%0d invalid=%0b overflow=%0b", count, invalid, overflow);
        freeze = 1; tick(); freeze = 0; tick();
        if (!frozen || enabled) $fatal(1, "freeze did not stop capture");
        read_record_at(0);
        if (!read_valid || read_record[0 +: 32] != 1 ||
            read_record[64 +: 32] != 11 ||
            read_record[256 +: 32] != 2 ||
            read_record[288 +: 64] != expected_slot1_start ||
            read_record[352 +: 64] != expected_slot1_end)
            $fatal(1, "first staggered correction record mismatch");
        read_record_at(1);
        if (!read_valid || read_record[0 +: 32] != 0 ||
            read_record[64 +: 32] != 10)
            $fatal(1, "second staggered correction record mismatch");

        pulse_clear();
        if (epoch != 2 || count != 0 || invalid || overflow)
            $fatal(1, "clear did not advance epoch and clear trace state");
        pulse_arm();
        send_request(2, 30, 40, 3, 0);
        freeze = 1; tick(); freeze = 0; tick();
        if (!invalid) $fatal(1, "missing return was not invalidated at freeze");

        pulse_clear();
        pulse_arm();
        send_request(0, 70, 80, 5, 0);
        send_request(0, 70, 80, 6, 0);
        send_correction(0, 70, 80, 6, 0);
        send_correction(0, 70, 80, 5, 0);
        if (count != 2 || invalid)
            $fatal(1, "same-context sequence identities did not pair out of order");
        freeze = 1; tick(); freeze = 0; tick();
        read_record_at(0);
        if (read_record[256 +: 32] != 6)
            $fatal(1, "out-of-order record sequence was not preserved");
        read_record_at(1);
        if (read_record[256 +: 32] != 5)
            $fatal(1, "second record sequence was not preserved");

        pulse_clear();
        pulse_arm();
        send_request(1, 50, 60, 7, 0);
        send_correction(1, 50, 60, 8, 0);
        if (!invalid || count != 0)
            $fatal(1, "identity-mismatched correction fabricated a trace");

        pulse_clear();
        pulse_arm();
        send_request(1, 51, 61, 9, 0);
        put_header(1, 1, 51, 61, 9);
        correction_data[1][127:96] = 17;
        correction_keep[1] = '1;
        correction_accept[1] = 1;
        correction_last_accept[1] = 1;
        tick();
        correction_accept[1] = 0;
        correction_last_accept[1] = 0;
        tick();
        if (!invalid || count != 0)
            $fatal(1, "early TLAST fabricated a correction trace");

        pulse_clear();
        pulse_arm();
        send_request(1, 52, 62, 10, 0);
        put_header(1, 1, 52, 62, 10);
        correction_data[1][127:96] = 17;
        correction_accept[1] = 1;
        correction_last_accept[1] = 0;
        tick();
        correction_accept[1] = 0;
        tick();
        if (!invalid || count != 0)
            $fatal(1, "short declared correction payload keep was accepted");

        pulse_clear();
        pulse_arm();
        send_request(1, 53, 63, 11, 0);
        put_header(1, 1, 53, 63, 11);
        correction_data[1][127:96] = 731;
        correction_keep[1] = '1;
        correction_accept[1] = 1;
        correction_last_accept[1] = 0;
        tick();
        correction_data[1] = '0;
        correction_keep[1] = 64'h7fff_ffff_ffff_ffff;
        correction_last_accept[1] = 0;
        tick();
        correction_accept[1] = 0;
        tick();
        if (!invalid || count != 0)
            $fatal(1, "short continuation keep for a 731-byte correction was accepted");

        change_owner_mid_correction(0);
        change_owner_mid_correction(1);

        // Back-to-back accepted request beats must not queue behind observer
        // processing: two slots, then the same slot on adjacent cycles.
        pulse_clear();
        pulse_arm();
        put_header(0, 0, 80, 90, 40);
        put_header(1, 0, 81, 91, 41);
        request_accept = 3'b011;
        request_last = 3'b011;
        expected_slot1_start = telemetry_cycle;
        tick();
        put_header(0, 0, 82, 92, 42);
        put_header(1, 0, 83, 93, 43);
        expected_adjacent_start = telemetry_cycle;
        tick();
        request_accept = '0;
        request_last = '0;
        tick(); // drain the final registered request beats
        send_correction(0, 82, 92, 42, 0);
        send_correction(1, 81, 91, 41, 0);
        send_correction(0, 80, 90, 40, 0);
        send_correction(1, 83, 93, 43, 0);
        if (count != 4 || invalid || overflow)
            $fatal(1, "continuous simultaneous slot events were lost");
        freeze = 1; tick(); freeze = 0; tick();
        read_record_at(0);
        if (read_record[256 +: 32] != 42 ||
            read_record[288 +: 64] != expected_adjacent_start)
            $fatal(1, "adjacent-cycle request timestamp was shifted");
        read_record_at(1);
        if (read_record[256 +: 32] != 41 ||
            read_record[288 +: 64] != expected_slot1_start)
            $fatal(1, "simultaneous slot request timestamp was shifted");

        // Clear at a pipeline boundary discards captured-but-unprocessed work.
        pulse_clear();
        pulse_arm();
        send_request(2, 84, 94, 44, 0);
        pulse_clear();
        if (count != 0 || invalid || overflow)
            $fatal(1, "clear retained a queued observer event");

        // Ownership is qualified at the accepted cycle and rechecked while
        // the event is in the observer pipeline.
        pulse_arm();
        send_request(1, 85, 95, 45, 0);
        owner_generation[1] = owner_generation[1] + 1;
        tick();
        send_correction(1, 85, 95, 45, 0);
        freeze = 1; tick(); freeze = 0; tick();
        if (!invalid || count != 0)
            $fatal(1, "queued event survived an ownership generation change");

        // A request queued before processing must retain its accepted header;
        // a correction queued before processing must retain its TLAST data and
        // timestamp even after the live stream changes on the next cycle.
        pulse_clear();
        pulse_arm();
        put_header(0, 0, 86, 96, 46);
        request_accept[0] = 1;
        request_last[0] = 1;
        expected_adjacent_start = telemetry_cycle;
        tick();
        request_accept[0] = 0;
        request_last[0] = 0;
        request_data[0] = '0;
        request_keep[0] = '0;
        put_header(0, 1, 86, 96, 46);
        correction_accept[0] = 1;
        correction_last_accept[0] = 1;
        expected_multibeat_end = telemetry_cycle;
        tick(); // queued request processes as correction is captured
        correction_accept[0] = 0;
        correction_last_accept[0] = 0;
        correction_data[0] = '0;
        correction_keep[0] = '0;
        tick(); // process queued TLAST after live data and cycle have changed
        if (count != 1 || invalid)
            $fatal(1, "queued events did not process from captured values");
        freeze = 1; tick(); freeze = 0; tick();
        read_record_at(0);
        if (!read_valid || read_record[256 +: 32] != 46 ||
            read_record[288 +: 64] != expected_adjacent_start ||
            read_record[352 +: 64] != expected_multibeat_end)
            $fatal(1, "queued request/correction timestamps or identity shifted");

        // Freeze exactly one cycle after correction TLAST acceptance must not
        // publish the still-queued event; this rejects same-edge live parsing.
        pulse_clear();
        pulse_arm();
        send_request(0, 87, 97, 47, 0);
        tick();
        put_header(0, 1, 87, 97, 47);
        correction_accept[0] = 1;
        correction_last_accept[0] = 1;
        tick();
        correction_accept[0] = 0;
        correction_last_accept[0] = 0;
        freeze = 1; tick(); freeze = 0; tick();
        if (!invalid || count != 0)
            $fatal(1, "freeze published a correction before queued processing");

        resetn = 0; tick(); resetn = 1; tick();
        pulse_clear();
        pulse_arm();
        for (int i = 0; i < 16; i++) begin
            send_request(0, 100 + i, 200 + i, 300 + i, 0);
            send_correction(0, 100 + i, 200 + i, 300 + i, 0);
        end
        if (count != 16 || invalid || overflow)
            $fatal(1, "trace did not fill its bounded capacity");
        send_request(0, 999, 999, 999, 0);
        tick(); // drain the accepted request through the observer pipeline
        if (!overflow || !invalid || count != 16)
            $fatal(1, "trace overflow was not rejected/invalidation marked");

        resetn = 0; tick(); resetn = 1; tick();
        if (count != 0 || enabled || frozen || invalid || overflow)
            $fatal(1, "reset did not clear trace state");
        $display("qshell_slot_boundary_trace_tb: PASS");
        $finish;
    end
endmodule
