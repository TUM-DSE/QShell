`timescale 1ns / 1ps

import qshell_pkg::*;

module qshell_loopback_service #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,

    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,

    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready
);

    logic [DATA_W-1:0] data_reg;
    logic [KEEP_W-1:0] keep_reg;
    logic              last_reg;
    logic              valid_reg;

    wire input_fire = s_tvalid && s_tready;
    wire output_fire = m_tvalid && m_tready;

    assign s_tready = !valid_reg || output_fire;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            data_reg <= '0;
            keep_reg <= '0;
            last_reg <= 1'b0;
            valid_reg <= 1'b0;
        end else begin
            if (input_fire) begin
                data_reg <= s_tdata;
                data_reg[QSHELL_FLAGS_LSB +: QSHELL_FLAGS_W] <=
                    s_tdata[QSHELL_FLAGS_LSB +: QSHELL_FLAGS_W] | QSHELL_FLAG_CORRECTION;
                data_reg[QSHELL_ABI_LSB +: QSHELL_ABI_W] <= QSHELL_ABI_VERSION[QSHELL_ABI_W-1:0];
                keep_reg <= s_tkeep;
                last_reg <= s_tlast;
                valid_reg <= 1'b1;
            end else if (output_fire) begin
                valid_reg <= 1'b0;
            end
        end
    end

    assign m_tdata = data_reg;
    assign m_tkeep = keep_reg;
    assign m_tlast = last_reg;
    assign m_tvalid = valid_reg;
endmodule
