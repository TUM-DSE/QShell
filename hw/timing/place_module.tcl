if {$argc != 4} {
    puts stderr "usage: place_module.tcl INPUT_DCP OUTPUT_DIR MAX_PATHS MAX_FANOUT_NETS"
    exit 2
}

lassign $argv input_dcp output_dir max_paths max_fanout_nets
source [file join [file dirname [info script]] synthesis_analysis_helpers.tcl]

if {[catch {
    if {![file isfile $input_dcp]} {
        error "module checkpoint does not exist: $input_dcp"
    }
    if {![string is integer -strict $max_paths] || $max_paths < 1} {
        error "maximum timing paths must be a positive integer"
    }
    if {![string is integer -strict $max_fanout_nets] || $max_fanout_nets < 1} {
        error "maximum high-fanout nets must be a positive integer"
    }

    file mkdir "$output_dir/checkpoints"
    file mkdir "$output_dir/reports"

    open_checkpoint $input_dcp
    opt_design
    place_design
    write_checkpoint -force "$output_dir/checkpoints/module_placed.dcp"

    check_timing -verbose -file "$output_dir/reports/check_timing.rpt"
    report_utilization -hierarchical -file "$output_dir/reports/utilization_hierarchical.rpt"
    report_high_fanout_nets -max_nets $max_fanout_nets \
        -file "$output_dir/reports/high_fanout_nets.rpt"
    report_timing -delay_type max -max_paths $max_paths \
        -file "$output_dir/reports/setup_paths.rpt"
    report_timing -delay_type min -max_paths $max_paths \
        -file "$output_dir/reports/hold_paths.rpt"

    set timing_summary [report_timing_summary -return_string]
    write_text_file "$output_dir/reports/timing_summary.rpt" $timing_summary
    set setup_path [worst_path max]
    set hold_path [worst_path min]
    set setup_tns [setup_tns_from_timing_summary $timing_summary]
    set setup_slack [path_property_or_empty $setup_path SLACK]
    set hold_slack [path_property_or_empty $hold_path SLACK]
    set setup_start [object_name_or_empty [path_property_or_empty $setup_path STARTPOINT_PIN]]
    set setup_end [object_name_or_empty [path_property_or_empty $setup_path ENDPOINT_PIN]]
    set setup_group [object_name_or_empty [path_property_or_empty $setup_path PATH_GROUP]]
    set setup_levels [path_property_or_empty $setup_path LOGIC_LEVELS]
    set top [get_property NAME [current_design]]
    set part [get_property PART [current_project]]

    set summary_fd [open "$output_dir/reports/summary.json" w]
    puts $summary_fd "{"
    puts $summary_fd "  \"schemaVersion\": 1,"
    puts $summary_fd "  \"kind\": \"qshell-module-placement-analysis\","
    puts $summary_fd "  \"predictiveOnly\": true,"
    puts $summary_fd "  \"assessmentScope\": \"module-out-of-context-placement\","
    puts $summary_fd "  \"top\": [json_string $top],"
    puts $summary_fd "  \"part\": [json_string $part],"
    puts $summary_fd "  \"vivadoVersion\": [json_string [version -short]],"
    puts $summary_fd "  \"implementation\": {"
    puts $summary_fd "    \"optimized\": true,"
    puts $summary_fd "    \"placed\": true,"
    puts $summary_fd "    \"routed\": false"
    puts $summary_fd "  },"
    puts $summary_fd "  \"timing\": {"
    puts $summary_fd "    \"setupWnsNs\": [json_number_or_null $setup_slack],"
    puts $summary_fd "    \"setupTnsNs\": [json_number_or_null $setup_tns],"
    puts $summary_fd "    \"holdWnsNs\": [json_number_or_null $hold_slack],"
    puts $summary_fd "    \"criticalPath\": {"
    puts $summary_fd "      \"startpoint\": [json_string $setup_start],"
    puts $summary_fd "      \"endpoint\": [json_string $setup_end],"
    puts $summary_fd "      \"pathGroup\": [json_string $setup_group],"
    puts $summary_fd "      \"logicLevels\": [json_number_or_null $setup_levels]"
    puts $summary_fd "    }"
    puts $summary_fd "  }"
    puts $summary_fd "}"
    close $summary_fd

    puts "MODULE_PLACEMENT_ANALYSIS_TOP=$top"
    puts "MODULE_PLACEMENT_ANALYSIS_SETUP_WNS_NS=$setup_slack"
    puts "MODULE_PLACEMENT_ANALYSIS_SETUP_TNS_NS=$setup_tns"
    puts "MODULE_PLACEMENT_ANALYSIS_HOLD_WNS_NS=$hold_slack"
    close_project
} errorstring]} {
    puts stderr "MODULE_PLACEMENT_ANALYSIS_ERROR=$errorstring"
    exit 1
}

exit 0
