`timescale 1ns / 1ps

// Registered-capacity stream boundary. Flush cancels queued transfers;
// disabling delivery pauses both interfaces without discarding payload. With
// LOCAL_CAPACITY_READY, s_tready reports occupancy only; the caller must
// qualify s_tvalid with its registered grant/enable/flush/reset contract so
// input handshakes still match actual FIFO pushes. With LOCAL_OCCUPANCY_VALID,
// m_tvalid reports occupancy only; the caller must qualify m_tready with the
// enable/flush/reset contract to keep canceled entries from being popped.
(* keep_hierarchy = "yes" *)
module qshell_stream_boundary #(
    parameter bit LOCAL_CAPACITY_READY = 1'b0,
    parameter bit LOCAL_OCCUPANCY_VALID = 1'b0
) (
    input  logic         aclk,
    input  logic         aresetn,
    input  logic         flush,
    input  logic         enable,
    input  logic [511:0] s_tdata,
    input  logic [63:0]  s_tkeep,
    input  logic         s_tlast,
    input  logic [31:0]  s_generation,
    input  logic         s_tvalid,
    output logic         s_tready,
    output logic [511:0] m_tdata,
    output logic [63:0]  m_tkeep,
    output logic         m_tlast,
    output logic [31:0]  m_generation,
    output logic         m_tvalid,
    input  logic         m_tready,
    output logic         idle
);
    logic [511:0] data_bank0, data_bank1;
    logic [63:0] keep_bank0, keep_bank1;
    logic last_bank0, last_bank1;
    logic [31:0] generation_bank0, generation_bank1;
    logic read_pointer, write_pointer;
    logic [1:0] count;
    logic push, pop;

    assign s_tready = LOCAL_CAPACITY_READY ? (count < 2) :
                      (aresetn && !flush && enable && (count < 2));
    assign m_tvalid = LOCAL_OCCUPANCY_VALID ? (count != 0) :
                      (aresetn && !flush && enable && (count != 0));
    assign idle = (count == 0);
    assign m_tdata = read_pointer ? data_bank1 : data_bank0;
    assign m_tkeep = read_pointer ? keep_bank1 : keep_bank0;
    assign m_tlast = read_pointer ? last_bank1 : last_bank0;
    assign m_generation = read_pointer ? generation_bank1 : generation_bank0;
    assign push = s_tvalid && s_tready;
    assign pop = m_tvalid && m_tready;

    // Payload banks deliberately have no reset; occupancy owns validity.
    always_ff @(posedge aclk) begin
        if (push) begin
            if (write_pointer) begin
                data_bank1 <= s_tdata;
                keep_bank1 <= s_tkeep;
                last_bank1 <= s_tlast;
                generation_bank1 <= s_generation;
            end else begin
                data_bank0 <= s_tdata;
                keep_bank0 <= s_tkeep;
                last_bank0 <= s_tlast;
                generation_bank0 <= s_generation;
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin : capacity_assertions
        if (aresetn)
            assert (count <= 2)
                else $fatal(1, "stream boundary occupancy exceeded capacity");
        if (LOCAL_CAPACITY_READY && s_tvalid)
            assert (aresetn && !flush && enable)
                else $fatal(1, "local-capacity caller presented unqualified valid");
        if (LOCAL_OCCUPANCY_VALID && m_tready)
            assert (aresetn && !flush && enable)
                else $fatal(1, "local-occupancy caller presented unqualified ready");
    end
`endif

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
