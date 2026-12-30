`timescale 1ns / 1ps

// Coyote type configuration for the single-region QShell peer-link tests.
package lynxTypes;
    localparam integer AXI_ADDR_BITS = 64;
    localparam integer AXI_DATA_BITS = 512;
    localparam integer AXI_ID_BITS = 6;
    localparam integer AXIL_DATA_BITS = 64;
    localparam integer PID_BITS = 32;
    localparam integer N_REGIONS = 1;
    localparam integer N_PEER_LINKS = 1;
    localparam time INPUT_TIMING = 1;
    localparam time OUTPUT_TIMING = 1;
endpackage
