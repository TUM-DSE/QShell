`timescale 1ns/1ps

// Simulation-only substitutes for the generated vendor IP used by Coyote's
// host read path (routed stream FIFO and register slice). They model the
// public AXIS ready/valid contract and capacity, not the vendor timing.
module axisr_data_fifo_512_host (
    input logic s_axis_aresetn,
    input logic s_axis_aclk,
    input logic s_axis_tvalid,
    output logic s_axis_tready,
    input logic [511:0] s_axis_tdata,
    input logic [63:0] s_axis_tkeep,
    input logic s_axis_tlast,
    input logic [5:0] s_axis_tid,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [511:0] m_axis_tdata,
    output logic [63:0] m_axis_tkeep,
    output logic m_axis_tlast,
    output logic [5:0] m_axis_tid
);
    localparam int DEPTH = 512;
    logic [511:0] data_mem[DEPTH];
    logic [63:0] keep_mem[DEPTH];
    logic [5:0] id_mem[DEPTH];
    logic last_mem[DEPTH];
    int unsigned read_ptr = 0, write_ptr = 0, occupancy = 0;
    logic push, pop;

    always_comb begin
        s_axis_tready = occupancy < DEPTH || m_axis_tready;
        m_axis_tvalid = occupancy != 0;
        m_axis_tdata = occupancy != 0 ? data_mem[read_ptr] : '0;
        m_axis_tkeep = occupancy != 0 ? keep_mem[read_ptr] : '0;
        m_axis_tlast = occupancy != 0 ? last_mem[read_ptr] : 1'b0;
        m_axis_tid = occupancy != 0 ? id_mem[read_ptr] : '0;
        push = s_axis_tvalid && s_axis_tready;
        pop = m_axis_tvalid && m_axis_tready;
    end

    always_ff @(posedge s_axis_aclk) begin
        if (!s_axis_aresetn) begin
            read_ptr <= 0;
            write_ptr <= 0;
            occupancy <= 0;
        end else begin
            if (push) begin
                data_mem[write_ptr] <= s_axis_tdata;
                keep_mem[write_ptr] <= s_axis_tkeep;
                last_mem[write_ptr] <= s_axis_tlast;
                id_mem[write_ptr] <= s_axis_tid;
                write_ptr <= write_ptr == DEPTH-1 ? 0 : write_ptr + 1;
            end
            if (pop) read_ptr <= read_ptr == DEPTH-1 ? 0 : read_ptr + 1;
            case ({push, pop})
                2'b10: occupancy <= occupancy + 1;
                2'b01: occupancy <= occupancy - 1;
                default: occupancy <= occupancy;
            endcase
        end
    end
endmodule

module axisr_register_slice_512 (
    input logic aclk,
    input logic aresetn,
    input logic s_axis_tvalid,
    output logic s_axis_tready,
    input logic [511:0] s_axis_tdata,
    input logic [63:0] s_axis_tkeep,
    input logic [5:0] s_axis_tid,
    input logic s_axis_tlast,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [511:0] m_axis_tdata,
    output logic [63:0] m_axis_tkeep,
    output logic [5:0] m_axis_tid,
    output logic m_axis_tlast
);
    logic valid_q = 1'b0;
    logic [511:0] data_q;
    logic [63:0] keep_q;
    logic [5:0] id_q;
    logic last_q;

    always_comb begin
        s_axis_tready = !valid_q || m_axis_tready;
        m_axis_tvalid = valid_q;
        m_axis_tdata = data_q;
        m_axis_tkeep = keep_q;
        m_axis_tid = id_q;
        m_axis_tlast = last_q;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            valid_q <= 1'b0;
        end else if (s_axis_tready) begin
            valid_q <= s_axis_tvalid;
            if (s_axis_tvalid) begin
                data_q <= s_axis_tdata;
                keep_q <= s_axis_tkeep;
                id_q <= s_axis_tid;
                last_q <= s_axis_tlast;
            end
        end
    end
endmodule
