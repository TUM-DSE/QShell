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
    qshell_frame_config frame_config();

    assign frame_config.valid = mgmt_valid;
    assign mgmt_ready = frame_config.ready;
    assign frame_config.op = mgmt_op;
    assign frame_config.context_id = mgmt_context_id;
    assign frame_config.frame_generation = mgmt_frame_generation;
    assign frame_config.qubit_count = mgmt_qubit_count;
    assign frame_config.word_index = mgmt_word_index;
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

    function automatic logic [63:0] keep_mask(input int valid_bytes);
        if (valid_bytes >= 64)
            keep_mask = 64'hffffffffffffffff;
        else
            keep_mask = (64'h1 << valid_bytes) - 1'b1;
    endfunction

    function automatic logic [63:0] expected_x_mask(input int entry);
        expected_x_mask = 64'h0102030405060708 ^ (64'(entry) << 8);
    endfunction

    function automatic logic [63:0] expected_z_mask(input int entry);
        expected_z_mask = 64'h8877665544332211 ^ (64'(entry) << 12);
    endfunction

    task automatic expect_output(input logic [511:0] first,
                                 input logic [511:0] second,
                                 input logic [511:0] third,
                                 input logic [63:0] second_keep,
                                 input logic [63:0] third_keep,
                                 input int beat_count,
                                 input logic apply_backpressure);
        begin
            if (apply_backpressure) begin
                wait (m_tvalid);
                repeat (3) begin
                    logic [511:0] held_data;
                    logic [63:0] held_keep;
                    logic held_last;
                    held_data = m_tdata;
                    held_keep = m_tkeep;
                    held_last = m_tlast;
                    @(posedge aclk);
                    if (!m_tvalid || m_tdata != held_data ||
                        m_tkeep != held_keep || m_tlast != held_last)
                        $fatal(1, "applied record changed under backpressure");
                end
            end
            @(negedge aclk); m_tready = 1;
            for (int beat = 0; beat < beat_count; beat++) begin
                while (!m_tvalid) @(negedge aclk);
                case (beat)
                    0: begin
                        if (m_tdata != first || m_tkeep != 64'hffffffffffffffff)
                            $fatal(1, "first returned beat changed");
                    end
                    1: begin
                        if (m_tdata != second || m_tkeep != second_keep)
                            $fatal(1, "second returned beat changed got=%h/%h expected=%h/%h",
                                   m_tdata, m_tkeep, second, second_keep);
                    end
                    2: begin
                        if (m_tdata != third || m_tkeep != third_keep)
                            $fatal(1, "third returned beat changed");
                    end
                    default: $fatal(1, "unexpected returned beat index");
                endcase
                if (m_tlast != (beat == beat_count - 1))
                    $fatal(1, "returned beat last flag changed");
                @(posedge aclk);
                @(negedge aclk);
            end
            m_tready = 0;
        end
    endtask

    task automatic send_update(input logic [31:0] context_id,
                               input logic [31:0] generation,
                               input int entry_count,
                               input logic malformed_reserved,
                               input logic apply_backpressure);
        logic [1151:0] payload;
        logic [511:0] first;
        logic [511:0] second;
        logic [511:0] third;
        logic [31:0] payload_bytes;
        logic [63:0] second_keep;
        logic [63:0] third_keep;
        int beat_count;
        begin
            payload = '0;
            payload_bytes = 8 + 20 * entry_count;
            payload[0 +: 32] = generation;
            payload[32 +: 16] = 16'(entry_count);
            payload[48 +: 16] = malformed_reserved ? 1 : 0;
            for (int entry = 0; entry < entry_count; entry++) begin
                payload[(8 + entry*20)*8 +: 32] = 32'(entry);
                payload[(12 + entry*20)*8 +: 64] = expected_x_mask(entry);
                payload[(20 + entry*20)*8 +: 64] = expected_z_mask(entry);
            end
            first = '0;
            first[96 +: 32] = payload_bytes;
            first[128 +: 32] = context_id;
            first[192 +: 32] = 32'h00030001;
            first[384 +: 128] = payload[0 +: 128];
            second = payload[128 +: 512];
            third = payload[640 +: 512];
            beat_count = payload_bytes <= 16 ? 1 :
                         2 + (payload_bytes - 17) / 64;
            second_keep = keep_mask(payload_bytes - 16 > 64 ? 64 :
                                    payload_bytes - 16);
            third_keep = keep_mask(payload_bytes - 80);
            send_beat(first, 64'hffffffffffffffff, 0);
            send_beat(second, second_keep, beat_count == 2);
            if (beat_count == 3)
                send_beat(third, third_keep, 1);
            if (!malformed_reserved)
                expect_output(first, second, third, second_keep, third_keep,
                              beat_count, apply_backpressure);
        end
    endtask

    task automatic verify_context(input logic [31:0] context_id,
                                  input int entry_count);
        begin
            for (int word = 0; word < 4; word++) begin
                manage(2, context_id, 1, 0, 16'(word), 0);
                if (word < entry_count) begin
                    if (mgmt_read_x != expected_x_mask(word) ||
                        mgmt_read_z != expected_z_mask(word))
                        $fatal(1, "committed frame word mismatch");
                end else if (mgmt_read_x != 0 || mgmt_read_z != 0) begin
                    $fatal(1, "unwritten frame word changed");
                end
            end
        end
    endtask

    task automatic send_overlong_update(input logic [31:0] context_id);
        logic [1151:0] payload;
        logic [511:0] first;
        begin
            payload = '0;
            payload[0 +: 32] = 1;
            payload[32 +: 16] = 4;
            for (int entry = 0; entry < 4; entry++) begin
                payload[(8 + entry*20)*8 +: 32] = 32'(entry);
                payload[(12 + entry*20)*8 +: 64] = expected_x_mask(entry);
                payload[(20 + entry*20)*8 +: 64] = expected_z_mask(entry);
            end
            first = '0;
            first[96 +: 32] = 88;
            first[128 +: 32] = context_id;
            first[192 +: 32] = 32'h00030001;
            first[384 +: 128] = payload[0 +: 128];
            send_beat(first, 64'hffffffffffffffff, 0);
            send_beat(payload[128 +: 512], 64'hffffffffffffffff, 0);
            send_beat(payload[640 +: 512], 64'h00000000000000ff, 0);
            wait (error_valid);
            if (error_code != 16'h0005)
                $fatal(1, "overlong Pauli-frame record was not rejected as length");
            @(posedge aclk);
        end
    endtask

    initial begin
        #20000;
        $fatal(1, "timeout state=%0d store_result=%0d error=%0d", dut.state,
               dut.store_update_result, error_valid);
    end

    initial begin
        mgmt_valid = 0; mgmt_op = 0; mgmt_context_id = 0;
        mgmt_frame_generation = 0; mgmt_qubit_count = 0; mgmt_word_index = 0;
        s_tdata = 0; s_tkeep = 0; s_tlast = 0; s_tvalid = 0; m_tready = 0;
        repeat (3) @(posedge aclk); aresetn = 1;

        manage(0, 32'h44, 0, 256, 0, 0);
        send_update(32'h44, 1, 2, 0, 1);
        verify_context(32'h44, 2);
        if (return_event_count != 1)
            $fatal(1, "return event mismatch after two-entry update");

        manage(0, 32'h45, 0, 256, 0, 0);
        send_update(32'h45, 1, 1, 0, 0);
        verify_context(32'h45, 1);

        manage(0, 32'h46, 0, 256, 0, 0);
        send_update(32'h46, 1, 3, 0, 0);
        verify_context(32'h46, 3);

        manage(0, 32'h47, 0, 256, 0, 0);
        send_update(32'h47, 1, 4, 0, 0);
        verify_context(32'h47, 4);

        send_update(32'h44, 1, 2, 1, 0);
        wait (error_valid);
        @(posedge aclk);
        verify_context(32'h44, 2);
        if (committed_records != 4 || rejected_records != 1)
            $fatal(1, "malformed record changed state or counters");

        send_overlong_update(32'h44);
        verify_context(32'h44, 2);
        if (committed_records != 4 || rejected_records != 2)
            $fatal(1, "overlong record changed state or counters");

        // An unsupported schema remains a transparent validated-record path.
        s_tdata = '0; s_tdata[192 +: 32] = 32'h00010002;
        m_tready = 1;
        send_beat(s_tdata, 64'hffffffffffffffff, 1);
        @(negedge aclk); m_tready = 0;

        $display("QSHELL_PAULI_FRAME_COMMIT_PASS");
        $finish;
    end
endmodule
