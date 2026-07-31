`timescale 1ns / 1ps

import lynxTypes::*;

module qshell_control_target (
    AXI4L.s s_axi_ctrl,
    input logic aclk,
    input logic aresetn
);
    `include "qshell_abi_generated.svh"

    localparam logic [63:0] CONTROL_MAGIC = 64'h0000_0000_3143_5351; // "QSC1"
    localparam logic [15:0] CONTROL_ABI_VERSION = 16'd1;
    localparam int COMMAND_BYTES = 64;
    localparam int RESPONSE_BYTES = 64;

    localparam logic [11:0] REG_MAGIC = 12'h000;
    localparam logic [11:0] REG_VERSION = 12'h008;
    localparam logic [11:0] REG_STATUS = 12'h010;
    localparam logic [11:0] REG_DOORBELL = 12'h018;
    localparam logic [11:0] REG_ACK = 12'h020;
    localparam logic [11:0] REG_RESPONSE_INFO = 12'h028;
    localparam logic [11:0] REG_LIVE_ROUTE = 12'h030;
    localparam logic [11:0] REG_SNAPSHOT_GENERATION = 12'h038;
    localparam logic [11:0] COMMAND_BASE = 12'h100;
    localparam logic [11:0] RESPONSE_BASE = 12'h180;

    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_EXECUTE = 2'd1;
    localparam logic [1:0] STATE_DONE = 2'd2;

    localparam logic [15:0] RESULT_SUCCESS = 16'd0;
    localparam logic [15:0] RESULT_MALFORMED = 16'd2;
    localparam logic [15:0] RESULT_UNSUPPORTED = 16'd3;
    localparam logic [15:0] RESULT_INVALID_BODY = 16'd4;
    localparam logic [15:0] RESULT_NOT_FOUND = 16'd5;
    localparam logic [15:0] RESULT_CONFLICT = 16'd6;

    localparam logic [15:0] CONTROL_RESPONSE_FLAG = 16'h0001;

    logic [1:0] state;
    logic [511:0] command_buffer;
    logic [511:0] response_buffer;
    logic [15:0] submitted_bytes;
    logic [15:0] response_bytes;
    logic [15:0] response_result;
    logic [31:0] response_request_id;

    logic route_valid;
    logic [351:0] route_live;
    logic service_state_valid;
    logic [63:0] service_state_live;
    logic quiesced;
    logic faulted;
    logic [31:0] reset_generation;
    logic [31:0] snapshot_generation;
    logic [63:0] accepted_commands;
    logic [63:0] rejected_commands;
    logic [63:0] readback_commands;

    logic aw_held;
    logic w_held;
    logic [AXI_ADDR_BITS-1:0] held_awaddr;
    logic [2:0] held_awprot;
    logic [AXIL_DATA_BITS-1:0] held_wdata;
    logic [AXIL_DATA_BITS/8-1:0] held_wstrb;
    logic bvalid;
    logic [1:0] bresp;
    logic rvalid;
    logic [1:0] rresp;
    logic [AXIL_DATA_BITS-1:0] rdata;

    logic aw_accept;
    logic w_accept;
    logic write_commit;
    logic [AXI_ADDR_BITS-1:0] write_addr;
    logic [AXIL_DATA_BITS-1:0] write_data;
    logic [AXIL_DATA_BITS/8-1:0] write_strb;
    logic write_allowed;

    function automatic logic is_command_word(input logic [11:0] address);
        is_command_word = address >= COMMAND_BASE &&
                          address < COMMAND_BASE + COMMAND_BYTES &&
                          address[2:0] == 3'b000;
    endfunction

    function automatic logic is_response_word(input logic [11:0] address);
        is_response_word = address >= RESPONSE_BASE &&
                           address < RESPONSE_BASE + RESPONSE_BYTES &&
                           address[2:0] == 3'b000;
    endfunction

    function automatic logic command_header_valid;
        logic [15:0] body_bytes;
        begin
            body_bytes = command_buffer[QSHELL_V2_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            command_header_valid =
                submitted_bytes >= QSHELL_V2_CONTROL_HEADER_BYTES &&
                submitted_bytes <= COMMAND_BYTES &&
                command_buffer[QSHELL_V2_CONTROL_HEADER_FLAGS_LSB +: 16] == 16'd0 &&
                command_buffer[QSHELL_V2_CONTROL_HEADER_REQUEST_ID_LSB +: 32] != 32'd0 &&
                command_buffer[QSHELL_V2_CONTROL_HEADER_BODY_VERSION_LSB +: 16] == 16'd1 &&
                body_bytes == submitted_bytes - QSHELL_V2_CONTROL_HEADER_BYTES &&
                command_buffer[QSHELL_V2_CONTROL_HEADER_RESERVED_LSB +: 32] == 32'd0;
        end
    endfunction

    task automatic finish_response(
        input logic [15:0] opcode,
        input logic [31:0] request_id,
        input logic [15:0] result,
        input logic [15:0] body_bytes,
        input logic [383:0] body,
        input logic count_readback
    );
        logic [511:0] next_response;
        begin
            next_response = '0;
            next_response[QSHELL_V2_CONTROL_HEADER_OPCODE_LSB +: 16] = opcode;
            next_response[QSHELL_V2_CONTROL_HEADER_FLAGS_LSB +: 16] = CONTROL_RESPONSE_FLAG;
            next_response[QSHELL_V2_CONTROL_HEADER_REQUEST_ID_LSB +: 32] = request_id;
            next_response[QSHELL_V2_CONTROL_HEADER_BODY_VERSION_LSB +: 16] = 16'd1;
            next_response[QSHELL_V2_CONTROL_HEADER_BODY_BYTES_LSB +: 16] = body_bytes;
            next_response[128 +: 384] = body;
            response_buffer <= next_response;
            response_bytes <= QSHELL_V2_CONTROL_HEADER_BYTES + body_bytes;
            response_result <= result;
            response_request_id <= request_id;
            state <= STATE_DONE;
            if (result == RESULT_SUCCESS) begin
                accepted_commands <= accepted_commands + 1'b1;
                if (count_readback)
                    readback_commands <= readback_commands + 1'b1;
            end else begin
                rejected_commands <= rejected_commands + 1'b1;
            end
        end
    endtask

    task automatic execute_command;
        logic [15:0] opcode;
        logic [31:0] request_id;
        logic [15:0] body_bytes;
        logic [383:0] response_body;
        logic [31:0] key;
        logic [31:0] next_snapshot_generation;
        begin
            opcode = command_buffer[QSHELL_V2_CONTROL_HEADER_OPCODE_LSB +: 16];
            request_id = command_buffer[QSHELL_V2_CONTROL_HEADER_REQUEST_ID_LSB +: 32];
            body_bytes = command_buffer[QSHELL_V2_CONTROL_HEADER_BODY_BYTES_LSB +: 16];
            response_body = '0;

            if (!command_header_valid()) begin
                finish_response(opcode, request_id, RESULT_MALFORMED, 16'd0, '0, 1'b0);
            end else begin
                case (opcode)
                    16'd1: begin // install_route
                        if (body_bytes != QSHELL_V2_INSTALL_ROUTE_V1_BYTES ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_CAPABILITY_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_SOURCE_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_DECODER_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_CORRECTION_ENDPOINT_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_SYNDROME_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_CORRECTION_SCHEMA_ID_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_INITIAL_ROUTE_VERSION_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_OUTPUT_WINDOW_ROUNDS_LSB + 31] ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_QUEUE_LIMIT_RECORDS_LSB +: 32] == 32'd0 ||
                            command_buffer[128 + QSHELL_V2_INSTALL_ROUTE_V1_QUEUE_LIMIT_RECORDS_LSB + 31]) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (route_valid) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT, 16'd0, '0, 1'b0);
                        end else begin
                            route_live <= command_buffer[128 +: 352];
                            route_valid <= 1'b1;
                            response_body[0 +: 352] = command_buffer[128 +: 352];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_INSTALL_ROUTE_V1_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    16'd3: begin // remove_route
                        key = command_buffer[128 +: 32];
                        if (body_bytes != QSHELL_V2_REMOVE_ROUTE_V1_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (!route_valid || route_live[0 +: 32] != key) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND, 16'd0, '0, 1'b0);
                        end else begin
                            route_valid <= 1'b0;
                            route_live <= '0;
                            response_body[0 +: 32] = key;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_REMOVE_ROUTE_V1_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    16'd4: begin // read_route
                        key = command_buffer[128 +: 32];
                        if (body_bytes != QSHELL_V2_READ_ROUTE_V1_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (!route_valid || route_live[0 +: 32] != key) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND, 16'd0, '0, 1'b1);
                        end else begin
                            response_body[0 +: 352] = route_live;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_INSTALL_ROUTE_V1_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd16: begin // set_service_state
                        if (body_bytes != QSHELL_V2_SET_SERVICE_STATE_V1_BYTES ||
                            command_buffer[128 +: 32] == 32'd0 ||
                            command_buffer[128 + 32 +: 8] > 8'd1 ||
                            command_buffer[128 + 40 +: 8] > 8'd1 ||
                            command_buffer[128 + 48 +: 16] != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (service_state_valid &&
                                     service_state_live[0 +: 32] !=
                                         command_buffer[128 +: 32]) begin
                            finish_response(opcode, request_id, RESULT_CONFLICT, 16'd0, '0, 1'b0);
                        end else begin
                            service_state_live <= command_buffer[128 +: 64];
                            service_state_valid <= 1'b1;
                            response_body[0 +: 64] = command_buffer[128 +: 64];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_SET_SERVICE_STATE_V1_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    16'd17: begin // read_service_state
                        key = command_buffer[128 +: 32];
                        if (body_bytes != QSHELL_V2_READ_SERVICE_STATE_V1_BYTES || key == 32'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else if (!service_state_valid || service_state_live[0 +: 32] != key) begin
                            finish_response(opcode, request_id, RESULT_NOT_FOUND, 16'd0, '0, 1'b1);
                        end else begin
                            response_body[0 +: 64] = service_state_live;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_SET_SERVICE_STATE_V1_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd32: begin // snapshot_counters
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            next_snapshot_generation = snapshot_generation + 1'b1;
                            snapshot_generation <= next_snapshot_generation;
                            response_body[0 +: 32] = next_snapshot_generation;
                            response_body[32 +: 32] = reset_generation;
                            response_body[64 +: 64] = accepted_commands + 1'b1;
                            response_body[128 +: 64] = rejected_commands;
                            response_body[192 +: 64] = readback_commands + 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_COUNTER_SNAPSHOT_V1_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd33: begin // get_control_status
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            response_body[0 +: 32] = reset_generation;
                            response_body[32 +: 8] = {7'd0, route_valid};
                            response_body[40 +: 8] = {7'd0, service_state_valid};
                            response_body[48 +: 8] = {7'd0, quiesced};
                            response_body[56 +: 8] = {7'd0, faulted};
                            response_body[64 +: 32] = snapshot_generation;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_CONTROL_STATUS_V1_BYTES,
                                            response_body, 1'b1);
                        end
                    end

                    16'd34: begin // set_quiesce
                        if (body_bytes != QSHELL_V2_SET_QUIESCE_V1_BYTES ||
                            command_buffer[128 +: 8] > 8'd1 ||
                            command_buffer[136 +: 56] != 56'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            quiesced <= command_buffer[128];
                            response_body[0 +: 64] = command_buffer[128 +: 64];
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_SET_QUIESCE_V1_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    16'd255: begin // reset_epoch
                        if (body_bytes != 16'd0) begin
                            finish_response(opcode, request_id, RESULT_INVALID_BODY, 16'd0, '0, 1'b0);
                        end else begin
                            route_valid <= 1'b0;
                            route_live <= '0;
                            service_state_valid <= 1'b0;
                            service_state_live <= '0;
                            quiesced <= 1'b0;
                            faulted <= 1'b0;
                            command_buffer <= '0;
                            submitted_bytes <= '0;
                            reset_generation <= reset_generation + 1'b1;
                            response_body[0 +: 32] = reset_generation + 1'b1;
                            finish_response(opcode, request_id, RESULT_SUCCESS,
                                            QSHELL_V2_RESET_EPOCH_RESPONSE_V1_BYTES,
                                            response_body, 1'b0);
                        end
                    end

                    default:
                        finish_response(opcode, request_id, RESULT_UNSUPPORTED, 16'd0, '0, 1'b0);
                endcase
            end
        end
    endtask

    always_comb begin
        s_axi_ctrl.awready = !aw_held && !bvalid;
        s_axi_ctrl.wready = !w_held && !bvalid;
        s_axi_ctrl.bvalid = bvalid;
        s_axi_ctrl.bresp = bresp;
        s_axi_ctrl.arready = !rvalid;
        s_axi_ctrl.rvalid = rvalid;
        s_axi_ctrl.rresp = rresp;
        s_axi_ctrl.rdata = rdata;

        aw_accept = s_axi_ctrl.awvalid && s_axi_ctrl.awready;
        w_accept = s_axi_ctrl.wvalid && s_axi_ctrl.wready;
        write_commit = !bvalid && (aw_held || aw_accept) && (w_held || w_accept);
        write_addr = aw_held ? held_awaddr : s_axi_ctrl.awaddr;
        write_data = w_held ? held_wdata : s_axi_ctrl.wdata;
        write_strb = w_held ? held_wstrb : s_axi_ctrl.wstrb;

        write_allowed = 1'b0;
        if (is_command_word(write_addr[11:0])) begin
            write_allowed = state == STATE_IDLE;
        end else if (write_addr[11:0] == REG_DOORBELL) begin
            write_allowed = state == STATE_IDLE && write_strb == 8'hff &&
                            write_data[63] && write_data[62:16] == 47'd0 &&
                            write_data[15:0] >= QSHELL_V2_CONTROL_HEADER_BYTES &&
                            write_data[15:0] <= COMMAND_BYTES;
        end else if (write_addr[11:0] == REG_ACK) begin
            write_allowed = state == STATE_DONE && write_strb == 8'hff &&
                            write_data[63] && write_data[62:32] == 31'd0 &&
                            write_data[31:0] == response_request_id;
        end
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            state <= STATE_IDLE;
            command_buffer <= '0;
            response_buffer <= '0;
            submitted_bytes <= '0;
            response_bytes <= '0;
            response_result <= '0;
            response_request_id <= '0;
            route_valid <= 1'b0;
            route_live <= '0;
            service_state_valid <= 1'b0;
            service_state_live <= '0;
            quiesced <= 1'b0;
            faulted <= 1'b0;
            reset_generation <= '0;
            snapshot_generation <= '0;
            accepted_commands <= '0;
            rejected_commands <= '0;
            readback_commands <= '0;
            aw_held <= 1'b0;
            w_held <= 1'b0;
            held_awaddr <= '0;
            held_awprot <= '0;
            held_wdata <= '0;
            held_wstrb <= '0;
            bvalid <= 1'b0;
            bresp <= 2'b00;
            rvalid <= 1'b0;
            rresp <= 2'b00;
            rdata <= '0;
        end else begin
            if (state == STATE_EXECUTE)
                execute_command();

            if (aw_accept) begin
                aw_held <= 1'b1;
                held_awaddr <= s_axi_ctrl.awaddr;
                held_awprot <= s_axi_ctrl.awprot;
            end
            if (w_accept) begin
                w_held <= 1'b1;
                held_wdata <= s_axi_ctrl.wdata;
                held_wstrb <= s_axi_ctrl.wstrb;
            end

            if (write_commit) begin
                aw_held <= 1'b0;
                w_held <= 1'b0;
                bvalid <= 1'b1;
                bresp <= write_allowed ? 2'b00 : 2'b10;
                if (write_allowed) begin
                    if (is_command_word(write_addr[11:0])) begin
                        for (int byte_index = 0; byte_index < 8; byte_index++) begin
                            if (write_strb[byte_index])
                                command_buffer[((write_addr[11:0] - COMMAND_BASE) * 8) +
                                               byte_index * 8 +: 8] <=
                                    write_data[byte_index * 8 +: 8];
                        end
                    end else if (write_addr[11:0] == REG_DOORBELL) begin
                        submitted_bytes <= write_data[15:0];
                        state <= STATE_EXECUTE;
                    end else if (write_addr[11:0] == REG_ACK) begin
                        state <= STATE_IDLE;
                        response_buffer <= '0;
                        response_bytes <= '0;
                        response_result <= '0;
                        response_request_id <= '0;
                    end
                end
            end else if (bvalid && s_axi_ctrl.bready) begin
                bvalid <= 1'b0;
            end

            if (!rvalid && s_axi_ctrl.arvalid && s_axi_ctrl.arready) begin
                rvalid <= 1'b1;
                rresp <= 2'b00;
                rdata <= '0;
                case (s_axi_ctrl.araddr[11:0])
                    REG_MAGIC: rdata <= CONTROL_MAGIC;
                    REG_VERSION:
                        rdata <= {8'd1, 8'd1, RESPONSE_BYTES[15:0],
                                  COMMAND_BYTES[15:0], CONTROL_ABI_VERSION};
                    REG_STATUS: begin
                        rdata[1:0] <= state;
                        rdata[2] <= state == STATE_DONE;
                        rdata[3] <= quiesced;
                        rdata[4] <= faulted;
                        rdata[5] <= route_valid;
                        rdata[6] <= service_state_valid;
                        rdata[63:32] <= reset_generation;
                    end
                    REG_RESPONSE_INFO:
                        rdata <= {response_request_id, response_bytes, response_result};
                    REG_LIVE_ROUTE:
                        rdata <= {route_live[QSHELL_V2_INSTALL_ROUTE_V1_INITIAL_ROUTE_VERSION_LSB +: 32],
                                  route_live[QSHELL_V2_INSTALL_ROUTE_V1_CAPABILITY_ID_LSB +: 32]};
                    REG_SNAPSHOT_GENERATION:
                        rdata <= snapshot_generation;
                    default: begin
                        if (is_command_word(s_axi_ctrl.araddr[11:0]))
                            rdata <= command_buffer[(s_axi_ctrl.araddr[11:0] - COMMAND_BASE) * 8 +: 64];
                        else if (is_response_word(s_axi_ctrl.araddr[11:0]))
                            rdata <= response_buffer[(s_axi_ctrl.araddr[11:0] - RESPONSE_BASE) * 8 +: 64];
                        else
                            rresp <= 2'b10;
                    end
                endcase
            end else if (rvalid && s_axi_ctrl.rready) begin
                rvalid <= 1'b0;
            end
        end
    end

endmodule
