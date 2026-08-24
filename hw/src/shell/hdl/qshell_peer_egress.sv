`timescale 1ns / 1ps

// Sends applied records to the physical peer bound to their validated
// destination endpoint. Other records retain the host/debug return path.
module qshell_peer_egress #(
    parameter logic [31:0] ENDPOINT_ID = 32'h8000_0001,
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic              link_up,
    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,
    output logic [DATA_W-1:0] m_host_tdata,
    output logic [KEEP_W-1:0] m_host_tkeep,
    output logic              m_host_tlast,
    output logic              m_host_tvalid,
    input  logic              m_host_tready,
    output logic [DATA_W-1:0] m_peer_tdata,
    output logic [KEEP_W-1:0] m_peer_tkeep,
    output logic              m_peer_tlast,
    output logic              m_peer_tvalid,
    input  logic              m_peer_tready
);
    `include "qshell_abi_generated.svh"

    logic destination_active;
    logic destination_peer;
    logic selected_peer;

    always_comb begin
        selected_peer = destination_active ? destination_peer :
            (s_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] == ENDPOINT_ID);

        m_host_tdata = s_tdata;
        m_host_tkeep = s_tkeep;
        m_host_tlast = s_tlast;
        m_host_tvalid = !flush && s_tvalid && !selected_peer;
        m_peer_tdata = s_tdata;
        m_peer_tkeep = s_tkeep;
        m_peer_tlast = s_tlast;
        m_peer_tvalid = !flush && s_tvalid && selected_peer;
        s_tready = !flush &&
            (selected_peer ? (link_up && m_peer_tready) : m_host_tready);
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            destination_active <= 1'b0;
            destination_peer <= 1'b0;
        end else if (!destination_active) begin
            if (s_tvalid) begin
                destination_peer <= selected_peer;
                destination_active <= !(s_tready && s_tlast);
            end
        end else if (s_tvalid && s_tready && s_tlast) begin
            destination_active <= 1'b0;
        end
    end

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell peer egress requires a 512-bit canonical stream");
        if (ENDPOINT_ID == 0)
            $fatal(1, "QShell peer endpoint ID zero is reserved");
    end
endmodule
