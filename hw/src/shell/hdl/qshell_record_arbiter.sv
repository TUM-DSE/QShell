`timescale 1ns / 1ps

// Two-input AXI-stream arbiter that changes ownership only between records.
// Simultaneous records alternate priority so either input waits for at most one
// record from the other input.
module qshell_record_arbiter #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic [DATA_W-1:0] s_host_tdata,
    input  logic [KEEP_W-1:0] s_host_tkeep,
    input  logic              s_host_tlast,
    input  logic              s_host_tvalid,
    output logic              s_host_tready,
    input  logic [DATA_W-1:0] s_peer_tdata,
    input  logic [KEEP_W-1:0] s_peer_tkeep,
    input  logic              s_peer_tlast,
    input  logic              s_peer_tvalid,
    output logic              s_peer_tready,
    input  logic              s_peer_abort,
    output logic              m_abort,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready
);
    logic owner_active;
    logic owner_peer;
    logic prefer_peer;
    logic selected_peer;

    always_comb begin
        selected_peer = owner_active ? owner_peer :
            (s_peer_tvalid && (!s_host_tvalid || prefer_peer));
        s_host_tready = 1'b0;
        s_peer_tready = 1'b0;
        m_tdata = '0;
        m_tkeep = '0;
        m_tlast = 1'b0;
        m_tvalid = 1'b0;
        m_abort = s_peer_abort && owner_active && owner_peer;

        if (!flush && !m_abort) begin
            if (selected_peer) begin
                m_tdata = s_peer_tdata;
                m_tkeep = s_peer_tkeep;
                m_tlast = s_peer_tlast;
                m_tvalid = s_peer_tvalid;
                s_peer_tready = m_tready;
            end else begin
                m_tdata = s_host_tdata;
                m_tkeep = s_host_tkeep;
                m_tlast = s_host_tlast;
                m_tvalid = s_host_tvalid;
                s_host_tready = m_tready;
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush || (s_peer_abort && owner_active && owner_peer)) begin
            owner_active <= 1'b0;
            owner_peer <= 1'b0;
            prefer_peer <= 1'b1;
        end else if (!owner_active) begin
            if (m_tvalid) begin
                owner_peer <= selected_peer;
                owner_active <= !(m_tready && m_tlast);
                if (m_tready && m_tlast)
                    prefer_peer <= !selected_peer;
            end
        end else if (m_tvalid && m_tready && m_tlast) begin
            owner_active <= 1'b0;
            prefer_peer <= !owner_peer;
        end
    end
endmodule
