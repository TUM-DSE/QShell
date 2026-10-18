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
        int wait_cycles;
        @(negedge clk);
        mgmt_op = op;
        mgmt_context_id = context_id;
        mgmt_frame_generation = generation;
        mgmt_qubit_count = qubits;
        mgmt_word_index = word;
        mgmt_valid = 1;
        wait_cycles = 0;
        do begin
            @(posedge clk);
            wait_cycles++;
        end while (!mgmt_ready && wait_cycles < 32);
        if (!mgmt_ready)
            $fatal(1, "management request not accepted op=%0d", op);
        @(negedge clk);
        mgmt_valid = 0;
        wait_cycles = 0;
        while (!mgmt_response_valid && wait_cycles < 32) begin
            @(negedge clk);
            wait_cycles++;
        end
        if (!mgmt_response_valid)
            $fatal(1, "management response timeout op=%0d", op);
        if (mgmt_result != expected_result)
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
        int response_cycles;
        @(negedge clk);
        update_context_id = context_id;
        update_frame_generation = generation;
        update_entry_count = count;
        update_word_indices = words;
        update_x_masks = x_masks;
        update_z_masks = z_masks;
        update_valid = 1;
        do @(posedge clk); while (!update_ready);
        @(negedge clk);
        update_valid = 0;
        response_cycles = 0;
        while (!update_response_valid) begin
            @(negedge clk);
            response_cycles++;
            // Four context slots and four entries: lookup plus atomic commit.
            if (response_cycles > 20)
                $fatal(1, "frame update exceeded its 20-cycle store bound");
        end
        if (update_result != expected_result)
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

        // A successful read owns both interfaces through capture and holds a
        // single stable response until accepted.
        @(negedge clk);
        mgmt_response_ready = 0;
        mgmt_op = 2;
        mgmt_context_id = 32'h10;
        mgmt_frame_generation = 1;
        mgmt_word_index = 0;
        mgmt_valid = 1;
        do @(posedge clk); while (!mgmt_ready);
        @(negedge clk);
        mgmt_valid = 0;
        begin : wait_read_response
            int wait_cycles;
            wait_cycles = 0;
            while (!mgmt_response_valid && wait_cycles < 8) begin
                if (mgmt_ready || update_ready || idle)
                    $fatal(1, "READ_WORD released ownership before response");
                @(negedge clk);
                wait_cycles++;
            end
            if (!mgmt_response_valid || mgmt_result != 0 ||
                mgmt_read_x != 1 || mgmt_read_z != 2)
                $fatal(1, "READ_WORD capture/response mismatch");
        end
        repeat (3) begin
            if (!mgmt_response_valid || mgmt_ready || update_ready || idle ||
                mgmt_read_x != 1 || mgmt_read_z != 2)
                $fatal(1, "READ_WORD response was not held atomically");
            @(negedge clk);
        end
        mgmt_response_ready = 1;
        @(posedge clk);
        @(negedge clk);
        if (!mgmt_ready || !update_ready || !idle)
            $fatal(1, "READ_WORD ownership did not release after response");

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
        if (committed_records != 1 || rejected_records != 3)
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

        // Search every slot and preserve error priority when several request
        // fields are invalid. An absent context must not reuse prior lookup.
        manage(0, 32'h21, 0, 64, 0, 0);
        manage(0, 32'h22, 0, 64, 0, 0);
        manage(0, 32'h23, 0, 256, 0, 0);
        apply_update(32'h23, 1, 4, {32'd3, 32'd2, 32'd1, 32'd0},
                     {64'h4, 64'h2, 64'h1, 64'h40}, 0, 0);
        manage(2, 32'h23, 1, 0, 0, 0);
        if (mgmt_read_x != 64'h40 || mgmt_read_z != 0)
            $fatal(1, "last-slot lookup mismatch");
        apply_update(32'h23, 0, 0, 0, 0, 0, 3);
        apply_update(32'h23, 1, 0, 0, 0, 0, 1);
        apply_update(32'h99, 0, 0, 0, 0, 0, 2);
        manage(2, 32'h23, 1, 0, 0, 0);
        if (mgmt_read_x != 64'h40)
            $fatal(1, "lookup rejection changed frame");

        // Abort at successive cycles while a missing-context lookup is in
        // flight. Flush invalidates all captured state and cannot release a
        // stale response or admit management during the active transaction.
        for (int delay_cycles = 0; delay_cycles < 8; delay_cycles++) begin
            @(negedge clk);
            update_context_id = 32'h99;
            update_frame_generation = 1;
            update_entry_count = 1;
            update_word_indices = 0;
            update_x_masks = 1;
            update_z_masks = 0;
            update_valid = 1;
            do @(posedge clk); while (!update_ready);
            @(negedge clk);
            update_valid = 0;
            repeat (delay_cycles) begin
                if (mgmt_ready || update_ready || idle)
                    $fatal(1, "lookup failed to exclude other operations");
                @(negedge clk);
            end
            flush = 1;
            @(negedge clk);
            flush = 0;
            repeat (12) begin
                @(negedge clk);
                if (update_response_valid || !idle)
                    $fatal(1, "flushed lookup leaked a response");
            end
        end
        manage(1, 32'h20, 0, 0, 0, 2);

        // Reset successful reads at several externally observed points,
        // including both pending work and a response held under backpressure.
        for (int reset_delay = 0; reset_delay <= 4; reset_delay++) begin
            manage(0, 32'h99, 0, 64, 0, 0);
            if (mgmt_read_generation == 0)
                $fatal(1, "reset/read fixture did not allocate context");
            @(negedge clk);
            mgmt_response_ready = 0;
            mgmt_op = 2;
            mgmt_context_id = 32'h99;
            mgmt_frame_generation = mgmt_read_generation;
            mgmt_word_index = 0;
            mgmt_valid = 1;
            do @(posedge clk); while (!mgmt_ready);
            @(negedge clk);
            mgmt_valid = 0;
            repeat (reset_delay) @(negedge clk);
            if (mgmt_ready || update_ready || idle)
                $fatal(1, "in-flight READ_WORD lost interface ownership");
            if (mgmt_response_valid &&
                (mgmt_result != 0 || mgmt_read_x != 0 || mgmt_read_z != 0))
                $fatal(1, "held READ_WORD response was not successful/atomic");
            resetn = 0;
            @(posedge clk);
            @(negedge clk);
            resetn = 1;
            mgmt_response_ready = 1;
            @(posedge clk);
            @(negedge clk);
            if (mgmt_response_valid || !mgmt_ready || !update_ready || !idle)
                $fatal(1, "reset during READ_WORD leaked response/ownership");
        end

        $display("QSHELL_PAULI_FRAME_STORE_PASS");
        $finish;
    end
endmodule
