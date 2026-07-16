`timescale 1ns / 1ps

`include "qshell_abi.svh"

package qshell_pkg;
    parameter int QSHELL_ABI_VERSION = `QSHELL_RECORD_ABI_VERSION;

    // Canonical QShell record header layout within an AXI stream word.
    // Payload starts at bit 96 and is opaque to the QShell shell.
    parameter int QSHELL_CONTEXT_ID_LSB = 0;
    parameter int QSHELL_CONTEXT_ID_W   = 16;
    parameter int QSHELL_ROUND_ID_LSB   = 16;
    parameter int QSHELL_ROUND_ID_W     = 32;
    parameter int QSHELL_SCHEMA_ID_LSB  = 48;
    parameter int QSHELL_SCHEMA_ID_W    = 16;
    parameter int QSHELL_FLAGS_LSB      = 64;
    parameter int QSHELL_FLAGS_W        = 8;
    parameter int QSHELL_ROUTE_ID_LSB   = 72;
    parameter int QSHELL_ROUTE_ID_W     = 16;
    parameter int QSHELL_ABI_LSB        = 88;
    parameter int QSHELL_ABI_W          = 8;
    parameter int QSHELL_PAYLOAD_LSB    = 96;

    parameter logic [QSHELL_FLAGS_W-1:0] QSHELL_FLAG_END_OF_ROUND = 8'h01;
    parameter logic [QSHELL_FLAGS_W-1:0] QSHELL_FLAG_CORRECTION   = 8'h02;
    parameter logic [QSHELL_FLAGS_W-1:0] QSHELL_FLAG_ERROR        = 8'h80;
endpackage
