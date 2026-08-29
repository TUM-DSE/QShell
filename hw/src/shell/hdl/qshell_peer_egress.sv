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

    // Both destinations terminate in the same explicit two-entry FF queue.
    // Destination selection is stored with each beat, and source readiness
    // depends only on local occupancy or deliberate link-down discard. This
    // prevents host/peer ready and Aurora health from reaching Pauli storage.
    logic [1:0] peer_queue_count;
    logic peer_queue_read_pointer;
    logic peer_queue_write_pointer;
    logic [DATA_W-1:0] data_slot0;
    logic [DATA_W-1:0] data_slot1;
    logic [KEEP_W-1:0] keep_slot0;
    logic [KEEP_W-1:0] keep_slot1;
    logic last_slot0;
    logic last_slot1;
    logic peer_slot0;
    logic peer_slot1;
    logic stale_peer_slot0;
    logic stale_peer_slot1;

    logic destination_active;
    logic destination_peer;
    logic selected_peer;
    logic head_peer;
    logic head_stale_bit;
    logic stale_peer_head;
    logic queued_peer_present;
    logic discard_input;
    logic discard_head;
    logic push;
    logic pop;
    logic link_up_previous;

    always_comb begin
        selected_peer = destination_active ? destination_peer :
            (s_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] == ENDPOINT_ID);

        if (peer_queue_read_pointer) begin
            m_host_tdata = data_slot1;
            m_host_tkeep = keep_slot1;
            m_host_tlast = last_slot1;
            m_peer_tdata = data_slot1;
            m_peer_tkeep = keep_slot1;
            m_peer_tlast = last_slot1;
            head_peer = peer_slot1;
            head_stale_bit = stale_peer_slot1;
        end else begin
            m_host_tdata = data_slot0;
            m_host_tkeep = keep_slot0;
            m_host_tlast = last_slot0;
            m_peer_tdata = data_slot0;
            m_peer_tkeep = keep_slot0;
            m_peer_tlast = last_slot0;
            head_peer = peer_slot0;
            head_stale_bit = stale_peer_slot0;
        end

        queued_peer_present =
            (peer_queue_count != 0 && head_peer) ||
            (peer_queue_count == 2 &&
             (peer_queue_read_pointer ? peer_slot0 : peer_slot1));
        stale_peer_head = head_peer && head_stale_bit;
        discard_input = selected_peer && !link_up;
        discard_head = peer_queue_count != 0 && head_peer &&
                       (!link_up || stale_peer_head);

        // There is intentionally no downstream-ready feedthrough. A queue
        // recovering from full occupancy has one refill bubble; otherwise a
        // simultaneous enqueue/dequeue sustains one beat per cycle.
        s_tready = !flush && (discard_input || peer_queue_count != 2);
        m_host_tvalid = !flush && peer_queue_count != 0 && !head_peer;
        m_peer_tvalid = !flush && link_up && peer_queue_count != 0 &&
                        head_peer && !stale_peer_head;
        push = s_tvalid && s_tready && !discard_input;
        pop = discard_head ||
              (m_host_tvalid && m_host_tready) ||
              (m_peer_tvalid && m_peer_tready);
    end

    always_ff @(posedge aclk) begin : destination_queue
        if (!aresetn || flush) begin
            peer_queue_count <= '0;
            peer_queue_read_pointer <= 1'b0;
            peer_queue_write_pointer <= 1'b0;
            destination_active <= 1'b0;
            destination_peer <= 1'b0;
            link_up_previous <= 1'b0;
            record_abort <= 1'b0;
        end else begin
            record_abort <= 1'b0;
            link_up_previous <= link_up;

            if (push) begin
                if (peer_queue_write_pointer) begin
                    data_slot1 <= s_tdata;
                    keep_slot1 <= s_tkeep;
                    last_slot1 <= s_tlast;
                    peer_slot1 <= selected_peer;
                    stale_peer_slot1 <= 1'b0;
                end else begin
                    data_slot0 <= s_tdata;
                    keep_slot0 <= s_tkeep;
                    last_slot0 <= s_tlast;
                    peer_slot0 <= selected_peer;
                    stale_peer_slot0 <= 1'b0;
                end
                peer_queue_write_pointer <= !peer_queue_write_pointer;
            end
            if (pop)
                peer_queue_read_pointer <= !peer_queue_read_pointer;
            case ({push, pop})
                2'b10: peer_queue_count <= peer_queue_count + 1'b1;
                2'b01: peer_queue_count <= peer_queue_count - 1'b1;
                default: peer_queue_count <= peer_queue_count;
            endcase

            if (s_tvalid && s_tready) begin
                if (!destination_active) begin
                    destination_peer <= selected_peer;
                    destination_active <= !s_tlast;
                end else if (s_tlast) begin
                    destination_active <= 1'b0;
                    destination_peer <= 1'b0;
                end
            end

            if (link_up_previous && !link_up) begin
                // Mark every queued peer beat stale. Stale bits do not suffer
                // epoch wraparound if a blocked host head spans reconnects.
                if (peer_slot0)
                    stale_peer_slot0 <= 1'b1;
                if (peer_slot1)
                    stale_peer_slot1 <= 1'b1;
            end

            if ((link_up_previous && !link_up &&
                 (queued_peer_present ||
                  (destination_active && destination_peer))) ||
                (s_tvalid && s_tready && discard_input &&
                 !destination_active)) begin
                // All queued peer beats and any incoming remainder are drained
                // while the link is down, so no old-epoch record can resume.
                record_abort <= 1'b1;
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && m_peer_tvalid && !m_peer_tready && !flush && link_up) begin
            assert($stable(m_peer_tdata));
            assert($stable(m_peer_tkeep));
            assert($stable(m_peer_tlast));
        end
        if (aresetn && m_host_tvalid && !m_host_tready && !flush) begin
            assert($stable(m_host_tdata));
            assert($stable(m_host_tkeep));
            assert($stable(m_host_tlast));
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
