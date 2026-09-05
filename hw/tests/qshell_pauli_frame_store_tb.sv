`timescale 1ns / 1ps

module tb;
    logic clk = 0;
    logic resetn = 0;
    logic flush = 0;
    always #5 clk = ~clk;

    logic mgmt_valid;
    logic mgmt_ready;
    logic [2:0] mgmt_op;
    logic [31:0] mgmt_context_id;
    logic [31:0] mgmt_frame_generation;
    logic [15:0] mgmt_qubit_count;
    logic [15:0] mgmt_word_index;
    logic release_permitted;
    logic mgmt_response_valid;
    logic mgmt_response_ready = 1;
    logic [2:0] mgmt_result;
    logic [15:0] mgmt_physical_slot;
    logic [15:0] mgmt_read_qubit_count;
    logic [31:0] mgmt_read_generation;
    logic [63:0] mgmt_read_x;
    logic [63:0] mgmt_read_z;
    logic update_prepare_valid;
    logic update_prepare_ready;
    logic update_valid;
    logic update_ready;
    logic [31:0] update_context_id;
    logic [31:0] update_frame_generation;
    logic [2:0] update_entry_count;
    logic [127:0] update_word_indices;
    logic [255:0] update_x_masks;
    logic [255:0] update_z_masks;
    logic update_response_valid;
    logic update_response_ready = 1;
    logic [2:0] update_result;
    logic [15:0] update_physical_slot;
    logic [63:0] committed_records;
    logic [63:0] rejected_records;
    logic idle;

    qshell_pauli_frame_store dut (
        .aclk(clk),
        .aresetn(resetn),
        .*
    );

    task automatic manage(
        input logic [2:0] op,
        input logic [31:0] context_id,
        input logic [31:0] generation,
        input logic [15:0] qubits,
        input logic [15:0] word,
        input logic [2:0] expected_result
    );
        @(negedge clk);
        mgmt_op = op;
        mgmt_context_id = context_id;
        mgmt_frame_generation = generation;
        mgmt_qubit_count = qubits;
        mgmt_word_index = word;
        mgmt_valid = 1;
        do @(posedge clk); while (!mgmt_ready);
        @(negedge clk);
        mgmt_valid = 0;
        if (!mgmt_response_valid || mgmt_result != expected_result)
            $fatal(1, "management result mismatch op=%0d got=%0d", op, mgmt_result);
        @(posedge clk);
    endtask

    task automatic apply_update(
        input logic [31:0] context_id,
        input logic [31:0] generation,
        input logic [2:0] count,
        input logic [127:0] words,
        input logic [255:0] x_masks,
        input logic [255:0] z_masks,
        input logic [2:0] expected_result
    );
        @(negedge clk);
        update_context_id = context_id;
        update_frame_generation = generation;
        update_entry_count = count;
        update_word_indices = words;
        update_x_masks = x_masks;
        update_z_masks = z_masks;
        update_prepare_valid = 1;
        do @(posedge clk); while (!update_prepare_ready);
        @(negedge clk);
        update_prepare_valid = 0;
        update_valid = 1;
        do @(posedge clk); while (!update_ready);
        @(negedge clk);
        update_valid = 0;
        if (!update_response_valid || update_result != expected_result)
            $fatal(1, "update result mismatch got=%0d", update_result);
        @(posedge clk);
    endtask

    initial begin
        mgmt_valid = 0;
        mgmt_op = 0;
        mgmt_context_id = 0;
        mgmt_frame_generation = 0;
        mgmt_qubit_count = 0;
        mgmt_word_index = 0;
        release_permitted = 0;
        update_prepare_valid = 0;
        update_valid = 0;
        update_context_id = 0;
        update_frame_generation = 0;
        update_entry_count = 0;
        update_word_indices = 0;
        update_x_masks = 0;
        update_z_masks = 0;
        repeat (3) @(posedge clk);
        resetn = 1;

        manage(0, 32'h10, 0, 130, 0, 0);
        if (mgmt_physical_slot != 0 || mgmt_read_generation != 1 ||
            mgmt_read_qubit_count != 130)
            $fatal(1, "initial context identity mismatch");

        apply_update(32'h10, 1, 2, {64'b0, 32'd2, 32'd0},
                     {128'b0, 64'h2, 64'h1},
                     {128'b0, 64'h1, 64'h2}, 0);
        manage(2, 32'h10, 1, 0, 0, 0);
        if (mgmt_read_x != 1 || mgmt_read_z != 2)
            $fatal(1, "word zero update mismatch");
        manage(2, 32'h10, 1, 0, 2, 0);
        if (mgmt_read_x != 2 || mgmt_read_z != 1)
            $fatal(1, "final word update mismatch");

        // Prepared updates are immutable: later payload changes and a held
        // management request cannot retarget or invalidate the prepared commit.
        @(negedge clk);
        update_context_id = 32'h10;
        update_frame_generation = 32'd1;
        update_entry_count = 3'd1;
        update_word_indices = {96'b0, 32'd1};
        update_x_masks = {192'b0, 64'h10};
        update_z_masks = {192'b0, 64'h20};
        update_prepare_valid = 1'b1;
        do @(posedge clk); while (!update_prepare_ready);
        @(negedge clk);
        update_prepare_valid = 1'b0;
        update_context_id = 32'h99;
        update_frame_generation = 32'd9;
        update_word_indices = {96'b0, 32'd0};
        update_x_masks = {192'b0, 64'h40};
        update_z_masks = {192'b0, 64'h80};
        mgmt_op = 3'd3;
        mgmt_context_id = 32'h10;
        mgmt_frame_generation = 32'd1;
        mgmt_valid = 1'b1;
        update_valid = 1'b1;
        #1;
        if (!update_ready || mgmt_ready)
            $fatal(1, "prepared update did not dominate held management");
        @(posedge clk);
        @(negedge clk);
        update_valid = 1'b0;
        mgmt_valid = 1'b0;
        if (!update_response_valid || update_result != 0)
            $fatal(1, "prepared update response mismatch");
        @(posedge clk);
        manage(2, 32'h10, 1, 0, 0, 0);
        if (mgmt_read_x != 1 || mgmt_read_z != 2)
            $fatal(1, "post-prepare payload change retargeted word zero");
        manage(2, 32'h10, 1, 0, 1, 0);
        if (mgmt_read_x != 64'h10 || mgmt_read_z != 64'h20)
            $fatal(1, "prepared payload was not committed exactly");

        // The valid first entry cannot commit when a later entry is invalid.
        apply_update(32'h10, 1, 2, {64'b0, 32'd3, 32'd0},
                     {128'b0, 64'h1, 64'h4},
                     {128'b0, 64'h0, 64'h8}, 4);
        manage(2, 32'h10, 1, 0, 0, 0);
        if (mgmt_read_x != 1 || mgmt_read_z != 2)
            $fatal(1, "rejected update partially mutated state");
        apply_update(32'h10, 1, 1, {96'b0, 32'd2},
                     {192'b0, 64'h4}, {256'b0}, 4);
        apply_update(32'h10, 2, 1, {128'b0},
                     {192'b0, 64'h1}, {256'b0}, 3);
        if (committed_records != 2 || rejected_records != 3)
            $fatal(1, "commit counters mismatch");

        manage(3, 32'h10, 1, 0, 0, 0);
        manage(2, 32'h10, 1, 0, 2, 0);
        if (mgmt_read_x != 0 || mgmt_read_z != 0)
            $fatal(1, "clear did not scrub frame");
        manage(4, 32'h10, 1, 0, 0, 5);
        release_permitted = 1;
        manage(4, 32'h10, 1, 0, 0, 0);
        manage(0, 32'h20, 0, 256, 0, 0);
        if (mgmt_physical_slot != 0 || mgmt_read_generation != 2)
            $fatal(1, "frame slot reuse generation mismatch");
        manage(2, 32'h20, 2, 0, 0, 0);
        if (mgmt_read_x != 0 || mgmt_read_z != 0)
            $fatal(1, "released frame was not scrubbed");

        // Flush between prepare and apply clears both the prepared update and
        // the context table, so no stale prepared mutation can be replayed.
        @(negedge clk);
        update_context_id = 32'h20;
        update_frame_generation = 32'd2;
        update_entry_count = 3'd1;
        update_word_indices = {96'b0, 32'd0};
        update_x_masks = {192'b0, 64'h1};
        update_z_masks = {192'b0, 64'h1};
        update_prepare_valid = 1'b1;
        do @(posedge clk); while (!update_prepare_ready);
        @(negedge clk);
        update_prepare_valid = 1'b0;
        flush = 1'b1;
        @(posedge clk);
        @(negedge clk);
        flush = 1'b0;
        update_valid = 1'b1;
        #1;
        if (update_ready || update_response_valid)
            $fatal(1, "flushed prepared update remained committable");
        @(posedge clk);
        @(negedge clk);
        update_valid = 1'b0;
        manage(1, 32'h20, 0, 0, 0, 2);
        $display("QSHELL_PAULI_FRAME_STORE_PASS");
        $finish;
    end
endmodule
