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
    logic legacy_enabled, legacy_frozen, legacy_overflow, legacy_invalid, legacy_read_valid;
    logic fifo_enabled, fifo_frozen, fifo_overflow, fifo_invalid, fifo_read_valid;
    logic [31:0] legacy_epoch, fifo_epoch;
    logic [4:0] legacy_count, fifo_count;
    logic [415:0] legacy_record, fifo_record;
    logic [63:0] start_slot0_a, start_slot0_b, start_slot1;
    logic [63:0] end_slot0_a, end_slot0_b, end_slot1;

    always #5 clk = ~clk;
    always @(posedge clk) begin
        if (!resetn) telemetry_cycle <= 0;
        else telemetry_cycle <= telemetry_cycle + 1;
    end

    qshell_slot_boundary_trace #(.SLOT_COUNT(3), .CAPACITY(16)) legacy (
        .aclk(clk), .aresetn(resetn), .request_accept, .request_last,
        .request_data, .request_keep, .correction_accept,
        .correction_last_accept, .correction_data, .correction_keep,
        .endpoint_id, .owner_generation, .telemetry_cycle, .clear, .arm,
        .freeze, .read_request, .read_index, .enabled(legacy_enabled),
        .frozen(legacy_frozen), .epoch(legacy_epoch), .count(legacy_count),
        .overflow(legacy_overflow), .invalid(legacy_invalid),
        .read_valid(legacy_read_valid), .read_record(legacy_record)
    );
    qshell_slot_boundary_trace #(
        .SLOT_COUNT(3), .CAPACITY(16), .FIFO_MODE(1'b1)
    ) fifo (
        .aclk(clk), .aresetn(resetn), .request_accept, .request_last,
        .request_data, .request_keep, .correction_accept,
        .correction_last_accept, .correction_data, .correction_keep,
        .endpoint_id, .owner_generation, .telemetry_cycle, .clear, .arm,
        .freeze, .read_request, .read_index, .enabled(fifo_enabled),
        .frozen(fifo_frozen), .epoch(fifo_epoch), .count(fifo_count),
        .overflow(fifo_overflow), .invalid(fifo_invalid),
        .read_valid(fifo_read_valid), .read_record(fifo_record)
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
    task automatic request_header(input int slot, input int context_id,
                                  input int round_id, input int sequence_id);
        request_data[slot] = '0;
        request_data[slot][31:0] = 32'h3248_5351;
        request_data[slot][39:32] = 8'd2;
        request_data[slot][63:48] = 16'h0001; // END_OF_ROUND, required by FIFO mode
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
    endtask
    task automatic correction_header(input int slot, input int context_id,
                                     input int round_id, input int sequence_id,
                                     input bit multi);
        correction_data[slot] = '0;
        correction_data[slot][31:0] = 32'h3248_5351;
        correction_data[slot][39:32] = 8'd2;
        correction_data[slot][47:40] = 8'd2;
        correction_data[slot][79:64] = 16'd48;
        correction_data[slot][16*8 +: 32] = context_id;
        correction_data[slot][20*8 +: 32] = round_id;
        correction_data[slot][24*8 +: 32] = 32'h2222; // response schema intentionally differs
        correction_data[slot][28*8 +: 32] = 32'd900;
        correction_data[slot][32*8 +: 32] = 32'd901;
        correction_data[slot][36*8 +: 32] = 32'habc;
        correction_data[slot][40*8 +: 32] = 32'd7;
        correction_data[slot][44*8 +: 32] = sequence_id;
        if (multi) begin
            correction_data[slot][127:96] = 17;
            correction_keep[slot] = '1;
        end else begin
            correction_keep[slot] = 64'h0000_ffff_ffff_ffff;
        end
    endtask
    task automatic send_request(input int slot, input int context_id,
                                input int round_id, input int sequence_id);
        request_header(slot, context_id, round_id, sequence_id);
        request_accept[slot] = 1;
        request_last[slot] = 1;
        tick();
        request_accept[slot] = 0;
        request_last[slot] = 0;
        tick();
    endtask
    task automatic send_correction(input int slot, input int context_id,
                                   input int round_id, input int sequence_id,
                                   input bit multi, output logic [63:0] end_cycle);
        correction_header(slot, context_id, round_id, sequence_id, multi);
        correction_accept[slot] = 1;
        correction_last_accept[slot] = !multi;
        if (!multi) end_cycle = telemetry_cycle;
        tick();
        if (multi) begin
            correction_accept[slot] = 0;
            correction_last_accept[slot] = 0;
            correction_data[slot] = '0;
            correction_keep[slot] = 64'd1;
            tick(); // accepted-beat gap is deliberately excluded from endpoint
            correction_accept[slot] = 1;
            correction_last_accept[slot] = 1;
            end_cycle = telemetry_cycle;
            tick();
        end
        correction_accept[slot] = 0;
        correction_last_accept[slot] = 0;
        tick();
    endtask
    task automatic read_compare(input int index);
        read_index = 4'(index);
        read_request = 1;
        tick();
        read_request = 0;
        if (!legacy_read_valid || !fifo_read_valid || legacy_record !== fifo_record)
            $fatal(1, "FIFO record %0d differs from legacy CSR record", index);
    endtask

    initial begin
        tick(); resetn = 1; tick();
        request_header(0, 9, 19, 39);
        request_accept[0] = 1; request_last[0] = 1;
        tick(); request_accept[0] = 0; request_last[0] = 0;
        tick();
        if (fifo_count != 0 || fifo_enabled)
            $fatal(1, "FIFO trace captured traffic while disabled");
        pulse_clear(); pulse_arm();
        if (fifo_epoch != 1)
            $fatal(1, "clear did not advance FIFO trace epoch");

        // Simultaneous slots and adjacent requests retain accepted first-beat cycles.
        request_header(0, 10, 20, 40);
        request_header(1, 11, 21, 41);
        request_accept = 3'b011;
        request_last = 3'b011;
        start_slot0_a = telemetry_cycle;
        start_slot1 = telemetry_cycle;
        tick();
        request_header(0, 12, 22, 42);
        request_accept = 3'b001;
        request_last = '0; // the record continues; start remains this first beat
        start_slot0_b = telemetry_cycle;
        tick();
        request_data[0] = '0; request_keep[0] = '1;
        request_last = 3'b001;
        tick();
        request_accept = '0; request_last = '0;
        tick();

        correction_header(0, 10, 20, 40, 0);
        correction_header(1, 11, 21, 41, 0);
        correction_accept = 3'b011;
        correction_last_accept = 3'b011;
        end_slot0_a = telemetry_cycle;
        end_slot1 = telemetry_cycle;
        tick();
        correction_accept = '0; correction_last_accept = '0;
        tick();
        send_correction(0, 12, 22, 42, 1, end_slot0_b);
        if (legacy_count != 3 || fifo_count != 3 || legacy_invalid || fifo_invalid ||
            legacy_overflow || fifo_overflow) begin
            $display("parity state legacy=%0d/%0b/%0b fifo=%0d/%0b/%0b",
                legacy_count, legacy_invalid, legacy_overflow,
                fifo_count, fifo_invalid, fifo_overflow);
            $fatal(1, "valid in-order FIFO/reference stream failed");
        end
        freeze = 1; tick(); freeze = 0; tick();
        read_compare(0);
        read_compare(1);
        read_compare(2);
        read_index = 0; read_request = 1; tick(); read_request = 0;
        if (fifo_record[288 +: 64] != start_slot0_a ||
            fifo_record[352 +: 64] != end_slot0_a)
            $fatal(1, "simultaneous slot 0 interval did not match accepted boundaries");
        read_index = 1; read_request = 1; tick(); read_request = 0;
        if (fifo_record[288 +: 64] != start_slot1 ||
            fifo_record[352 +: 64] != end_slot1)
            $fatal(1, "simultaneous slot 1 interval did not match accepted boundaries");
        read_index = 2; read_request = 1; tick(); read_request = 0;
        if (fifo_record[288 +: 64] != start_slot0_b ||
            fifo_record[352 +: 64] != end_slot0_b)
            $fatal(1, "back-to-back slot 0 interval changed");

        // Empty-FIFO same-cycle push/pop forwards the just-accepted request head.
        pulse_clear(); pulse_arm();
        request_header(2, 30, 40, 50);
        correction_header(2, 30, 40, 50, 0);
        request_accept[2] = 1; request_last[2] = 1;
        correction_accept[2] = 1; correction_last_accept[2] = 1;
        start_slot1 = telemetry_cycle;
        tick();
        request_accept[2] = 0; request_last[2] = 0;
        correction_accept[2] = 0; correction_last_accept[2] = 0;
        tick();
        if (fifo_count != 1 || fifo_invalid || fifo_overflow)
            $fatal(1, "empty-FIFO simultaneous push/pop was not forwarded");
        freeze = 1; tick(); freeze = 0; tick();
        read_index = 0; read_request = 1; tick(); read_request = 0;
        if (fifo_record[288 +: 64] != start_slot1 ||
            fifo_record[352 +: 64] != start_slot1)
            $fatal(1, "simultaneous push/pop interval was not zero-cycle");

        // Full-ring head reuse: accepted TLAST pops the old head while a new
        // request reuses the same physical FIFO location without overflow.
        pulse_clear(); pulse_arm();
        for (int i = 0; i < 16; i++) send_request(0, 100+i, 200+i, 300+i);
        request_header(0, 116, 216, 316);
        correction_header(0, 100, 200, 300, 0);
        request_accept[0] = 1; request_last[0] = 1;
        correction_accept[0] = 1; correction_last_accept[0] = 1;
        tick();
        request_accept[0] = 0; request_last[0] = 0;
        correction_accept[0] = 0; correction_last_accept[0] = 0;
        tick();
        if (fifo_count != 1 || fifo_invalid || fifo_overflow)
            $fatal(1, "full FIFO simultaneous pop/push did not reuse the head safely");
        send_correction(0, 101, 201, 301, 0, end_slot0_a);
        if (fifo_count != 2 || fifo_invalid || fifo_overflow)
            $fatal(1, "full-ring reuse corrupted the following FIFO head");
        freeze = 1; tick(); freeze = 0; tick();
        read_index = 1; read_request = 1; tick(); read_request = 0;
        if (fifo_record[256 +: 32] != 301)
            $fatal(1, "full-ring reuse changed the next request identity");

        // FIFO depth exhaustion, orphan correction, freeze cancellation, and
        // owner changes all fail closed without backpressuring accepted beats.
        pulse_clear(); pulse_arm();
        send_request(0, 500, 600, 700);
        owner_generation[0] = owner_generation[0] + 1;
        tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "live owner change did not invalidate queued evidence");
        pulse_clear(); pulse_arm();
        request_header(2, 513, 613, 713);
        request_accept[2] = 1; request_last[2] = 1;
        tick(); request_accept[2] = 0; request_last[2] = 0;
        owner_generation[2] = owner_generation[2] + 1;
        tick();
        freeze = 1; tick(); freeze = 0; tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "owner change before first-request processing was not invalidated");
        pulse_clear(); pulse_arm();
        send_request(2, 514, 614, 714);
        correction_header(2, 514, 614, 714, 0);
        correction_accept[2] = 1; correction_last_accept[2] = 1;
        tick(); correction_accept[2] = 0; correction_last_accept[2] = 0;
        owner_generation[2] = owner_generation[2] + 1;
        tick();
        freeze = 1; tick(); freeze = 0; tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "owner change before correction processing was not invalidated");
        pulse_clear(); pulse_arm();
        send_request(0, 508, 608, 708);
        correction_header(0, 508, 608, 708, 1);
        correction_accept[0] = 1; correction_last_accept[0] = 0;
        tick(); correction_accept[0] = 0;
        owner_generation[0] = owner_generation[0] + 1;
        tick();
        correction_data[0] = '0; correction_keep[0] = 64'd1;
        correction_accept[0] = 1; correction_last_accept[0] = 1;
        tick(); correction_accept[0] = 0; correction_last_accept[0] = 0;
        tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "ownership change during correction published a stale record");
        pulse_clear(); pulse_arm();
        send_request(0, 509, 609, 709);
        endpoint_id[0] = endpoint_id[0] + 10;
        tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "live endpoint change did not invalidate queued evidence");
        endpoint_id[0] = endpoint_id[0] - 10;
        pulse_clear(); pulse_arm();
        send_request(1, 501, 601, 701);
        freeze = 1; tick(); freeze = 0; tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "freeze did not cancel an unmatched queued request");
        pulse_clear(); pulse_arm();
        send_request(1, 502, 602, 702);
        correction_header(1, 502, 602, 702, 0);
        correction_accept[1] = 1; correction_last_accept[1] = 1;
        freeze = 1;
        tick();
        correction_accept[1] = 0; correction_last_accept[1] = 0;
        freeze = 0; tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "freeze did not cancel a correction accepted on the boundary");
        pulse_clear(); pulse_arm();
        send_request(1, 510, 610, 710);
        correction_header(1, 510, 610, 710, 0);
        correction_accept[1] = 1; correction_last_accept[1] = 1;
        tick(); correction_accept[1] = 0; correction_last_accept[1] = 0;
        freeze = 1; tick(); freeze = 0; tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "freeze did not discard a staged correction before commit");
        pulse_clear(); pulse_arm();
        send_request(1, 511, 611, 711);
        correction_header(1, 511, 611, 711, 0);
        correction_accept[1] = 1; correction_last_accept[1] = 1;
        tick(); correction_accept[1] = 0; correction_last_accept[1] = 0;
        clear = 1; tick(); clear = 0; tick();
        if (fifo_invalid || fifo_count != 0 || fifo_overflow)
            $fatal(1, "clear did not discard a staged correction cleanly");
        pulse_arm();
        send_request(1, 512, 612, 712);
        correction_header(1, 512, 612, 712, 0);
        correction_accept[1] = 1; correction_last_accept[1] = 1;
        tick(); correction_accept[1] = 0; correction_last_accept[1] = 0;
        resetn = 0; tick(); resetn = 1; tick();
        if (fifo_invalid || fifo_count != 0 || fifo_overflow)
            $fatal(1, "reset did not discard a staged correction cleanly");
        pulse_clear(); pulse_arm();
        correction_header(1, 503, 603, 703, 0);
        correction_accept[1] = 1; correction_last_accept[1] = 1;
        tick(); correction_accept[1] = 0; correction_last_accept[1] = 0;
        tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "orphan correction did not fail closed");

        pulse_clear(); pulse_arm();
        send_request(0, 503, 603, 703);
        send_request(0, 504, 604, 704);
        send_correction(0, 504, 604, 704, 0, end_slot0_a);
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "out-of-order correction was not rejected at the FIFO head");

        pulse_clear(); pulse_arm();
        request_header(2, 505, 605, 705);
        request_data[2][63:48] = 16'd0; // unsupported non-END_OF_ROUND record
        request_accept[2] = 1; request_last[2] = 1;
        tick(); request_accept[2] = 0; request_last[2] = 0;
        tick();
        if (!fifo_invalid || fifo_count != 0)
            $fatal(1, "unsupported non-EOR request was not invalidated");

        pulse_clear(); pulse_arm();
        for (int i = 0; i < 16; i++) send_request(0, 800+i, 900+i, 1000+i);
        send_request(0, 816, 916, 1016);
        if (!fifo_invalid || !fifo_overflow || fifo_count != 0)
            $fatal(1, "per-slot FIFO overflow was not rejected");

        pulse_clear(); pulse_arm();
        for (int i = 0; i < 16; i++) begin
            send_request(0, 2000+i, 3000+i, 4000+i);
            send_correction(0, 2000+i, 3000+i, 4000+i, 0, end_slot0_a);
        end
        send_request(0, 2016, 3016, 4016);
        send_correction(0, 2016, 3016, 4016, 0, end_slot0_a);
        if (!fifo_invalid || !fifo_overflow || fifo_count != 16)
            $fatal(1, "CSR completion ring overflow was not rejected");

        resetn = 0; tick(); resetn = 1; tick();
        if (fifo_count != 0 || fifo_invalid || fifo_overflow || fifo_enabled || fifo_frozen)
            $fatal(1, "reset did not discard FIFO state");
        $display("qshell_slot_boundary_trace_fifo_tb: PASS");
        $finish;
    end
endmodule
