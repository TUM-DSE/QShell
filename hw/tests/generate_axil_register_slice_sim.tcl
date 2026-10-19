# Generate the real 2025.1 Vivado behavioral model for Coyote's generic
# AXI-Lite register slice. This intentionally mirrors Coyote's pinned
# scripts/ip_inst/common_infrastructure.tcl configuration.
if {$argc != 1} {
    error "usage: generate_axil_register_slice_sim.tcl <output-dir>"
}
set output_dir [file normalize [lindex $argv 0]]
set actual_vivado [version -short]
set expected_vivado $::env(QSHELL_EXPECTED_VIVADO_VERSION)
if {$actual_vivado ne $expected_vivado} {
    error "expected Vivado $expected_vivado, got $actual_vivado"
}
set project_dir [file join $output_dir project]
create_project -force axil_register_slice_sim $project_dir \
    -part xcv80-lsva4737-2MHP-e-S
set_property simulator_language Verilog [current_project]
create_ip -name axi_register_slice -vendor xilinx.com -library ip \
    -version 2.1 -module_name axil_register_slice
set axil_ip [get_ips axil_register_slice]
set_property -dict [list \
    CONFIG.PROTOCOL {AXI4LITE} \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {64} \
    CONFIG.REG_AW {1} \
    CONFIG.REG_AR {1} \
    CONFIG.REG_W {1} \
    CONFIG.REG_R {1} \
    CONFIG.REG_B {1} \
] $axil_ip
set actual_ipdef [get_property IPDEF $axil_ip]
if {$actual_ipdef ne "xilinx.com:ip:axi_register_slice:2.1"} {
    error "unexpected AXI-Lite slice IP definition: $actual_ipdef"
}
set properties_file [open [file join $output_dir actual-properties.txt] w]
puts $properties_file "vivado_version=$actual_vivado"
puts $properties_file "ip_definition=$actual_ipdef"
foreach {parameter expected} {
    PROTOCOL AXI4LITE ADDR_WIDTH 64 DATA_WIDTH 64
    REG_AW 1 REG_AR 1 REG_W 1 REG_R 1 REG_B 1
} {
    set actual [get_property CONFIG.$parameter $axil_ip]
    if {$actual ne $expected} {
        close $properties_file
        error "CONFIG.$parameter expected $expected, got $actual"
    }
    puts $properties_file "CONFIG.$parameter=$actual"
}
close $properties_file
generate_target simulation $axil_ip
export_ip_user_files -of_objects [get_ips axil_register_slice] \
    -no_script -sync -force -quiet
set ip_dir [file join $project_dir axil_register_slice_sim.gen sources_1 ip axil_register_slice]
set actual_xci [get_property IP_FILE $axil_ip]
if {![file exists $actual_xci]} {
    error "Vivado did not expose the generated AXI-Lite slice XCI: $actual_xci"
}
file copy -force $actual_xci [file join $output_dir axil_register_slice.xci]
set output_sim [file join $output_dir sim]
file mkdir $output_sim
foreach relative {
    sim/axil_register_slice.v
    hdl/axi_register_slice_v2_1_vl_rfs.v
    hdl/axi_infrastructure_v1_1_vl_rfs.v
    hdl/axi_infrastructure_v1_1_0.vh
} {
    set source [file join $ip_dir $relative]
    if {![file exists $source]} {
        error "Vivado did not generate required AXI-Lite simulation source: $source"
    }
    file copy -force $source $output_sim
}
close_project
puts "Generated AXI-Lite simulation sources in $output_sim"
exit
