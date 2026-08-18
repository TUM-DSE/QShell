if {[catch {
    if {$argc != 1} {
        error "usage: check_coprocessor_application_project.tcl <application-project>"
    }

    open_project [lindex $argv 0]
    set_property top design_user_wrapper_0 [current_fileset]
    update_compile_order -fileset sources_1

    foreach source_file {
        vfpga_top.svh
        qshell_service_slot_0.sv
        user_logic_c0_0.sv
        user_wrapper_c0_0.sv
    } {
        set matches [get_files -quiet "*/$source_file"]
        if {[llength $matches] != 1} {
            error "expected exactly one $source_file in the application project, found [llength $matches]"
        }
    }

    set service_file [lindex [get_files -quiet "*/qshell_service_slot_0.sv"] 0]
    set synthesis_files [get_files -quiet -compile_order sources -used_in synthesis]
    if {[lsearch -exact $synthesis_files $service_file] < 0} {
        error "qshell_service_slot_0.sv is absent from synthesis compile order"
    }

    set top_file [lindex [get_files -quiet "*/vfpga_top.svh"] 0]
    set stream [open $top_file r]
    set top_source [read $stream]
    close $stream
    foreach token {
        inst_loopback
        axis_coprocessor_send
        axis_coprocessor_recv
        s_axi_coprocessor_mmio
    } {
        if {[string first $token $top_source] < 0} {
            error "co-processor loopback top does not contain $token"
        }
    }

    puts "QSHELL_COPROCESSOR_APPLICATION_PROJECT_PASS"
    close_project
} errorstring]} {
    puts stderr "QShell co-processor application project check failed: $errorstring"
    exit 1
}

exit 0
