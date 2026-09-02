`timescale 1ns / 1ps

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

`include "qshell_abi_generated.svh"

    logic [DATA_W-1:0] data_reg;
    logic [KEEP_W-1:0] keep_reg;
    logic              last_reg;
    logic              valid_reg;
    logic              input_first;

    wire input_fire = s_tvalid && s_tready;
    wire output_fire = m_tvalid && m_tready;

    assign s_tready = !valid_reg || output_fire;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            data_reg <= '0;
            keep_reg <= '0;
            last_reg <= 1'b0;
            valid_reg <= 1'b0;
            input_first <= 1'b1;
        end else begin
            if (input_fire) begin
                data_reg <= s_tdata;
                if (input_first) begin
                    data_reg[
                        QSHELL_RECORD_CLASS_LSB +: QSHELL_RECORD_CLASS_W
                    ] <= QSHELL_CLASS_CORRECTION;
                    data_reg[
                        QSHELL_SCHEMA_ID_LSB +: QSHELL_SCHEMA_ID_W
                    ] <= QSHELL_SCHEMA_OPAQUE_LOOPBACK;
                    data_reg[
                        QSHELL_SOURCE_ENDPOINT_ID_LSB +:
                            QSHELL_SOURCE_ENDPOINT_ID_W
                    ] <= s_tdata[
                        QSHELL_DESTINATION_ENDPOINT_ID_LSB +:
                            QSHELL_DESTINATION_ENDPOINT_ID_W
                    ];
                    data_reg[
                        QSHELL_DESTINATION_ENDPOINT_ID_LSB +:
                            QSHELL_DESTINATION_ENDPOINT_ID_W
                    ] <= s_tdata[
                        QSHELL_SOURCE_ENDPOINT_ID_LSB +:
                            QSHELL_SOURCE_ENDPOINT_ID_W
                    ];
                    data_reg[
                        QSHELL_RECORD_SEQUENCE_LSB +:
                            QSHELL_RECORD_SEQUENCE_W
                    ] <= '0;
                end
                keep_reg <= s_tkeep;
                last_reg <= s_tlast;
                valid_reg <= 1'b1;
                input_first <= s_tlast;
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
