`timescale 1ns/1ps
module tb;
    logic aclk = 0;
    always #5 aclk = !aclk;
    logic aresetn = 0, flush = 0, enable = 0;
    logic [511:0] s_tdata, m_tdata;
    logic [63:0] s_tkeep, m_tkeep;
    logic [31:0] s_generation, m_generation;
    logic s_tlast, s_tvalid = 0, s_tready;
    logic m_tlast, m_tvalid, m_tready = 0, idle;
    logic local_resetn = 0, local_flush = 0, local_enable = 0;
    logic [511:0] local_s_data = '0, local_m_data;
    logic [63:0] local_s_keep = '0, local_m_keep;
    logic [31:0] local_s_generation = '0, local_m_generation;
    logic local_s_last = 0, local_s_valid = 0, local_s_ready;
    logic local_m_last, local_m_valid, local_m_ready = 0, local_idle;
    qshell_stream_boundary #(
        .LOCAL_CAPACITY_READY(1'b1),
        .LOCAL_OCCUPANCY_VALID(1'b1)
    ) local_occupancy_dut (
        .aclk(aclk), .aresetn(local_resetn), .flush(local_flush),
        .enable(local_enable), .s_tdata(local_s_data),
        .s_tkeep(local_s_keep), .s_tlast(local_s_last),
        .s_generation(local_s_generation), .s_tvalid(local_s_valid),
        .s_tready(local_s_ready), .m_tdata(local_m_data),
        .m_tkeep(local_m_keep), .m_tlast(local_m_last),
        .m_generation(local_m_generation), .m_tvalid(local_m_valid),
        .m_tready(local_m_ready), .idle(local_idle)
    );
    qshell_stream_boundary dut (.*);

    typedef struct packed {
        logic [511:0] data;
        logic [63:0] keep;
        logic last;
        logic [31:0] generation;
    } beat_t;
    beat_t expected [0:8191];
    beat_t incoming, outgoing, stalled_beat;
    integer head = 0, tail = 0, occupancy = 0, serial = 1;
    integer pushes = 0, pops = 0, simultaneous = 0, cancellations = 0;
    integer full_releases = 0, paused_backlog = 0;
    logic was_stalled = 0;
    logic did_push, did_pop;
    logic [31:0] rng = 32'h735a9d21;
    logic offer = 0;

    function automatic beat_t payload(input integer id);
        beat_t value;
        for (integer word_index = 0; word_index < 16; word_index++)
            value.data[word_index*32 +: 32] =
                (32'h9e3779b9 * (32'(id) + 32'(word_index))) ^
                (32'(id) << (word_index % 13));
        value.keep = {32'(id) ^ 32'hdeadbeef, 32'(id) * 32'h45d9f3b};
        value.last = (id % 5 == 0);
        value.generation = 32'(id % 7);
        return value;
    endfunction

    // Every cycle is checked at the public interface before its active edge.
    // The scoreboard never refers to implementation registers.
    task automatic cycle(input logic valid_in, ready_out, run, cancel, reset_n);
        @(negedge aclk);
        aresetn = reset_n;
        flush = cancel;
        enable = run;
        s_tvalid = valid_in;
        m_tready = ready_out;
        incoming = payload(serial);
        {s_tdata, s_tkeep, s_tlast, s_generation} = incoming;
        #1;
        outgoing = {m_tdata, m_tkeep, m_tlast, m_generation};
        if (s_tready !== (reset_n && !cancel && run && occupancy < 2))
            $fatal(1, "upstream ready is not registered-capacity-only");
        if (m_tvalid !== (reset_n && !cancel && run && occupancy != 0))
            $fatal(1, "output valid/latency mismatch");
        if (idle !== (occupancy == 0)) $fatal(1, "idle mismatch");
        if (was_stalled && reset_n && !cancel && outgoing !== stalled_beat)
            $fatal(1, "stalled payload changed (including pause)");
        if (m_tvalid && outgoing !== expected[head])
            $fatal(1, "payload/keep/last mismatch at output %0d", head);
        did_push = s_tvalid && s_tready;
        did_pop = m_tvalid && m_tready;
        if (!reset_n || cancel) begin
            if (did_push || did_pop) $fatal(1, "handshake during cancellation");
            if (occupancy != 0 && valid_in && ready_out) cancellations++;
        end
        if (occupancy == 2 && ready_out && run && reset_n && !cancel)
            full_releases++;
        if (!run && occupancy != 0 && reset_n && !cancel) paused_backlog++;
        was_stalled = reset_n && !cancel && occupancy != 0 && !did_pop;
        stalled_beat = outgoing;
        @(posedge aclk);
        if (!reset_n || cancel) begin
            head = tail;
            occupancy = 0;
            was_stalled = 0;
        end else begin
            if (did_pop) begin
                head++;
                occupancy--;
                pops++;
            end
            if (did_push) begin
                if (tail >= 8192) $fatal(1, "scoreboard capacity exhausted");
                expected[tail] = incoming;
                tail++;
                serial++;
                occupancy++;
                pushes++;
            end
            if (did_push && did_pop) simultaneous++;
        end
        #1;
        if (idle !== (occupancy == 0)) $fatal(1, "post-edge idle mismatch");
    endtask

    initial begin
        // Check caller-qualified raw-occupancy-valid mode used between
        // regional and shared correction FIFOs. Disabling delivery or flush
        // may leave m_tvalid high, but caller m_tready must prevent a pop.
        repeat (2) @(posedge aclk);
        @(negedge aclk);
        local_resetn = 1'b1;
        local_enable = 1'b1;
        local_s_data = 512'h1234;
        local_s_keep = '1;
        local_s_last = 1'b1;
        local_s_generation = 32'd9;
        local_s_valid = 1'b1;
        #1;
        if (!local_s_ready) $fatal(1, "local occupancy input lacked capacity");
        @(posedge aclk);
        @(negedge aclk);
        local_s_valid = 1'b0;
        local_enable = 1'b0;
        local_m_ready = 1'b0;
        #1;
        if (!local_m_valid || local_idle || local_m_generation != 32'd9)
            $fatal(1, "local occupancy-valid did not expose queued metadata");
        @(posedge aclk);
        @(negedge aclk);
        if (local_idle || !local_m_valid)
            $fatal(1, "caller stall popped occupancy while delivery disabled");
        local_enable = 1'b1;
        local_m_ready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        local_m_ready = 1'b0;
        if (!local_idle || local_m_valid)
            $fatal(1, "local occupancy FIFO failed qualified pop");

        local_s_data = 512'h5678;
        local_s_generation = 32'd10;
        local_s_valid = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        local_s_valid = 1'b0;
        local_flush = 1'b1;
        #1;
        if (!local_m_valid || local_m_generation != 32'd10)
            $fatal(1, "raw occupancy-valid was hidden by flush");
        @(posedge aclk);
        @(negedge aclk);
        local_flush = 1'b0;
        if (!local_idle || local_m_valid)
            $fatal(1, "flush failed to cancel locally buffered beat");

        local_s_data = 512'h1111;
        local_s_generation = 32'd11;
        local_s_valid = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        local_s_data = 512'h2222;
        local_s_generation = 32'd12;
        @(posedge aclk);
        @(negedge aclk);
        local_s_valid = 1'b0;
        #1;
        if (local_s_ready || !local_m_valid || local_m_generation != 32'd11)
            $fatal(1, "local-capacity mode failed to stop at two entries");
        local_s_data = 512'h3333;
        local_s_generation = 32'd13;
        local_s_valid = 1'b1;
        local_m_ready = 1'b0;
        #1;
        if (local_s_ready)
            $fatal(1, "full local FIFO accepted a third beat");
        @(posedge aclk);
        @(negedge aclk);
        local_s_valid = 1'b0;
        local_m_ready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        if (!local_m_valid || local_m_generation != 32'd12)
            $fatal(1, "local FIFO metadata/order changed on refill");
        @(posedge aclk);
        @(negedge aclk);
        local_m_ready = 1'b0;
        if (!local_idle || local_m_valid)
            $fatal(1, "local FIFO did not drain completely");

        local_resetn = 1'b0;
        local_enable = 1'b0;
        local_s_valid = 1'b0;
        local_m_ready = 1'b0;
        repeat (1) @(posedge aclk);
        @(negedge aclk);
        local_resetn = 1'b1;
        local_enable = 1'b1;

        cycle(0, 0, 1, 0, 1);
        cycle(1, 1, 1, 0, 1);
        if (!did_push || did_pop) $fatal(1, "empty queue fell through");
        repeat (64) begin
            cycle(1, 1, 1, 0, 1);
            if (!did_push || !did_pop) $fatal(1, "steady stream did not sustain II1");
        end
        cycle(1, 0, 1, 0, 1); // Fill second bank.
        repeat (8) cycle(1, 0, 1, 0, 1);
        repeat (8) cycle(1, 1, 0, 0, 1); // Pause with full backlog.
        cycle(1, 1, 1, 0, 1);
        if (did_push || !did_pop) $fatal(1, "full release must retain refill bubble");
        cycle(1, 1, 1, 0, 1);
        if (!did_push || !did_pop) $fatal(1, "simultaneous refill/drain missing");
        cycle(1, 1, 1, 1, 1); // Flush with both sides requesting transfer.
        cycle(1, 1, 1, 0, 1);
        cycle(1, 0, 1, 0, 1);
        cycle(1, 1, 1, 0, 0); // Reset with both sides requesting transfer.
        cycle(0, 1, 1, 0, 1);
        if (did_pop) $fatal(1, "stale output after reset");

        // Deterministic randomized source gaps, sink stalls and pauses.
        // An offered beat is held until accepted, even across a pause.
        repeat (2000) begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            if (!offer) offer = rng[0];
            cycle(offer, rng[3], rng[7:4] != 0, 0, 1);
            if (did_push) offer = 0;
        end
        if (offer) begin
            cycle(1, 1, 1, 0, 1);
            if (!did_push) cycle(1, 1, 1, 0, 1);
            if (!did_push) $fatal(1, "pending source did not drain");
        end
        repeat (3) cycle(0, 1, 1, 0, 1);
        if (!idle || occupancy != 0) $fatal(1, "bounded drain failed");
        if (simultaneous < 64 || cancellations != 2 || full_releases == 0 ||
            paused_backlog < 8 || pushes < 100 || pops < 100)
            $fatal(1, "required behavioral coverage missing");
        $display("qshell_stream_boundary_tb PASS: pushes=%0d pops=%0d simultaneous=%0d",
                 pushes, pops, simultaneous);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "test watchdog expired");
    end
endmodule
