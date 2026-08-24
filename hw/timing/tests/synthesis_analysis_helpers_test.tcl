if {$argc != 1} {
    puts stderr "usage: synthesis_analysis_helpers_test.tcl HELPERS"
    exit 2
}

source [lindex $argv 0]

set valid_summary {
Design Timing Summary
---------------------
 WNS(ns)      TNS(ns)  TNS Failing Endpoints
 -------      -------  ---------------------
  -0.125      -12.500                     42
}
if {[setup_tns_from_timing_summary $valid_summary] ne "-12.500"} {
    puts stderr "failed to parse a valid timing-summary TNS"
    exit 1
}

set positive_summary {
 WNS(ns)      TNS(ns)  TNS Failing Endpoints
 -------      -------  ---------------------
   0.500        0.000                      0
}
if {[setup_tns_from_timing_summary $positive_summary] ne "0.000"} {
    puts stderr "failed to parse a positive timing summary"
    exit 1
}

foreach malformed [list \
    "" \
    "WNS(ns) TNS(ns)\nno separator" \
    "WNS(ns) TNS(ns)\n------- -------\nnot numeric"] {
    if {[setup_tns_from_timing_summary $malformed] ne ""} {
        puts stderr "accepted malformed timing summary"
        exit 1
    }
}

if {[json_number_or_null ""] ne "null"} {
    puts stderr "empty JSON number was not encoded as null"
    exit 1
}
if {[json_number_or_null "-0.125"] ne "-0.125"} {
    puts stderr "numeric JSON value changed"
    exit 1
}
if {[json_string "quoted\"value"] ne "\"quoted\\\"value\""} {
    puts stderr "JSON string escaping failed"
    exit 1
}

puts "QSHELL_MODULE_SYNTHESIS_HELPERS_PASS"
exit 0
