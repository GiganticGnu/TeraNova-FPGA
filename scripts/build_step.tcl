# -----------------------------------------------------------------------------
# build_step.tcl  --  TeraNova board steps (branch teranova-steps)
#
# Builds the board step that is checked out (hdl/core/STEP says which one):
#   refresh the module reference teranova_core_0 -> synthesis -> implementation
#   -> bitstream -> export hardware (XSA with bitstream), and copies everything
#   the board run needs to   build/step-<N>/   (not in git):
#     teranova_step<N>.xsa   for the Vitis platform (Update Hardware Specification)
#     *.bit / *.ltx          bitstream and ILA probes
#     summary.txt            step, git commit, WNS/WHS, DSP/LUT/FF/BRAM use
#     utilization.txt, timing.txt
# The block design is the SAME in every step (only hdl/core/*.vhd changes), so
# this script never edits the block design.
#
# Licence PC, Vivado 2025.1.1. Either in the Tcl console (project open or not):
#     source C:/PLD/scripts/build_step.tcl
# or from a command prompt in the repository folder:
#     C:\Xilinx\2025.1.1\Vivado\bin\vivado.bat -mode batch -source scripts\build_step.tcl
# Doing the same by hand in the GUI is fine too: Refresh Changed Modules (if the
# block design offers it), Generate Bitstream, File > Export > Export Hardware.
# -----------------------------------------------------------------------------
set root [file normalize [file join [file dirname [info script]] ..]]

# --- which step -----------------------------------------------------------------
if {![file exists $root/hdl/core/STEP]} {
    error "hdl/core/STEP not found: is branch teranova-steps checked out in $root?"
}
set f [open $root/hdl/core/STEP]; set line [gets $f]; close $f
set step [lindex $line 0]; set name [lindex $line 1]
puts "=== Board step $step ($name) ==="

# --- Vivado 2025.1.1 only (2025.1 locks every IP of this project) ------------------
set vivado_dir ""
catch {set vivado_dir $::env(XILINX_VIVADO)}
if {![string match "*2025.1.1*" $vivado_dir]} {
    error "This is not Vivado 2025.1.1 (running from '$vivado_dir'). Nothing was done."
}

# --- git: which commit, and is the step clean? ---------------------------------------
set commit "?"; set dirty ""
catch {set commit [exec git -C $root rev-parse --short HEAD]}
catch {set dirty [exec git -C $root status --porcelain -- hdl/core S7_integration_vit/interrupt_rerun_test/src/tn_step.h]}
set tag ""
catch {set tag [exec git -C $root describe --tags --exact-match HEAD]}
puts "Git commit $commit $tag"
if {$dirty ne ""} {
    puts "WARNING: hdl/core or tn_step.h has local changes - this is not exactly step $step:"
    puts $dirty
}

# --- the project -----------------------------------------------------------------------
if {[llength [get_projects -quiet]] == 0} {
    open_project $root/S7_integration/S7_integration.xpr
}
set xpr [get_property DIRECTORY [current_project]]
if {[file normalize $xpr] ne [file normalize $root/S7_integration]} {
    error "The open project is $xpr, not $root/S7_integration. Nothing was done."
}
foreach v {teranova_core tn_partitioner tn_m2p tn_matmul tn_acc tn_writer} {
    if {[llength [get_files -quiet $root/hdl/core/$v.vhd]] == 0} {
        error "hdl/core/$v.vhd is not in the project. Is this branch teranova-steps (step 4 or later)?"
    }
}

# --- the module reference: pick up the HDL of this step --------------------------------
open_bd_design [get_files accu_to_DDR.bd]
if {[catch {update_module_reference [get_ips accu_to_DDR_teranova_core_0_0]} msg]} {
    puts "NOTE: update_module_reference: $msg"
}
# the ports are the same in every step; if Vivado still changed the block design,
# validate and save it (the change is then visible in git status)
if {[catch {validate_bd_design} msg]} { puts "NOTE: validate_bd_design: $msg" }
save_bd_design

# the HDL wrapper lives in the (not committed) .gen folder; make sure it is the top
if {[catch {make_wrapper -files [get_files accu_to_DDR.bd] -top -force} msg]} {
    puts "NOTE: make_wrapper: $msg"
}
set w [file normalize $root/S7_integration/S7_integration.gen/sources_1/bd/accu_to_DDR/hdl/accu_to_DDR_wrapper.vhd]
if {[llength [get_files -quiet *accu_to_DDR_wrapper.vhd]] == 0} { add_files -norecurse -fileset sources_1 $w }
set_property top accu_to_DDR_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1

# --- build ------------------------------------------------------------------------------
reset_run synth_1
foreach r [get_runs -quiet -filter {IS_SYNTHESIS && NAME =~ "*teranova_core*"}] { reset_run $r }
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set st [get_property STATUS [get_runs impl_1]]
puts "impl_1: $st"
if {![string match "*write_bitstream Complete*" $st]} {
    error "Step $step: the bitstream was not made ($st). See the run logs in S7_integration/S7_integration.runs/."
}

# --- export ----------------------------------------------------------------------------
set out $root/build/step-$step
file mkdir $out
open_run impl_1
set wns [get_property STATS.WNS [get_runs impl_1]]
set whs [get_property STATS.WHS [get_runs impl_1]]
report_utilization    -file $out/utilization.txt
report_timing_summary -file $out/timing.txt -max_paths 10
write_hw_platform -fixed -include_bit -force -file $out/teranova_step$step.xsa
set rundir [get_property DIRECTORY [get_runs impl_1]]
foreach b [glob -nocomplain $rundir/*.bit $rundir/*.ltx] { file copy -force $b $out/ }

proc util {kind} {
    set n ""
    catch {set n [llength [get_cells -hierarchical -filter "PRIMITIVE_TYPE =~ $kind"]]}
    return $n
}
set s [open $out/summary.txt w]
puts $s "TeraNova board step $step ($name)"
puts $s "git commit $commit $tag[expr {$dirty ne "" ? " (WITH LOCAL CHANGES)" : ""}]"
puts $s "WNS $wns ns, WHS $whs ns (must both be >= 0)"
puts $s "DSP48E2 [util ARITHMETIC.DSP.*]  LUT [util CLB.LUT.*]  FF [util REGISTER.SDR.*]  BRAM [util BLOCKRAM.BRAM.*]"
puts $s "XSA: $out/teranova_step$step.xsa"
close $s
set s [open $out/summary.txt]; puts [read $s]; close $s
if {$wns < 0 || $whs < 0} {
    puts "WARNING: timing is NOT met (WNS $wns, WHS $whs) - the board result of this step is not reliable."
}
puts "Done. Next: Vitis -> platform interrupt_rerun_plat -> Update Hardware Specification ->"
puts "      $out/teranova_step$step.xsa, build the platform and interrupt_rerun_test, run."
