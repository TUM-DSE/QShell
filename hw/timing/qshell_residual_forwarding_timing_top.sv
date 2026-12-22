`timescale 1ns / 1ps

// Out-of-context area of residual-syndrome forwarding: the Pauli-frame
// commit with its residual store and one slot-input stage per decoder slot.
// The baseline top builds the same boundary without forwarding, so the
// difference of the two is the cost of the feature.
module qshell_residual_forwarding_area #(
    parameter bit RESIDUAL_FORWARDING = 1'b1,
    parameter int SLOTS = 2
) (
    input  logic aclk,
    input  logic aresetn,
    input  logic flush,

    input  logic mgmt_valid,
    output logic mgmt_ready,
    input  logic [2:0] mgmt_op,
    input  logic [31:0] mgmt_context_id,
    input  logic [31:0] mgmt_frame_generation,
    input  logic [15:0] mgmt_qubit_count,
    input  logic [15:0] mgmt_word_index,
    input  logic mgmt_residual_forwarding,
    output logic mgmt_response_valid,
    input  logic mgmt_response_ready,
    output logic [2:0] mgmt_result,
    output logic [15:0] mgmt_physical_slot,
    output logic [63:0] mgmt_read_x,
    output logic [63:0] mgmt_read_z,

    input  logic [511:0] correction_tdata,
    input  logic [63:0] correction_tkeep,
    input  logic correction_tlast,
    input  logic correction_tvalid,
    output logic correction_tready,
    output logic [511:0] applied_tdata,
    output logic [63:0] applied_tkeep,
    output logic applied_tlast,
    output logic applied_tvalid,
    input  logic applied_tready,

    input  logic [SLOTS-1:0][511:0] request_s_tdata,
    input  logic [SLOTS-1:0][63:0] request_s_tkeep,
    input  logic [SLOTS-1:0] request_s_tlast,
    input  logic [SLOTS-1:0] request_s_tvalid,
    output logic [SLOTS-1:0] request_s_tready,
    output logic [SLOTS-1:0][511:0] request_m_tdata,
    output logic [SLOTS-1:0][63:0] request_m_tkeep,
    output logic [SLOTS-1:0] request_m_tlast,
    output logic [SLOTS-1:0] request_m_tvalid,
    input  logic [SLOTS-1:0] request_m_tready,

    output logic error_valid,
    output logic [15:0] error_code
);
    qshell_frame_config frame_config();
    assign frame_config.valid = mgmt_valid;
    assign mgmt_ready = frame_config.ready;
    assign frame_config.op = mgmt_op;
    assign frame_config.context_id = mgmt_context_id;
    assign frame_config.frame_generation = mgmt_frame_generation;
    assign frame_config.qubit_count = mgmt_qubit_count;
    assign frame_config.word_index = mgmt_word_index;
    assign frame_config.residual_forwarding = mgmt_residual_forwarding;
    assign mgmt_response_valid = frame_config.response_valid;
    assign frame_config.response_ready = mgmt_response_ready;
    assign mgmt_result = frame_config.result;
    assign mgmt_physical_slot = frame_config.physical_slot;
    assign mgmt_read_x = frame_config.read_x;
    assign mgmt_read_z = frame_config.read_z;

    logic [SLOTS-1:0][31:0] view_context_id;
    logic [SLOTS-1:0] view_enabled;
    logic [SLOTS-1:0][1:0] view_slot;
    logic [SLOTS-1:0][1:0] view_state;
    logic [SLOTS-1:0][31:0] view_round;
    logic [SLOTS-1:0][2:0] view_count;
    logic [SLOTS-1:0][4*9-1:0] view_indices;
    logic [SLOTS-1:0][4*64-1:0] view_masks;
    logic [SLOTS-1:0] claim_valid;
    logic [SLOTS-1:0][1:0] claim_slot;
    logic [SLOTS-1:0][31:0] claim_context_id;
    logic [SLOTS-1:0][1:0] claim_state;
    logic [SLOTS-1:0][31:0] claim_observed_round;
    logic [SLOTS-1:0][31:0] claim_round;
    logic [SLOTS-1:0] claim_granted;

    (* keep_hierarchy = "yes" *) qshell_pauli_frame_commit #(
        .RESIDUAL_FORWARDING(RESIDUAL_FORWARDING),
        .RESIDUAL_PORTS(SLOTS)
    ) frame_commit (
        .aclk(aclk), .aresetn(aresetn), .flush(flush),
        .frame_config(frame_config),
        .release_check_ready(1'b1), .release_permitted(1'b1),
        .s_tdata(correction_tdata), .s_tkeep(correction_tkeep),
        .s_tlast(correction_tlast), .s_tvalid(correction_tvalid),
        .s_tready(correction_tready),
        .m_tdata(applied_tdata), .m_tkeep(applied_tkeep),
        .m_tlast(applied_tlast), .m_tvalid(applied_tvalid),
        .m_tready(applied_tready),
        .s_return_route_slot('0), .s_input_complete_cycle('0),
        .return_presented_valid(), .return_presented_route_slot(),
        .return_presented_input_cycle(),
        .error_valid(error_valid), .error_ready(1'b1), .error_code(error_code),
        .error_context_id(), .committed_records(), .rejected_records(), .idle(),
        .residual_view_context_id(view_context_id),
        .residual_view_enabled(view_enabled),
        .residual_view_slot(view_slot),
        .residual_view_state(view_state),
        .residual_view_round(view_round),
        .residual_view_count(view_count),
        .residual_view_indices(view_indices),
        .residual_view_masks(view_masks),
        .residual_claim_valid(claim_valid),
        .residual_claim_slot(claim_slot),
        .residual_claim_context_id(claim_context_id),
        .residual_claim_state(claim_state),
        .residual_claim_observed_round(claim_observed_round),
        .residual_claim_round(claim_round),
        .residual_claim_granted(claim_granted),
        .residual_commit_valid()
    );

    for (genvar slot = 0; slot < SLOTS; slot++) begin : slots
        if (RESIDUAL_FORWARDING) begin : stage
            (* keep_hierarchy = "yes" *) qshell_residual_syndrome_apply apply (
                .aclk(aclk), .aresetn(aresetn), .invalidate(flush),
                .s_tdata(request_s_tdata[slot]), .s_tkeep(request_s_tkeep[slot]),
                .s_tlast(request_s_tlast[slot]), .s_tvalid(request_s_tvalid[slot]),
                .s_tready(request_s_tready[slot]),
                .m_tdata(request_m_tdata[slot]), .m_tkeep(request_m_tkeep[slot]),
                .m_tlast(request_m_tlast[slot]), .m_tvalid(request_m_tvalid[slot]),
                .m_tready(request_m_tready[slot]),
                .view_context_id(view_context_id[slot]),
                .view_enabled(view_enabled[slot]),
                .view_slot(view_slot[slot]),
                .view_state(view_state[slot]),
                .view_round(view_round[slot]),
                .view_count(view_count[slot]),
                .view_indices(view_indices[slot]),
                .view_masks(view_masks[slot]),
                .claim_valid(claim_valid[slot]),
                .claim_slot(claim_slot[slot]),
                .claim_context_id(claim_context_id[slot]),
                .claim_state(claim_state[slot]),
                .claim_observed_round(claim_observed_round[slot]),
                .claim_round(claim_round[slot]),
                .claim_granted(claim_granted[slot]),
                .held(), .applied()
            );
        end else begin : direct
            assign request_m_tdata[slot] = request_s_tdata[slot];
            assign request_m_tkeep[slot] = request_s_tkeep[slot];
            assign request_m_tlast[slot] = request_s_tlast[slot];
            assign request_m_tvalid[slot] = request_s_tvalid[slot];
            assign request_s_tready[slot] = request_m_tready[slot];
            assign view_context_id[slot] = '0;
            assign claim_valid[slot] = 1'b0;
            assign claim_slot[slot] = '0;
            assign claim_context_id[slot] = '0;
            assign claim_state[slot] = '0;
            assign claim_observed_round[slot] = '0;
            assign claim_round[slot] = '0;
        end
    end
endmodule

module qshell_residual_forwarding_timing_top #(parameter int SLOTS = 2) (
    input  logic aclk, aresetn, flush,
    input  logic mgmt_valid, output logic mgmt_ready,
    input  logic [2:0] mgmt_op,
    input  logic [31:0] mgmt_context_id, mgmt_frame_generation,
    input  logic [15:0] mgmt_qubit_count, mgmt_word_index,
    input  logic mgmt_residual_forwarding,
    output logic mgmt_response_valid, input logic mgmt_response_ready,
    output logic [2:0] mgmt_result, output logic [15:0] mgmt_physical_slot,
    output logic [63:0] mgmt_read_x, mgmt_read_z,
    input  logic [511:0] correction_tdata, input logic [63:0] correction_tkeep,
    input  logic correction_tlast, correction_tvalid, output logic correction_tready,
    output logic [511:0] applied_tdata, output logic [63:0] applied_tkeep,
    output logic applied_tlast, applied_tvalid, input logic applied_tready,
    input  logic [SLOTS-1:0][511:0] request_s_tdata,
    input  logic [SLOTS-1:0][63:0] request_s_tkeep,
    input  logic [SLOTS-1:0] request_s_tlast, request_s_tvalid,
    output logic [SLOTS-1:0] request_s_tready,
    output logic [SLOTS-1:0][511:0] request_m_tdata,
    output logic [SLOTS-1:0][63:0] request_m_tkeep,
    output logic [SLOTS-1:0] request_m_tlast, request_m_tvalid,
    input  logic [SLOTS-1:0] request_m_tready,
    output logic error_valid, output logic [15:0] error_code
);
    qshell_residual_forwarding_area #(.RESIDUAL_FORWARDING(1'b1), .SLOTS(SLOTS)) area (.*);
endmodule

module qshell_residual_forwarding_baseline_timing_top #(parameter int SLOTS = 2) (
    input  logic aclk, aresetn, flush,
    input  logic mgmt_valid, output logic mgmt_ready,
    input  logic [2:0] mgmt_op,
    input  logic [31:0] mgmt_context_id, mgmt_frame_generation,
    input  logic [15:0] mgmt_qubit_count, mgmt_word_index,
    input  logic mgmt_residual_forwarding,
    output logic mgmt_response_valid, input logic mgmt_response_ready,
    output logic [2:0] mgmt_result, output logic [15:0] mgmt_physical_slot,
    output logic [63:0] mgmt_read_x, mgmt_read_z,
    input  logic [511:0] correction_tdata, input logic [63:0] correction_tkeep,
    input  logic correction_tlast, correction_tvalid, output logic correction_tready,
    output logic [511:0] applied_tdata, output logic [63:0] applied_tkeep,
    output logic applied_tlast, applied_tvalid, input logic applied_tready,
    input  logic [SLOTS-1:0][511:0] request_s_tdata,
    input  logic [SLOTS-1:0][63:0] request_s_tkeep,
    input  logic [SLOTS-1:0] request_s_tlast, request_s_tvalid,
    output logic [SLOTS-1:0] request_s_tready,
    output logic [SLOTS-1:0][511:0] request_m_tdata,
    output logic [SLOTS-1:0][63:0] request_m_tkeep,
    output logic [SLOTS-1:0] request_m_tlast, request_m_tvalid,
    input  logic [SLOTS-1:0] request_m_tready,
    output logic error_valid, output logic [15:0] error_code
);
    qshell_residual_forwarding_area #(.RESIDUAL_FORWARDING(1'b0), .SLOTS(SLOTS)) area (.*);
endmodule
