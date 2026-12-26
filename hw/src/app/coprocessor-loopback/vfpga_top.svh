// Stable loopback seed for a shell that exposes one logical co-processor role.
// The loopback data path remains independent of that optional role.

import lynxTypes::*;

qshell_service_slot_0 #(
    .DATA_W(AXI_DATA_BITS),
    .KEEP_W(AXI_DATA_BITS / 8)
) inst_loopback (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_tdata(axis_host_recv[0].tdata),
    .s_tkeep(axis_host_recv[0].tkeep),
    .s_tlast(axis_host_recv[0].tlast),
    .s_tvalid(axis_host_recv[0].tvalid),
    .s_tready(axis_host_recv[0].tready),
    .m_tdata(axis_host_send[0].tdata),
    .m_tkeep(axis_host_send[0].tkeep),
    .m_tlast(axis_host_send[0].tlast),
    .m_tvalid(axis_host_send[0].tvalid),
    .m_tready(axis_host_send[0].tready)
);

assign axis_host_send[0].tid = '0;

// The loopback uses only host stream 0. All other Coyote application
// interfaces are terminated locally and do not become service control/MMIO.
always_comb notify.tie_off_m();
always_comb sq_rd.tie_off_m();
always_comb sq_wr.tie_off_m();
always_comb cq_rd.tie_off_s();
always_comb cq_wr.tie_off_s();
always_comb axi_ctrl.tie_off_s();

`ifdef EN_MEM
for (genvar card = 0; card < N_CARD_AXI; card++) begin : gen_tie_off_card
    always_comb begin
        axis_card_send[card].tie_off_m();
        axis_card_recv[card].tready = 1'b1;
    end
end
`endif

`ifdef EN_RDMA
always_comb rq_rd.tie_off_s();
for (genvar rdma = 0; rdma < N_RDMA_AXI; rdma++) begin : gen_tie_off_rdma
    always_comb begin
        axis_rreq_send[rdma].tie_off_m();
        axis_rreq_recv[rdma].tready = 1'b1;
        axis_rrsp_send[rdma].tie_off_m();
        axis_rrsp_recv[rdma].tready = 1'b1;
    end
end
`endif

`ifdef EN_NET
always_comb rq_wr.tie_off_s();
`endif

`ifdef EN_TCP
for (genvar tcp = 0; tcp < N_TCP_AXI; tcp++) begin : gen_tie_off_tcp
    always_comb begin
        axis_tcp_send[tcp].tie_off_m();
        axis_tcp_recv[tcp].tready = 1'b1;
    end
end
`endif

`ifdef EN_SNIFFER
always_comb begin
    axis_rx_sniffer.tready = 1'b1;
    axis_tx_sniffer.tready = 1'b1;
    filter_config.tie_off_m();
end
`endif

// This seed does not use the logical co-processor role. Keep every application
// output inactive while allowing provider-to-application packets to drain.
always_comb begin
    axis_coprocessor_send[0].tie_off_m();
    axis_coprocessor_recv[0].tready = 1'b1;
    s_axi_coprocessor_mmio[0].tie_off_s();
    // No readout record stream: the provider's record input stays inactive.
    coprocessor_record_valid = 1'b0;
    coprocessor_record_data = '0;
    coprocessor_record_address = '0;
end
