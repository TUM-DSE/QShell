`timescale 1ns / 1ps

import lynxTypes::*;

// Resident QShell MVP service. It implements Coyote's complete external
// dynamic-service contract while deliberately leaving routing as identity.
module qshell_dynamic_service (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic aclk,
    input logic aresetn
);

    qshell_control_target inst_control_target (
        .s_axi_ctrl(s_axi_ctrl),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    for (genvar region = 0; region < N_REGIONS; region++) begin : gen_region
        qshell_round_router #(
            .DATA_W(AXI_DATA_BITS),
            .KEEP_W(AXI_DATA_BITS / 8)
        ) inst_ingress_passthrough (
            .aclk(aclk),
            .aresetn(aresetn),
            .s_tdata(s_axis_host_in[region].tdata),
            .s_tkeep(s_axis_host_in[region].tkeep),
            .s_tlast(s_axis_host_in[region].tlast),
            .s_tvalid(s_axis_host_in[region].tvalid),
            .s_tready(s_axis_host_in[region].tready),
            .m_tdata(m_axis_host_in[region].tdata),
            .m_tkeep(m_axis_host_in[region].tkeep),
            .m_tlast(m_axis_host_in[region].tlast),
            .m_tvalid(m_axis_host_in[region].tvalid),
            .m_tready(m_axis_host_in[region].tready)
        );

        qshell_correction_router #(
            .DATA_W(AXI_DATA_BITS),
            .KEEP_W(AXI_DATA_BITS / 8)
        ) inst_egress_passthrough (
            .aclk(aclk),
            .aresetn(aresetn),
            .s_tdata(s_axis_host_out[region].tdata),
            .s_tkeep(s_axis_host_out[region].tkeep),
            .s_tlast(s_axis_host_out[region].tlast),
            .s_tvalid(s_axis_host_out[region].tvalid),
            .s_tready(s_axis_host_out[region].tready),
            .m_tdata(m_axis_host_out[region].tdata),
            .m_tkeep(m_axis_host_out[region].tkeep),
            .m_tlast(m_axis_host_out[region].tlast),
            .m_tvalid(m_axis_host_out[region].tvalid),
            .m_tready(m_axis_host_out[region].tready)
        );
    end

endmodule
