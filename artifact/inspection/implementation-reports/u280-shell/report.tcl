set_param general.maxThreads 4
open_checkpoint /nix/store/2z9ax6ian5znq597ypbhn59la5ymyns9-qshell-u280-shell-0.1.0/checkpoints/config_0/shell_routed_c0.dcp
set cell [get_cells inst_shell/inst_dynamic/inst_external_dynamic_service]
if {[llength $cell] != 1} {error "missing resident QShell instance"}
report_utilization -cells $cell -file resident.rpt
report_utilization -hierarchical -hierarchical_depth 4 -file hierarchy.rpt
puts "RESIDENT_RESOURCE_REPORT_COMPLETE"
exit
