module tb(
 input logic clk, resetn, selected,
 input logic [15:0] awaddr, araddr,
 input logic [31:0] wdata,
 input logic awvalid,wvalid,arvalid,
 output logic awready,wready,arready,bvalid,rvalid,
 output logic [1:0] bresp,rresp,
 output logic [31:0] rdata,
 input logic [511:0] in_data,
 input logic [63:0] in_keep,
 input logic in_last,in_valid,
 output logic in_ready,
 output logic [511:0] out_data,
 output logic [63:0] out_keep,
 output logic out_last,out_valid,
 output logic available,healthy,fault
);
logic [511:0] request_data,response_data;
logic [63:0] request_keep,response_keep;
logic [5:0] request_id,response_id;
logic request_last,request_valid,request_ready,response_last,response_valid,response_ready;
logic [11:0] m_awaddr,m_araddr;
logic [2:0] m_awprot,m_arprot;
logic [63:0] m_wdata,m_rdata;
logic [7:0] m_wstrb;
logic m_awvalid,m_awready,m_wvalid,m_wready,m_bvalid,m_bready,m_arvalid,m_arready,m_rvalid,m_rready;
logic [1:0] m_bresp,m_rresp;
r5_packet_queue_provider provider(
 .aclk(clk),.aresetn(resetn),
 .provider_selected(selected),.provider_quiesce(1'b0),.provider_abort(1'b0),.management_recover(1'b0),.active_generation(selected?32'd1:32'd0),
 .provider_available(available),.provider_healthy(healthy),.provider_idle(),.provider_fault(fault),.endpoint_generation(),
 .firmware_runtime_abi(),.firmware_abi_id(),.firmware_image_identity(),
 .s_axi_awaddr(awaddr),.s_axi_awprot(3'b0),.s_axi_awvalid(awvalid),.s_axi_awready(awready),
 .s_axi_wdata(wdata),.s_axi_wstrb(4'hf),.s_axi_wvalid(wvalid),.s_axi_wready(wready),
 .s_axi_bresp(bresp),.s_axi_bvalid(bvalid),.s_axi_bready(1'b1),
 .s_axi_araddr(araddr),.s_axi_arprot(3'b0),.s_axi_arvalid(arvalid),.s_axi_arready(arready),
 .s_axi_rdata(rdata),.s_axi_rresp(rresp),.s_axi_rvalid(rvalid),.s_axi_rready(1'b1),
 .s_axis_request_tdata(request_data),.s_axis_request_tkeep(request_keep),.s_axis_request_tid(request_id),
 .s_axis_request_tlast(request_last),.s_axis_request_tvalid(request_valid),.s_axis_request_tready(request_ready),.s_axis_request_generation(32'd1),
 .m_axis_response_tdata(response_data),.m_axis_response_tkeep(response_keep),.m_axis_response_tid(response_id),
 .m_axis_response_tlast(response_last),.m_axis_response_tvalid(response_valid),.m_axis_response_tready(response_ready),.m_axis_response_generation(),
 .provider_mmio_generation(),
 .provider_mmio_awaddr(m_awaddr),.provider_mmio_awprot(m_awprot),.provider_mmio_awvalid(m_awvalid),.provider_mmio_awready(m_awready),
 .provider_mmio_wdata(m_wdata),.provider_mmio_wstrb(m_wstrb),.provider_mmio_wvalid(m_wvalid),.provider_mmio_wready(m_wready),
 .provider_mmio_bresp(m_bresp),.provider_mmio_bvalid(m_bvalid),.provider_mmio_bready(m_bready),
 .provider_mmio_araddr(m_araddr),.provider_mmio_arprot(m_arprot),.provider_mmio_arvalid(m_arvalid),.provider_mmio_arready(m_arready),
 .provider_mmio_rdata(m_rdata),.provider_mmio_rresp(m_rresp),.provider_mmio_rvalid(m_rvalid),.provider_mmio_rready(m_rready)
);
microblossom_coprocessor_application app(
 .aclk(clk),.aresetn(resetn),.coprocessor_bound(selected),.coprocessor_ready(available&&healthy),.coprocessor_fault(fault),
 .host_request_tdata(in_data),.host_request_tkeep(in_keep),.host_request_tid(6'b0),.host_request_tlast(in_last),.host_request_tvalid(in_valid),.host_request_tready(in_ready),
 .host_result_tdata(out_data),.host_result_tkeep(out_keep),.host_result_tid(),.host_result_tlast(out_last),.host_result_tvalid(out_valid),.host_result_tready(1'b1),
 .coprocessor_send_tdata(request_data),.coprocessor_send_tkeep(request_keep),.coprocessor_send_tid(request_id),.coprocessor_send_tlast(request_last),.coprocessor_send_tvalid(request_valid),.coprocessor_send_tready(request_ready),
 .coprocessor_recv_tdata(response_data),.coprocessor_recv_tkeep(response_keep),.coprocessor_recv_tid(response_id),.coprocessor_recv_tlast(response_last),.coprocessor_recv_tvalid(response_valid),.coprocessor_recv_tready(response_ready),
 .mmio_awaddr(m_awaddr),.mmio_awprot(m_awprot),.mmio_awvalid(m_awvalid),.mmio_awready(m_awready),
 .mmio_wdata(m_wdata),.mmio_wstrb(m_wstrb),.mmio_wvalid(m_wvalid),.mmio_wready(m_wready),
 .mmio_bresp(m_bresp),.mmio_bvalid(m_bvalid),.mmio_bready(m_bready),
 .mmio_araddr(m_araddr),.mmio_arprot(m_arprot),.mmio_arvalid(m_arvalid),.mmio_arready(m_arready),
 .mmio_rdata(m_rdata),.mmio_rresp(m_rresp),.mmio_rvalid(m_rvalid),.mmio_rready(m_rready)
);
endmodule
