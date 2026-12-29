#!/usr/bin/env bash
# Device-free QShell round trip over the Coyote Aurora peer transport model.
set -euo pipefail
coyote_root="${COYOTE_ROOT:?set COYOTE_ROOT to the pinned Coyote source tree}"
repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
hw="$repository_root/hw"
work="$(mktemp -d "${TMPDIR:-/tmp}/qshell-peer-path.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
verilator --binary --timing --no-assert --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -j "${NIX_BUILD_CORES:-8}" --Mdir "$work" \
  -I"$coyote_root/hw/hdl/pkg" -I"$hw/src/abi/hdl" -I"$hw/tests" \
  "$hw/tests/qshell_peer_test_pkg.sv" \
  "$coyote_root/hw/hdl/pkg/axi_intf.sv" \
  "$coyote_root/hw/hdl/peer/peer_pkg.sv" \
  "$coyote_root/hw/tests/peer/xpm_sim_models.sv" \
  "$coyote_root/hw/hdl/peer/peer_axis_skid_buffer.sv" \
  "$coyote_root/hw/hdl/peer/peer_aurora_width.sv" \
  "$coyote_root/hw/hdl/peer/peer_frame_verdict.sv" \
  "$coyote_root/hw/hdl/peer/peer_frame_commit_buffer.sv" \
  "$coyote_root/hw/hdl/peer/peer_aurora_transport.sv" \
  "$coyote_root/hw/tests/peer/peer_aurora_link_model.sv" \
  "$coyote_root/hw/hdl/common/axil_address_splitter.sv" \
  "$hw/src/control/hdl/qshell_route_config.sv" \
  "$hw/src/control/hdl/qshell_frame_config.sv" \
  "$hw/src/shell/hdl/qshell_correction_ownership.sv" \
  "$hw/src/abi/hdl/qshell_record_first_beat.sv" \
  "$hw/src/control/hdl/qshell_control_target.sv" \
  "$hw/src/shell/hdl/qshell_event_counter_bank.sv" \
  "$hw/src/shell/hdl/qshell_latency_statistics.sv" \
  "$hw/src/shell/hdl/qshell_route_dispatcher.sv" \
  "$hw/src/shell/hdl/qshell_record_scheduler.sv" \
  "$hw/src/shell/hdl/qshell_correction_router.sv" \
  "$hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
  "$hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
  "$hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
  "$hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
  "$hw/src/shell/hdl/qshell_slot_link.sv" \
  "$hw/src/shell/hdl/qshell_stream_skid_stage.sv" \
  "$hw/src/shell/hdl/qshell_dynamic_service.sv" \
  "$hw/src/shell/hdl/qshell_peer_service.sv" \
  "$hw/src/app/service/hdl/qshell_loopback_service.sv" \
  "$hw/tests/qshell_peer_path_tb.sv"
"$work/Vtb"
