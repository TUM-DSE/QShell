module tb(
 input logic nclk,qclk,nreset,qreset,
 input logic [511:0] nd,qd,
 input logic [63:0] nk,qk,
 input logic nl,ql,nv,qv,
 output logic nr,qr,
 output logic [511:0] nod,qod,
 output logic [63:0] nok,qok,
 output logic nol,qol,nov,qov
);
`include "graph.svh"
logic fast_reset,slow_clk,slow_reset;
microblossom_qshell_clock_div2 native_clock(.aclk(nclk),.aresetn(nreset),.fast_aresetn(fast_reset),.slow_clk(slow_clk),.slow_aresetn(slow_reset));
microblossom_qshell_core #(.GRAPH_ID(GRAPH_ID)) native_path(
 .aclk(nclk),.slow_clk(slow_clk),.aresetn(fast_reset),.slow_aresetn(slow_reset),
 .s_axis_tdata(nd),.s_axis_tkeep(nk),.s_axis_tid(6'b0),.s_axis_tlast(nl),.s_axis_tvalid(nv),.s_axis_tready(nr),
 .m_axis_tdata(nod),.m_axis_tkeep(nok),.m_axis_tid(),.m_axis_tlast(nol),.m_axis_tvalid(nov),.m_axis_tready(1'b1));
microblossom_qshell_application #(.GRAPH_ID(GRAPH_ID)) qshell_path(
 .aclk(qclk),.aresetn(qreset),
 .s_axis_tdata(qd),.s_axis_tkeep(qk),.s_axis_tid(6'b0),.s_axis_tlast(ql),.s_axis_tvalid(qv),.s_axis_tready(qr),
 .m_axis_tdata(qod),.m_axis_tkeep(qok),.m_axis_tid(),.m_axis_tlast(qol),.m_axis_tvalid(qov),.m_axis_tready(1'b1));
endmodule
