`timescale 1ns / 1ps

module qshell_peer_path_tb;
    `include "qshell_abi_generated.svh"
    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #2 aclk = ~aclk;

    logic link_up;
    logic flush;
    logic [511:0] raw_data;
    logic [63:0] raw_keep;
    logic raw_last;
    logic raw_valid;
    logic raw_ready;
    logic [511:0] bound_data;
    logic [63:0] bound_keep;
    logic bound_last;
    logic bound_valid;
    logic bound_ready;
    logic peer_record_abort;
    logic arb_abort;

    logic [511:0] host_data;
    logic [63:0] host_keep;
    logic host_last;
    logic host_valid;
    logic host_ready;
    logic [511:0] arb_data;
    logic [63:0] arb_keep;
    logic arb_last;
    logic arb_valid;
    logic arb_ready;

    logic egress_ready;
    logic [511:0] egress_host_data;
    logic [63:0] egress_host_keep;
    logic egress_host_last;
    logic egress_host_valid;
    logic egress_host_ready;
    logic [511:0] egress_peer_data;
    logic [63:0] egress_peer_keep;
    logic egress_peer_last;
    logic egress_peer_valid;
    logic egress_peer_ready;
    logic egress_record_abort;
    integer peer_count;
    integer host_count;
    integer host_count_before;
    integer queued_peer_count;
    logic [31:0] peer_marker [0:7];
    logic [31:0] peer_source [0:7];
    logic [31:0] host_marker [0:7];

    localparam logic [31:0] PEER_ID = 32'h8000_0001;

    qshell_peer_ingress #(.ENDPOINT_ID(PEER_ID)) ingress (
        .aclk(aclk), .aresetn(aresetn), .flush(flush), .link_up(link_up),
        .s_tdata(raw_data), .s_tkeep(raw_keep), .s_tlast(raw_last),
        .s_tvalid(raw_valid), .s_tready(raw_ready),
        .m_tdata(bound_data), .m_tkeep(bound_keep), .m_tlast(bound_last),
        .m_tvalid(bound_valid), .m_tready(bound_ready),
        .record_abort(peer_record_abort)
    );

    qshell_record_arbiter arbiter (
        .aclk(aclk), .aresetn(aresetn), .flush(flush),
        .s_host_tdata(host_data), .s_host_tkeep(host_keep),
        .s_host_tlast(host_last), .s_host_tvalid(host_valid),
        .s_host_tready(host_ready),
        .s_peer_tdata(bound_data), .s_peer_tkeep(bound_keep),
        .s_peer_tlast(bound_last), .s_peer_tvalid(bound_valid),
        .s_peer_tready(bound_ready), .s_peer_abort(peer_record_abort),
        .m_abort(arb_abort),
        .m_tdata(arb_data), .m_tkeep(arb_keep), .m_tlast(arb_last),
        .m_tvalid(arb_valid), .m_tready(arb_ready)
    );

    qshell_peer_egress #(.ENDPOINT_ID(PEER_ID)) egress (
        .aclk(aclk), .aresetn(aresetn), .flush(flush), .link_up(link_up),
        .s_tdata(arb_data), .s_tkeep(arb_keep), .s_tlast(arb_last),
        .s_tvalid(arb_valid), .s_tready(egress_ready),
        .m_host_tdata(egress_host_data), .m_host_tkeep(egress_host_keep),
        .m_host_tlast(egress_host_last), .m_host_tvalid(egress_host_valid),
        .m_host_tready(egress_host_ready),
        .m_peer_tdata(egress_peer_data), .m_peer_tkeep(egress_peer_keep),
        .m_peer_tlast(egress_peer_last), .m_peer_tvalid(egress_peer_valid),
        .m_peer_tready(egress_peer_ready), .record_abort(egress_record_abort)
    );

    assign arb_ready = egress_ready;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            peer_count <= 0;
            host_count <= 0;
        end else begin
            if (egress_peer_valid && egress_peer_ready && link_up) begin
                peer_marker[peer_count] <= egress_peer_data[511:480];
                peer_source[peer_count] <=
                    egress_peer_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32];
                peer_count <= peer_count + 1;
            end
            if (egress_host_valid && egress_host_ready) begin
                host_marker[host_count] <= egress_host_data[511:480];
                host_count <= host_count + 1;
            end
        end
    end

    task automatic drive_peer_beat(
        input logic [31:0] claimed_source,
        input logic [31:0] destination,
        input logic [31:0] marker,
        input logic last
    );
        raw_data = '0;
        raw_data[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = claimed_source;
        raw_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = destination;
        raw_data[511:480] = marker;
        raw_keep = '1;
        raw_last = last;
        raw_valid = 1'b1;
        do @(posedge aclk); while (!raw_ready);
        @(negedge aclk);
        raw_valid = 1'b0;
    endtask

    task automatic drive_host_beat(
        input logic [31:0] destination,
        input logic [31:0] marker,
        input logic last
    );
        host_data = '0;
        host_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = destination;
        host_data[511:480] = marker;
        host_keep = '1;
        host_last = last;
        host_valid = 1'b1;
        do @(posedge aclk); while (!host_ready);
        @(negedge aclk);
        host_valid = 1'b0;
    endtask

    initial begin
        link_up = 1'b0;
        flush = 1'b0;
        raw_data = '0;
        raw_keep = '0;
        raw_last = 1'b0;
        raw_valid = 1'b0;
        host_data = '0;
        host_keep = '0;
        host_last = 1'b0;
        host_valid = 1'b0;
        egress_host_ready = 1'b1;
        egress_peer_ready = 1'b1;

        repeat (4) @(posedge aclk);
        aresetn = 1'b1;
        link_up = 1'b1;
        repeat (2) @(posedge aclk);
        @(negedge aclk);

        // Peer wins simultaneous arbitration, is stamped once, and the whole
        // record stays on the peer return selected by its first beat.
        host_data = '0;
        host_data[511:480] = 32'h484f5354;
        host_keep = '1;
        host_last = 1'b1;
        host_valid = 1'b1;
        drive_peer_beat(32'hdead_beef, PEER_ID, 32'h5045_4552, 1'b0);
        if (host_count != 0)
            $fatal(1, "host advanced inside peer record");

        // Continuation payload at the source-field bit positions is opaque.
        drive_peer_beat(32'hcafe_f00d, 32'h1234, 32'h5045_4553, 1'b1);

        // The waiting host record follows only after peer TLAST and returns to
        // the host because its destination is not the peer endpoint.
        do @(posedge aclk); while (!host_ready);
        @(negedge aclk);
        host_valid = 1'b0;
        repeat (4) @(posedge aclk);
        if (peer_count != 2 || host_count != 1)
            $fatal(1, "record-boundary arbitration count mismatch: peer=%0d host=%0d",
                   peer_count, host_count);
        if (peer_marker[0] != 32'h5045_4552 || peer_source[0] != PEER_ID)
            $fatal(1, "peer first beat was not authenticated");
        if (peer_marker[1] != 32'h5045_4553 || peer_source[1] != 32'hcafe_f00d)
            $fatal(1, "peer continuation beat was rewritten");
        if (host_marker[0] != 32'h484f5354)
            $fatal(1, "host record did not follow completed peer record");

        // A continuously valid peer cannot starve a waiting host record. The
        // first simultaneous record follows reset priority; the next boundary
        // must select the other input even when another peer record is ready.
        @(negedge aclk);
        host_data = '0;
        host_data[511:480] = 32'h4641_4952;
        host_keep = '1;
        host_last = 1'b1;
        host_valid = 1'b1;
        raw_data = '0;
        raw_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = PEER_ID;
        raw_data[511:480] = 32'h5045_4554;
        raw_keep = '1;
        raw_last = 1'b1;
        raw_valid = 1'b1;
        do @(posedge aclk); while (!raw_ready);
        raw_data[511:480] = 32'h5045_4555;
        do @(posedge aclk); while (!host_ready);
        @(negedge aclk);
        host_valid = 1'b0;
        do @(posedge aclk); while (!raw_ready);
        @(negedge aclk);
        raw_valid = 1'b0;
        repeat (3) @(posedge aclk);
        if (peer_count != 4 || host_count != 2 ||
            host_marker[1] != 32'h4641_4952)
            $fatal(1, "record-boundary round-robin arbitration failed");

        // Epoch reset clears all partial endpoint selection state. A host
        // record after a flushed partial peer record must not inherit the peer
        // destination.
        @(negedge aclk);
        host_count_before = host_count;
        drive_peer_beat(32'h1111_2222, PEER_ID, 32'h5052_5354, 1'b0);
        flush = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        flush = 1'b0;
        drive_host_beat(32'h1234_5678, 32'h4852_5354, 1'b1);
        repeat (2) @(posedge aclk);
        if (host_count != host_count_before + 1 ||
            host_marker[host_count - 1] != 32'h4852_5354)
            $fatal(1, "epoch reset retained stale peer selection state");

        // The registered peer queue accepts independently of the distant CDC
        // ready path, then holds its output stable under backpressure.
        @(negedge aclk);
        egress_peer_ready = 1'b0;
        queued_peer_count = peer_count;
        drive_peer_beat(32'h1111_2222, PEER_ID, 32'h5354_414c, 1'b1);
        drive_host_beat(PEER_ID, 32'h5354_414d, 1'b1);
        do @(posedge aclk); while (egress.peer_queue_count != 2);
        repeat (3) begin
            @(posedge aclk);
            if (!egress_peer_valid || egress_peer_data[511:480] != 32'h5354_414c)
                $fatal(1, "registered peer output was not held stable");
        end
        egress_peer_ready = 1'b1;
        do @(posedge aclk); while (peer_count != queued_peer_count + 2);
        if (peer_marker[queued_peer_count] != 32'h5354_414c ||
            peer_marker[queued_peer_count + 1] != 32'h5354_414d)
            $fatal(1, "registered peer queue changed output ordering");

        // Link loss in the middle of a peer record emits an abort and clears
        // record-boundary ownership before the next transport epoch.
        drive_peer_beat(32'h1111_2222, PEER_ID, 32'h4142_4f52, 1'b0);
        @(negedge aclk);
        link_up = 1'b0;
        @(posedge aclk);
        @(negedge aclk);
        if (!peer_record_abort || !arb_abort)
            $fatal(1, "partial peer record did not abort on link loss");
        @(posedge aclk);
        @(negedge aclk);
        link_up = 1'b1;
        repeat (2) @(posedge aclk);
        drive_host_beat(32'h1234_5678, 32'h4146_5445, 1'b1);
        repeat (3) @(posedge aclk);
        if (host_marker[host_count - 1] != 32'h4146_5445)
            $fatal(1, "link epoch retained stale peer ownership");

        // A peer-bound outgoing record must never resume after reconnect. The
        // already transmitted prefix belongs to the old transport epoch; drain
        // and discard the local remainder while the link is down.
        drive_host_beat(PEER_ID, 32'h4547_5230, 1'b0);
        @(negedge aclk);
        link_up = 1'b0;
        @(posedge aclk);
        @(negedge aclk);
        if (!egress_record_abort)
            $fatal(1, "partial peer egress did not abort on link loss");
        drive_host_beat(PEER_ID, 32'h4547_5231, 1'b1);
        if (peer_marker[peer_count - 1] != 32'h4547_5230)
            $fatal(1, "peer egress remainder escaped after link loss");
        link_up = 1'b1;
        repeat (2) @(posedge aclk);
        drive_host_beat(32'h1234_5678, 32'h4547_5232, 1'b1);
        repeat (3) @(posedge aclk);
        if (host_marker[host_count - 1] != 32'h4547_5232)
            $fatal(1, "peer egress selection survived reconnect");

        // A complete record accepted only into the local output queue is also
        // purged at the transport epoch boundary and cannot escape later.
        do @(posedge aclk); while (egress.peer_queue_count != 0);
        @(negedge aclk);
        egress_peer_ready = 1'b0;
        queued_peer_count = peer_count;
        drive_host_beat(PEER_ID, 32'h5155_4555, 1'b1);
        do @(posedge aclk); while (!egress_peer_valid);
        if (egress_peer_ready || peer_count != queued_peer_count)
            $fatal(1, "queued peer record escaped before link loss");
        @(negedge aclk);
        link_up = 1'b0;
        @(posedge aclk);
        @(negedge aclk);
        if (!egress_record_abort || egress_peer_valid)
            $fatal(1, "queued peer record survived link loss");
        egress_peer_ready = 1'b1;
        link_up = 1'b1;
        repeat (3) @(posedge aclk);
        if (egress_peer_valid || peer_count != queued_peer_count)
            $fatal(1, "queued peer record resumed after reconnect: valid=%0d count=%0d expected=%0d queue=%0d marker=%h",
                   egress_peer_valid, peer_count, queued_peer_count,
                   egress.peer_queue_count, peer_marker[peer_count - 1]);

        // A blocked host beat may sit ahead of a peer beat during a short link
        // outage. The peer beat must remain stale after reconnect until the
        // host head leaves; a one-cycle link-low pulse is enough to invalidate
        // every queued peer slot.
        for (int timeout = 0; egress.peer_queue_count != 0; timeout++) begin
            if (timeout > 12)
                $fatal(1, "prior egress traffic did not drain");
            @(posedge aclk);
        end
        @(negedge aclk);
        egress_host_ready = 1'b0;
        egress_peer_ready = 1'b0;
        queued_peer_count = peer_count;
        drive_host_beat(32'h1234_5678, 32'h484f_4c44, 1'b1);
        host_data = '0;
        host_data[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] = PEER_ID;
        host_data[511:480] = 32'h5354_414c;
        host_keep = '1;
        host_last = 1'b1;
        host_valid = 1'b1;
        for (int timeout = 0; !host_ready; timeout++) begin
            if (timeout > 12)
                $fatal(1, "peer beat behind host was not admitted: queue=%0d",
                       egress.peer_queue_count);
            @(negedge aclk);
        end
        @(posedge aclk);
        @(negedge aclk);
        host_valid = 1'b0;
        for (int timeout = 0; egress.peer_queue_count != 2; timeout++) begin
            if (timeout > 12)
                $fatal(1, "host/peer queue did not fill");
            @(posedge aclk);
        end
        @(negedge aclk);
        link_up = 1'b0;
        @(posedge aclk);
        @(negedge aclk);
        if (!egress_record_abort)
            $fatal(1, "peer beat behind host was not invalidated");
        link_up = 1'b1;
        egress_host_ready = 1'b1;
        egress_peer_ready = 1'b1;
        for (int timeout = 0; egress.peer_queue_count != 0; timeout++) begin
            if (timeout > 12)
                $fatal(1, "stale peer queue did not drain: count=%0d stale0=%0d stale1=%0d",
                       egress.peer_queue_count, egress.stale_peer_slot0,
                       egress.stale_peer_slot1);
            @(posedge aclk);
        end
        repeat (2) @(posedge aclk);
        if (peer_count != queued_peer_count || egress_peer_valid)
            $fatal(1, "stale peer beat behind host resumed after reconnect");
        if (host_marker[host_count - 1] != 32'h484f_4c44)
            $fatal(1, "host head was lost while stale peer beat drained");

        // Link-down blocks both ingress acceptance and peer egress completion.
        link_up = 1'b0;
        raw_valid = 1'b1;
        @(posedge aclk);
        if (raw_ready || bound_valid)
            $fatal(1, "link-down peer ingress was accepted");
        raw_valid = 1'b0;

        $display("PASS: authenticated record-boundary peer ingress and egress");
        $finish;
    end
endmodule
