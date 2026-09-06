if {$argc != 8} {
    puts stderr "usage: analyze_module.tcl SOURCE_ROOT MANIFEST TOP PART CLOCK_PERIOD_NS OUTPUT_DIR MAX_PATHS MAX_FANOUT_NETS"
    exit 2
}

lassign $argv source_root manifest top part clock_period_ns output_dir max_paths max_fanout_nets
set architecture [expr {[string match "xcu*" [string tolower $part]] ? "ultrascale_plus" : "versal"}]
source [file join [file dirname [info script]] synthesis_analysis_helpers.tcl]

if {[catch {
    if {![string is double -strict $clock_period_ns] || $clock_period_ns <= 0} {
        error "clock period must be a positive number"
    }
    if {![string is integer -strict $max_paths] || $max_paths < 1} {
        error "maximum timing paths must be a positive integer"
    }
    if {![string is integer -strict $max_fanout_nets] || $max_fanout_nets < 1} {
        error "maximum high-fanout nets must be a positive integer"
    }
    if {![file isdirectory $source_root]} {
        error "source root does not exist: $source_root"
    }
    if {![file isfile $manifest]} {
        error "source manifest does not exist: $manifest"
    }

    file mkdir "$output_dir/checkpoints"
    file mkdir "$output_dir/reports"

    set fd [open $manifest r]
    set manifest_contents [read $fd]
    close $fd
    set source_paths {}
    foreach relative [split $manifest_contents "\n"] {
        set relative [string trim $relative]
        if {$relative eq ""} {
            continue
        }
        set source_path [file normalize "$source_root/$relative"]
        if {![file isfile $source_path]} {
            error "module-analysis source does not exist: $source_path"
        }
        lappend source_paths $source_path
    }
    if {[llength $source_paths] == 0} {
        error "module-analysis source manifest is empty"
    }

    create_project -in_memory -part $part
    set_property include_dirs [list "$source_root/src/abi/hdl"] [current_fileset]
    read_verilog -sv $source_paths

    set constraint_path "$output_dir/reports/module_timing.xdc"
    set constraint_fd [open $constraint_path w]
    puts $constraint_fd "create_clock -name aclk -period $clock_period_ns \[get_ports aclk\]"
    puts $constraint_fd {set_false_path -from [get_ports aresetn]}
    close $constraint_fd
    read_xdc $constraint_path

    synth_design -mode out_of_context -flatten_hierarchy rebuilt -top $top -part $part
    write_checkpoint -force "$output_dir/checkpoints/$top.dcp"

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

    set valid true
    set reasons {}
    if {$setup_path eq ""} {
        set valid false
        lappend reasons "no clocked setup timing path was found in the synthesized module"
    }
    if {$hold_path eq ""} {
        set valid false
        lappend reasons "no clocked hold timing path was found in the synthesized module"
    }
    if {$setup_tns eq ""} {
        set valid false
        lappend reasons "setup TNS could not be parsed from the module timing summary"
    }
    if {$valid} {
        lappend reasons "out-of-context module timing evidence collected; DFX boundaries, integration, placement, congestion, routing, DRC, images, and hardware are not assessed"
    }

    set reason_json {}
    foreach reason $reasons {
        lappend reason_json [json_string $reason]
    }

    set summary_fd [open "$output_dir/reports/summary.json" w]
    puts $summary_fd "{"
    puts $summary_fd "  \"schemaVersion\": 1,"
    puts $summary_fd "  \"kind\": \"coyote-synthesis-analysis\","
    puts $summary_fd "  \"predictiveOnly\": true,"
    puts $summary_fd "  \"assessmentScope\": \"module-out-of-context\","
    puts $summary_fd "  \"top\": [json_string $top],"
    puts $summary_fd "  \"architecture\": \"$architecture\","
    puts $summary_fd "  \"part\": [json_string $part],"
    puts $summary_fd "  \"vivadoVersion\": [json_string [version -short]],"
    puts $summary_fd "  \"targetClockPeriodNs\": $clock_period_ns,"
    puts $summary_fd "  \"implementation\": {"
    puts $summary_fd "    \"linked\": false,"
    puts $summary_fd "    \"optimized\": false,"
    puts $summary_fd "    \"placed\": false,"
    puts $summary_fd "    \"routed\": false"
    puts $summary_fd "  },"
    puts $summary_fd "  \"reportLimits\": {"
    puts $summary_fd "    \"maxPaths\": $max_paths,"
    puts $summary_fd "    \"maxFanoutNets\": $max_fanout_nets"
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
    puts $summary_fd "  },"
    puts $summary_fd "  \"valid\": [expr {$valid ? "true" : "false"}],"
    puts $summary_fd "  \"reasons\": \[[join $reason_json {, }]\]"
    puts $summary_fd "}"
    close $summary_fd

    puts "MODULE_SYNTHESIS_ANALYSIS_TOP=$top"
    puts "MODULE_SYNTHESIS_ANALYSIS_VALID=$valid"
    puts "MODULE_SYNTHESIS_ANALYSIS_SETUP_WNS_NS=$setup_slack"
    puts "MODULE_SYNTHESIS_ANALYSIS_SETUP_TNS_NS=$setup_tns"
    puts "MODULE_SYNTHESIS_ANALYSIS_HOLD_WNS_NS=$hold_slack"
    close_project
} errorstring]} {
    puts stderr "MODULE_SYNTHESIS_ANALYSIS_ERROR=$errorstring"
    exit 1
}

exit 0
