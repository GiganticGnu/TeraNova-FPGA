# -----------------------------------------------------------------------------
# ooc_synth.tcl -- synthesise one board step (hdl/core files of that step) with
# Vivado 2025.1.1, out of context, for a LICENCE-FREE UltraScale+ device, and
# write the synthesised netlist as VHDL for a post-synthesis simulation.
# Called by run_all_steps.bat:   -tclargs <folder with the 6 .vhd files> <out folder> <part>
# Same synthesis engine and DSP48E2 / LUTRAM fabric as the ZCU102's xczu9eg, so
# a synthesis mistake like the one Badr found in partitioner v6 ('integer / 5')
# shows up as a mismatch in the post-synthesis simulation.
# (Based on sim/final/vivado_check/ooc_synth.tcl of branch teranova-final.)
# -----------------------------------------------------------------------------
set src  [file normalize [lindex $argv 0]]
set out  [file normalize [lindex $argv 1]]
set part [lindex $argv 2]
if {$part eq ""} { set part xczu7ev-ffvc1156-2-e }
file mkdir $out
# plain VHDL (93), exactly as the module reference is read in the project
read_vhdl [list $src/tn_m2p.vhd $src/tn_partitioner.vhd $src/tn_matmul.vhd \
                $src/tn_acc.vhd $src/tn_writer.vhd $src/teranova_core.vhd]
set xdc $out/clk.xdc
set f [open $xdc w]; puts $f "create_clock -period 10.000 -name clk \[get_ports clk\]"; close $f
read_xdc -mode out_of_context $xdc
synth_design -top teranova_core -part $part -mode out_of_context
report_utilization     -file $out/utilization.rpt
report_timing_summary  -file $out/timing.rpt -max_paths 10
report_methodology     -file $out/methodology.rpt
write_vhdl -mode funcsim -force $out/teranova_core_funcsim.vhd
puts "OOC SYNTHESIS DONE ($part)"
