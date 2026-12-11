#!/usr/bin/env bash
set -euo pipefail

coyote_root="${COYOTE_ROOT:?set COYOTE_ROOT to the pinned Coyote source tree}"
repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
test_dir="$repository_root/hw/tests"
# Keep the behavioral FIFO model tied to the pinned Coyote credit/FIFO contract.
grep -F 'set nn512 [expr {$cfg(n_outs) * ($nn / 64)}]' \
	"$coyote_root/scripts/ip_inst/common_infrastructure.tcl" >/dev/null
grep -F 'assign xfer[i] = s_axis[i].tvalid & s_axis[i].tready' \
	"$coyote_root/hw/hdl/user/credits/local_credits_host_wr.sv" >/dev/null
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/qshell-packed-coyote.XXXXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

sources=(
	"$test_dir/qshell_packed_coyote_test_pkg.sv"
	"$test_dir/qshell_packed_coyote_path_tb.sv"
	"$coyote_root/hw/hdl/common/queues/fifo.sv"
	"$coyote_root/hw/hdl/common/queues/queue_stream.sv"
	"$coyote_root/hw/hdl/user/req/req_parser.sv"
	"$coyote_root/hw/hdl/user/credits/req_credits_wr.sv"
	"$coyote_root/hw/hdl/user/dest/dest_req_arb.sv"
	"$coyote_root/hw/hdl/user/axis_mux/axis_mux_user_wr.sv"
	"$coyote_root/hw/hdl/static/qdma_wr_wrapper.sv"
)

for mode in packed short; do
	params=()
	if [[ "$mode" == short ]]; then
		params=(-GSHORT_RETURN=1)
	fi
	build_dir="$work_dir/$mode"
	verilator --binary --timing --assert --top-module tb -Wno-fatal \
		"${params[@]}" --Mdir "$build_dir" "${sources[@]}"
	"$build_dir/Vtb"
done
