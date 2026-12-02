# =============================================================================
# create_writer_v3_project.tcl  --  rung 3 board model with writer v3
# Kai Janssen, 27 Nov 2026, Vivado 2025.1.1 (simulation only, no licence needed)
#
# Same as create_rung3_project.tcl, but RAM_INTERFACE is the new writer
# (sim/steps/5_writer_no_wait/RAM_INTERFACE.vhd: no wait for the write
# responses after every tile). Project in C:/PLD/sim/rung3_hw/project_v3.
# In the Vivado Tcl Console (start page, no project open):
#     source C:/PLD/sim/rung3_hw/create_writer_v3_project.tcl
# Expected in the Tcl Console: PL total 85.76 us (HLS writer: 120.52 us),
# "accumulator waiting for the writer : 0 cycles", RESULT: ALL 1 RUNS CORRECT
# =============================================================================
set rung3_writer v3
source [file join [file dirname [info script]] create_rung3_project.tcl]
unset rung3_writer
