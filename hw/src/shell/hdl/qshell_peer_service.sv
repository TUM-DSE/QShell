`timescale 1ns / 1ps

import lynxTypes::*;
import coyote_peer_pkg::*;

`include "axi_macros.svh"

// QShell on a Coyote peer link.
//
// The Coyote peer transport delivers only complete, intact frames and ends
// an epoch on every loss (coyote_peer_pkg). One frame carries one QShell
// record. This wrapper joins the link to the unchanged resident service:
//
//   * ingress: a peer record's source endpoint is overwritten with the
//     provisioned PEER_ENDPOINT_ID, so the producer's field is never trusted,
//     and the record joins the slot-0 host ingress at a record boundary with
//     fair arbitration. The same dispatcher, router and correction path
//     serve both sources; routes authorize the peer endpoint like any other.
//     Peer records are accepted only while the host has enabled peer
//     ingress (after admitting the endpoint); otherwise the link applies
//     backpressure.
//   * egress: an applied correction whose validated destination endpoint is
//     PEER_ENDPOINT_ID is sent to the peer; all other records keep the host
//     return. A record for the peer is discarded while the link is down.
//   * control: addresses [0, 0x800) of the service window reach the QShell
//     control target unchanged; [0x800, 0x1000) are the peer registers.
module qshell_peer_dynamic_service #(
    parameter logic [31:0] PEER_ENDPOINT_ID = 32'h8000_0001,
    parameter bit PACKED_HOST_RETURN_CAPABLE = 1'b0,
    parameter bit SLOT_TRACE_ENABLE = 1'b0,
    parameter bit SLOT_TRACE_FIFO = 1'b0
) (
    AXI4L.s     s_axi_ctrl,
    AXI4S.s     s_axis_host_in  [N_REGIONS],
    AXI4S.m     m_axis_host_in  [N_REGIONS],
    AXI4S.s     s_axis_host_out [N_REGIONS],
    AXI4S.m     m_axis_host_out [N_REGIONS],
    input logic [N_REGIONS-1:0] s_slot_decoupled,
    AXI4S.s     s_axis_peer_recv [N_PEER_LINKS],
    AXI4S.m     m_axis_peer_send [N_PEER_LINKS],
    input  peer_link_status_t  [N_PEER_LINKS-1:0] peer_status,
    output peer_link_control_t [N_PEER_LINKS-1:0] peer_control,
    input logic aclk,
    input logic aresetn
);
    AXI4S service_host_in [N_REGIONS] ();
    AXI4S service_host_out [N_REGIONS] ();
    AXI4L control_target_axi ();
    AXI4L peer_axi ();
    AXI4L window_axi ();

    // Peer link state seen by QShell, registered once at the boundary.
    logic link_up;
    always_ff @(posedge aclk) begin
        if (!aresetn)
            link_up <= 1'b0;
        else
            link_up <= peer_status[0].link_up;
    end

    logic ingress_enable;
    logic [63:0] ingress_records, ingress_held_cycles;
    logic [63:0] egress_records, egress_discarded_records;
    logic ingress_record_done, egress_record_done, egress_record_discarded;

    // ------------------------------------------------------------------
    // Ingress
    // ------------------------------------------------------------------
    for (genvar slot = 1; slot < N_REGIONS; slot++) begin : g_host_in_passthrough
        `AXIS_ASSIGN(s_axis_host_in[slot], service_host_in[slot])
    end

    qshell_peer_ingress_arbiter #(
        .ENDPOINT_ID(PEER_ENDPOINT_ID)
    ) inst_ingress (
        .aclk(aclk),
        .aresetn(aresetn),
        .peer_enable(ingress_enable),
        .s_host_tdata(s_axis_host_in[0].tdata),
        .s_host_tkeep(s_axis_host_in[0].tkeep),
        .s_host_tlast(s_axis_host_in[0].tlast),
        .s_host_tvalid(s_axis_host_in[0].tvalid),
        .s_host_tready(s_axis_host_in[0].tready),
        .s_peer_tdata(s_axis_peer_recv[0].tdata),
        .s_peer_tkeep(s_axis_peer_recv[0].tkeep),
        .s_peer_tlast(s_axis_peer_recv[0].tlast),
        .s_peer_tvalid(s_axis_peer_recv[0].tvalid),
        .s_peer_tready(s_axis_peer_recv[0].tready),
        .m_tdata(service_host_in[0].tdata),
        .m_tkeep(service_host_in[0].tkeep),
        .m_tlast(service_host_in[0].tlast),
        .m_tvalid(service_host_in[0].tvalid),
        .m_tready(service_host_in[0].tready),
        .peer_record_done(ingress_record_done)
    );

    // ------------------------------------------------------------------
    // Service
    // ------------------------------------------------------------------
    qshell_dynamic_service #(
        .PACKED_HOST_RETURN_CAPABLE(PACKED_HOST_RETURN_CAPABLE),
        .SLOT_TRACE_ENABLE(SLOT_TRACE_ENABLE),
        .SLOT_TRACE_FIFO(SLOT_TRACE_FIFO)
    ) inst_dynamic_service (
        .s_axi_ctrl(control_target_axi),
        .s_axis_host_in(service_host_in),
        .m_axis_host_in(m_axis_host_in),
        .s_axis_host_out(s_axis_host_out),
        .m_axis_host_out(service_host_out),
        .s_slot_decoupled(s_slot_decoupled),
        .aclk(aclk),
        .aresetn(aresetn)
    );

    // ------------------------------------------------------------------
    // Egress
    // ------------------------------------------------------------------
    for (genvar slot = 1; slot < N_REGIONS; slot++) begin : g_host_out_passthrough
        `AXIS_ASSIGN(service_host_out[slot], m_axis_host_out[slot])
    end

    qshell_peer_egress #(
        .ENDPOINT_ID(PEER_ENDPOINT_ID)
    ) inst_egress (
        .aclk(aclk),
        .aresetn(aresetn),
        .flush(1'b0),
        .link_up(link_up),
        .s_tdata(service_host_out[0].tdata),
        .s_tkeep(service_host_out[0].tkeep),
        .s_tlast(service_host_out[0].tlast),
        .s_tvalid(service_host_out[0].tvalid),
        .s_tready(service_host_out[0].tready),
        .m_host_tdata(m_axis_host_out[0].tdata),
        .m_host_tkeep(m_axis_host_out[0].tkeep),
        .m_host_tlast(m_axis_host_out[0].tlast),
        .m_host_tvalid(m_axis_host_out[0].tvalid),
        .m_host_tready(m_axis_host_out[0].tready),
        .m_peer_tdata(m_axis_peer_send[0].tdata),
        .m_peer_tkeep(m_axis_peer_send[0].tkeep),
        .m_peer_tlast(m_axis_peer_send[0].tlast),
        .m_peer_tvalid(m_axis_peer_send[0].tvalid),
        .m_peer_tready(m_axis_peer_send[0].tready),
        .peer_record_sent(egress_record_done),
        .record_abort(egress_record_discarded)
    );

    // ------------------------------------------------------------------
    // Control window split and peer registers
    // ------------------------------------------------------------------
    // The service window is 4 KiB; decode within it.
    always_comb begin
        window_axi.awaddr = {{(AXI_ADDR_BITS-12){1'b0}}, s_axi_ctrl.awaddr[11:0]};
        window_axi.awprot = s_axi_ctrl.awprot;
        window_axi.awqos = s_axi_ctrl.awqos;
        window_axi.awregion = s_axi_ctrl.awregion;
        window_axi.awvalid = s_axi_ctrl.awvalid;
        s_axi_ctrl.awready = window_axi.awready;
        window_axi.wdata = s_axi_ctrl.wdata;
        window_axi.wstrb = s_axi_ctrl.wstrb;
        window_axi.wvalid = s_axi_ctrl.wvalid;
        s_axi_ctrl.wready = window_axi.wready;
        s_axi_ctrl.bresp = window_axi.bresp;
        s_axi_ctrl.bvalid = window_axi.bvalid;
        window_axi.bready = s_axi_ctrl.bready;
        window_axi.araddr = {{(AXI_ADDR_BITS-12){1'b0}}, s_axi_ctrl.araddr[11:0]};
        window_axi.arprot = s_axi_ctrl.arprot;
        window_axi.arqos = s_axi_ctrl.arqos;
        window_axi.arregion = s_axi_ctrl.arregion;
        window_axi.arvalid = s_axi_ctrl.arvalid;
        s_axi_ctrl.arready = window_axi.arready;
        s_axi_ctrl.rdata = window_axi.rdata;
        s_axi_ctrl.rresp = window_axi.rresp;
        s_axi_ctrl.rvalid = window_axi.rvalid;
        window_axi.rready = s_axi_ctrl.rready;
    end

    axil_address_splitter #(
        .SHELL_BYTES(64'h800),
        .SERVICE_BASE(64'h800),
        .SERVICE_BYTES(64'h800)
    ) inst_control_split (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_axi(window_axi),
        .m_axi_shell(control_target_axi),
        .m_axi_service(peer_axi)
    );

    qshell_peer_control #(
        .ENDPOINT_ID(PEER_ENDPOINT_ID)
    ) inst_peer_control (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_axi(peer_axi),
        .peer_status(peer_status[0]),
        .peer_control(peer_control[0]),
        .ingress_enable(ingress_enable),
        .ingress_records(ingress_records),
        .ingress_held_cycles(ingress_held_cycles),
        .egress_records(egress_records),
        .egress_discarded_records(egress_discarded_records)
    );

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            ingress_records <= '0;
            ingress_held_cycles <= '0;
            egress_records <= '0;
            egress_discarded_records <= '0;
        end else begin
            if (ingress_record_done) ingress_records <= ingress_records + 1'b1;
            if (s_axis_peer_recv[0].tvalid && !s_axis_peer_recv[0].tready)
                ingress_held_cycles <= ingress_held_cycles + 1'b1;
            if (egress_record_done) egress_records <= egress_records + 1'b1;
            if (egress_record_discarded) egress_discarded_records <= egress_discarded_records + 1'b1;
        end
    end

    initial begin
        if (N_PEER_LINKS != 1)
            $fatal(1, "QShell supports one peer link");
        if (PEER_ENDPOINT_ID == 0)
            $fatal(1, "QShell peer endpoint ID zero is reserved");
    end
endmodule

// Two-input record arbiter for the slot-0 ingress. Ownership changes only
// between records; simultaneous records alternate, so either input waits for
// at most one record of the other. The first beat of every peer record
// carries the provisioned source endpoint. A peer record starts only while
// peer_enable is set; a started record always completes. A first beat that
// is offered and not yet accepted keeps its input selected, so the output
// stays stable while it waits.
module qshell_peer_ingress_arbiter #(
    parameter logic [31:0] ENDPOINT_ID = 32'h8000_0001,
    parameter int DATA_W = 512,
    parameter int KEEP_W = DATA_W / 8
) (
    input  logic              aclk,
    input  logic              aresetn,
    input  logic              peer_enable,
    input  logic [DATA_W-1:0] s_host_tdata,
    input  logic [KEEP_W-1:0] s_host_tkeep,
    input  logic              s_host_tlast,
    input  logic              s_host_tvalid,
    output logic              s_host_tready,
    input  logic [DATA_W-1:0] s_peer_tdata,
    input  logic [KEEP_W-1:0] s_peer_tkeep,
    input  logic              s_peer_tlast,
    input  logic              s_peer_tvalid,
    output logic              s_peer_tready,
    output logic [DATA_W-1:0] m_tdata,
    output logic [KEEP_W-1:0] m_tkeep,
    output logic              m_tlast,
    output logic              m_tvalid,
    input  logic              m_tready,
    output logic              peer_record_done
);
    `include "qshell_abi_generated.svh"

    logic owner_active;
    logic owner_peer;
    logic offer_active;
    logic offer_peer;
    logic prefer_peer;
    logic peer_eligible;
    logic selected_peer;

    assign peer_eligible = s_peer_tvalid && peer_enable;

    always_comb begin
        selected_peer = owner_active ? owner_peer :
            offer_active ? offer_peer :
            (peer_eligible && (!s_host_tvalid || prefer_peer));
        s_host_tready = 1'b0;
        s_peer_tready = 1'b0;
        if (selected_peer) begin
            m_tdata = s_peer_tdata;
            if (!owner_active)
                m_tdata[QSHELL_SOURCE_ENDPOINT_ID_LSB +: 32] = ENDPOINT_ID;
            m_tkeep = s_peer_tkeep;
            m_tlast = s_peer_tlast;
            m_tvalid = s_peer_tvalid;
            s_peer_tready = m_tready;
        end else begin
            m_tdata = s_host_tdata;
            m_tkeep = s_host_tkeep;
            m_tlast = s_host_tlast;
            m_tvalid = s_host_tvalid;
            s_host_tready = m_tready;
        end
    end

    assign peer_record_done = selected_peer && m_tvalid && m_tready && m_tlast;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            owner_active <= 1'b0;
            owner_peer <= 1'b0;
            offer_active <= 1'b0;
            offer_peer <= 1'b0;
            prefer_peer <= 1'b1;
        end else if (m_tvalid && m_tready) begin
            offer_active <= 1'b0;
            if (m_tlast) begin
                owner_active <= 1'b0;
                prefer_peer <= !selected_peer;
            end else begin
                owner_active <= 1'b1;
                owner_peer <= selected_peer;
            end
        end else if (m_tvalid && !owner_active) begin
            offer_active <= 1'b1;
            offer_peer <= selected_peer;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge aclk) begin
        if (aresetn && $past(aresetn) && $past(m_tvalid && !m_tready)) begin
            assert (m_tvalid);
            assert (m_tdata == $past(m_tdata) && m_tkeep == $past(m_tkeep) &&
                    m_tlast == $past(m_tlast));
        end
    end
`endif

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell peer ingress requires a 512-bit canonical stream");
    end
endmodule

// Selects the peer or the host return by the validated destination endpoint
// in each record's first beat. Both destinations share one two-entry queue
// whose source ready depends only on local occupancy, so link state cannot
// reach the correction path's ready. Peer beats are discarded while the link
// is down; a peer record cut by a link loss is discarded to its end and
// reported once.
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
    output logic              peer_record_sent,
    output logic              record_abort
);
    `include "qshell_abi_generated.svh"

    logic [1:0] count;
    logic rd_ptr, wr_ptr;
    logic [DATA_W-1:0] data_q [2];
    logic [KEEP_W-1:0] keep_q [2];
    logic [1:0] last_q, peer_q, stale_q;

    logic destination_active, destination_peer, selected_peer;
    logic head_peer, head_stale, head_last;
    logic discard_input, discard_head, push, pop;
    logic link_up_q;

    always_comb begin
        selected_peer = destination_active ? destination_peer :
            (s_tdata[QSHELL_DESTINATION_ENDPOINT_ID_LSB +: 32] == ENDPOINT_ID);
        head_peer = peer_q[rd_ptr];
        head_stale = stale_q[rd_ptr];
        head_last = last_q[rd_ptr];
        m_host_tdata = data_q[rd_ptr];
        m_host_tkeep = keep_q[rd_ptr];
        m_host_tlast = head_last;
        m_peer_tdata = data_q[rd_ptr];
        m_peer_tkeep = keep_q[rd_ptr];
        m_peer_tlast = head_last;

        discard_input = selected_peer && !link_up;
        discard_head = count != 0 && head_peer && (!link_up || head_stale);
        s_tready = !flush && (discard_input || count != 2);
        m_host_tvalid = !flush && count != 0 && !head_peer;
        m_peer_tvalid = !flush && link_up && count != 0 && head_peer && !head_stale;
        push = s_tvalid && s_tready && !discard_input;
        pop = discard_head || (m_host_tvalid && m_host_tready) ||
              (m_peer_tvalid && m_peer_tready);
    end

    assign peer_record_sent = m_peer_tvalid && m_peer_tready && m_peer_tlast;

    always_ff @(posedge aclk) begin
        if (push) begin
            data_q[wr_ptr] <= s_tdata;
            keep_q[wr_ptr] <= s_tkeep;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn || flush) begin
            count <= '0;
            rd_ptr <= 1'b0;
            wr_ptr <= 1'b0;
            destination_active <= 1'b0;
            destination_peer <= 1'b0;
            link_up_q <= 1'b0;
            record_abort <= 1'b0;
            last_q <= '0;
            peer_q <= '0;
            stale_q <= '0;
        end else begin
            link_up_q <= link_up;
            if (push) begin
                last_q[wr_ptr] <= s_tlast;
                peer_q[wr_ptr] <= selected_peer;
                stale_q[wr_ptr] <= 1'b0;
                wr_ptr <= !wr_ptr;
            end
            if (pop)
                rd_ptr <= !rd_ptr;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: ;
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
            if (link_up_q && !link_up) begin
                // Queued peer beats belong to the ended epoch.
                if (peer_q[0]) stale_q[0] <= 1'b1;
                if (peer_q[1]) stale_q[1] <= 1'b1;
            end
            // One report per peer record that does not reach the link
            // whole: its final beat is discarded.
            record_abort <= (s_tvalid && s_tready && discard_input && s_tlast) ||
                            (discard_head && head_last);
        end
    end

    initial begin
        if (DATA_W != 512 || KEEP_W != 64)
            $fatal(1, "QShell peer egress requires a 512-bit canonical stream");
        if (ENDPOINT_ID == 0)
            $fatal(1, "QShell peer endpoint ID zero is reserved");
    end
endmodule

// Peer registers, offsets within [0x800, 0x1000) of the service window
// (rebased to 0 here). All registers are 64-bit.
//   0x000  identity: [63:48] wire contract version, [47:32] interface version, [31:0] endpoint ID
//   0x008  link: [0] link_up, [4:1] lane_up, [5] channel_up, [6] ingress enabled,
//          [31:16] fault (since epoch start), [47:32] last_fault
//   0x010  [31:0] epoch, [63:32] epochs ended
//   0x018  receive frames          0x020  receive beats
//   0x028  [31:0] receive frames dropped, [63:32] transmit beats discarded
//   0x030  transmit frames         0x038  transmit beats
//   0x040  [31:0] integrity errors, [63:32] soft errors
//   0x048  [31:0] hard errors, [63:32] pause requests
//   0x050  pause cycles
//   0x058  [15:0] receive buffer high water, [31:16] capacity (beats)
//   0x060  QShell: peer records admitted to the dispatcher
//   0x068  QShell: cycles a peer record was held at ingress
//   0x070  QShell: records sent to the peer
//   0x078  QShell: peer records discarded at egress (link down)
//   0x080  control (read/write): [0] link reset request, [1] clear faults,
//          [4:2] loopback, [8] peer ingress enable
//   0x088  control reads received (AXI4-Lite read transactions)
//   0x090  control writes received (AXI4-Lite write transactions)
// Unused offsets read as zero and ignore writes: a host access can reach this
// block together with transactions to the neighbouring words, and an error
// response to any of them would fail the host access.
module qshell_peer_control #(
    parameter logic [31:0] ENDPOINT_ID = 32'h8000_0001,
    parameter logic [15:0] WIRE_CONTRACT_VERSION = 16'd1
) (
    input  logic aclk,
    input  logic aresetn,
    AXI4L.s      s_axi,
    input  peer_link_status_t  peer_status,
    output peer_link_control_t peer_control,
    output logic ingress_enable,
    input  logic [63:0] ingress_records,
    input  logic [63:0] ingress_held_cycles,
    input  logic [63:0] egress_records,
    input  logic [63:0] egress_discarded_records
);
    logic [8:0] control_q;
    logic [63:0] read_data;
    logic [10:0] read_offset;
    logic [63:0] control_reads, control_writes;

    assign peer_control.reset_request = control_q[0];
    assign peer_control.clear_faults = control_q[1];
    assign peer_control.loopback = control_q[4:2];
    assign ingress_enable = control_q[8];

    always_comb begin
        read_data = '0;
        case ({read_offset[10:3], 3'b000})
            11'h000: read_data = {WIRE_CONTRACT_VERSION, 16'(PEER_INTERFACE_VERSION), ENDPOINT_ID};
            11'h008: read_data = {16'd0, peer_status.last_fault, peer_status.fault, 9'd0,
                                  ingress_enable, peer_status.channel_up, peer_status.lane_up,
                                  peer_status.link_up};
            11'h010: read_data = {peer_status.epochs_ended, peer_status.epoch};
            11'h018: read_data = peer_status.rx_frames;
            11'h020: read_data = peer_status.rx_beats;
            11'h028: read_data = {peer_status.tx_discarded_beats, peer_status.rx_dropped_frames};
            11'h030: read_data = peer_status.tx_frames;
            11'h038: read_data = peer_status.tx_beats;
            11'h040: read_data = {peer_status.soft_errors, peer_status.integrity_errors};
            11'h048: read_data = {peer_status.pause_requests, peer_status.hard_errors};
            11'h050: read_data = peer_status.pause_cycles;
            11'h058: read_data = {32'd0, peer_status.rx_buffer_capacity, peer_status.rx_buffer_high_water};
            11'h060: read_data = ingress_records;
            11'h068: read_data = ingress_held_cycles;
            11'h070: read_data = egress_records;
            11'h078: read_data = egress_discarded_records;
            11'h080: read_data = {55'd0, control_q};
            11'h088: read_data = control_reads;
            11'h090: read_data = control_writes;
            default: read_data = '0;
        endcase
    end

    // Reads: one outstanding, address captured, response registered.
    logic read_pending;
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            read_pending <= 1'b0;
            s_axi.rvalid <= 1'b0;
            control_reads <= '0;
        end else begin
            if (s_axi.rvalid && s_axi.rready)
                s_axi.rvalid <= 1'b0;
            if (s_axi.arvalid && s_axi.arready) begin
                read_offset <= s_axi.araddr[10:0];
                read_pending <= 1'b1;
                control_reads <= control_reads + 1'b1;
            end
            if (read_pending && !s_axi.rvalid) begin
                s_axi.rdata <= read_data;
                s_axi.rresp <= 2'b00;
                s_axi.rvalid <= 1'b1;
                read_pending <= 1'b0;
            end
        end
    end
    assign s_axi.arready = !read_pending && !s_axi.rvalid;

    // Writes: address and data are collected independently.
    logic aw_held, w_held;
    logic [10:0] write_offset;
    logic [63:0] write_data;
    logic [7:0] write_strb;
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            aw_held <= 1'b0;
            w_held <= 1'b0;
            s_axi.bvalid <= 1'b0;
            control_q <= '0;
            control_writes <= '0;
        end else begin
            if (s_axi.bvalid && s_axi.bready)
                s_axi.bvalid <= 1'b0;
            if (s_axi.awvalid && s_axi.awready) begin
                aw_held <= 1'b1;
                write_offset <= s_axi.awaddr[10:0];
            end
            if (s_axi.wvalid && s_axi.wready) begin
                w_held <= 1'b1;
                write_data <= s_axi.wdata;
                write_strb <= s_axi.wstrb;
            end
            if (aw_held && w_held && !s_axi.bvalid) begin
                aw_held <= 1'b0;
                w_held <= 1'b0;
                s_axi.bvalid <= 1'b1;
                s_axi.bresp <= 2'b00;
                control_writes <= control_writes + 1'b1;
                if ({write_offset[10:3], 3'b000} == 11'h080) begin
                    if (write_strb[0]) control_q[7:0] <= write_data[7:0];
                    if (write_strb[1]) control_q[8] <= write_data[8];
                end
            end
        end
    end
    assign s_axi.awready = !aw_held && !s_axi.bvalid;
    assign s_axi.wready = !w_held && !s_axi.bvalid;
endmodule
