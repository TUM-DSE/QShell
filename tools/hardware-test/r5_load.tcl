# xsdb r5_load.tcl URL CABLE_SERIAL R5_ID VERSAL_ID PEER_ID ELF
# Load ELF on Cortex-R5 #0 of the board on CABLE_SERIAL and start it.
#
# The core is found by cable serial and exact name, must be the explicit
# target R5_ID, sit under a Versal target, and be stopped or in RPU Reset (no
# warm or running core is touched). When both cores are in RPU Reset (a freshly
# programmed image), the PLM first sets split mode through XPm_DevIoctl
# (IPI5), which also sets TCM combining, the clamp and the default-subsystem
# ownership; otherwise split mode must already read back. Then processor reset
# and stop, download, run. No server is created, no board is reset, and no
# mode or ECC register is written directly. Prints R5_STARTED on success.
if {[llength $argv] != 6} {
 puts stderr "usage: r5_load.tcl URL CABLE_SERIAL R5_ID VERSAL_ID PEER_ID ELF"
 exit 1
}
lassign $argv url serial target_id versal_id peer_id elf
set target_name "Cortex-R5 #0"
proc load {url serial target_id versal_id peer_id elf target_name} {
 connect -url $url
 set inventory [targets -target-properties]
 set matches {}
 foreach item $inventory {
  if {[dict exists $item jtag_cable_serial] && [dict get $item jtag_cable_serial] eq $serial
      && [dict get $item name] eq $target_name} {lappend matches $item}
 }
 if {[llength $matches] != 1} {error "$target_name on $serial: [llength $matches] matches"}
 set cpu [lindex $matches 0]
 if {[dict get $cpu target_id] ne $target_id} {error "$target_name is not target $target_id"}
 set ctx [dict get $cpu parent_ctx]
 set versal_target ""
 for {set depth 0} {$ctx ne "" && $depth < 20} {incr depth} {
  set found 0
  foreach parent $inventory {
   if {[dict get $parent target_ctx] eq $ctx} {
    if {[string match "Versal*" [dict get $parent name]]} {set versal_target [dict get $parent target_id]}
    set ctx [dict get $parent parent_ctx]
    set found 1
    break
   }
  }
  if {!$found} {error "incomplete target ancestry"}
 }
 if {$versal_target eq "" || $ctx ne ""} {error "not under a Versal target"}
 if {$versal_target ne $versal_id} {error "Versal target is $versal_target, expected $versal_id"}
 set in_reset [expr {[dict exists $cpu state_reason] && [dict get $cpu state_reason] eq "RPU Reset"}]
 if {![dict exists $cpu suspended] || (![dict get $cpu suspended] && !$in_reset)} {
  error "the core is neither stopped nor in RPU Reset; a running core is not touched"
 }
 set peer_in_reset 0
 foreach item $inventory {
  if {[dict exists $item jtag_cable_serial] && [dict get $item jtag_cable_serial] eq $serial
      && [dict get $item parent_ctx] eq [dict get $cpu parent_ctx]
      && [dict get $item name] eq "Cortex-R5 #1"} {
   if {[dict get $item target_id] ne $peer_id} {error "Cortex-R5 #1 is not target $peer_id"}
   set peer_in_reset [expr {[dict exists $item state_reason] && [dict get $item state_reason] eq "RPU Reset"}]
  }
 }
 if {$in_reset && $peer_in_reset} {
  targets $versal_id
  set response [pmc -ipi 5 generic -response-size 1 0x040222 0x18110005 1 1 0]
  puts "R5_SPLIT_PLM_RESPONSE $response"
  if {[llength $response] != 1 || [lindex $response 0] != 0} {error "PLM split-mode call failed"}
  set control [mrd -force -value 0xff9a0000]
  if {($control & 0x58) != 8} {error "split/TCM/clamp readback $control"}
  puts "R5_COLD_SPLIT_INITIALIZED control=$control"
 }
 targets $target_id
 if {[catch {set control [mrd -force -value 0xff9a0000]} read_error]} {
  if {!$in_reset} {error $read_error}
  puts "R5_READINESS_PENDING mode unreadable in RPU Reset; checked after the processor reset"
 } elseif {($control & 8) == 0} {
  error "the RPU is not in split mode"
 }
 set ::activation_failed 0
 rename puts vendor_puts
 proc puts {args} {
  if {[string match -nocase "*Cannot activate default subsystem*" [join $args]]} {
   set ::activation_failed 1
  }
  uplevel 1 [list vendor_puts {*}$args]
 }
 rst -processor -stop
 if {$::activation_failed} {error "subsystem activation failed; no download"}
 set stopped 0
 foreach item [targets -target-properties] {
  if {[dict get $item target_ctx] eq [dict get $cpu target_ctx]} {
   if {[dict get $item target_id] ne $target_id || [dict get $item name] ne $target_name
       || [dict get $item jtag_cable_serial] ne $serial
       || [dict get $item parent_ctx] ne [dict get $cpu parent_ctx]} {
    error "target changed during the reset"
   }
   if {[dict exists $item suspended] && [dict get $item suspended]} {incr stopped}
  }
 }
 if {$stopped != 1} {error "the processor reset did not leave the core stopped; no download"}
 targets $target_id
 set control [mrd -force -value 0xff9a0000]
 if {($control & 8) == 0} {error "the RPU is not in split mode after the reset; no download"}
 dow $elf
 if {$::activation_failed} {error "subsystem activation failed; not started"}
 con
 puts "R5_STARTED"
}
if {[catch {load $url $serial $target_id $versal_id $peer_id $elf $target_name} message]} {
 puts stderr "R5_LOAD_FAILURE $message"
 exit 1
}
exit 0
