# xsdb r5_plm_query.tcl URL CABLE_SERIAL
# The PLM must answer an IPI5 get_device_id before the R5 is loaded. Prints
# PLM_QUERY_ACKNOWLEDGED on success. Reads only, apart from the IPI itself.
if {[llength $argv] != 2} {puts stderr "usage: r5_plm_query.tcl URL CABLE_SERIAL"; exit 1}
lassign $argv url serial
if {[catch {
 connect -url $url
 for {set i 0} {$i < 40} {incr i} {
  set matches {}
  foreach t [targets -target-properties] {
   if {[dict exists $t jtag_cable_serial] && [dict get $t jtag_cable_serial] eq $serial
       && [string match "Versal *" [dict get $t name]] && [dict get $t parent_ctx] eq ""} {
    lappend matches $t
   }
  }
  if {[llength $matches] > 0} break
  after 250
 }
 if {[llength $matches] != 1} {error "Versal target: [llength $matches] matches"}
 targets [dict get [lindex $matches 0] target_id]
 if {([mrd -force -value 0xff320014] & 0x80) != 0} {error "IPI5 masked"}
 if {[mrd -force -value 0xff380004] != 0} {error "IPI pending"}
 set reply [pmc -ipi 5 get_device_id]
 puts "PLM_DEVICE_ID $reply"
 if {![regexp {status[ \t]+:[ \t]+0x0\n} $reply]} {error "PLM returned an unsuccessful status"}
 puts "PLM_QUERY_ACKNOWLEDGED"
 disconnect
} detail]} {puts stderr "PLM_QUERY_FAILURE $detail"; exit 1}
exit 0
