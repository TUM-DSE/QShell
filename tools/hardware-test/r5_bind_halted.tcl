# xsdb r5_bind_halted.tcl URL CABLE_SERIAL R5_ID GO_FILE [TIMEOUT_S]
# Hold Cortex-R5 #0 halted while the host binds its endpoint. The bind steps
# the provider's transport epoch, and the provider answers a read whose
# address and data straddle that step with SLVERR, which the running core takes
# as a data abort. A halted core has no read in flight.
#
# Connect, halt the core (found by cable serial and exact name, and it must be
# the explicit target R5_ID), print R5_BIND_HALTED, then wait until GO_FILE
# exists (the runner binds; GO_FILE holds the bind's exit status) or TIMEOUT_S
# (default 60) passes, and resume the core whatever the bind did. Prints
# BIND_RC and R5_BIND_RESUMED. Exits 0 only if the core was halted, the bind
# returned 0 and the core runs again. No memory or register writes.
if {[llength $argv] < 4 || [llength $argv] > 5} {
 puts stderr "usage: r5_bind_halted.tcl URL CABLE_SERIAL R5_ID GO_FILE \[TIMEOUT_S\]"
 exit 1
}
lassign $argv url serial target_id go timeout_s
if {$timeout_s eq ""} {set timeout_s 60}
proc core_state {id} {
 foreach t [targets -target-properties] {
  if {[dict get $t target_id] == $id} {
   return [list [expr {[dict exists $t suspended] ? [dict get $t suspended] : "?"}] \
                [expr {[dict exists $t state_reason] ? [dict get $t state_reason] : ""}]]
  }
 }
 error "target $id vanished"
}
proc wait_state {id want} {
 for {set i 0} {$i < 30} {incr i} {
  set s [core_state $id]
  if {[lindex $s 0] == $want} {return $s}
  after 100
 }
 error "core state [core_state $id], wanted suspended=$want"
}
set halted 0
if {[catch {
 connect -url $url
 for {set i 0} {$i < 40} {incr i} {
  set m {}
  foreach t [targets -target-properties] {
   if {[dict exists $t jtag_cable_serial] && [dict get $t jtag_cable_serial] eq $serial
       && [dict get $t name] eq "Cortex-R5 #0"} {lappend m $t}
  }
  if {[llength $m] == 1} break
  after 250
 }
 if {[llength $m] != 1} {error "Cortex-R5 #0: [llength $m] matches on $serial"}
 if {[dict get [lindex $m 0] target_id] ne $target_id} {error "Cortex-R5 #0 is not target $target_id"}
 set before [core_state $target_id]
 if {[lindex $before 0] == 1} {error "the core is already halted before the bind: $before"}
 targets $target_id
 stop
 set halted 1
 set after [wait_state $target_id 1]
 puts "R5_BIND_HALTED id=$target_id before={$before} after={$after}"
 flush stdout
} detail]} {
 puts stderr "R5_BIND_FAILURE halt: $detail"
 if {$halted} {catch {con}}
 exit 1
}
set rc timeout
for {set i 0} {$i < $timeout_s * 10} {incr i} {
 if {[file exists $go]} {
  set f [open $go]; set rc [string trim [read $f]]; close $f
  break
 }
 after 100
}
puts "BIND_RC $rc"
if {[catch {con; set s [wait_state $target_id 0]; puts "R5_BIND_RESUMED $s"} e]} {
 puts stderr "R5_BIND_FAILURE resume: $e"
 exit 1
}
catch {disconnect}
exit [expr {$rc eq "0" ? 0 : 1}]
