/**
 * QShell Coyote vFPGA top.
 *
 * The first QShell FPGA image is a static bring-up shell with one loopback
 * service slot. It exercises the QShell FPGA-side stream ABI without depending
 * on any real decoder implementation such as Helios.
 */

import lynxTypes::*;

qshell_coyote_wrapper inst_qshell (
    .axis_in(axis_host_recv[0]),
    .axis_out(axis_host_send[0]),
    .aclk(aclk),
    .aresetn(aresetn)
);

// Card/HBM streams are disabled for this milestone. Guard the tie-off so the
// same top remains safe if EN_MEM is enabled for later experiments.
`ifdef EN_MEM
always_comb begin
    axis_card_send[0].tie_off_m();
    axis_card_recv[0].tready = 1'b1;
end
`endif

// Tie off unused Coyote interfaces.
always_comb notify.tie_off_m();
always_comb sq_rd.tie_off_m();
always_comb sq_wr.tie_off_m();
always_comb cq_rd.tie_off_s();
always_comb cq_wr.tie_off_s();
always_comb axi_ctrl.tie_off_s();
