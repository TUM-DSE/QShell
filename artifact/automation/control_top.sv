`timescale 1ns / 1ps

import lynxTypes::*;

// The resident QShell service with its AXI-Lite control port exposed as plain
// signals, so that a C++ host can drive it. Decoder streams stay idle.
module control_top (
    input  logic        aclk,
    input  logic        aresetn,
    input  logic [63:0] awaddr,
    input  logic        awvalid,
    output logic        awready,
    input  logic [63:0] wdata,
    input  logic [7:0]  wstrb,
    input  logic        wvalid,
    output logic        wready,
    output logic [1:0]  bresp,
    output logic        bvalid,
    input  logic        bready,
    input  logic [63:0] araddr,
    input  logic        arvalid,
    output logic        arready,
    output logic [63:0] rdata,
    output logic [1:0]  rresp,
    output logic        rvalid,
    input  logic        rready,
    // Mailbox state of the control target (0 idle, 2 response ready).
    output logic [4:0]  control_state
);
    AXI4L control(aclk, aresetn);
    AXI4S axis_host_in_shell[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_in_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_user[N_REGIONS](aclk, aresetn);
    AXI4S axis_host_out_shell[N_REGIONS](aclk, aresetn);

    assign control.awaddr = awaddr;
    assign control.awprot = 3'b000;
    assign control.awqos = '0;
    assign control.awregion = '0;
    assign control.awvalid = awvalid;
    assign awready = control.awready;
    assign control.wdata = wdata;
    assign control.wstrb = wstrb;
    assign control.wvalid = wvalid;
    assign wready = control.wready;
    assign bresp = control.bresp;
    assign bvalid = control.bvalid;
    assign control.bready = bready;
    assign control.araddr = araddr;
    assign control.arprot = 3'b000;
    assign control.arqos = '0;
    assign control.arregion = '0;
    assign control.arvalid = arvalid;
    assign arready = control.arready;
    assign rdata = control.rdata;
    assign rresp = control.rresp;
    assign rvalid = control.rvalid;
    assign control.rready = rready;

    for (genvar region = 0; region < N_REGIONS; region++) begin : g_idle
        assign axis_host_in_shell[region].tdata = '0;
        assign axis_host_in_shell[region].tkeep = '0;
        assign axis_host_in_shell[region].tlast = 1'b0;
        assign axis_host_in_shell[region].tvalid = 1'b0;
        assign axis_host_in_user[region].tready = 1'b1;
        assign axis_host_out_user[region].tdata = '0;
        assign axis_host_out_user[region].tkeep = '0;
        assign axis_host_out_user[region].tlast = 1'b0;
        assign axis_host_out_user[region].tvalid = 1'b0;
        assign axis_host_out_shell[region].tready = 1'b1;
    end

    assign control_state = dut.inst_control_target.state;

    qshell_dynamic_service dut (
        .s_axi_ctrl(control),
        .s_axis_host_in(axis_host_in_shell),
        .m_axis_host_in(axis_host_in_user),
        .s_axis_host_out(axis_host_out_user),
        .m_axis_host_out(axis_host_out_shell),
        .s_slot_decoupled('0),
        .aclk(aclk),
        .aresetn(aresetn)
    );
endmodule
