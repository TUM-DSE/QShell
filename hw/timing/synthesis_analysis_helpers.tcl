proc json_escape {value} {
    return [string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $value]
}

proc json_string {value} {
    return "\"[json_escape $value]\""
}

proc json_number_or_null {value} {
    if {$value eq ""} {
        return "null"
    }
    return $value
}

proc object_name_or_empty {object} {
    if {$object eq ""} {
        return ""
    }
    if {[catch {set name [get_property NAME $object]}]} {
        return "$object"
    }
    return $name
}

proc path_property_or_empty {path property} {
    if {$path eq ""} {
        return ""
    }
    if {[catch {set value [get_property $property $path]}]} {
        return ""
    }
    return $value
}

proc worst_path {delay_type} {
    set paths [get_timing_paths -delay_type $delay_type -max_paths 1 -nworst 1]
    if {[llength $paths] == 0} {
        return ""
    }
    return [lindex $paths 0]
}

proc setup_tns_from_timing_summary {summary} {
    set found_header false
    set found_separator false
    foreach line [split $summary "\n"] {
        set trimmed [string trim $line]
        if {!$found_header} {
            if {[string first "WNS(ns)" $trimmed] >= 0 && [string first "TNS(ns)" $trimmed] >= 0} {
                set found_header true
            }
            continue
        }
        if {!$found_separator} {
            if {[regexp {^-+[[:space:]]+-+} $trimmed]} {
                set found_separator true
            }
            continue
        }
        if {[regexp {^([+-]?[0-9]+(?:\.[0-9]+)?)[[:space:]]+([+-]?[0-9]+(?:\.[0-9]+)?)} \
                $trimmed match wns tns]} {
            return $tns
        }
    }
    return ""
}

proc write_text_file {path contents} {
    set fd [open $path w]
    puts -nonewline $fd $contents
    close $fd
}
