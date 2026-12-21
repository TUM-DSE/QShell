`timescale 1ns/1ps

// Simulation-only substitutes for generated vendor IP used by Coyote's real
// local_credits_host_wr. The AXIS FIFO has the configured 512-beat host-write
// capacity and preserves the public AXIS data/keep/last/valid/ready contract.
module axis_data_fifo_512_host (
    input logic s_axis_aresetn,
    input logic s_axis_aclk,
    input logic s_axis_tvalid,
    output logic s_axis_tready,
    input logic [511:0] s_axis_tdata,
    input logic [63:0] s_axis_tkeep,
    input logic s_axis_tlast,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [511:0] m_axis_tdata,
    output logic [63:0] m_axis_tkeep,
    output logic m_axis_tlast
);
    localparam int DEPTH = 512;
    logic [511:0] data_mem[DEPTH];
    logic [63:0] keep_mem[DEPTH];
    logic last_mem[DEPTH];
    int unsigned read_ptr = 0, write_ptr = 0, occupancy = 0;
    logic push, pop;

    always_comb begin
        s_axis_tready = occupancy < DEPTH || m_axis_tready;
        m_axis_tvalid = occupancy != 0;
        m_axis_tdata = occupancy != 0 ? data_mem[read_ptr] : '0;
        m_axis_tkeep = occupancy != 0 ? keep_mem[read_ptr] : '0;
        m_axis_tlast = occupancy != 0 ? last_mem[read_ptr] : 1'b0;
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

// One-entry elastic model for the generated metadata register-slice IP.
// This models ready/valid and capacity only, not vendor timing implementation.
module qshell_meta_register_slice_model #(parameter int DATA_BITS = 32) (
    input logic aclk,
    input logic aresetn,
    input logic s_axis_tvalid,
    output logic s_axis_tready,
    input logic [DATA_BITS-1:0] s_axis_tdata,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [DATA_BITS-1:0] m_axis_tdata
);
    logic valid_q = 1'b0;
    logic [DATA_BITS-1:0] data_q;

    always_comb begin
        s_axis_tready = !valid_q || m_axis_tready;
        m_axis_tvalid = valid_q;
        m_axis_tdata = data_q;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            valid_q <= 1'b0;
        end else if (s_axis_tready) begin
            valid_q <= s_axis_tvalid;
            if (s_axis_tvalid) data_q <= s_axis_tdata;
        end
    end
endmodule

module axis_register_slice_meta_128 (
    input logic aclk, aresetn, s_axis_tvalid,
    output logic s_axis_tready,
    input logic [127:0] s_axis_tdata,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [127:0] m_axis_tdata
);
    qshell_meta_register_slice_model #(.DATA_BITS(128)) model (.*);
endmodule

module axis_register_slice_meta_32 (
    input logic aclk, aresetn, s_axis_tvalid,
    output logic s_axis_tready,
    input logic [31:0] s_axis_tdata,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [31:0] m_axis_tdata
);
    qshell_meta_register_slice_model #(.DATA_BITS(32)) model (.*);
endmodule

// One-entry elastic model for the generated AXI register-slice IP. This is
// deliberately only a protocol/capacity model, not a timing implementation.
module axis_register_slice_512 (
    input logic aclk,
    input logic aresetn,
    input logic s_axis_tvalid,
    output logic s_axis_tready,
    input logic [511:0] s_axis_tdata,
    input logic [63:0] s_axis_tkeep,
    input logic s_axis_tlast,
    output logic m_axis_tvalid,
    input logic m_axis_tready,
    output logic [511:0] m_axis_tdata,
    output logic [63:0] m_axis_tkeep,
    output logic m_axis_tlast
);
    logic valid_q = 1'b0;
    logic [511:0] data_q;
    logic [63:0] keep_q;
    logic last_q;

    always_comb begin
        s_axis_tready = !valid_q || m_axis_tready;
        m_axis_tvalid = valid_q;
        m_axis_tdata = data_q;
        m_axis_tkeep = keep_q;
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
                last_q <= s_axis_tlast;
            end
        end
    end
endmodule

// QDMA's generated ECC encoder is outside this source-level test contract.
module qdma_ecc (
    input logic [56:0] ecc_data_in,
    output logic [56:0] ecc_data_out,
    output logic [6:0] ecc_chkbits_out
);
    assign ecc_data_out = ecc_data_in;
    assign ecc_chkbits_out = ^ecc_data_in ? 7'h55 : 7'h2a;
endmodule
