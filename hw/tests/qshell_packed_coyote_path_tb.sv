`timescale 1ns/1ps

import lynxTypes::*;

// One-entry metadata slice model; the credit controller and data mux under
// test are the unmodified Coyote source modules.
module meta_reg #(parameter DATA_BITS = 32) (
    input logic aclk,
    input logic aresetn,
    metaIntf.s s_meta,
    metaIntf.m m_meta
);
    logic valid_q;
    logic [DATA_BITS-1:0] data_q;
    always_comb begin
        s_meta.ready = !valid_q || m_meta.ready;
        m_meta.valid = valid_q;
        m_meta.data = data_q;
    end
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            valid_q <= 1'b0;
            data_q <= '0;
        end else if (s_meta.ready) begin
            valid_q <= s_meta.valid;
            if (s_meta.valid) data_q <= s_meta.data;
        end
    end
endmodule

module qdma_ecc (
    input logic [56:0] ecc_data_in,
    output logic [56:0] ecc_data_out,
    output logic [6:0] ecc_chkbits_out
);
    assign ecc_data_out = ecc_data_in;
    assign ecc_chkbits_out = ^ecc_data_in ? 7'h55 : 7'h2a;
endmodule

module tb #(
    parameter bit SHORT_RETURN = 1'b0,
    parameter bit PACKED_MODE = 1'b1
);
    localparam int FIFO_DEPTH = 512;
    localparam int MAX_BEATS = 600;
    localparam int LARGE_FRAME_BYTES = 779;
    localparam int LARGE_FRAME_BEATS = 13;
    localparam int SMALL_FRAME_BYTES = 57;
    localparam int SMALL_FRAME_BEATS = 1;
    localparam int LOOPBACK_FRAME_BYTES = 75;
    localparam int LOOPBACK_FRAME_BEATS = 2;

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;
    always @(posedge aclk) cycle_counter++;

    metaIntf #(.STYPE(req_t)) host_request(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) parsed_request(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) credited_request(aclk, aresetn);
    metaIntf #(.STYPE(req_t)) request_by_destination[1](aclk, aresetn);
    metaIntf #(.STYPE(req_t)) dma_metadata(aclk, aresetn);
    metaIntf #(.STYPE(mux_user_t)) user_sequence(aclk, aresetn);

    req_parser #(.PARSE_SIZE(PMTU_HOST)) parser (
        .aclk(aclk), .aresetn(aresetn),
        .s_req(host_request), .m_req(parsed_request)
    );
    logic fifo_xfer;
    req_credits_wr credits (
        .aclk(aclk), .aresetn(aresetn),
        .s_req(parsed_request), .m_req(credited_request), .xfer(fifo_xfer)
    );

    dest_req_arb #(.N_DESTS(1)) request_arbiter (
        .aclk(aclk), .aresetn(aresetn), .s_req(request_by_destination),
        .m_req(dma_metadata), .mux(user_sequence)
    );

    AXI4S fifo_stream[1](aclk, aresetn);
    AXI4S mux_stream(aclk, aresetn);
    AXI4S dma_stream[1](aclk, aresetn);
    axis_mux_user_wr #(.N_DESTS(1)) user_mux (
        .aclk(aclk), .aresetn(aresetn), .mux(user_sequence),
        .s_axis(fifo_stream), .m_axis(mux_stream)
    );

    dmaIntf dma_write[1](aclk);
    qdmaC2HIntf qdma_command();
    qdmaC2HSts qdma_status();
    qdmaC2HS qdma_data();
    logic pfch_tag_valid = 1'b0;
    logic [11:0] pfch_tag_qid = '0;
    logic [6:0] pfch_tag = '0;
    logic qdma_status_valid_q = 1'b0;
    int dma_completion_count = 0;
    qdma_wr_wrapper #(.N_CHAN(1), .N_QUEUES_PER_CHAN(1)) qdma_writer (
        .aclk(aclk), .aresetn(aresetn), .s_dma_wr(dma_write),
        .m_qdma_c2h_cmd(qdma_command), .s_qdma_c2h_sts(qdma_status),
        .qdma_in(qdma_data), .dyn_in(dma_stream),
        .pfch_tag_valid(pfch_tag_valid), .pfch_tag_qid(pfch_tag_qid),
        .pfch_tag(pfch_tag)
    );

    assign dma_stream[0].tvalid = mux_stream.tvalid;
    assign dma_stream[0].tdata = mux_stream.tdata;
    assign dma_stream[0].tkeep = mux_stream.tkeep;
    assign dma_stream[0].tlast = mux_stream.tlast;
    assign mux_stream.tready = dma_stream[0].tready;

    // The local host-write FIFO model uses the generated QShell U280 sim
    // geometry: 512 beats, while req_parser splits at 4096 bytes (64 beats).
    logic [511:0] fifo_data[0:FIFO_DEPTH-1];
    logic [63:0] fifo_keep[0:FIFO_DEPTH-1];
    logic fifo_last[0:FIFO_DEPTH-1];
    int fifo_read = 0, fifo_write = 0, fifo_count = 0;
    logic [511:0] packed_beats[0:MAX_BEATS-1];
    logic [511:0] source_beats[0:MAX_BEATS-1];
    logic [63:0] source_keep[0:MAX_BEATS-1];
    logic packed_last[0:MAX_BEATS-1];
    int total_beats = 0, output_beats = 0;
    int valid_record_bytes = 0;
    int produced_beats = 0, observed_beats = 0;
    int cycle_counter = 0, first_output_cycle = -1, final_output_cycle = -1;
    int expected_chunk_beats = 0, chunk_beats_seen = 0, descriptor_count = 0;
    logic producer_enable = 1'b0;
    logic producer_valid, producer_ready, fifo_pop;

    always_comb begin
        producer_valid = producer_enable && produced_beats < output_beats;
        producer_ready = fifo_count < FIFO_DEPTH || fifo_pop;
        fifo_xfer = producer_valid && producer_ready;
        fifo_pop = fifo_stream[0].tvalid && fifo_stream[0].tready;

        fifo_stream[0].tvalid = fifo_count != 0;
        fifo_stream[0].tdata = fifo_count != 0 ? fifo_data[fifo_read] : '0;
        fifo_stream[0].tkeep = fifo_count != 0 ? fifo_keep[fifo_read] : '0;
        fifo_stream[0].tlast = fifo_count != 0 ? fifo_last[fifo_read] : 1'b0;

        request_by_destination[0].valid = credited_request.valid;
        request_by_destination[0].data = credited_request.data;
        credited_request.ready = request_by_destination[0].ready;
        dma_metadata.ready = dma_write[0].ready;

        dma_write[0].valid = dma_metadata.valid;
        dma_write[0].req = '0;
        dma_write[0].req.paddr = 44'h10000 + descriptor_count * PMTU_HOST;
        dma_write[0].req.len = dma_metadata.data.len;
        dma_write[0].req.last = dma_metadata.data.last;

        qdma_command.ready = 1'b1;
        qdma_data.tready = 1'b1;
        qdma_status.valid = qdma_status_valid_q;
        qdma_status.qid = QDMA_WR_QUEUE_START_IDX;
        qdma_status.drop = 1'b0;
        qdma_status.error = 1'b0;
        qdma_status.last = 1'b0;
        qdma_status.cmp = 1'b0;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            fifo_read <= 0;
            fifo_write <= 0;
            fifo_count <= 0;
            produced_beats <= 0;
            observed_beats <= 0;
            descriptor_count <= 0;
            chunk_beats_seen <= 0;
            expected_chunk_beats <= 0;
            qdma_status_valid_q <= 1'b0;
            dma_completion_count <= 0;
        end else begin
            qdma_status_valid_q <= qdma_data.tvalid && qdma_data.tready &&
                                   qdma_data.tlast;
            if (dma_write[0].rsp.done)
                dma_completion_count <= dma_completion_count + 1;
            if (fifo_xfer) begin
                fifo_data[fifo_write] <= PACKED_MODE
                                               ? packed_beats[produced_beats]
                                               : source_beats[produced_beats];
                fifo_keep[fifo_write] <= PACKED_MODE
                                               ? 64'hffff_ffff_ffff_ffff
                                               : source_keep[produced_beats];
                fifo_last[fifo_write] <= packed_last[produced_beats];
                fifo_write <= fifo_write == FIFO_DEPTH-1 ? 0 : fifo_write + 1;
                produced_beats <= produced_beats + 1;
            end
            if (fifo_pop) begin
                if (mux_stream.tlast !== fifo_last[fifo_read])
                    $fatal(1, "Coyote user mux changed a QShell record TLAST");
                fifo_read <= fifo_read == FIFO_DEPTH-1 ? 0 : fifo_read + 1;
            end
            case ({fifo_xfer, fifo_pop})
                2'b10: fifo_count <= fifo_count + 1;
                2'b01: fifo_count <= fifo_count - 1;
                default: fifo_count <= fifo_count;
            endcase

            if (credited_request.valid && credited_request.ready) begin
                $display("credit descriptor #%0d len=%0d producer=%0d fifo=%0d",
                         descriptor_count, credited_request.data.len,
                         produced_beats, fifo_count);
                if (credited_request.data.dest != 0 ||
                    credited_request.data.len == 0 ||
                    credited_request.data.len % 64 != 0)
                    $fatal(1, "host RX request was not beat aligned on channel 0");
            end
            if (dma_write[0].valid && dma_write[0].ready) begin
                expected_chunk_beats <= dma_write[0].req.len / 64;
                chunk_beats_seen <= 0;
                descriptor_count <= descriptor_count + 1;
                $display("QDMA cmd len=%0d", dma_write[0].req.len);
            end
            if (user_sequence.valid && user_sequence.ready)
                $display("mux seq len_minus1=%0d", user_sequence.data.len);
            if (qdma_data.tvalid && qdma_data.tready) begin
                if (observed_beats >= total_beats ||
                    qdma_data.payload.tdata !==
                        (PACKED_MODE ? packed_beats[observed_beats]
                                     : source_beats[observed_beats]))
                    $fatal(1, "QDMA altered packed record bytes/order at beat %0d",
                           observed_beats);
                if (qdma_data.payload.mty != 0)
                    $fatal(1, "aligned packed descriptor had nonzero final mty");
                if (qdma_data.tlast !==
                    (chunk_beats_seen == expected_chunk_beats - 1)) begin
                    $display("credit chunk len=%0d expected beats=%0d seen=%0d qdma last=%0d total=%0d",
                             dma_write[0].req.len, expected_chunk_beats,
                             chunk_beats_seen, qdma_data.tlast, observed_beats);
                    $fatal(1, "QDMA TLAST did not match the credit descriptor boundary");
                end
                if (observed_beats == 0)
                    first_output_cycle <= cycle_counter;
                if (!SHORT_RETURN && observed_beats + 1 == output_beats)
                    final_output_cycle <= cycle_counter;
                observed_beats <= observed_beats + 1;
                if (qdma_data.tlast) begin
                    $display("qdma descriptor done observed=%0d len=%0d",
                             observed_beats + 1, dma_write[0].req.len);
                    chunk_beats_seen <= 0;
                end else begin
                    chunk_beats_seen <= chunk_beats_seen + 1;
                end
            end
        end
    end

    function automatic logic [7:0] le_byte(
        input logic [31:0] value,
        input int byte_index
    );
        le_byte = value[byte_index*8 +: 8];
    endfunction

    function automatic logic [7:0] qshell_record_byte(
        input int byte_offset,
        input int frame_bytes,
        input logic [31:0] tag
    );
        int payload_bytes;
        payload_bytes = frame_bytes - 48;
        case (byte_offset)
            0: qshell_record_byte = 8'h51;
            1: qshell_record_byte = 8'h53;
            2: qshell_record_byte = 8'h48;
            3: qshell_record_byte = 8'h32;
            4: qshell_record_byte = 8'd2;
            5: qshell_record_byte = 8'd2;
            6: qshell_record_byte = 8'd1;
            7, 10, 11: qshell_record_byte = 0;
            8: qshell_record_byte = 8'd48;
            9: qshell_record_byte = 0;
            12,13,14,15: qshell_record_byte = le_byte(32'(payload_bytes), byte_offset-12);
            16,17,18,19: qshell_record_byte = le_byte(tag, byte_offset-16);
            20,21,22,23: qshell_record_byte = le_byte(32'd1, byte_offset-20);
            24,25,26,27: qshell_record_byte = le_byte(tag+32'h10000, byte_offset-24);
            28,29,30,31: qshell_record_byte = le_byte(tag+32'h30, byte_offset-28);
            32,33,34,35: qshell_record_byte = le_byte(tag+32'h40, byte_offset-32);
            36,37,38,39: qshell_record_byte = le_byte(tag+32'h100, byte_offset-36);
            40,41,42,43: qshell_record_byte = le_byte(32'd1, byte_offset-40);
            44,45,46,47: qshell_record_byte = 0;
            default: qshell_record_byte = 8'(tag + byte_offset - 48);
        endcase
    endfunction

    task automatic add_frame(input int frame_bytes, input logic [31:0] tag);
        int beats;
        int valid_bytes;
        logic [63:0] keep;
        logic [511:0] data;
        beats = (frame_bytes + 63) / 64;
        for (int beat = 0; beat < beats; beat++) begin
            valid_bytes = beat == beats - 1 ? frame_bytes - beat*64 : 64;
            keep = '0;
            data = '0;
            for (int byte_index = 0; byte_index < 64; byte_index++) begin
                if (byte_index < valid_bytes) begin
                    keep[byte_index] = 1'b1;
                    data[byte_index*8 +: 8] =
                        qshell_record_byte(beat*64 + byte_index,
                                           frame_bytes, tag);
                end else begin
                    // Model the QShell formatter: only invalid tail bytes change.
                    data[byte_index*8 +: 8] = 8'hd7;
                end
            end
            // Packed TKEEP is full and pad bytes are zero, but beat count and
            // per-record TLAST are identical to the legacy output stream.
            packed_beats[total_beats] = '0;
            for (int byte_index = 0; byte_index < 64; byte_index++) begin
                packed_beats[total_beats][byte_index*8 +: 8] =
                    keep[byte_index] ? data[byte_index*8 +: 8] : 8'd0;
            end
            source_beats[total_beats] = data;
            source_keep[total_beats] = keep;
            packed_last[total_beats] = beat == beats - 1;
            total_beats++;
        end
        valid_record_bytes += frame_bytes;
    endtask

    task automatic wait_for_output(input int expected_beats);
        int cycles = 0;
        while (observed_beats < expected_beats && cycles < 30000) begin
            @(posedge aclk);
            cycles++;
        end
        if (observed_beats != expected_beats)
            $fatal(1, "timed out waiting for expected packed DMA output");
    endtask

    initial begin
        host_request.valid = 1'b0;
        host_request.data = '0;
        repeat (4) @(posedge aclk);
        aresetn = 1'b1;
        repeat (2) @(posedge aclk);

        // The large correction is first in return order, followed by distinct
        // 9-byte/731-byte payloads and a third small response. The remaining
        // large records force actual PMTU_HOST chunk boundaries through frames
        // and more than one 512-beat host FIFO fill/drain cycle.
        add_frame(LARGE_FRAME_BYTES, 32'hd1300000);
        add_frame(SMALL_FRAME_BYTES, 32'hd3000000);
        add_frame(LOOPBACK_FRAME_BYTES, 32'h10000000);
        for (int i = 0; i < 39; i++)
            add_frame(LARGE_FRAME_BYTES, 32'hd1300100 + i*4096);
        // A final 64-byte record leaves descriptor-final TKEEP full in both
        // modes, allowing per-record latency/credit comparison on the same
        // aggregate Coyote DMA geometry.
        add_frame(64, 32'h10000001);
        if (total_beats != 524 || valid_record_bytes != 31356)
            $fatal(1, "packed beat accounting for stress batch changed");

        // Load the QDMA prefetch tag used by the real C2H wrapper.
        @(negedge aclk);
        pfch_tag_valid = 1'b1;
        pfch_tag_qid = QDMA_WR_QUEUE_START_IDX;
        pfch_tag = 7'h21;
        @(posedge aclk);
        @(negedge aclk);
        pfch_tag_valid = 1'b0;

        output_beats = total_beats;
        if (SHORT_RETURN) begin
            // Truncate the first 731-byte response by one beat and assert its
            // TLAST early; following records still arrive on the same host
            // stream, but the aggregate Coyote descriptor remains one beat short.
            packed_last[LARGE_FRAME_BEATS-2] = 1'b1;
            for (int beat = LARGE_FRAME_BEATS-1; beat < total_beats-1; beat++) begin
                packed_beats[beat] = packed_beats[beat+1];
                source_beats[beat] = source_beats[beat+1];
                source_keep[beat] = source_keep[beat+1];
                packed_last[beat] = packed_last[beat+1];
            end
            output_beats = total_beats - 1;
        end
        producer_enable = 1'b1;
        host_request.data.dest = 0;
        host_request.data.len = total_beats * 64;
        host_request.data.last = 1'b1;
        host_request.valid = 1'b1;
        do @(posedge aclk); while (!host_request.ready);
        @(negedge aclk);
        host_request.valid = 1'b0;
        if (SHORT_RETURN) begin
            repeat (6000) @(posedge aclk);
            if (observed_beats != 8 * (PMTU_HOST/64) || descriptor_count != 8 ||
                dma_completion_count != 8 || produced_beats != total_beats - 1)
                $fatal(1, "short whole-beat response did not stall the final credit descriptor");
            $display("PASS: Coyote beat credits withheld completion on short aggregate RX");
            $finish;
        end

        wait_for_output(total_beats);
        repeat (2) @(posedge aclk);
        if (descriptor_count != (total_beats + (PMTU_HOST/64) - 1) /
                                (PMTU_HOST/64))
            $fatal(1, "Coyote PMTU chunk count mismatch: %0d", descriptor_count);
        if (produced_beats != total_beats || fifo_count != 0 ||
            dma_completion_count != descriptor_count) begin
            $display("produced=%0d expected=%0d fifo=%0d dma_done=%0d desc=%0d",
                     produced_beats, total_beats, fifo_count,
                     dma_completion_count, descriptor_count);
            $fatal(1, "packed host-return FIFO or QDMA completion count mismatch");
        end
        $display("PACKED_C2H_LATENCY mode=%0d beats=%0d valid_bytes=%0d cycles=%0d chunks=%0d",
                 PACKED_MODE, observed_beats, valid_record_bytes,
                 final_output_cycle - first_output_cycle + 1, descriptor_count);
        $display("PASS: Coyote credit/mux/QDMA preserved %0d reordered beats in %0d PMTU chunks", total_beats, descriptor_count);
        $finish;
    end
endmodule
