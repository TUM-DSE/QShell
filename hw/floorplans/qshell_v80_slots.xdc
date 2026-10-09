# Experimental heterogeneous application geometry for a PL-only V80 shell.
# Configurable services, shared clocks and platform logic remain outside RPs.
# Native-device-derived ranges require routed capacity and clock qualification;
# they do not establish interchangeable partial images.
# Use explicit XDC commands: read_xdc does not execute Tcl control flow.
# Each RP owns a complete divider tile. Snapped alternate RAM/DSP sites are
# aliases, not extra capacity. NoC IDs reserve namespaces, not bandwidth.

create_pblock pblock_inst_user_wrapper_0
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_0] [get_cells inst_shell/inst_dynamic/inst_user_wrapper_0]
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {SLICE_X84Y620:SLICE_X123Y715 RAMB36_X2Y156:RAMB36_X3Y179 URAM288_X2Y156:URAM288_X2Y179 DSP_X0Y310:DSP_X3Y357}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {BUFGCE_DIV_X2Y0:BUFGCE_DIV_X2Y3}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_0]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_0]
set_property NOC_HIGH_ID_MIN 6 [get_pblocks pblock_inst_user_wrapper_0]
set_property NOC_HIGH_ID_MAX 7 [get_pblocks pblock_inst_user_wrapper_0]
# A disjoint RP requires one child identifying its primary fabric region;
# the separate divider tile remains owned by the parent RP.
create_pblock pblock_inst_user_wrapper_0_primary
set_property PARENT pblock_inst_user_wrapper_0 [get_pblocks pblock_inst_user_wrapper_0_primary]
resize_pblock [get_pblocks pblock_inst_user_wrapper_0_primary] -add {SLICE_X84Y620:SLICE_X123Y715 RAMB36_X2Y156:RAMB36_X3Y179 URAM288_X2Y156:URAM288_X2Y179 DSP_X0Y310:DSP_X3Y357}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_0_primary]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_0_primary]
# Only unplaced site-bearing fabric belongs to the primary child. Keep
# clocks, constant pseudo-primitives and located resources with the parent.
# Including constants can select every RP descendant, causing Vivado to
# coalesce membership into the whole RP and promote the child to its pblock.
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_0_primary] [get_cells -hierarchical -filter {NAME =~ inst_shell/inst_dynamic/inst_user_wrapper_0/* && IS_PRIMITIVE == 1 && PRIMITIVE_GROUP != CLOCK && REF_NAME != GND && REF_NAME != VCC && LOC == ""}]

create_pblock pblock_inst_user_wrapper_1
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_1] [get_cells inst_shell/inst_dynamic/inst_user_wrapper_1]
resize_pblock [get_pblocks pblock_inst_user_wrapper_1] -add {SLICE_X28Y332:SLICE_X163Y619 RAMB36_X1Y84:RAMB36_X5Y155 URAM288_X0Y84:URAM288_X3Y155 DSP_X0Y166:DSP_X7Y309}
resize_pblock [get_pblocks pblock_inst_user_wrapper_1] -add {BUFGCE_DIV_X5Y0:BUFGCE_DIV_X5Y3}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_1]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_1]
set_property NOC_HIGH_ID_MIN 8 [get_pblocks pblock_inst_user_wrapper_1]
set_property NOC_HIGH_ID_MAX 15 [get_pblocks pblock_inst_user_wrapper_1]
create_pblock pblock_inst_user_wrapper_1_primary
set_property PARENT pblock_inst_user_wrapper_1 [get_pblocks pblock_inst_user_wrapper_1_primary]
resize_pblock [get_pblocks pblock_inst_user_wrapper_1_primary] -add {SLICE_X28Y332:SLICE_X163Y619 RAMB36_X1Y84:RAMB36_X5Y155 URAM288_X0Y84:URAM288_X3Y155 DSP_X0Y166:DSP_X7Y309}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_1_primary]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_1_primary]
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_1_primary] [get_cells -hierarchical -filter {NAME =~ inst_shell/inst_dynamic/inst_user_wrapper_1/* && IS_PRIMITIVE == 1 && PRIMITIVE_GROUP != CLOCK && REF_NAME != GND && REF_NAME != VCC && LOC == ""}]

# The medium divider intersects the imported single-region large RP routing
# footprint. Distinct sites alone do not establish clock-routing isolation.
create_pblock pblock_inst_user_wrapper_2
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_2] [get_cells inst_shell/inst_dynamic/inst_user_wrapper_2]
resize_pblock [get_pblocks pblock_inst_user_wrapper_2] -add {SLICE_X204Y192:SLICE_X323Y767 DSP58_CPLX_X6Y96:DSP58_CPLX_X11Y191 DSP_X12Y96:DSP_X23Y191 RAMB18_X9Y98:RAMB18_X13Y193 RAMB36_X9Y49:RAMB36_X13Y96 URAM288_X5Y49:URAM288_X7Y96 URAM_CAS_DLY_X5Y2:URAM_CAS_DLY_X7Y3}
resize_pblock [get_pblocks pblock_inst_user_wrapper_2] -add {BUFGCE_DIV_X6Y0:BUFGCE_DIV_X6Y3}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_2]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_2]
set_property NOC_HIGH_ID_MIN 16 [get_pblocks pblock_inst_user_wrapper_2]
set_property NOC_HIGH_ID_MAX 63 [get_pblocks pblock_inst_user_wrapper_2]
create_pblock pblock_inst_user_wrapper_2_primary
set_property PARENT pblock_inst_user_wrapper_2 [get_pblocks pblock_inst_user_wrapper_2_primary]
resize_pblock [get_pblocks pblock_inst_user_wrapper_2_primary] -add {SLICE_X204Y192:SLICE_X323Y767 DSP58_CPLX_X6Y96:DSP58_CPLX_X11Y191 DSP_X12Y96:DSP_X23Y191 RAMB18_X9Y98:RAMB18_X13Y193 RAMB36_X9Y49:RAMB36_X13Y96 URAM288_X5Y49:URAM288_X7Y96 URAM_CAS_DLY_X5Y2:URAM_CAS_DLY_X7Y3}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_2_primary]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_2_primary]
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_2_primary] [get_cells -hierarchical -filter {NAME =~ inst_shell/inst_dynamic/inst_user_wrapper_2/* && IS_PRIMITIVE == 1 && PRIMITIVE_GROUP != CLOCK && REF_NAME != GND && REF_NAME != VCC && LOC == ""}]

