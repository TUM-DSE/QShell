`timescale 1ns / 1ps

import lynxTypes::*;

module tb;
    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    always #5 aclk = ~aclk;

    AXI4L s_axi(aclk, aresetn);
    AXI4L m_axi(aclk, aresetn);
    logic allow_aw = 1'b0;
    logic allow_w = 1'b0;
    logic allow_ar = 1'b0;
    logic [63:0] m_araddr_seen;
    logic [63:0] m_awaddr_seen;
    logic [63:0] m_wdata_seen;
    logic [7:0] m_wstrb_seen;
    logic [1:0] bresp_source = 2'b00;
    logic bvalid_source = 1'b0;
    logic [63:0] rdata_source = '0;
    logic [1:0] rresp_source = 2'b00;
    logic rvalid_source = 1'b0;
    int aw_count = 0;
    int w_count = 0;
    int ar_count = 0;

    assign m_axi.awready = allow_aw;
    assign m_axi.wready = allow_w;
    assign m_axi.arready = allow_ar;
    assign m_axi.bvalid = bvalid_source;
    assign m_axi.bresp = bresp_source;
    assign m_axi.rvalid = rvalid_source;
    assign m_axi.rdata = rdata_source;
    assign m_axi.rresp = rresp_source;

    axil_reg dut (
        .aclk(aclk), .aresetn(aresetn), .s_axi(s_axi), .m_axi(m_axi)
    );

    always @(posedge aclk) begin
        if (!aresetn) begin
            aw_count <= 0;
            w_count <= 0;
            ar_count <= 0;
        end else begin
            if (m_axi.awvalid && m_axi.awready) begin
                m_awaddr_seen <= m_axi.awaddr;
                aw_count <= aw_count + 1;
            end
            if (m_axi.wvalid && m_axi.wready) begin
                m_wdata_seen <= m_axi.wdata;
                m_wstrb_seen <= m_axi.wstrb;
                w_count <= w_count + 1;
            end
            if (m_axi.arvalid && m_axi.arready) begin
                m_araddr_seen <= m_axi.araddr;
                ar_count <= ar_count + 1;
            end
        end
    end

    task automatic send_aw(input logic [63:0] addr);
        @(negedge aclk);
        s_axi.awaddr = addr;
        s_axi.awprot = 3'b101;
        s_axi.awvalid = 1'b1;
        do @(posedge aclk); while (!s_axi.awready);
        @(negedge aclk);
        s_axi.awvalid = 1'b0;
    endtask

    task automatic send_w(input logic [63:0] data, input logic [7:0] strb);
        @(negedge aclk);
        s_axi.wdata = data;
        s_axi.wstrb = strb;
        s_axi.wvalid = 1'b1;
        do @(posedge aclk); while (!s_axi.wready);
        @(negedge aclk);
        s_axi.wvalid = 1'b0;
    endtask

    task automatic send_ar(input logic [63:0] addr);
        @(negedge aclk);
        s_axi.araddr = addr;
        s_axi.arprot = 3'b010;
        s_axi.arvalid = 1'b1;
        do @(posedge aclk); while (!s_axi.arready);
        @(negedge aclk);
        s_axi.arvalid = 1'b0;
    endtask

    task automatic return_b(input logic [1:0] resp);
        @(negedge aclk);
        bresp_source = resp;
        bvalid_source = 1'b1;
        do @(posedge aclk); while (!m_axi.bready);
        @(negedge aclk);
        bvalid_source = 1'b0;
        repeat (3) begin
            if (!s_axi.bvalid || s_axi.bresp !== resp)
                $fatal(1, "B response was not held stable under upstream stall");
            @(negedge aclk);
        end
        s_axi.bready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        s_axi.bready = 1'b0;
        if (s_axi.bvalid) $fatal(1, "B response repeated after handshake");
    endtask

    task automatic return_r(input logic [63:0] data, input logic [1:0] resp);
        @(negedge aclk);
        rdata_source = data;
        rresp_source = resp;
        rvalid_source = 1'b1;
        do @(posedge aclk); while (!m_axi.rready);
        @(negedge aclk);
        rvalid_source = 1'b0;
        repeat (3) begin
            if (!s_axi.rvalid || s_axi.rdata !== data || s_axi.rresp !== resp)
                $fatal(1, "R response was not held stable under upstream stall");
            @(negedge aclk);
        end
        s_axi.rready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        s_axi.rready = 1'b0;
        if (s_axi.rvalid) $fatal(1, "R response repeated after handshake");
    endtask

    initial begin
        s_axi.tie_off_m();
        // Reset while an AW is buffered but W has not arrived. The stage must
        // discard the in-flight request and must not emit a phantom response.
        repeat (3) @(negedge aclk);
        aresetn = 1'b1;
        repeat (3) @(negedge aclk);
        fork
            send_aw(64'hdead_0000_0000_0008);
        join
        repeat (2) @(negedge aclk);
        aresetn = 1'b0;
        repeat (3) @(negedge aclk);
        if (m_axi.awvalid || m_axi.wvalid || m_axi.arvalid || s_axi.bvalid || s_axi.rvalid)
            $fatal(1, "reset did not clear buffered channel state");
        aresetn = 1'b1;
        repeat (3) @(negedge aclk);

        // AW and W are independent: AW-first, with downstream AW blocked while
        // W can move, then the reverse downstream order.
        fork
            send_aw(64'h100);
            send_w(64'h1122_3344_5566_7788, 8'hf3);
        join
        repeat (2) @(negedge aclk);
        if (!m_axi.awvalid || !m_axi.wvalid || m_axi.awaddr !== 64'h100 ||
            m_axi.wdata !== 64'h1122_3344_5566_7788 || m_axi.wstrb !== 8'hf3)
            $fatal(1, "buffer did not retain independent AW/W payloads");
        allow_w = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        allow_w = 1'b0;
        if (!m_axi.awvalid || aw_count != 0 || w_count != 1)
            $fatal(1, "W handshake incorrectly consumed independent AW");
        allow_aw = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        allow_aw = 1'b0;
        if (m_awaddr_seen !== 64'h100 || m_wdata_seen !== 64'h1122_3344_5566_7788 ||
            m_wstrb_seen !== 8'hf3)
            $fatal(1, "AW/W payload changed while independently stalled");
        return_b(2'b10);

        // W-first ordering; address/data pairing and response are preserved.
        send_w(64'h8877_6655_4433_2211, 8'h5a);
        send_aw(64'h108);
        allow_aw = 1'b1;
        allow_w = 1'b1;
        do @(posedge aclk); while (!(m_axi.awvalid && m_axi.wvalid));
        @(negedge aclk);
        allow_aw = 1'b0;
        allow_w = 1'b0;
        if (m_awaddr_seen !== 64'h108 || m_wdata_seen !== 64'h8877_6655_4433_2211 ||
            m_wstrb_seen !== 8'h5a)
            $fatal(1, "W-first transfer payload mismatch");
        return_b(2'b00);

        // A read may progress concurrently with a stalled write response.
        allow_aw = 1'b1;
        allow_w = 1'b1;
        fork
            send_aw(64'h110);
            send_w(64'habcdef0123456789, 8'hff);
            send_ar(64'h208);
        join
        allow_aw = 1'b0;
        allow_w = 1'b0;
        if (ar_count != 0 || !m_axi.arvalid || m_axi.araddr !== 64'h208)
            $fatal(1, "AR was not independently buffered");
        allow_ar = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        allow_ar = 1'b0;
        if (m_araddr_seen !== 64'h208) $fatal(1, "AR address changed");
        fork
            return_b(2'b00);
            return_r(64'hfeed_cafe_0123_4567, 2'b10);
        join

        // Accepted requests outstanding across reset must not reappear.
        allow_aw = 1'b0;
        send_aw(64'h300);
        repeat (2) @(negedge aclk);
        aresetn = 1'b0;
        repeat (3) @(negedge aclk);
        aresetn = 1'b1;
        repeat (3) @(negedge aclk);
        if (m_axi.awvalid || s_axi.bvalid || s_axi.rvalid)
            $fatal(1, "pre-reset AW reappeared after reset release");

        $display("PASS actual Coyote AXI-Lite register slice protocol");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "AXI-Lite register slice test timed out");
    end
endmodule
