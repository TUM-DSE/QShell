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
            // Payload and timestamp are inaccessible while valid is clear.
            stored_valid <= 1'b0;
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

// Two-entry boundary with no downstream-ready feedthrough. Explicit slot
// registers prevent LUTRAM inference and keep upstream memory commands local.
// It sustains one beat/cycle while occupancy is below full; after downstream
// releases a completely full queue, one refill bubble is intentional.
module qshell_axis_local_queue #(
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8,
    parameter int USER_W = 1
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              flush,
    input  logic [DATA_W-1:0] s_tdata,
    input  logic [KEEP_W-1:0] s_tkeep,
    input  logic              s_tlast,
    input  logic [USER_W-1:0] s_tuser,
    input  logic              s_tvalid,
    output logic              s_tready,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic [USER_W-1:0] m_tuser,
    output logic              m_tvalid,
    input  logic              m_tready
);
    logic [DATA_W-1:0] data_slot0;
    logic [DATA_W-1:0] data_slot1;
    logic [KEEP_W-1:0] keep_slot0;
    logic [KEEP_W-1:0] keep_slot1;
    logic last_slot0;
    logic last_slot1;
    logic [USER_W-1:0] user_slot0;
    logic [USER_W-1:0] user_slot1;
    logic read_pointer;
    logic write_pointer;
    logic [1:0] count;
    logic push;
    logic pop;

    always_comb begin
        if (read_pointer) begin
            m_tdata = data_slot1;
            m_tkeep = keep_slot1;
            m_tlast = last_slot1;
            m_tuser = user_slot1;
        end else begin
            m_tdata = data_slot0;
            m_tkeep = keep_slot0;
            m_tlast = last_slot0;
            m_tuser = user_slot0;
        end
        s_tready = !flush && count != 2;
        m_tvalid = !flush && count != 0;
        push = s_tvalid && s_tready;
        pop = m_tvalid && m_tready;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            read_pointer <= 1'b0;
            write_pointer <= 1'b0;
            count <= '0;
        end else begin
            if (push) begin
                if (write_pointer) begin
                    data_slot1 <= s_tdata;
                    keep_slot1 <= s_tkeep;
                    last_slot1 <= s_tlast;
                    user_slot1 <= s_tuser;
                end else begin
                    data_slot0 <= s_tdata;
                    keep_slot0 <= s_tkeep;
                    last_slot0 <= s_tlast;
                    user_slot0 <= s_tuser;
                end
                write_pointer <= !write_pointer;
            end
            if (pop)
                read_pointer <= !read_pointer;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && m_tvalid && !m_tready && !flush) begin
            assert($stable(m_tdata));
            assert($stable(m_tkeep));
            assert($stable(m_tlast));
            assert($stable(m_tuser));
        end
    end
`endif
endmodule
