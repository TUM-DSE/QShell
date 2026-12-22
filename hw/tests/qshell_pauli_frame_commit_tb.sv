`timescale 1ns / 1ps

module tb;
    logic aclk = 0;
    logic aresetn = 0;
    logic flush = 0;
    always #5 aclk = ~aclk;

    logic mgmt_valid, mgmt_ready;
    logic [2:0] mgmt_op, mgmt_result;
    logic [31:0] mgmt_context_id, mgmt_frame_generation;
    logic [15:0] mgmt_qubit_count, mgmt_word_index;
    logic release_check_ready = 1;
    logic release_permitted = 1;
    logic mgmt_response_valid;
    logic mgmt_response_ready = 1;
    logic [15:0] mgmt_physical_slot, mgmt_read_qubit_count;
    logic [31:0] mgmt_read_generation;
    logic [63:0] mgmt_read_x, mgmt_read_z;
    logic [511:0] s_tdata, m_tdata;
    logic [63:0] s_tkeep, m_tkeep;
    logic s_tlast, s_tvalid, s_tready;
    logic m_tlast, m_tvalid, m_tready;
    logic [31:0] s_return_route_slot = 3;
    logic [63:0] s_input_complete_cycle = 100;
    logic return_presented_valid;
    logic [31:0] return_presented_route_slot;
    logic [63:0] return_presented_input_cycle;
    logic [31:0] return_event_count = 0;
    logic error_valid;
    logic error_ready = 1;
    logic [15:0] error_code;
    logic [31:0] error_context_id;
    logic [63:0] committed_records, rejected_records;
    logic idle;
    // Residual-syndrome forwarding is not built in this instance.
    logic [0:0][31:0] residual_view_context_id = '0;
    logic [0:0] residual_view_enabled;
    logic [0:0][1:0] residual_view_slot;
    logic [0:0][1:0] residual_view_state;
    logic [0:0][31:0] residual_view_round;
    logic [0:0][2:0] residual_view_count;
    logic [0:0][35:0] residual_view_indices;
    logic [0:0][255:0] residual_view_masks;
    logic [0:0] residual_claim_valid = '0;
    logic [0:0][1:0] residual_claim_slot = '0;
    logic [0:0][31:0] residual_claim_context_id = '0;
    logic [0:0][1:0] residual_claim_state = '0;
    logic [0:0][31:0] residual_claim_observed_round = '0;
    logic [0:0][31:0] residual_claim_round = '0;
    logic [0:0] residual_claim_granted;
    logic residual_commit_valid;
    qshell_frame_config frame_config();

    assign frame_config.valid = mgmt_valid;
    assign mgmt_ready = frame_config.ready;
    assign frame_config.op = mgmt_op;
    assign frame_config.context_id = mgmt_context_id;
    assign frame_config.frame_generation = mgmt_frame_generation;
    assign frame_config.qubit_count = mgmt_qubit_count;
    assign frame_config.word_index = mgmt_word_index;
    assign frame_config.residual_forwarding = 1'b0;
    assign mgmt_response_valid = frame_config.response_valid;
    assign frame_config.response_ready = mgmt_response_ready;
    assign mgmt_result = frame_config.result;
    assign mgmt_physical_slot = frame_config.physical_slot;
    assign mgmt_read_qubit_count = frame_config.read_qubit_count;
    assign mgmt_read_generation = frame_config.read_generation;
    assign mgmt_read_x = frame_config.read_x;
    assign mgmt_read_z = frame_config.read_z;

    qshell_pauli_frame_commit dut (.*);

    always_ff @(posedge aclk) begin
        if (return_presented_valid) begin
            return_event_count <= return_event_count + 1'b1;
            if (return_presented_route_slot != 3 ||
                return_presented_input_cycle != 100)
                $fatal(1, "return presentation provenance mismatch");
        end
    end

    task automatic manage(input logic [2:0] op, input logic [31:0] ctx,
                          input logic [31:0] generation,
                          input logic [15:0] qubits,
                          input logic [15:0] word,
                          input logic [2:0] expected);
        @(negedge aclk);
        mgmt_op = op; mgmt_context_id = ctx;
        mgmt_frame_generation = generation; mgmt_qubit_count = qubits;
        mgmt_word_index = word; mgmt_valid = 1;
        do @(posedge aclk); while (!mgmt_ready);
        @(negedge aclk); mgmt_valid = 0;
        while (!mgmt_response_valid) @(negedge aclk);
        if (mgmt_result != expected)
            $fatal(1, "management mismatch");
        @(posedge aclk);
    endtask

    task automatic send_beat(input logic [511:0] data,
                             input logic [63:0] keep, input logic last);
        @(negedge aclk);
        s_tdata = data; s_tkeep = keep; s_tlast = last; s_tvalid = 1;
        do @(posedge aclk); while (!s_tready);
        @(negedge aclk); s_tvalid = 0;
    endtask

    task automatic send_update(input logic [31:0] generation,
                               input logic malformed_reserved);
        logic [1151:0] payload;
        logic [511:0] first;
        begin
            payload = '0;
            payload[0 +: 32] = generation;
            payload[32 +: 16] = 2;
            payload[48 +: 16] = malformed_reserved ? 1 : 0;
            payload[64 +: 32] = 0;
            payload[96 +: 64] = 64'h5;
            payload[160 +: 64] = 64'ha;
            payload[224 +: 32] = 2;
            payload[256 +: 64] = 64'h2;
            payload[320 +: 64] = 64'h1;
            first = '0;
            first[96 +: 32] = 48;
            first[128 +: 32] = 32'h44;
            first[192 +: 32] = 32'h00030001;
            first[384 +: 128] = payload[0 +: 128];
            send_beat(first, 64'hffffffffffffffff, 0);
            send_beat(payload[128 +: 512], 64'h00000000ffffffff, 1);
        end
    endtask

    initial begin
        #5000;
        $fatal(1, "timeout state=%0d store_result=%0d error=%0d", dut.state,
               dut.store_update_result, error_valid);
    end

    initial begin
        mgmt_valid = 0; mgmt_op = 0; mgmt_context_id = 0;
        mgmt_frame_generation = 0; mgmt_qubit_count = 0; mgmt_word_index = 0;
        s_tdata = 0; s_tkeep = 0; s_tlast = 0; s_tvalid = 0; m_tready = 0;
        repeat (3) @(posedge aclk); aresetn = 1;

        manage(0, 32'h44, 0, 130, 0, 0);
        send_update(1, 0);
        wait (m_tvalid);
        repeat (3) begin
            logic [511:0] held;
            held = m_tdata;
            @(posedge aclk);
            if (!m_tvalid || m_tdata != held)
                $fatal(1, "applied record changed under backpressure");
        end
        m_tready = 1;
        wait (m_tvalid && m_tlast);
        @(posedge aclk);
        @(negedge aclk); m_tready = 0;
        manage(2, 32'h44, 1, 0, 0, 0);
        if (mgmt_read_x != 5 || mgmt_read_z != 10 || return_event_count != 1)
            $fatal(1, "committed frame or return event mismatch");
        manage(2, 32'h44, 1, 0, 2, 0);
        if (mgmt_read_x != 2 || mgmt_read_z != 1)
            $fatal(1, "committed final word mismatch");

        send_update(1, 1);
        wait (error_valid);
        @(posedge aclk);
        manage(2, 32'h44, 1, 0, 0, 0);
        if (mgmt_read_x != 5 || committed_records != 1 || rejected_records != 1)
            $fatal(1, "malformed record changed state or counters");

        // An unsupported schema remains a transparent validated-record path.
        s_tdata = '0; s_tdata[192 +: 32] = 32'h00010002;
        m_tready = 1;
        send_beat(s_tdata, 64'hffffffffffffffff, 1);
        @(negedge aclk); m_tready = 0;

        $display("QSHELL_PAULI_FRAME_COMMIT_PASS");
        $finish;
    end
endmodule
