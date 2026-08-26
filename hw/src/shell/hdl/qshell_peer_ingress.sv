`timescale 1ns / 1ps

// Binds one physical peer port to a trusted QShell source endpoint before the
// canonical parser sees the record. Payload and all other header fields remain
// transport opaque.
module qshell_peer_ingress #(
    parameter logic [31:0] ENDPOINT_ID = 32'h8000_0001,
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic              link_up,
    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready,
    output logic              record_abort
);
    `include "qshell_abi_generated.svh"

    logic record_active;
    logic link_up_previous;

    always_comb begin
        m_tdata = s_tdata;
        if (!record_active)
            m_tdata[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = ENDPOINT_ID;
        m_tkeep = s_tkeep;
        m_tlast = s_tlast;
        m_tvalid = !flush && link_up && s_tvalid;
        s_tready = !flush && link_up && m_tready;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            record_active <= 1'b0;
            link_up_previous <= 1'b0;
            record_abort <= 1'b0;
        end else begin
            record_abort <= record_active &&
                            (flush || (link_up_previous && !link_up));
            link_up_previous <= link_up;
            if (flush || !link_up)
                record_active <= 1'b0;
            else if (s_tvalid && s_tready)
                record_active <= !s_tlast;
        end
    end

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell peer ingress requires a 512-bit canonical stream");
        if (ENDPOINT_ID == 0)
            $fatal(1, "QShell peer endpoint ID zero is reserved");
    end
endmodule
