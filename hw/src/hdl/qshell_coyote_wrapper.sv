`timescale 1ns / 1ps

import lynxTypes::*;

module qshell_coyote_wrapper (
    AXI4SR.s axis_in,
    AXI4SR.m axis_out,
    input logic aclk,
    input logic aresetn
);

    localparam int AXIS_DATA_W = $bits(axis_in.tdata);
    localparam int AXIS_KEEP_W = $bits(axis_in.tkeep);

    qshell_shell #(
        .DATA_W(AXIS_DATA_W),
        .KEEP_W(AXIS_KEEP_W)
    ) inst_shell (
        .aclk(aclk),
        .aresetn(aresetn),
        .ingress_tdata(axis_in.tdata),
        .ingress_tkeep(axis_in.tkeep),
        .ingress_tlast(axis_in.tlast),
        .ingress_tvalid(axis_in.tvalid),
        .ingress_tready(axis_in.tready),
        .egress_tdata(axis_out.tdata),
        .egress_tkeep(axis_out.tkeep),
        .egress_tlast(axis_out.tlast),
        .egress_tvalid(axis_out.tvalid),
        .egress_tready(axis_out.tready)
    );

    assign axis_out.tid = '0;
endmodule
