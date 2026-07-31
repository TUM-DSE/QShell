`timescale 1ns / 1ps

import lynxTypes::*;

module qshell_dynamic_service (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic aclk,
    input logic aresetn
);
    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();

    logic service_state_valid;
    logic [31:0] service_endpoint_id;
    logic service_available;
    logic service_quarantined;
    logic quiesced;
    logic [31:0] reset_generation;

    logic legacy_record_active;
    logic legacy_correction_active;
    logic configuration_safe;
    logic dispatcher_s_ready;
    logic [511:0] dispatcher_m_data;
    logic [63:0] dispatcher_m_keep;
    logic dispatcher_m_last;
    logic dispatcher_m_valid;
    logic dispatcher_error_valid;
    logic [15:0] dispatcher_error_code;
    logic [31:0] dispatcher_error_capability;
    logic [63:0] dispatcher_error_observed;
    logic [63:0] dispatcher_error_expected;
    logic [63:0] ingress_accepted;
    logic [63:0] ingress_rejected;
    logic [63:0] route_commits;
    logic correction_error_valid;
    logic [15:0] correction_error_code;
    logic [31:0] correction_error_capability;
    logic [63:0] correction_error_observed;
    logic [63:0] correction_error_expected;
    logic [63:0] corrections_accepted;
    logic [63:0] corrections_rejected;
    logic correction_s_ready;
    logic [511:0] correction_m_data;
    logic [63:0] correction_m_keep;
    logic correction_m_last;
    logic correction_m_valid;

    qshell_control_target inst_control_target (
        .s_axi_ctrl(s_axi_ctrl),
        .route_config(route_config),
        .service_state_valid(service_state_valid),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .quiesced(quiesced),
        .reset_generation(reset_generation),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    assign configuration_safe = correction_ownership.validation_active ||
                                (!legacy_record_active &&
                                 !s_axis_host_in[0].tvalid &&
                                 !legacy_correction_active &&
                                 !s_axis_host_out[0].tvalid);

    qshell_route_dispatcher inst_route_dispatcher (
        .aclk(aclk),
        .aresetn(aresetn),
        .route_config(route_config),
        .correction_ownership(correction_ownership),
        .service_endpoint_id(service_endpoint_id),
        .service_available(service_available),
        .service_quarantined(service_quarantined),
        .service_generation(reset_generation),
        .quiesced(quiesced),
        .configuration_safe(configuration_safe),
        .s_tdata(s_axis_host_in[0].tdata),
        .s_tkeep(s_axis_host_in[0].tkeep),
        .s_tlast(s_axis_host_in[0].tlast),
        .s_tvalid(s_axis_host_in[0].tvalid &&
                  correction_ownership.validation_active),
        .s_tready(dispatcher_s_ready),
        .m_tdata(dispatcher_m_data),
        .m_tkeep(dispatcher_m_keep),
        .m_tlast(dispatcher_m_last),
        .m_tvalid(dispatcher_m_valid),
        .m_tready(m_axis_host_in[0].tready),
        .error_valid(dispatcher_error_valid),
        .error_ready(1'b1),
        .error_code(dispatcher_error_code),
        .error_capability_id(dispatcher_error_capability),
        .error_observed(dispatcher_error_observed),
        .error_expected(dispatcher_error_expected),
        .ingress_accepted(ingress_accepted),
        .ingress_rejected(ingress_rejected),
        .route_commits(route_commits)
    );

    assign s_axis_host_in[0].tready = correction_ownership.validation_active ?
                                      dispatcher_s_ready :
                                      m_axis_host_in[0].tready;
    assign m_axis_host_in[0].tdata = correction_ownership.validation_active ?
                                     dispatcher_m_data :
                                     s_axis_host_in[0].tdata;
    assign m_axis_host_in[0].tkeep = correction_ownership.validation_active ?
                                     dispatcher_m_keep :
                                     s_axis_host_in[0].tkeep;
    assign m_axis_host_in[0].tlast = correction_ownership.validation_active ?
                                     dispatcher_m_last :
                                     s_axis_host_in[0].tlast;
    assign m_axis_host_in[0].tvalid = correction_ownership.validation_active ?
                                      dispatcher_m_valid :
                                      s_axis_host_in[0].tvalid;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            legacy_record_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            legacy_record_active <= 1'b0;
        end else if (s_axis_host_in[0].tvalid && s_axis_host_in[0].tready) begin
            legacy_record_active <= !s_axis_host_in[0].tlast;
        end
    end

    qshell_correction_router #(
        .DATA_W(AXI_DATA_BITS),
        .KEEP_W(AXI_DATA_BITS / 8)
    ) inst_correction_validator (
        .aclk(aclk),
        .aresetn(aresetn),
        .correction_ownership(correction_ownership),
        .service_generation(reset_generation),
        .s_tdata(s_axis_host_out[0].tdata),
        .s_tkeep(s_axis_host_out[0].tkeep),
        .s_tlast(s_axis_host_out[0].tlast),
        .s_tvalid(s_axis_host_out[0].tvalid &&
                  correction_ownership.validation_active),
        .s_tready(correction_s_ready),
        .m_tdata(correction_m_data),
        .m_tkeep(correction_m_keep),
        .m_tlast(correction_m_last),
        .m_tvalid(correction_m_valid),
        .m_tready(m_axis_host_out[0].tready),
        .error_valid(correction_error_valid),
        .error_ready(1'b1),
        .error_code(correction_error_code),
        .error_capability_id(correction_error_capability),
        .error_observed(correction_error_observed),
        .error_expected(correction_error_expected),
        .corrections_accepted(corrections_accepted),
        .corrections_rejected(corrections_rejected)
    );

    assign s_axis_host_out[0].tready = correction_ownership.validation_active ?
                                       correction_s_ready :
                                       m_axis_host_out[0].tready;
    assign m_axis_host_out[0].tdata = correction_ownership.validation_active ?
                                      correction_m_data :
                                      s_axis_host_out[0].tdata;
    assign m_axis_host_out[0].tkeep = correction_ownership.validation_active ?
                                      correction_m_keep :
                                      s_axis_host_out[0].tkeep;
    assign m_axis_host_out[0].tlast = correction_ownership.validation_active ?
                                      correction_m_last :
                                      s_axis_host_out[0].tlast;
    assign m_axis_host_out[0].tvalid = correction_ownership.validation_active ?
                                       correction_m_valid :
                                       s_axis_host_out[0].tvalid;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            legacy_correction_active <= 1'b0;
        end else if (correction_ownership.validation_active) begin
            legacy_correction_active <= 1'b0;
        end else if (s_axis_host_out[0].tvalid &&
                     s_axis_host_out[0].tready) begin
            legacy_correction_active <= !s_axis_host_out[0].tlast;
        end
    end

    initial begin
        if (N_REGIONS != 1)
            $fatal(1, "QShell requires one aggregate stream region");
        if (AXI_DATA_BITS != 512)
            $fatal(1, "QShell requires a 512-bit stream");
    end
endmodule
