`timescale 1ns / 1ps

module tb;
    localparam int DATA_W = 512;
    localparam int KEEP_W = DATA_W / 8;

`include "qshell_abi_generated.svh"

    logic aclk = 1'b0;
    logic aresetn = 1'b0;
    logic [DATA_W-1:0] s_tdata;
    logic [KEEP_W-1:0] s_tkeep;
    logic s_tlast;
    logic s_tvalid;
    logic s_tready;
    logic [DATA_W-1:0] m_tdata;
    logic [KEEP_W-1:0] m_tkeep;
    logic m_tlast;
    logic m_tvalid;
    logic m_tready;

    qshell_loopback_service dut (.*);

    always #2 aclk = ~aclk;

    task automatic send_beat(
        input logic [DATA_W-1:0] data,
        input logic [KEEP_W-1:0] keep,
        input logic last
    );
        @(negedge aclk);
        s_tdata = data;
        s_tkeep = keep;
        s_tlast = last;
        s_tvalid = 1'b1;
        do @(posedge aclk); while (!s_tready);
        @(negedge aclk);
        s_tvalid = 1'b0;
    endtask

    task automatic accept_output;
        @(negedge aclk);
        m_tready = 1'b1;
        @(posedge aclk);
        @(negedge aclk);
        m_tready = 1'b0;
    endtask

    logic [DATA_W-1:0] first;
    logic [DATA_W-1:0] continuation;
    logic [DATA_W-1:0] held;

    initial begin
        s_tdata = '0;
        s_tkeep = '0;
        s_tlast = 1'b0;
        s_tvalid = 1'b0;
        m_tready = 1'b0;
        first = '0;
        continuation = '0;

        repeat (3) @(posedge aclk);
        @(negedge aclk);
        aresetn = 1'b1;

        first[QSHELL_MAGIC_LSB +: QSHELL_MAGIC_W] = QSHELL_MAGIC;
        first[QSHELL_ABI_VERSION_LSB +: QSHELL_ABI_VERSION_W] =
            QSHELL_ABI_VERSION;
        first[QSHELL_RECORD_CLASS_LSB +: QSHELL_RECORD_CLASS_W] =
            QSHELL_CLASS_SYNDROME;
        first[QSHELL_FLAGS_LSB +: QSHELL_FLAGS_W] = QSHELL_FLAG_END_OF_ROUND;
        first[QSHELL_HEADER_BYTES_LSB +: QSHELL_HEADER_BYTES_W] =
            QSHELL_HEADER_BYTES;
        first[QSHELL_RESERVED_LSB +: QSHELL_RESERVED_W] = '0;
        first[QSHELL_PAYLOAD_BYTES_LSB +: QSHELL_PAYLOAD_BYTES_W] = 32'd80;
        first[QSHELL_CONTEXT_ID_LSB +: QSHELL_CONTEXT_ID_W] = 32'd4660;
        first[QSHELL_ROUND_ID_LSB +: QSHELL_ROUND_ID_W] = 32'd1;
        first[QSHELL_SCHEMA_ID_LSB +: QSHELL_SCHEMA_ID_W] =
            QSHELL_SCHEMA_OPAQUE_LOOPBACK;
        first[QSHELL_SOURCE_ENDPOINT_ID_LSB +: QSHELL_SOURCE_ENDPOINT_ID_W] =
            32'h8000_0001;
        first[
            QSHELL_DESTINATION_ENDPOINT_ID_LSB +:
                QSHELL_DESTINATION_ENDPOINT_ID_W
        ] = 32'd20;
        first[QSHELL_ROUTE_CAPABILITY_ID_LSB +: QSHELL_ROUTE_CAPABILITY_ID_W] =
            32'd1;
        first[QSHELL_ROUTE_VERSION_LSB +: QSHELL_ROUTE_VERSION_W] = 32'd1;
        first[QSHELL_RECORD_SEQUENCE_LSB +: QSHELL_RECORD_SEQUENCE_W] =
            32'hffff_ffff;
        first[511:384] = 128'hffeeddccbbaa99887766554433221100;

        send_beat(first, '1, 1'b0);
        wait (m_tvalid);
        assert (m_tdata[QSHELL_RECORD_CLASS_LSB +: QSHELL_RECORD_CLASS_W] ==
            QSHELL_CLASS_CORRECTION);
        assert (m_tdata[QSHELL_FLAGS_LSB +: QSHELL_FLAGS_W] ==
            QSHELL_FLAG_END_OF_ROUND);
        assert (m_tdata[QSHELL_HEADER_BYTES_LSB +: QSHELL_HEADER_BYTES_W] ==
            QSHELL_HEADER_BYTES);
        assert (m_tdata[QSHELL_RESERVED_LSB +: QSHELL_RESERVED_W] == 0);
        assert (m_tdata[QSHELL_SCHEMA_ID_LSB +: QSHELL_SCHEMA_ID_W] ==
            QSHELL_SCHEMA_OPAQUE_LOOPBACK);
        assert (m_tdata[QSHELL_SOURCE_ENDPOINT_ID_LSB +:
            QSHELL_SOURCE_ENDPOINT_ID_W] == 32'd20);
        assert (m_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +:
            QSHELL_DESTINATION_ENDPOINT_ID_W] == 32'h8000_0001);
        assert (m_tdata[QSHELL_RECORD_SEQUENCE_LSB +:
            QSHELL_RECORD_SEQUENCE_W] == 0);
        assert (m_tdata[QSHELL_ROUTE_VERSION_LSB +: QSHELL_ROUTE_VERSION_W] ==
            32'd1);
        assert (m_tdata[511:384] == first[511:384]);
        assert (m_tkeep == '1);
        assert (!m_tlast);

        held = m_tdata;
        repeat (3) begin
            @(posedge aclk);
            assert (m_tvalid && m_tdata == held && m_tkeep == '1 && !m_tlast);
        end
        accept_output();

        continuation = 512'h0123456789abcdef;
        send_beat(continuation, 64'h0000_0000_0000_ffff, 1'b1);
        wait (m_tvalid);
        assert (m_tdata == continuation);
        assert (m_tkeep == 64'h0000_0000_0000_ffff);
        assert (m_tlast);
        accept_output();

        // The beat after TLAST is a new first beat and must be transformed.
        first[QSHELL_PAYLOAD_BYTES_LSB +: QSHELL_PAYLOAD_BYTES_W] = 32'd4;
        first[QSHELL_RECORD_SEQUENCE_LSB +: QSHELL_RECORD_SEQUENCE_W] = 32'd9;
        send_beat(first, 64'h000f_ffff_ffff_ffff, 1'b1);
        wait (m_tvalid);
        assert (m_tdata[QSHELL_RECORD_CLASS_LSB +: QSHELL_RECORD_CLASS_W] ==
            QSHELL_CLASS_CORRECTION);
        assert (m_tdata[QSHELL_SOURCE_ENDPOINT_ID_LSB +:
            QSHELL_SOURCE_ENDPOINT_ID_W] == 32'd20);
        assert (m_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +:
            QSHELL_DESTINATION_ENDPOINT_ID_W] == 32'h8000_0001);
        assert (m_tdata[QSHELL_RECORD_SEQUENCE_LSB +:
            QSHELL_RECORD_SEQUENCE_W] == 0);
        assert (m_tlast);
        accept_output();

        $display("qshell_loopback_service_tb: PASS");
        $finish;
    end

    initial begin
        #2000;
        $fatal(1, "qshell_loopback_service_tb timed out");
    end
endmodule

`include "qshell_loopback_service.sv"
