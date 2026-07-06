`timescale 1ns / 1ps

module qshell_round_router #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,

    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,

    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready
);

    // Milestone router: a single static route to service slot 0. Later versions
    // will use context/round IDs and commit pending bindings on end-of-round.
    assign m_tdata = s_tdata;
    assign m_tkeep = s_tkeep;
    assign m_tlast = s_tlast;
    assign m_tvalid = s_tvalid;
    assign s_tready = m_tready;
endmodule
