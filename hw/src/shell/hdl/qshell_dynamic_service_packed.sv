`timescale 1ns / 1ps

import lynxTypes::*;

// Static opt-in image entry point for the packed host-replay return path.
// The unparameterized qshell_dynamic_service remains the default legacy image.
module qshell_dynamic_service_packed (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_dynamic_service #(
        .PACKED_HOST_RETURN_CAPABLE(1'b1)
    ) inst_dynamic_service (
        .s_axi_ctrl(s_axi_ctrl),
        .s_axis_host_in(s_axis_host_in),
        .m_axis_host_in(m_axis_host_in),
        .s_axis_host_out(s_axis_host_out),
        .m_axis_host_out(m_axis_host_out),
        .s_slot_decoupled(s_slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );
endmodule

module qshell_dynamic_service_packed_fifo (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    input logic aclk,
    input logic aresetn
);
    qshell_dynamic_service #(
        .PACKED_HOST_RETURN_CAPABLE(1'b1),
        .SLOT_TRACE_ENABLE(1'b1),
        .SLOT_TRACE_FIFO(1'b1)
    ) inst_dynamic_service (
        .s_axi_ctrl(s_axi_ctrl),
        .s_axis_host_in(s_axis_host_in),
        .m_axis_host_in(m_axis_host_in),
        .s_axis_host_out(s_axis_host_out),
        .m_axis_host_out(m_axis_host_out),
        .s_slot_decoupled(s_slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );
endmodule
