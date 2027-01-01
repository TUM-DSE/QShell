# xsdb r5_targets.tcl URL CABLE_SERIAL
# Read-only JTAG inventory: the board's Versal, Cortex-R5 #0 and Cortex-R5 #1
# target IDs. hw_server numbers targets in cable enumeration order (another
# board's cable may come first), so they are found by cable serial, name and
# parent chain. Prints "R5_TARGETS versal=<id> r5=<id> peer=<id>".
if {[llength $argv] != 2} {puts stderr "usage: r5_targets.tcl URL CABLE_SERIAL"; exit 1}
lassign $argv url serial
proc one {list pattern parent what} {
 set m {}
 foreach t $list {
  if {[string match $pattern [dict get $t name]] && [dict get $t parent_ctx] eq $parent} {lappend m $t}
 }
 if {[llength $m] != 1} {error "$what: [llength $m] matches"}
 return [lindex $m 0]
}
if {[catch {
 connect -url $url
 # hw_server lists targets asynchronously after connect: wait up to 10 s for
 # the board's Cortex-R5 #1.
 for {set i 0} {$i < 40} {incr i} {
  set seen 0
  foreach t [targets -target-properties] {
   if {[dict exists $t jtag_cable_serial] && [dict get $t jtag_cable_serial] eq $serial
       && [dict get $t name] eq "Cortex-R5 #1"} {incr seen}
  }
  if {$seen > 0} break
  after 250
 }
 set mine {}
 foreach t [targets -target-properties] {
  if {[dict exists $t jtag_cable_serial] && [dict get $t jtag_cable_serial] eq $serial} {lappend mine $t}
 }
 set versal [one $mine "Versal *" "" "Versal"]
 set rpu [one $mine "RPU*" [dict get $versal target_ctx] "RPU"]
 set r0 [one $mine "Cortex-R5 #0" [dict get $rpu target_ctx] "Cortex-R5 #0"]
 set r1 [one $mine "Cortex-R5 #1" [dict get $rpu target_ctx] "Cortex-R5 #1"]
 puts "R5_TARGETS versal=[dict get $versal target_id] r5=[dict get $r0 target_id] peer=[dict get $r1 target_id]"
 disconnect
} detail]} {puts stderr "R5_TARGETS_FAILURE $detail"; exit 1}
exit 0
