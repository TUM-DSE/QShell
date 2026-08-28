`timescale 1ns / 1ps

// Sends applied records to the physical peer bound to their validated
// destination endpoint. Other records retain the host/debug return path.
module qshell_peer_egress #(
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
    output logic [DATA_W-1:0] m_host_tdata,
    output logic [KEEP_W-1:0] m_host_tkeep,
    output logic              m_host_tlast,
    output logic              m_host_tvalid,
    input  logic              m_host_tready,
    output logic [DATA_W-1:0] m_peer_tdata,
    output logic [KEEP_W-1:0] m_peer_tkeep,
    output logic              m_peer_tlast,
    output logic              m_peer_tvalid,
    input  logic              m_peer_tready,
    output logic              record_abort
);
    `include "qshell_abi_generated.svh"

    logic destination_active;
    logic destination_peer;
    logic selected_peer;
    logic drop_peer_record;
    logic link_up_previous;

    logic [1:0] peer_queue_count;
    logic peer_queue_read_pointer;
    logic peer_queue_write_pointer;
    logic [DATA_W-1:0] peer_queue_data[2];
    logic [KEEP_W-1:0] peer_queue_keep[2];
    logic peer_queue_last[2];
    logic peer_queue_ready;
    logic peer_queue_enqueue;
    logic peer_queue_dequeue;

    assign peer_queue_ready = peer_queue_count != 2;
    assign peer_queue_enqueue = !flush && !drop_peer_record && s_tvalid &&
                                selected_peer && link_up && peer_queue_ready;
    assign peer_queue_dequeue = !flush && link_up &&
                                peer_queue_count != 0 && m_peer_tready;

    always_comb begin
        selected_peer = destination_active ? destination_peer :
            (s_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] == ENDPOINT_ID);

        m_host_tdata = s_tdata;
        m_host_tkeep = s_tkeep;
        m_host_tlast = s_tlast;
        m_host_tvalid = !flush && !drop_peer_record && s_tvalid && !selected_peer;
        m_peer_tdata = peer_queue_data[peer_queue_read_pointer];
        m_peer_tkeep = peer_queue_keep[peer_queue_read_pointer];
        m_peer_tlast = peer_queue_last[peer_queue_read_pointer];
        m_peer_tvalid = !flush && link_up && peer_queue_count != 0;
        s_tready = !flush && (drop_peer_record ||
            (selected_peer ? (link_up && peer_queue_ready) : m_host_tready));
    end

    // A two-entry registered-occupancy queue breaks return payload selection
    // and destination decoding away from the distant Aurora CDC FIFO. Ready
    // depends only on local occupancy; steady dequeue/enqueue retains one beat
    // per cycle. Payload is inaccessible when count is zero and needs no reset.
    always_ff @(posedge aclk) begin : peer_output_queue
        if (!aresetn || flush || !link_up) begin
            peer_queue_count <= '0;
            peer_queue_read_pointer <= 1'b0;
            peer_queue_write_pointer <= 1'b0;
        end else begin
            if (peer_queue_enqueue) begin
                peer_queue_data[peer_queue_write_pointer] <= s_tdata;
                peer_queue_keep[peer_queue_write_pointer] <= s_tkeep;
                peer_queue_last[peer_queue_write_pointer] <= s_tlast;
                peer_queue_write_pointer <= !peer_queue_write_pointer;
            end
            if (peer_queue_dequeue)
                peer_queue_read_pointer <= !peer_queue_read_pointer;
            case ({peer_queue_enqueue, peer_queue_dequeue})
                2'b10: peer_queue_count <= peer_queue_count + 1'b1;
                2'b01: peer_queue_count <= peer_queue_count - 1'b1;
                default: begin end
            endcase
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            destination_active <= 1'b0;
            destination_peer <= 1'b0;
            drop_peer_record <= 1'b0;
            link_up_previous <= 1'b0;
            record_abort <= 1'b0;
        end else begin
            record_abort <= 1'b0;
            link_up_previous <= link_up;

            if (link_up_previous && !link_up &&
                ((destination_active && destination_peer) ||
                 peer_queue_count != 0)) begin
                // The remote endpoint aborts its partial ingress record at the
                // same transport-epoch boundary. Purge queued beats and consume
                // any local remainder so it can never resume after reconnect.
                drop_peer_record <= destination_active && destination_peer;
                record_abort <= 1'b1;
            end

            if (drop_peer_record) begin
                if (s_tvalid && s_tready && s_tlast) begin
                    drop_peer_record <= 1'b0;
                    destination_active <= 1'b0;
                    destination_peer <= 1'b0;
                end
            end else if (!destination_active) begin
                if (s_tvalid) begin
                    destination_peer <= selected_peer;
                    destination_active <= !(s_tready && s_tlast);
                end
            end else if (s_tvalid && s_tready && s_tlast) begin
                destination_active <= 1'b0;
                destination_peer <= 1'b0;
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && m_peer_tvalid && !m_peer_tready && !flush && link_up) begin
            assert ($stable(m_peer_tdata));
            assert ($stable(m_peer_tkeep));
            assert ($stable(m_peer_tlast));
        end
    end
`endif

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell peer egress requires a 512-bit canonical stream");
        if (ENDPOINT_ID == 0)
            $fatal(1, "QShell peer endpoint ID zero is reserved");
    end
endmodule
