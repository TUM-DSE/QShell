#!/usr/bin/env bash
# Multi-slot host path through Coyote's per-application host-stream wrappers.
#   credits: Coyote's per-vFPGA credits in every wrapper; the run must stall,
#            because only gateway vFPGA 0 sees the host's descriptors.
#   forward: wrappers built with EN_USER_HOST_FORWARD (uncredited forwarding);
#            every round must return all corrections byte-exact.
# Single-region host path with legacy (unpacked) return, through the one
# application wrapper; every correction must return byte-exact under random
# application and host-write backpressure:
#   single-credits: Coyote's per-vFPGA credits (the single-region default);
#   single-forward: the uncredited forwarding modules.
# Usage: run_qshell_multislot_coyote_path_test.sh [credits] [forward]
#          [single-credits] [single-forward]
set -euo pipefail

coyote_root="${COYOTE_ROOT:?set COYOTE_ROOT to the pinned Coyote source tree}"
repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
hw_dir="$repository_root/hw"
modes=("$@")
if [[ ${#modes[@]} -eq 0 ]]; then
  modes=(credits forward single-credits single-forward)
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/qshell-multislot-coyote.XXXXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

common=(
  "$hw_dir/tests/qshell_multislot_coyote_test_pkg.sv"
  "$coyote_root/hw/hdl/pkg/axi_intf.sv"
  "$hw_dir/tests/qshell_packed_coyote_vendor_ip_model.sv"
  "$hw_dir/tests/qshell_multislot_coyote_vendor_ip_model.sv"
  "$coyote_root/hw/hdl/common/queues/fifo.sv"
  "$coyote_root/hw/hdl/common/queues/queue_meta.sv"
  "$coyote_root/hw/hdl/common/queues/queue_stream.sv"
  "$coyote_root/hw/hdl/common/regs/meta_reg.sv"
  "$coyote_root/hw/hdl/common/regs/axis_reg.sv"
  "$coyote_root/hw/hdl/common/regs/axisr_reg.sv"
  "$coyote_root/hw/hdl/user/dest/dest_req_mux.sv"
  "$coyote_root/hw/hdl/user/dest/dest_req_arb.sv"
  "$coyote_root/hw/hdl/user/req/req_parser.sv"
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
)

credit_sources=(
  "$coyote_root/hw/hdl/user/credits/req_credits_rd.sv"
  "$coyote_root/hw/hdl/user/credits/req_credits_wr.sv"
  "$coyote_root/hw/hdl/user/axis_mux/axis_mux_user_rd.sv"
  "$coyote_root/hw/hdl/user/axis_mux/axis_mux_user_wr.sv"
  "$coyote_root/hw/hdl/user/credits/local_credits_host_rd.sv"
  "$coyote_root/hw/hdl/user/credits/local_credits_host_wr.sv"
)
forward_sources=(
  "$coyote_root/hw/hdl/user/credits/local_forward_host_rd.sv"
  "$coyote_root/hw/hdl/user/credits/local_forward_host_wr.sv"
)

for mode in "${modes[@]}"; do
  testbench="$hw_dir/tests/qshell_multislot_coyote_path_tb.sv"
  case $mode in
  single-credits)
    sources=("${credit_sources[@]}")
    defines=(-DQSHELL_TEST_SINGLE_REGION)
    plusargs=()
    testbench="$hw_dir/tests/qshell_single_region_coyote_path_tb.sv"
    ;;
  single-forward)
    sources=("${forward_sources[@]}")
    defines=(-DQSHELL_TEST_SINGLE_REGION -DQSHELL_TEST_FORWARD)
    plusargs=()
    testbench="$hw_dir/tests/qshell_single_region_coyote_path_tb.sv"
    ;;
  credits)
    sources=("${credit_sources[@]}")
    defines=()
    plusargs=(+EXPECT_STALL)
    ;;
  forward)
    sources=("${forward_sources[@]}")
    defines=(-DQSHELL_TEST_FORWARD)
    plusargs=()
    ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 2
    ;;
  esac
  build_dir="$work_dir/$mode"
  verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
    -j "${NIX_BUILD_CORES:-4}" "${defines[@]}" \
    -I"$coyote_root/hw/hdl/pkg" -I"$hw_dir/src/abi/hdl" -I"$hw_dir/tests" \
    --Mdir "$build_dir" "${common[@]}" "${sources[@]}" \
    "$testbench"
  "$build_dir/Vtb" "${plusargs[@]}"
done
