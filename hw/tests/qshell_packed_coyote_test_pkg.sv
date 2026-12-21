`timescale 1ns/1ps

// Minimal, explicit Coyote type configuration for the source-backed host-write
// regression. Widths and PMTU match the generated QShell U280 simulation image.
package lynxTypes;
    function integer clog2s(input integer value);
        integer temp;
        begin
            if (value <= 1) return 1;
            temp = value - 1;
            for (clog2s = 0; temp > 0; clog2s++) temp = temp >> 1;
        end
    endfunction

    localparam integer AXI_DATA_BITS = 512;
    localparam integer AXIL_DATA_BITS = 64;
    localparam integer AXI_ADDR_BITS = 64;
    localparam integer AXI_ID_BITS = 2;
    localparam integer PADDR_BITS = 44;
    localparam integer LEN_BITS = 28;
    localparam integer PID_BITS = 6;
    localparam integer STRM_BITS = 2;
    localparam integer DEST_BITS = 4;
    localparam integer N_REGIONS_BITS = 1;
    localparam integer VADDR_BITS = 48;
    localparam integer OFFS_BITS = 6;
    localparam integer OPCODE_BITS = 5;
    localparam integer BEAT_LOG_BITS = 6;
    localparam integer BLEN_BITS = LEN_BITS - BEAT_LOG_BITS;
    localparam integer N_OUTSTANDING = 8;
    localparam integer N_OUTSTANDING_REGION = 4 * N_OUTSTANDING;
    localparam integer PMTU_HOST = 4096;
    localparam integer MAX_TRANSFER_SIZE = 128 * 1024 * 1024;
    localparam integer QDMA_N_QUEUES = 512;
    localparam integer QDMA_WR_QUEUE_START_IDX = QDMA_N_QUEUES / 2;
    localparam time INPUT_TIMING = 1ps;
    localparam time OUTPUT_TIMING = 1ps;

    typedef struct packed {
        logic [OPCODE_BITS-1:0] opcode;
        logic [STRM_BITS-1:0] strm;
        logic [N_REGIONS_BITS-1:0] vfid;
        logic [PID_BITS-1:0] pid;
        logic [DEST_BITS-1:0] dest;
        logic last;
        logic [VADDR_BITS-1:0] vaddr;
        logic [LEN_BITS-1:0] len;
        logic actv;
        logic host;
        logic [OFFS_BITS-1:0] offs;
        logic [128-OFFS_BITS-2-VADDR_BITS-LEN_BITS-1-DEST_BITS-N_REGIONS_BITS-PID_BITS-STRM_BITS-OPCODE_BITS-1:0] rsrvd;
    } req_t;

    typedef struct packed {
        logic [DEST_BITS-1:0] dest;
        logic [BLEN_BITS-1:0] len;
        logic [PID_BITS-1:0] pid;
    } mux_user_t;

    typedef struct packed {
        logic [PADDR_BITS-1:0] paddr;
        logic [LEN_BITS-1:0] len;
        logic last;
        logic [96-PADDR_BITS-LEN_BITS-2:0] rsrvd;
    } dma_req_t;

    typedef struct packed { logic done; } dma_rsp_t;

    typedef struct packed {
        logic [AXI_DATA_BITS-1:0] tdata;
        logic [31:0] tcrc;
        logic [15:0] len;
        logic [11:0] qid;
        logic has_cmpt;
        logic marker;
        logic [2:0] port_id;
        logic [6:0] ecc;
        logic [5:0] mty;
        logic [9:0] rsrvd;
    } qdma_c2h_data_t;

    typedef struct packed {
        logic [63:0] addr;
        logic [11:0] qid;
        logic error;
        logic [11:0] func;
        logic [2:0] port_id;
        logic [6:0] pfch_tag;
        logic [4:0] rsvrd;
    } qdma_c2h_cmd_t;
endpackage

interface metaIntf #(parameter type STYPE = lynxTypes::req_t) (
    input logic aclk,
    input logic aresetn
);
    logic valid;
    logic ready;
    STYPE data;
    modport s(input valid, data, output ready);
    modport m(output valid, data, input ready);
endinterface

interface AXI4S (
    input logic aclk,
    input logic aresetn
);
    logic [511:0] tdata;
    logic [63:0] tkeep;
    logic tlast, tvalid, tready;
    modport s(input tdata, tkeep, tlast, tvalid, output tready);
    modport m(output tdata, tkeep, tlast, tvalid, input tready);
endinterface

// Routed AXI stream interface used by Coyote local_credits_host_wr.
interface AXI4SR (
    input logic aclk,
    input logic aresetn
);
    logic [511:0] tdata;
    logic [63:0] tkeep;
    logic [5:0] tid;
    logic tlast, tvalid, tready;
    modport s(input tdata, tkeep, tid, tlast, tvalid, output tready);
    modport m(output tdata, tkeep, tid, tlast, tvalid, input tready);
endinterface

interface dmaIntf(input logic aclk);
    lynxTypes::dma_req_t req;
    lynxTypes::dma_rsp_t rsp;
    logic valid, ready;
    modport s(input req, valid, output ready, rsp);
endinterface

interface qdmaC2HIntf;
    lynxTypes::qdma_c2h_cmd_t req;
    logic valid, ready;
    modport m(output req, valid, input ready);
endinterface

interface qdmaC2HSts;
    logic valid, drop, error;
    logic [11:0] qid;
    logic last, cmp;
    modport s(input valid, qid, drop, error, last, cmp);
endinterface

interface qdmaC2HS;
    lynxTypes::qdma_c2h_data_t payload;
    logic tvalid, tready, tlast;
    modport m(output payload, tvalid, tlast, input tready);
endinterface
