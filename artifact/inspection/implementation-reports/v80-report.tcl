# Offline hierarchy extraction only; no synthesis, implementation, or hardware connection.
set out [lindex $argv 0]
set inputs [list \
    helios-d9 /nix/store/71qis1clvx3c5030gyzqyg33cyfyc2k2-helios-d9-circuit-qshell-v80-app-recurrence-group-locality-nonstrict-0.1.0/checkpoints/config_0/shell_routed_c0.dcp \
    micro-d9 /nix/store/5kgl11wvyh6chwmj82g3b597k5v049nm-microblossom-circuit-level-d9-qshell-v80-app-0.1.0/checkpoints/config_0/shell_routed_c0.dcp]
foreach {label dcp} $inputs {
    open_checkpoint $dcp
    report_utilization -hierarchical -hierarchical_depth 6 -file $out/$label-hierarchy.rpt
    report_utilization -file $out/$label-utilization.rpt
    close_design
    puts "REPORT_COMPLETE $label"
}
exit
