`timescale 1ns / 1ps

// One-beat registered AXI-stream boundary. It breaks transport arbitration and
// flush/reconnect control away from record parsing while retaining full
// throughput through replacement on a simultaneous dequeue/enqueue.
module qshell_axis_elastic_buffer #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic              s_abort,
    input  logic [63:0]       s_accept_cycle,
    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic              s_tvalid,
    output logic              s_tready,
    output logic              m_abort,
    output logic [63:0]       m_accept_cycle,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready
);
    logic stored_valid;
    logic [DATA_W-1:0] stored_data;
    logic [KEEP_W-1:0] stored_keep;
    logic stored_last;
    logic [63:0] stored_accept_cycle;

    assign s_tready = !flush && (!stored_valid || m_tready);
    assign m_tdata = stored_data;
    assign m_tkeep = stored_keep;
    assign m_tlast = stored_last;
    assign m_tvalid = stored_valid;
    assign m_accept_cycle = stored_accept_cycle;

    always_ff @(posedge aclk) begin
        if (!aresetn || flush || s_abort) begin
            stored_valid <= 1'b0;
            stored_data <= '0;
            stored_keep <= '0;
            stored_last <= 1'b0;
            stored_accept_cycle <= '0;
            m_abort <= s_abort && aresetn && !flush;
        end else begin
            m_abort <= 1'b0;
            if (s_tready) begin
                stored_valid <= s_tvalid;
                if (s_tvalid) begin
                    stored_data <= s_tdata;
                    stored_keep <= s_tkeep;
                    stored_last <= s_tlast;
                    stored_accept_cycle <= s_accept_cycle;
                end
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && m_tvalid && !m_tready && !flush && !s_abort) begin
            assert ($stable(m_tdata));
            assert ($stable(m_tkeep));
            assert ($stable(m_tlast));
        end
    end
`endif
endmodule
