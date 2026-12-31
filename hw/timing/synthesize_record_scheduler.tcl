# Out-of-context synthesis of the record scheduler on the U280 part, with its
# resource envelope. Reads $env(src) (latency statistics and scheduler RTL) and
# writes reports and the checkpoint to $env(out).
create_project -in_memory -part xcu280-fsvh2892-2L-e
read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_latency_statistics.sv
read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_record_scheduler.sv
synth_design -top qshell_record_scheduler \
  -part xcu280-fsvh2892-2L-e -mode out_of_context
create_clock -name aclk -period 4.000 [get_ports aclk]
set_false_path -from [get_ports aresetn]
set brams [get_cells -hier -filter {REF_NAME =~ RAMB*}]
set flops [get_cells -hier -filter {REF_NAME =~ FD*}]
set luts [get_cells -hier -filter {REF_NAME =~ LUT*}]
puts "QSHELL_SCHEDULER_SYNTHESIS brams=[llength $brams] flops=[llength $flops] luts=[llength $luts]"
if {[llength $brams] < 32 || [llength $brams] > 80} {
  error "scheduler block RAM count is outside the physical envelope"
}
if {[llength $flops] > 10000} {
  error "scheduler synthesized to too many flip-flops"
}
if {[llength $luts] > 20000} {
  error "scheduler synthesized to too many LUTs"
}
set setup_path [get_timing_paths -delay_type max -max_paths 1]
set setup_wns [get_property SLACK $setup_path]
puts "QSHELL_SCHEDULER_TIMING setup_wns_ns=$setup_wns target_period_ns=4.000"
report_timing_summary -file $::env(out)/timing_summary.rpt
report_timing -delay_type max -max_paths 100 \
  -file $::env(out)/setup_paths.rpt
report_utilization -file $::env(out)/utilization.rpt
write_checkpoint -force $::env(out)/scheduler_synthesized.dcp
