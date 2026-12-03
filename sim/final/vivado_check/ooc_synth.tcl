# -----------------------------------------------------------------------------
# ooc_synth.tcl -- synthesise hdl/rung9 (teranova_core) with Vivado 2025.1.1,
# out of context, for a LICENCE-FREE UltraScale+ device (xczu3eg), and write the
# synthesised netlist as VHDL for a post-synthesis simulation (run_ooc_check.bat).
# Same synthesis engine and DSP48E2 / LUTRAM fabric as the ZCU102's xczu9eg, so
# a synthesis mistake like the one Badr found in partitioner v6 ('integer / 5')
# shows up as a mismatch in the post-synthesis simulation.
# -----------------------------------------------------------------------------
set here [file normalize [file dirname [info script]]]
set root [file normalize $here/../../..]
set out  $here/out
file mkdir $out
set part xczu3eg-sbva484-1-e
set d $root/hdl/rung9
read_vhdl [list $d/tn_partitioner_v10.vhd $d/tn_m2p.vhd $d/tn_matmul_v3.vhd \
                $d/tn_acc_v3.vhd $d/tn_writer_v5.vhd $d/teranova_core.vhd]
set xdc $out/clk.xdc
set f [open $xdc w]; puts $f "create_clock -period 10.000 -name clk \[get_ports clk\]"; close $f
read_xdc -mode out_of_context $xdc
synth_design -top teranova_core -part $part -mode out_of_context
report_utilization     -file $out/utilization.rpt
report_timing_summary  -file $out/timing.rpt -max_paths 10
report_methodology     -file $out/methodology.rpt
write_vhdl -mode funcsim -force $out/teranova_core_funcsim.vhd
puts "OOC SYNTHESIS DONE"
