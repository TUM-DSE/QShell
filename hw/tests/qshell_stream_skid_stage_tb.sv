`timescale 1ns / 1ps
module tb #(parameter bit RECORD_LOCK = 1'b0);
    logic aclk = 0, aresetn = 0, invalidate = 0;
    logic [31:0] service_generation = 1, service_endpoint = 32'h40;
    wire [31:0] s_generation = service_generation, s_endpoint = service_endpoint;
    logic [511:0] s_data = '0, m_data;
    logic [63:0] s_keep = '0, m_keep;
    logic s_last = 0, s_legacy = 0, s_valid = 0, s_ready;
    logic [1:0] s_route = 0, m_route;
    logic m_last, m_legacy, m_valid, m_ready = 0, empty, legacy_busy, dropping;
    logic [31:0] m_endpoint, m_generation;
    logic [3:0] busy_routes;
    logic [3:0][1:0] complete_records;
    always #2 aclk = !aclk;
    qshell_stream_skid_stage #(.RECORD_LOCK(RECORD_LOCK)) dut (.*);

    task automatic send(input int tag, input logic last,
                        input logic legacy, input logic [1:0] route);
        @(negedge aclk);
        s_data = 512'(tag); s_keep = 64'hff;
        s_last = last; s_legacy = legacy; s_route = route; s_valid = 1;
        do @(posedge aclk); while (!s_ready);
        @(negedge aclk); s_valid = 0;
    endtask

    initial begin
        repeat (2) @(negedge aclk);
        aresetn = 1;
        send(1, 0, 0, 2);
        send(2, 1, 0, 2);
        if (s_ready || !m_valid || !busy_routes[2] || complete_records[2] != 1)
            $fatal(1, "full buffer/record accounting mismatch");
        repeat (3) begin
            @(negedge aclk);
            if (m_data != 1 || m_keep != 64'hff || m_last ||
                m_endpoint != 32'h40 || m_generation != 1 || m_legacy)
                $fatal(1, "held data or physical authority changed");
        end
        m_ready = 1;
        @(negedge aclk);
        if (!m_valid || m_data != 2 || !m_last)
            $fatal(1, "terminal beat lost or reordered");
        @(negedge aclk);
        if (!empty || busy_routes || complete_records)
            $fatal(1, "drained buffer retained ownership");

        // At occupancy one, continuously replace the head for II=1.
        m_ready = 0;
        send(3, 0, 1, 0);
        if (!legacy_busy || busy_routes || complete_records)
            $fatal(1, "legacy origin was confused with route zero");
        for (int tag = 4; tag < 20; tag++) begin
            s_data = 512'(tag); s_last = tag == 19; s_valid = 1; m_ready = 1;
            #1;
            if (!s_ready || !m_valid || m_data != 512'(tag - 1))
                $fatal(1, "count-one pipeline did not sustain II=1");
            @(negedge aclk);
        end
        s_valid = 0;
        @(negedge aclk);
        if (!empty) $fatal(1, "II=1 stream did not drain");

        m_ready = 0;
        send(23, 1, 0, 1);
        if (s_ready == RECORD_LOCK)
            $fatal(1, "record lock/capacity credit mismatch");
        m_ready = 1;
        @(negedge aclk);

        // Reset and explicit invalidation suppress BOTH handshakes in the same
        // cycle. Generation/endpoint changes are observed through a local
        // register: they suppress both handshakes from the next cycle, and the
        // beat stored on the changing edge carries the old authority and is
        // flushed rather than delivered.
        for (int boundary = 0; boundary < 4; boundary++) begin
            m_ready = 0;
            send(100 + boundary, 1, 0, 1);
            s_valid = 1; m_ready = boundary >= 2 ? 0 : 1;
            case (boundary)
                0: aresetn = 0;
                1: invalidate = 1;
                2: service_generation++;
                3: service_endpoint++;
            endcase
            if (boundary >= 2) begin
                @(negedge aclk);
                m_ready = 1;
            end
            #1;
            if (s_ready || m_valid)
                $fatal(1, "authority change exposed stale handshake");
            @(negedge aclk);
            s_valid = 0; aresetn = 1; invalidate = 0;
            repeat (2) @(negedge aclk);
            if (!empty || m_valid || busy_routes || complete_records || legacy_busy)
                $fatal(1, "stale state survived authority boundary");
        end
        // Empty does not imply no authority: a nonterminal beat may already
        // have drained. A held tail on the epoch-changing edge is not accepted,
        // and the replacement record must not inherit the old record lock.
        for (int boundary = 0; boundary < 2; boundary++) begin
            m_ready = 1;
            send(200, 0, 0, 2);
            @(negedge aclk);
            if (!empty) $fatal(1, "open-record setup did not drain payload");
            s_valid = 1; s_last = 1; s_data = 512'hbad;
            if (boundary == 0) service_generation++;
            else service_endpoint++;
            // The tail may be stored on the changing edge, under the old
            // authority; it must be flushed, never presented downstream.
            @(negedge aclk);
            s_valid = 0;
            #1;
            if (s_ready || m_valid)
                $fatal(1, "empty/open record missed epoch invalidation");
            @(negedge aclk);
            m_ready = 0;
            send(201, 1, 0, 2);
            if (!m_valid || m_data != 201 || m_generation != service_generation ||
                m_endpoint != service_endpoint)
                $fatal(1, "replacement record inherited stale authority/lock");
            m_ready = 1;
            @(negedge aclk);
        end
        $display("qshell_stream_skid_stage_tb: PASS hold/credit/II1/origin/reset/invalidation/endpoint/generation/empty-open");
        $finish;
    end
    initial begin
        #10000;
        $fatal(1, "stream cut timeout");
    end
endmodule
