`timescale 1ns / 1ps

module tb;
    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    logic invalidate = 1'b0;
    logic [31:0] service_generation = '0;
    logic [511:0] s_data = '0;
    logic [63:0] s_keep = '0;
    logic s_last = 1'b0;
    logic [1:0] s_route = '0;
    logic s_legacy = 1'b0;
    logic s_valid = 1'b0;
    logic s_ready;
    logic [511:0] m_data;
    logic [63:0] m_keep;
    logic m_last;
    logic [1:0] m_route;
    logic m_valid;
    logic m_ready = 1'b0;
    logic empty;
    logic [3:0] busy_routes;
    logic legacy_busy;

    always #5 aclk = ~aclk;

    qshell_stream_skid_stage dut (.*);

    task automatic send(input logic [511:0] data,
                        input logic [63:0] keep,
                        input logic last,
                        input logic [1:0] route,
                        input logic legacy);
        @(negedge aclk);
        s_data = data;
        s_keep = keep;
        s_last = last;
        s_route = route;
        s_legacy = legacy;
        s_valid = 1'b1;
        while (!s_ready) @(negedge aclk);
        @(posedge aclk);
        @(negedge aclk);
        s_valid = 1'b0;
    endtask

    initial begin
        repeat (2) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        // Queue one complete record while its consumer is stalled, then
        // pause the producer. The beat and sidebands must remain stable.
        send(512'h1111, 64'h3, 1'b0, 2'd0, 1'b0);
        send(512'h2222, 64'h1, 1'b1, 2'd0, 1'b0);
        if (s_ready || !m_valid || empty || !busy_routes[0])
            $fatal(1, "two-entry stage did not report full occupancy");
        repeat (3) begin
            @(posedge aclk);
            #1;
            if (!m_valid || m_data != 512'h1111 || m_keep != 64'h3 || m_last)
                $fatal(1, "held output beat changed during backpressure");
        end

        m_ready = 1'b1;
        @(posedge aclk);
        #1;
        if (!m_valid || m_data != 512'h2222 || m_keep != 64'h1 || !m_last)
            $fatal(1, "queued terminal beat was lost or reordered");
        @(posedge aclk);
        #1;
        if (m_valid || !empty)
            $fatal(1, "stage did not drain completely");

        // A simultaneous pop/push at occupancy one must preserve order and
        // each beat's route/legacy-drain ownership metadata.
        m_ready = 1'b0;
        send(512'h3333, 64'h5, 1'b0, 2'd0, 1'b0);
        @(negedge aclk);
        s_data = 512'h4444;
        s_keep = 64'h9;
        s_last = 1'b1;
        s_route = 2'd1;
        s_legacy = 1'b1;
        s_valid = 1'b1;
        m_ready = 1'b1;
        #1;
        if (!s_ready || !m_valid || m_data != 512'h3333 ||
            m_route != 2'd0 || !busy_routes[0] || legacy_busy)
            $fatal(1, "count-one simultaneous transfer inputs were invalid");
        @(posedge aclk);
        #1;
        if (!m_valid || m_data != 512'h4444 || m_keep != 64'h9 ||
            !m_last || m_route != 2'd1 || busy_routes[0] ||
            !busy_routes[1] || !legacy_busy)
            $fatal(1, "simultaneous pop/push corrupted beat or route metadata");
        @(negedge aclk);
        s_valid = 1'b0;
        @(posedge aclk);
        #1;
        if (m_valid || !empty || legacy_busy || busy_routes != '0)
            $fatal(1, "simultaneous-transfer queue did not drain");

        // A pending beat must not survive a reset/epoch boundary and reappear
        // after the physical consumer becomes ready again.
        m_ready = 1'b0;
        send(512'hdead, 64'hff, 1'b1, 2'd0, 1'b0);
        @(negedge aclk);
        aresetn = 1'b0;
        s_valid = 1'b1;
        m_ready = 1'b1;
        #1;
        if (s_ready || m_valid)
            $fatal(1, "reset did not suppress simultaneous stream handshakes");
        @(posedge aclk);
        @(negedge aclk);
        s_valid = 1'b0;
        aresetn = 1'b1;
        m_ready = 1'b1;
        repeat (2) @(posedge aclk);
        #1;
        if (m_valid || !empty)
            $fatal(1, "stale beat crossed reset/epoch boundary");

        // Invalidation must suppress both handshakes combinationally on the
        // exact edge even when valid and ready would otherwise coincide.
        m_ready = 1'b0;
        send(512'hbeef, 64'h7, 1'b1, 2'd0, 1'b0);
        @(negedge aclk);
        invalidate = 1'b1;
        s_data = 512'hf00d;
        s_valid = 1'b1;
        m_ready = 1'b1;
        #1;
        if (m_valid || s_ready || empty)
            $fatal(1, "invalidate did not fail-close simultaneous handshakes");
        @(posedge aclk);
        @(negedge aclk);
        s_valid = 1'b0;
        invalidate = 1'b0;
        repeat (2) @(posedge aclk);
        #1;
        if (m_valid || !empty)
            $fatal(1, "stale beat crossed slot invalidation");

        // A management-owned generation change also invalidates a held beat.
        m_ready = 1'b0;
        send(512'hcafe, 64'hf, 1'b1, 2'd0, 1'b0);
        @(negedge aclk);
        s_data = 512'hbad0;
        s_valid = 1'b1;
        m_ready = 1'b1;
        service_generation = service_generation + 1'b1;
        #1;
        if (m_valid || s_ready || empty)
            $fatal(1, "generation change did not suppress stale handshakes");
        @(posedge aclk);
        @(negedge aclk);
        s_valid = 1'b0;
        repeat (2) @(posedge aclk);
        #1;
        if (m_valid || !empty)
            $fatal(1, "stale beat crossed management generation change");

        $display("PASS stream skid hold/quiesce/drain/reset/invalidate/generation");
        $finish;
    end
endmodule
