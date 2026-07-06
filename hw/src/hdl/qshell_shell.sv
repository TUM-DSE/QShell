`timescale 1ns / 1ps

module qshell_shell #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,

    input  logic [DATA_W-1:0] ingress_tdata,
    input  logic [KEEP_W-1:0] ingress_tkeep,
    input  logic              ingress_tlast,
    input  logic              ingress_tvalid,
    output logic              ingress_tready,

    output logic [DATA_W-1:0] egress_tdata,
    output logic [KEEP_W-1:0] egress_tkeep,
    output logic              egress_tlast,
    output logic              egress_tvalid,
    input  logic              egress_tready
);

    logic [DATA_W-1:0] routed_tdata;
    logic [KEEP_W-1:0] routed_tkeep;
    logic              routed_tlast;
    logic              routed_tvalid;
    logic              routed_tready;

    logic [DATA_W-1:0] service_tdata;
    logic [KEEP_W-1:0] service_tkeep;
    logic              service_tlast;
    logic              service_tvalid;
    logic              service_tready;

    qshell_round_router #(
        .DATA_W(DATA_W),
        .KEEP_W(KEEP_W)
    ) inst_router (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_tdata(ingress_tdata),
        .s_tkeep(ingress_tkeep),
        .s_tlast(ingress_tlast),
        .s_tvalid(ingress_tvalid),
        .s_tready(ingress_tready),
        .m_tdata(routed_tdata),
        .m_tkeep(routed_tkeep),
        .m_tlast(routed_tlast),
        .m_tvalid(routed_tvalid),
        .m_tready(routed_tready)
    );

    qshell_loopback_service #(
        .DATA_W(DATA_W),
        .KEEP_W(KEEP_W)
    ) inst_service_slot_0 (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_tdata(routed_tdata),
        .s_tkeep(routed_tkeep),
        .s_tlast(routed_tlast),
        .s_tvalid(routed_tvalid),
        .s_tready(routed_tready),
        .m_tdata(service_tdata),
        .m_tkeep(service_tkeep),
        .m_tlast(service_tlast),
        .m_tvalid(service_tvalid),
        .m_tready(service_tready)
    );

    qshell_correction_router #(
        .DATA_W(DATA_W),
        .KEEP_W(KEEP_W)
    ) inst_correction_router (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_tdata(service_tdata),
        .s_tkeep(service_tkeep),
        .s_tlast(service_tlast),
        .s_tvalid(service_tvalid),
        .s_tready(service_tready),
        .m_tdata(egress_tdata),
        .m_tkeep(egress_tkeep),
        .m_tlast(egress_tlast),
        .m_tvalid(egress_tvalid),
        .m_tready(egress_tready)
    );
endmodule
