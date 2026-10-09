# Bind replacement fabric to the selected slot's restored primary region.
# Geometry and sibling memberships belong to the immutable parent checkpoint.
if {![info exists cfg(app_target_region)] ||
    ![string is integer -strict $cfg(app_target_region)] ||
    $cfg(app_target_region) < 0 || $cfg(app_target_region) > 2 ||
    $cfg(n_reg) != 3 || $cfg(fpga_arch) ne "versal"} {
    error "QShell slot application binding requires a physical region in the three-slot V80 parent"
}
set slot_target "inst_shell/inst_dynamic/inst_user_wrapper_$cfg(app_target_region)"
set slot_parent "pblock_inst_user_wrapper_$cfg(app_target_region)"
set slot_primary "${slot_parent}_primary"
if {[llength [get_cells -quiet $slot_target]] != 1 ||
    [llength [get_pblocks -quiet $slot_parent]] != 1 ||
    [llength [get_pblocks -quiet $slot_primary]] != 1 ||
    [get_property PARENT [get_pblocks $slot_primary]] ne $slot_parent} {
    error "Selected QShell slot's exact parent and primary pblocks must be restored before binding"
}
set slot_fabric [get_cells -hierarchical -filter \
    "NAME =~ $slot_target/* && IS_PRIMITIVE == 1 && PRIMITIVE_GROUP != CLOCK && REF_NAME != GND && REF_NAME != VCC && LOC == \"\""]
if {[llength $slot_fabric] == 0} {
    error "Selected QShell slot has no unplaced application fabric to bind"
}
add_cells_to_pblock [get_pblocks $slot_primary] $slot_fabric
unset slot_target slot_parent slot_primary slot_fabric
