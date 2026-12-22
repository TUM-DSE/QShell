set root [file normalize [lindex $argv 0]]
set h [lindex $argv 1]
set distance [lindex $argv 2]
set part [lindex $argv 3]
create_project matched_helios "$root/project" -part $part -force
set fd [open "$root/files.txt" r]
set sources [split [string trim [read $fd]] "\n"]
close $fd
add_files -fileset sim_1 $sources
set_property include_dirs [list $h "$h/parameters" "$h/design/pe" "$h/design/stage_controller" "$h/design/channels" "$h/design/generics" "$h/design/wrappers"] [get_filesets sim_1]
set_property verilog_define [list "DISTANCE=$distance"] [get_filesets sim_1]
set_property top tb [get_filesets sim_1]
set_property xsim.simulate.runtime all [get_filesets sim_1]
launch_simulation
close_sim
exit
