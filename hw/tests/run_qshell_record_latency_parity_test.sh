#!/usr/bin/env bash
set -euo pipefail

coyote_root="${COYOTE_ROOT:?set COYOTE_ROOT to the pinned Coyote source tree}"
repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
hw_dir="$repository_root/hw"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/qshell-record-parity.XXXXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

sources=(
  "$hw_dir/tests/qshell_slot_test_pkg.sv"
  "$coyote_root/hw/hdl/pkg/axi_intf.sv"
  "$hw_dir/src/control/hdl/qshell_route_config.sv"
  "$hw_dir/src/control/hdl/qshell_frame_config.sv"
  "$hw_dir/src/shell/hdl/qshell_correction_ownership.sv"
  "$hw_dir/src/abi/hdl/qshell_record_first_beat.sv"
  "$hw_dir/src/control/hdl/qshell_control_target.sv"
  "$hw_dir/src/shell/hdl/qshell_event_counter_bank.sv"
  "$hw_dir/src/shell/hdl/qshell_latency_statistics.sv"
  "$hw_dir/src/shell/hdl/qshell_route_dispatcher.sv"
  "$hw_dir/src/shell/hdl/qshell_record_scheduler.sv"
  "$hw_dir/src/shell/hdl/qshell_correction_router.sv"
  "$hw_dir/src/shell/hdl/qshell_pauli_frame_store.sv"
  "$hw_dir/src/shell/hdl/qshell_residual_syndromes.sv"
  "$hw_dir/src/shell/hdl/qshell_pauli_frame_commit.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_boundary_trace.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_link.sv"
  "$hw_dir/src/shell/hdl/qshell_stream_skid_stage.sv"
  "$hw_dir/src/shell/hdl/qshell_dynamic_service.sv"
  "$hw_dir/src/app/service/hdl/qshell_loopback_service.sv"
  "$hw_dir/tests/qshell_record_latency_tb.sv"
)

for mode in legacy packed; do
  packed_return=0
  [[ $mode == packed ]] && packed_return=1
  build_dir="$work_dir/$mode"
  verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
    -GPACKED_RETURN="$packed_return" -DN_REGIONS=2 \
    -I"$coyote_root/hw/hdl/pkg" -I"$hw_dir/src/abi/hdl" \
    -I"$hw_dir/tests" --Mdir "$build_dir" "${sources[@]}"
  "$build_dir/Vtb" | tee "$work_dir/$mode.log"
  grep -E '^(BEAT |LATENCY |RETURN_HANDSHAKES |qshell_record_latency_tb PASS:)' \
    "$work_dir/$mode.log" >"$work_dir/$mode.events"
done

diff -u "$work_dir/legacy.events" "$work_dir/packed.events"
echo "PASS: packed and legacy QShell normalization match over native payload sizes 0..731"
