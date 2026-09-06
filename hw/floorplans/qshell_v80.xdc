# One reconfigurable application region for the QShell V80 shell.
# Versal uses application DFX only; EN_SHELL_PBLOCK remains disabled.

create_pblock pblock_inst_user_wrapper_0
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_0] [get_cells -quiet [list inst_shell/inst_dynamic/inst_user_wrapper_0]]
# Keep the proven east-side footprint and extend it only into the measured-empty
# north clock regions. This provides 552,960 logic LUT sites for larger decoder
# applications without capturing the fixed shell immediately south or west.
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {SLICE_X204Y192:SLICE_X323Y767}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {DSP58_CPLX_X6Y96:DSP58_CPLX_X11Y191}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {DSP_X12Y96:DSP_X23Y191}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {RAMB18_X9Y98:RAMB18_X13Y193}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {RAMB36_X9Y49:RAMB36_X13Y96}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {URAM288_X5Y49:URAM288_X7Y96}
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {URAM_CAS_DLY_X5Y2:URAM_CAS_DLY_X7Y3}
set application_pblock [get_pblocks pblock_inst_user_wrapper_0]
set_property SNAPPING_MODE ON $application_pblock
set_property IS_SOFT FALSE $application_pblock

# Reserve the unoccupied divider clock tile and the remaining NoC destination
# high-ID namespace when the parent configuration is first linked. Versal DFX
# records both resources in parent metadata; a packaged application cannot add
# them after importing the routed shell.
resize_pblock $application_pblock -add {BUFGCE_DIV_X6Y0:BUFGCE_DIV_X6Y3}
set_property NOC_HIGH_ID_MIN 6 $application_pblock
set_property NOC_HIGH_ID_MAX 63 $application_pblock
