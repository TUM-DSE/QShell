`timescale 1ns / 1ps

// Registered-capacity stream boundary. Flush cancels queued transfers;
// disabling delivery pauses both interfaces without discarding payload.
(* keep_hierarchy = "yes" *)
module qshell_stream_boundary (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic         flush,
    input  logic         enable,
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
    output logic         idle
);
    logic [511:0] data_bank0, data_bank1;
    logic [63:0] keep_bank0, keep_bank1;
    logic last_bank0, last_bank1;
    logic read_pointer, write_pointer;
    logic [1:0] count;
    logic push, pop;

    assign s_tready = aresetn && !flush && enable && (count < 2);
    assign m_tvalid = aresetn && !flush && enable && (count != 0);
    assign idle = (count == 0);
    assign m_tdata = read_pointer ? data_bank1 : data_bank0;
    assign m_tkeep = read_pointer ? keep_bank1 : keep_bank0;
    assign m_tlast = read_pointer ? last_bank1 : last_bank0;
    assign push = s_tvalid && s_tready;
    assign pop = m_tvalid && m_tready;

    // Payload banks deliberately have no reset; occupancy owns validity.
    always_ff @(posedge aclk) begin
        if (push) begin
            if (write_pointer) begin
                data_bank1 <= s_tdata;
                keep_bank1 <= s_tkeep;
                last_bank1 <= s_tlast;
            end else begin
                data_bank0 <= s_tdata;
                keep_bank0 <= s_tkeep;
                last_bank0 <= s_tlast;
            end
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            read_pointer <= 1'b0;
            write_pointer <= 1'b0;
            count <= 2'd0;
        end else begin
            if (push) write_pointer <= !write_pointer;
            if (pop) read_pointer <= !read_pointer;
            case ({push, pop})
                2'b10: count <= count + 2'd1;
                2'b01: count <= count - 2'd1;
                default: ;
            endcase
        end
    end
endmodule
