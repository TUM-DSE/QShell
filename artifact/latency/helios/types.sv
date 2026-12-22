`timescale 1ns/1ps
package lynxTypes;
 parameter int AXI_DATA_BITS=512, PID_BITS=6;
endpackage
interface AXI4SR #(parameter int AXI4S_DATA_BITS=512,AXI4S_ID_BITS=6)(input logic aclk,aresetn);
 logic [AXI4S_DATA_BITS-1:0] tdata;
 logic [AXI4S_DATA_BITS/8-1:0] tkeep;
 logic [AXI4S_ID_BITS-1:0] tid;
 logic tlast,tvalid,tready;
 modport m(input tready,output tdata,tkeep,tid,tlast,tvalid);
 modport s(input tdata,tkeep,tid,tlast,tvalid,output tready);
endinterface
