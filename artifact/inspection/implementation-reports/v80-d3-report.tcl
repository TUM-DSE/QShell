# Report-only extraction from a routed checkpoint (no synthesis or implementation).
# argv: <dcp> <out-dir> <mode: design|resident>
set dcp [lindex $argv 0]
set out [lindex $argv 1]
set mode [lindex $argv 2]
set_param general.maxThreads 4
open_checkpoint $dcp
if {$mode eq "resident"} {
  set cell [get_cells inst_shell/inst_dynamic/inst_external_dynamic_service]
  if {[llength $cell] != 1} {error "missing resident QShell instance"}
  report_utilization -cells $cell -file $out/resident.rpt
  report_utilization -hierarchical -hierarchical_depth 4 -file $out/hierarchy.rpt
} else {
  report_utilization -file $out/utilization.rpt
  report_utilization -hierarchical -hierarchical_depth 6 -file $out/hierarchy.rpt
}
close_design
puts "REPORT_COMPLETE $mode"
exit
