`timescale 1ns / 1ps
module tb;
    logic clk = 0;
    always #5 clk = !clk;
    logic resetn = 0, flush = 0, passthrough_flush = 0;
    logic [63:0] in_data = 0, out_data;
    logic [7:0] in_keep = '1, out_keep;
    logic in_last = 0, in_valid = 0, in_ready;
    logic in_passthrough = 0, record_ready, passthrough_ready;
    logic [1:0] in_route = 0, out_route;
    logic [31:0] in_generation = 7, generation = 7;
    logic [31:0] previous_generation = 7, next_generation = 7;
    wire generation_changed = generation != previous_generation;
    always_ff @(posedge clk) begin
        previous_generation <= generation;
        generation <= next_generation;
    end
    logic in_first = 0, out_valid, out_last, out_ready = 0;
    logic [63:0] in_cycle = 0, out_cycle;
    logic complete, delivered, retirement, beat, first, backpressured, idle;
    logic [1:0] retired_route;
    logic [2:0] retired_routes;
    always @(posedge clk) begin
        if (resetn && !flush && !passthrough_flush)
            assert(retired_routes == (retirement ? (3'b001 << retired_route) : 3'b000))
                else $fatal(1, "retirement mask lost route identity or cycle");
    end
    qshell_scheduler_output_queue #(
        .DATA_W(64), .KEEP_W(8), .ROUTE_W(2), .ROUTE_COUNT(3),
        .PASSTHROUGH_QUEUE(1'b1)
    ) dut (
        .aclk(clk), .aresetn(resetn), .flush(flush),
        .passthrough_flush(passthrough_flush),
        .s_tdata(in_data), .s_tkeep(in_keep), .s_tlast(in_last),
        .s_tvalid(in_valid), .s_passthrough(in_passthrough), .s_tready(in_ready),
        .record_ready(record_ready), .passthrough_ready(passthrough_ready),
        .s_route(in_route), .s_generation(in_generation), .s_first(in_first),
        .s_enqueue_cycle(in_cycle), .service_available(1'b1),
        .passthrough_enable(1'b0), .service_generation(generation),
        .generation_changed(generation_changed),
        .m_tdata(out_data), .m_tkeep(out_keep), .m_tlast(out_last),
        .m_tvalid(out_valid), .m_tready(out_ready),
        .record_complete(complete), .record_delivered(delivered),
        .retirement_event_valid(retirement), .retirement_event_route(retired_route),
        .retirement_routes(retired_routes),
        .completed_route(out_route), .delivered_beat(beat),
        .first_delivered(first), .delivered_enqueue_cycle(out_cycle),
        .backpressured(backpressured), .idle(idle)
    );
    task automatic tick;
        @(posedge clk); #1;
        if (resetn && !flush && !in_passthrough)
            assert(in_ready == record_ready) else $fatal(1, "record credit disagrees with regular input readiness");
        @(negedge clk);
    endtask
    task automatic offer(input logic [63:0] data, input logic [7:0] keep,
                         input logic last, input logic first_beat,
                         input logic [63:0] cycle_tag);
        in_data = data; in_keep = keep; in_last = last;
        in_first = first_beat; in_cycle = cycle_tag; in_route = 2;
        in_generation = generation; in_valid = 1;
        #1; assert(in_ready) else $fatal(1, "queue did not accept offered beat");
        tick(); in_valid = 0;
    endtask
    initial begin
        repeat (3) tick(); resetn = 1; tick();
        // Invalid input activity must not create an offer.
        for (int i = 0; i < 12; i++) begin
            in_data = 64'(i); in_generation = 32'(i); in_route = 2'(i);
            tick(); assert(!out_valid && idle);
        end
        offer(64'h1122334455667788, 8'hff, 0, 1, 64'd17);
        // A free bank may be overwritten, but the occupied head must be stable.
        for (int i = 0; i < 20; i++) begin
            in_data = ~64'(i); in_generation = 32'(i + 100);
            in_keep = 8'(i); in_route = 2'(i); in_cycle = 64'(i);
            tick();
            assert(out_valid && out_data == 64'h1122334455667788 &&
                   out_keep == 8'hff && !out_last && out_route == 2 && out_cycle == 17);
        end
        offer(64'h8877665544332211, 8'h0f, 1, 0, 64'd18);
        for (int i = 0; i < 20; i++) begin
            in_data = 64'(i * 13); in_generation = 32'(i);
            in_last = 1'(i); tick();
            assert(!in_ready && !passthrough_ready && out_valid && out_data == 64'h1122334455667788);
        end
        out_ready = 1; tick(); out_ready = 0;
        assert(out_valid && out_data == 64'h8877665544332211 &&
               out_keep == 8'h0f && out_last && out_route == 2 && out_cycle == 18);
        // Legacy input permission cannot advance a stored-record prefetch
        // while that record's completed owner remains in the output queue.
        in_passthrough = 1; #1;
        assert(in_ready && passthrough_ready && !record_ready) else $fatal(1, "legacy permission leaked into record credit");
        in_passthrough = 0; #1;
        assert(!in_ready && !record_ready && passthrough_ready);
        for (int i = 0; i < 20; i++) begin
            in_data = 64'(i * 71); tick();
            assert(out_valid && out_data == 64'h8877665544332211 && out_cycle == 18);
        end
        out_ready = 1; #1; assert(complete && delivered);
        tick(); out_ready = 0; assert(!out_valid && idle);
        assert(retirement && retired_route == 2);
        // Flush and generation invalidation still remove queued ownership.
        offer(64'habc, 8'hff, 1, 1, 64'd19);
        flush = 1; tick(); flush = 0; assert(!out_valid && idle && !retirement);
        offer(64'hdef, 8'hff, 1, 1, 64'd20);
        next_generation = 8; tick();
        assert(!out_valid && complete && !delivered);
        tick(); assert(idle && retirement && retired_route == 2);
        tick(); assert(!retirement);

        // A directory mutation on the enqueue edge must suppress the newly
        // captured old-generation beat before it can become an output offer.
        in_data = 64'h123; in_keep = '1; in_last = 1; in_first = 1;
        in_route = 1; in_generation = generation; in_valid = 1;
        next_generation = 9; tick(); in_valid = 0;
        assert(!out_valid && complete && !delivered);
        tick(); assert(idle && retirement && retired_route == 1);
        tick(); assert(!retirement);

        // Consecutive mutations drain a full partial record one beat at a
        // time, with exactly one record retirement and no delivered beat.
        offer(64'h456, 8'hff, 0, 1, 64'd21);
        offer(64'h789, 8'hff, 1, 0, 64'd21);
        next_generation = 10; tick();
        assert(!out_valid && !complete && !delivered);
        next_generation = 11; tick();
        assert(!out_valid && complete && !delivered && !retirement);
        tick(); assert(idle && retirement && retired_route == 2);
        tick(); assert(!retirement);
        offer(64'hfed, 8'hff, 1, 1, 64'd22);
        assert(out_valid && out_data == 64'hfed);
        out_ready = 1; #1; assert(complete && delivered);
        tick(); assert(idle && retirement && retired_route == 2);
        tick(); assert(!retirement);
        // Fresh ownership arriving while an invalid partial head is retired
        // must win over the old-generation authorization clear.
        out_ready = 0;
        offer(64'haaa, 8'hff, 0, 1, 64'd23);
        next_generation = 12; tick();
        assert(!out_valid && !complete && in_ready);
        in_data = 64'hbbb; in_last = 1; in_first = 1;
        in_generation = generation; in_route = 1; in_valid = 1;
        tick(); in_valid = 0;
        assert(out_valid && out_data == 64'hbbb && out_route == 1 && !retirement);
        out_ready = 1; #1; assert(complete && delivered);
        tick(); assert(idle && retirement && retired_route == 1);
        tick(); assert(!retirement);

        // The slot-0-local flush input is composed with the global flush
        // inside this preserved queue boundary and cancels queued ownership.
        out_ready = 0;
        offer(64'hcafe, 8'hff, 1, 1, 64'd24);
        assert(out_valid && out_data == 64'hcafe);
        passthrough_flush = 1; tick(); passthrough_flush = 0;
        assert(!out_valid && idle && !retirement);
        $display("QSHELL_OUTPUT_QUEUE_PASS invalid-payload full-stall metadata flush generation");
        $finish;
    end
    initial begin #100000; $fatal(1, "timeout"); end
endmodule
