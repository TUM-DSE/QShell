// Stable application fixture used only while building the reusable V80 static
// checkpoint. It deliberately has no dependency on resident QShell RTL.

import lynxTypes::*;

assign axis_host_send[0].tdata = axis_host_recv[0].tdata;
assign axis_host_send[0].tkeep = axis_host_recv[0].tkeep;
assign axis_host_send[0].tlast = axis_host_recv[0].tlast;
assign axis_host_send[0].tvalid = axis_host_recv[0].tvalid;
assign axis_host_send[0].tid = '0;
assign axis_host_recv[0].tready = axis_host_send[0].tready;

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

for (genvar copro = 0; copro < N_COPROCESSOR_PORTS; copro++) begin : gen_tie_off_coprocessor
    always_comb begin
        axis_coprocessor_send[copro].tie_off_m();
        axis_coprocessor_recv[copro].tready = 1'b1;
        s_axi_coprocessor_mmio[copro].tie_off_s();
    end
end
