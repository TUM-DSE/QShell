#!/usr/bin/env bash
set -euo pipefail
# Compile the production-generated user fixture with real Coyote interfaces.
source_dir=$1
coyote_root=$2
output_dir=$3
mkdir -p "$output_dir"
"$VIVADO" -version | tee "$output_dir/tool-version.log"
grep -iF 'vivado v2025.1' "$output_dir/tool-version.log"
for enabled in 0 1; do
    build_dir="$output_dir/ports-$enabled"
    cmake -S "$source_dir" -B "$build_dir" \
        -DCYT_DIR:PATH="$coyote_root" -DFDEV_NAME:STRING=v80 \
        -DBUILD_APP:STRING=0 -DBUILD_STATIC:STRING=1 -DBUILD_SHELL:STRING=0 \
        -DEN_PR:STRING=0 -DEN_SHELL_PBLOCK:STRING=1 -DSCLK_F:STRING=333 \
        -DEN_V80_R5_PLATFORM:STRING="$enabled" \
        -DEN_V80_R5_PROVIDER:STRING="$enabled" -DPCIE_GEN:STRING=4 \
        -DQSHELL_STATIC_ONLY_BUILD:BOOL=ON
    user_dir="$build_dir/qshell-fpga_config_0/user_c0_0"
    mkdir -p "$user_dir/hdl/wrappers" "$user_dir/xdc"
    (cd "$build_dir"; python3 write_hdl.py 2 0 0)
    cp "$source_dir/static-fixture/vfpga_top.svh" "$user_dir/hdl/"
    cat > "$user_dir/hdl/top.sv" <<'EOF'
import lynxTypes::*;
module top(input logic aclk, input logic aresetn);
AXI4L axi_ctrl(aclk, aresetn);
metaIntf notify(aclk, aresetn);
metaIntf sq_rd(aclk, aresetn), sq_wr(aclk, aresetn);
metaIntf cq_rd(aclk, aresetn), cq_wr(aclk, aresetn);
AXI4SR axis_host_recv[N_STRM_AXI](aclk, aresetn);
AXI4SR axis_host_send[N_STRM_AXI](aclk, aresetn);
EOF
    if [ "$enabled" = 1 ]; then
        cat >> "$user_dir/hdl/top.sv" <<'EOF'
AXI4SR axis_coprocessor_recv[N_COPROCESSOR_PORTS](aclk, aresetn);
AXI4SR axis_coprocessor_send[N_COPROCESSOR_PORTS](aclk, aresetn);
AXI4L s_axi_coprocessor_mmio[N_COPROCESSOR_PORTS](aclk, aresetn);
coprocessor_port_status_t coprocessor_status[N_COPROCESSOR_PORTS];
EOF
    fi
    printf 'design_user_logic_c0_0 dut(.*);\nendmodule\n' >> "$user_dir/hdl/top.sv"
    cat > "$build_dir/elaborate.tcl" <<EOF
set_param general.maxThreads 2
read_verilog -sv [list $user_dir/hdl/lynx_pkg.sv $coyote_root/hw/hdl/pkg/axi_intf.sv $coyote_root/hw/hdl/pkg/lynx_intf.sv $user_dir/hdl/wrappers/user_logic_c0_0.sv $user_dir/hdl/top.sv]
synth_design -rtl -top top -part xcv80-lsva4737-2MHP-e-S -include_dirs [list $coyote_root/hw/hdl/pkg $user_dir/hdl]
set receipt [open $build_dir/elaboration.complete w]
puts \$receipt complete
close \$receipt
exit
EOF
    (cd "$build_dir"; "$VIVADO" -mode batch -source elaborate.tcl \
        -log elaboration.log -journal elaboration.jou)
    test -f "$build_dir/elaboration.complete"
    printf 'fixture elaboration ports-%s PASS\n' "$enabled"
done
