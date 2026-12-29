`timescale 1ns / 1ps

interface qshell_frame_config;
    logic valid;
    logic ready;
    logic [2:0] op;
    logic [31:0] context_id;
    logic [31:0] frame_generation;
    logic [15:0] qubit_count;
    logic [15:0] word_index;
    // initialize_frame_context: forward residual syndromes between windows.
    logic residual_forwarding;
    logic response_valid;
    logic response_ready;
    logic [2:0] result;
    logic [15:0] physical_slot;
    logic [15:0] read_qubit_count;
    logic [31:0] read_generation;
    logic [63:0] read_x;
    logic [63:0] read_z;

    modport requester (
        output valid, input ready, output op, output context_id,
        output frame_generation, output qubit_count, output word_index,
        output residual_forwarding,
        input response_valid, output response_ready, input result,
        input physical_slot, input read_qubit_count, input read_generation,
        input read_x, input read_z
    );
    modport responder (
        input valid, output ready, input op, input context_id,
        input frame_generation, input qubit_count, input word_index,
        input residual_forwarding,
        output response_valid, input response_ready, output result,
        output physical_slot, output read_qubit_count, output read_generation,
        output read_x, output read_z
    );
endinterface
