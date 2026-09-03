`timescale 1ns / 1ps

// A deterministic, flow-controllable decoder stand-in for the device-free
// multi-service integration test. It returns a QSH2 correction through the
// ordinary loopback adapter and records only externally visible request
// identity for the testbench scoreboard.
module qshell_two_service_stub #(
    parameter logic [31:0] ENDPOINT_ID = 32'd1,
    parameter int MAX_OBSERVED_RECORDS = 8
) (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic         accept_enabled,

    input  logic [511:0] s_tdata,
    input  logic [63:0]  s_tkeep,
    input  logic         s_tlast,
    input  logic         s_tvalid,
    output logic         s_tready,

    output logic [511:0] m_tdata,
    output logic [63:0]  m_tkeep,
    output logic         m_tlast,
    output logic         m_tvalid,
    input  logic         m_tready,

    output logic [31:0]  accepted_records,
    output logic [31:0]  accepted_beats,
    output logic         protocol_error
);
    `include "qshell_abi_generated.svh"

    logic loopback_ready;
    logic input_first;
    logic [31:0] current_context;
    logic [31:0] current_round;
    logic [31:0] current_route_version;
    logic [31:0] current_beats;

    logic [31:0] observed_context[0:MAX_OBSERVED_RECORDS-1];
    logic [31:0] observed_round[0:MAX_OBSERVED_RECORDS-1];
    logic [31:0] observed_route_version[0:MAX_OBSERVED_RECORDS-1];
    logic [31:0] observed_beats[0:MAX_OBSERVED_RECORDS-1];

    wire input_fire = s_tvalid && s_tready;

    assign s_tready = accept_enabled && loopback_ready;

    qshell_loopback_service inst_loopback (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tlast(s_tlast),
        .s_tvalid(s_tvalid && accept_enabled),
        .s_tready(loopback_ready),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready)
    );

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            accepted_records <= '0;
            accepted_beats <= '0;
            protocol_error <= 1'b0;
            input_first <= 1'b1;
            current_context <= '0;
            current_round <= '0;
            current_route_version <= '0;
            current_beats <= '0;
            for (int record = 0; record < MAX_OBSERVED_RECORDS; record++) begin
                observed_context[record] <= '0;
                observed_round[record] <= '0;
                observed_route_version[record] <= '0;
                observed_beats[record] <= '0;
            end
        end else if (input_fire) begin
            accepted_beats <= accepted_beats + 1'b1;
            if (input_first) begin
                current_context <= s_tdata[QSHELL_CONTEXT_ID_LSB +: 32];
                current_round <= s_tdata[QSHELL_ROUND_ID_LSB +: 32];
                current_route_version <=
                    s_tdata[QSHELL_ROUTE_VERSION_LSB +: 32];
                current_beats <= 32'd1;
                if (s_tdata[QSHELL_RECORD_CLASS_LSB +: 8] !=
                        QSHELL_CLASS_SYNDROME ||
                    s_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] !=
                        ENDPOINT_ID)
                    protocol_error <= 1'b1;
            end else begin
                current_beats <= current_beats + 1'b1;
            end

            if (s_tlast) begin
                if (accepted_records < MAX_OBSERVED_RECORDS) begin
                    observed_context[accepted_records] <= input_first ?
                        s_tdata[QSHELL_CONTEXT_ID_LSB +: 32] : current_context;
                    observed_round[accepted_records] <= input_first ?
                        s_tdata[QSHELL_ROUND_ID_LSB +: 32] : current_round;
                    observed_route_version[accepted_records] <= input_first ?
                        s_tdata[QSHELL_ROUTE_VERSION_LSB +: 32] :
                        current_route_version;
                    observed_beats[accepted_records] <= input_first ?
                        32'd1 : current_beats + 1'b1;
                end else begin
                    protocol_error <= 1'b1;
                end
                accepted_records <= accepted_records + 1'b1;
                input_first <= 1'b1;
                current_beats <= '0;
            end else begin
                input_first <= 1'b0;
            end
        end
    end
endmodule
