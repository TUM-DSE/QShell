#!/usr/bin/env bash
set -euo pipefail

coyote_root="${COYOTE_ROOT:?set COYOTE_ROOT to the pinned Coyote source tree}"
repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
hw_dir="$repository_root/hw"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/qshell-return-modes.XXXXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

sources=(
  "$hw_dir/tests/qshell_control_test_pkg.sv"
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
  "$hw_dir/src/shell/hdl/qshell_round_router.sv"
  "$hw_dir/src/shell/hdl/qshell_correction_router.sv"
  "$hw_dir/src/shell/hdl/qshell_pauli_frame_store.sv"
  "$hw_dir/src/shell/hdl/qshell_residual_syndromes.sv"
  "$hw_dir/src/shell/hdl/qshell_pauli_frame_commit.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_boundary_trace.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv"
  "$hw_dir/src/shell/hdl/qshell_slot_link.sv"
  "$hw_dir/src/shell/hdl/qshell_stream_skid_stage.sv"
  "$hw_dir/src/shell/hdl/qshell_dynamic_service.sv"
  "$hw_dir/src/shell/hdl/qshell_dynamic_service_packed.sv"
  "$hw_dir/tests/qshell_control_target_tb.sv"
)

for mode in legacy packed; do
  params=()
  if [[ $mode == packed ]]; then
    params=(-GPACKED_RETURN=1)
  fi
  build_dir="$work_dir/$mode"
  verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
    "${params[@]}" -I"$coyote_root/hw/hdl/pkg" \
    -I"$hw_dir/src/abi/hdl" --Mdir "$build_dir" "${sources[@]}"
  "$build_dir/Vtb" | tee "$work_dir/$mode.log"
  grep '^QSH_RETURN_LATENCY ' "$work_dir/$mode.log" \
    >"$work_dir/$mode.latency"
done

diff -u "$work_dir/legacy.latency" "$work_dir/packed.latency"
