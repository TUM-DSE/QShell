#!/usr/bin/env bash
# Build the circuit Helios d9 native simulator from the exact app RTL source.
set -euo pipefail
root=/nix/store/1ffang0wxmf7lhxhkgbkyx64dkzbdbmr-helios-qshell-circuit-hw-src-d9/src/qshell/hdl
cd "$(dirname "$0")"
verilator --binary --timing --assert --build-jobs 16 -Wno-fatal \
  -GDISTANCE=9 --top-module helios_circuit_tb \
  -I$root -I$root/design/channels -I$root/design/generics \
  -I$root/design/pe -I$root/design/stage_controller -I$root/design/wrappers \
  $root/design/channels/neighbor_link_internal_v2.v \
  $root/design/generics/plane_status_reducer.sv \
  $root/design/generics/tree_compare_solver.sv \
  $root/design/generics/fifo_fwft.v \
  $root/design/channels/serdes.sv \
  $root/design/pe/processing_unit_single_FPGA_v2.v \
  $root/design/stage_controller/control_node_single_FPGA.v \
  $root/design/wrappers/single_FPGA_decoding_graph_dynamic_rsc.sv \
  $root/design/wrappers/Helios_single_FPGA_core.v \
  helios_circuit_tb.sv
verilator --version
