`timescale 1ns / 1ps

module qshell_record_scheduler_model_top (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic [1:0]   route_enabled,
    input  logic [31:0]  route_queue_limit_0,
    input  logic [31:0]  route_queue_limit_1,
    input  logic [1:0]   service_shared,
    input  logic [1:0]   service_available,
    output logic [31:0]  route_occupancy_0,
    output logic [31:0]  route_occupancy_1,
    output logic [31:0]  route_high_water_occupancy_0,
    output logic [31:0]  route_high_water_occupancy_1,
    output logic [63:0]  route_enqueued_records_0,
    output logic [63:0]  route_enqueued_records_1,
    output logic [63:0]  route_dequeued_records_0,
    output logic [63:0]  route_dequeued_records_1,
    output logic [63:0]  route_backpressure_cycles_0,
    output logic [63:0]  route_backpressure_cycles_1,
    output logic [63:0]  service_request_records_0,
    output logic [63:0]  service_request_records_1,
    output logic [63:0]  service_output_beats_0,
    output logic [63:0]  service_output_beats_1,
    output logic [63:0]  service_backpressure_cycles_0,
    output logic [63:0]  service_backpressure_cycles_1,
    output logic [63:0]  service_invalidated_records_0,
    output logic [63:0]  service_invalidated_records_1,
    output logic [63:0]  route_queue_latency_samples_0,
    output logic [63:0]  route_queue_latency_samples_1,
    output logic [63:0]  route_queue_latency_minimum_0,
    output logic [63:0]  route_queue_latency_minimum_1,
    output logic [63:0]  route_queue_latency_maximum_0,
    output logic [63:0]  route_queue_latency_maximum_1,
    output logic [63:0]  route_queue_latency_total_0,
    output logic [63:0]  route_queue_latency_total_1,
    output logic [63:0]  telemetry_cycle_value,
    input  logic [31:0]  s_route_slot,
    input  logic [31:0]  s_service_slot,
    input  logic [63:0]  s_tdata,
    input  logic [7:0]   s_tkeep,
    input  logic         s_tlast,
    input  logic         s_tvalid,
    output logic         s_tready,
    output logic [63:0]  m_0_tdata,
    output logic [7:0]   m_0_tkeep,
    output logic         m_0_tlast,
    output logic         m_0_tvalid,
    input  logic         m_0_tready,
    output logic [63:0]  m_1_tdata,
    output logic [7:0]   m_1_tkeep,
    output logic         m_1_tlast,
    output logic         m_1_tvalid,
    input  logic         m_1_tready
);
    logic [1:0][31:0] route_queue_limit;
    logic [1:0][31:0] route_occupancy;
    logic [1:0][31:0] route_high_water_occupancy;
    logic [1:0][63:0] route_enqueued_records;
    logic [1:0][63:0] route_dequeued_records;
    logic [1:0][63:0] route_backpressure_cycles;
    logic [1:0][63:0] service_request_records;
    logic [1:0][63:0] service_output_beats;
    logic [1:0][63:0] service_backpressure_cycles;
    logic [1:0][63:0] service_invalidated_records;
    logic [63:0] telemetry_cycle;
    logic [1:0][63:0] route_queue_latency_samples;
    logic [1:0][63:0] route_queue_latency_minimum;
    logic [1:0][63:0] route_queue_latency_maximum;
    logic [1:0][63:0] route_queue_latency_total;
    logic [1:0][63:0] m_tdata;
    logic [1:0][7:0] m_tkeep;
    logic [1:0] m_tlast;
    logic [1:0] m_tvalid;
    logic [1:0] m_tready;

    assign route_queue_limit[0] = route_queue_limit_0;
    assign route_queue_limit[1] = route_queue_limit_1;
    assign route_occupancy_0 = route_occupancy[0];
    assign route_occupancy_1 = route_occupancy[1];
    assign route_high_water_occupancy_0 = route_high_water_occupancy[0];
    assign route_high_water_occupancy_1 = route_high_water_occupancy[1];
    assign route_enqueued_records_0 = route_enqueued_records[0];
    assign route_enqueued_records_1 = route_enqueued_records[1];
    assign route_dequeued_records_0 = route_dequeued_records[0];
    assign route_dequeued_records_1 = route_dequeued_records[1];
    assign route_backpressure_cycles_0 = route_backpressure_cycles[0];
    assign route_backpressure_cycles_1 = route_backpressure_cycles[1];
    assign service_request_records_0 = service_request_records[0];
    assign service_request_records_1 = service_request_records[1];
    assign service_output_beats_0 = service_output_beats[0];
    assign service_output_beats_1 = service_output_beats[1];
    assign service_backpressure_cycles_0 = service_backpressure_cycles[0];
    assign service_backpressure_cycles_1 = service_backpressure_cycles[1];
    assign service_invalidated_records_0 = service_invalidated_records[0];
    assign service_invalidated_records_1 = service_invalidated_records[1];
    assign route_queue_latency_samples_0 = route_queue_latency_samples[0];
    assign route_queue_latency_samples_1 = route_queue_latency_samples[1];
    assign route_queue_latency_minimum_0 = route_queue_latency_minimum[0];
    assign route_queue_latency_minimum_1 = route_queue_latency_minimum[1];
    assign route_queue_latency_maximum_0 = route_queue_latency_maximum[0];
    assign route_queue_latency_maximum_1 = route_queue_latency_maximum[1];
    assign route_queue_latency_total_0 = route_queue_latency_total[0];
    assign route_queue_latency_total_1 = route_queue_latency_total[1];
    assign telemetry_cycle_value = telemetry_cycle;
    assign m_0_tdata = m_tdata[0];
    assign m_0_tkeep = m_tkeep[0];
    assign m_0_tlast = m_tlast[0];
    assign m_0_tvalid = m_tvalid[0];
    assign m_tready[0] = m_0_tready;
    assign m_1_tdata = m_tdata[1];
    assign m_1_tkeep = m_tkeep[1];
    assign m_1_tlast = m_tlast[1];
    assign m_1_tvalid = m_tvalid[1];
    assign m_tready[1] = m_1_tready;

    always_ff @(posedge aclk) begin
        if (!aresetn)
            telemetry_cycle <= '0;
        else
            telemetry_cycle <= telemetry_cycle + 1'b1;
    end

    qshell_record_scheduler #(
        .DATA_W(64),
        .KEEP_W(8),
        .ROUTE_SLOTS(2),
        .SERVICE_SLOTS(2),
        .QUEUE_DEPTH(4),
        .MAX_RECORD_BEATS(4)
    ) dut (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(1'b0),
        .route_enabled(route_enabled),
        .route_queue_limit(route_queue_limit),
        .service_shared(service_shared),
        .service_available(service_available),
        .delivery_available(service_available),
        .service_generation({2{32'd1}}),
        .service_generation_changed('0),
        .route_occupancy(route_occupancy),
        .route_high_water_occupancy(route_high_water_occupancy),
        .route_enqueued_records(route_enqueued_records),
        .route_dequeued_records(route_dequeued_records),
        .route_backpressure_cycles(route_backpressure_cycles),
        .service_request_records(service_request_records),
        .service_output_beats(service_output_beats),
        .service_backpressure_cycles(service_backpressure_cycles),
        .service_invalidated_records(service_invalidated_records),
        .telemetry_cycle(telemetry_cycle),
        .route_queue_latency_samples(route_queue_latency_samples),
        .route_queue_latency_minimum(route_queue_latency_minimum),
        .route_queue_latency_maximum(route_queue_latency_maximum),
        .route_queue_latency_total(route_queue_latency_total),
        .s_route_slot(s_route_slot),
        .s_service_slot(s_service_slot),
        .s_service_generation(32'd1),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tlast(s_tlast),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .continuation_ready(),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .passthrough_enable(1'b0),
        .passthrough_flush(1'b0),
        .passthrough_generation('0),
        .passthrough_tdata('0),
        .passthrough_tkeep('0),
        .passthrough_tlast(1'b0),
        .passthrough_tvalid(1'b0),
        .passthrough_tready(),
        .output_queue_idle()
    );
endmodule
