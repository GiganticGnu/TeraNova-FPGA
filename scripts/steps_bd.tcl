# -----------------------------------------------------------------------------
# steps_bd.tcl  --  TeraNova board steps (branch teranova-steps, 9 Dec 2026)
#
# Puts the board top hdl/core/teranova_core.vhd (ONE module reference, three
# AXI masters) into Badr's hardware-validated v6 block design (tag
# badr-zcu102-v6-fixed). The block design is the SAME for every board step 4..9:
# all steps give teranova_core exactly the same ports, only the inside differs.
#
# This is scripts/final_rung9_bd.tcl of branch teranova-final with the file
# names of hdl/core/. The accu_to_DDR.bd committed in step 4 is the one that
# script made on 3 Dec 2026 (Kai, Vivado 2025.1.1): the module reference is
# found by its entity name and ports, which are identical here, so running this
# script on Badr's v6 design gives the same block design. Nobody has to run it;
# it documents the change and can make it again if the v6 design ever changes.
#
# What this script changes in accu_to_DDR.bd (and nothing else):
#   removes  the BRAM data path: matrix_partitioner_B_0, Part0..3 (BRAMs),
#            axi_bram_ctrl_0..3, smartconnect_0, mult_gen_0/1, ReadEnable,
#            WriteEnable, the hierarchy Cezars_pin_paradise (MatMul5x5_PAR_IF,
#            MatMul5x5_Acc, matrix_to_ports x2, ilconcat, its ILA),
#            RAM_INTERFACE_0, and the top-level system_ila_0 (it watched BRAM
#            signals that no longer exist; a new one is added)
#   adds     teranova_core_0  ONE RTL module reference (hdl/core/*.vhd)
#            A_BASE / B_BASE  constants 0x8_0000_0000 / 0x8_0000_5000
#            axi_smc_hp0      SmartConnect: A (read) + C (write) -> S_AXI_HP0_FPD
#            axi_smc_hp1      SmartConnect: B (read)           -> S_AXI_HP1_FPD
#            system_ila_0     new ILA, 8 one-bit probes:
#                             0 rst, 1 start, 2 done, 3/4 block pair valid/ready,
#                             5/6 finished block valid/ready, 7 overflow
#   changes  PS: S_AXI_HP0_FPD and S_AXI_HP1_FPD on, 128 bit, on the 100 MHz PL clock
#            DDR_BASEADDRESS 0x4_0000_0000 (PL DDR4) -> 0x8_0000_A000 (C in PS DDR)
#            axi_smc  : 2 -> 1 slave port (only the CPU path to the PL DDR4 is left)
#            axi_smc_1: 2 -> 1 master port (only the GPIO is left)
#   keeps    the clock (ddr4_0/addn_ui_clkout1, 100 MHz) and all resets, the
#            DDR4 MIG, the PS settings Badr validated, GPIO (same address),
#            toggle2pulse, done -> GPIO channel 2 + pl_ps_irq0 (IRQ 121),
#            the top-level ports. The PL clock stays 100 MHz.
#
# Needs no licence. In the Vivado 2025.1.1 Tcl console, with S7_integration.xpr
# of tag badr-zcu102-v6-fixed open (or in batch mode: it opens the project itself):
#   source <repo>/scripts/steps_bd.tcl
# -----------------------------------------------------------------------------
set root   [file normalize [file join [file dirname [info script]] ..]]
set hdldir $root/hdl/core
set hdls   [list $hdldir/tn_partitioner.vhd $hdldir/tn_m2p.vhd $hdldir/tn_matmul.vhd \
                 $hdldir/tn_acc.vhd $hdldir/tn_writer.vhd $hdldir/teranova_core.vhd]
set branch_needed teranova-steps

# PS DDR buffers (must match the application, helloworld.c)
set A_ADDR 0x800000000
set B_ADDR 0x800005000
set C_ADDR 0x80000A000

# --- safety: only Vivado 2025.1.1 (2025.1 locks every IP of this project) ---
set vivado_dir ""
catch {set vivado_dir $::env(XILINX_VIVADO)}
if {![string match "*2025.1.1*" $vivado_dir]} {
    error "This is not Vivado 2025.1.1 (running from '$vivado_dir'). Nothing was changed."
}
puts "Vivado: $vivado_dir (ok)"

# --- safety: only on the steps branch -----------------------------------------
if {[catch {exec git -C $root rev-parse --abbrev-ref HEAD} branch]} {
    error "Could not ask git for the branch ($branch). Nothing was changed."
} elseif {$branch ne $branch_needed} {
    error "You are on git branch '$branch', not $branch_needed. Nothing was changed."
}
puts "Git branch: $branch (ok)"
foreach f $hdls { if {![file exists $f]} { error "Not found: $f. Nothing was changed." } }

# --- the project ------------------------------------------------------------------
if {[llength [get_projects -quiet]] == 0} {
    open_project $root/S7_integration/S7_integration.xpr
}
set xpr [get_property DIRECTORY [current_project]]
if {[file normalize $xpr] ne [file normalize $root/S7_integration]} {
    error "The open project is $xpr, not $root/S7_integration. Nothing was changed."
}

# --- 1. the hdl/core sources (plain VHDL: a module-reference top cannot be 2008) --
foreach f $hdls {
    if {[llength [get_files -quiet $f]] == 0} { add_files -norecurse -fileset sources_1 $f }
    set_property file_type {VHDL} [get_files $f]
    set_property library xil_defaultlib [get_files $f]
}
update_compile_order -fileset sources_1
puts "Added the 6 files of hdl/core to the design sources"

open_bd_design [get_files accu_to_DDR.bd]

foreach c {zynq_ultra_ps_e_0 ddr4_0 rst_ps8_0_99M toggle2pulse_0 Cezars_pin_paradise
           RAM_INTERFACE_0 DDR_BASEADDRESS axi_smc axi_smc_1 axi_gpio_0 system_ila_0
           matrix_partitioner_B_0 smartconnect_0} {
    if {[llength [get_bd_cells -quiet /$c]] == 0} {
        error "Block design cell $c not found - is this Badr's v6 design? Nothing was changed."
    }
}
if {[llength [get_bd_cells -quiet /teranova_core_0]] > 0} {
    error "teranova_core_0 is already in the design. Nothing was changed."
}

# create the new core FIRST: if Vivado cannot make it, stop before anything is removed
if {[catch {create_bd_cell -type module -reference teranova_core teranova_core_0} msg]} {
    error "Could not create teranova_core_0 ($msg). The block design was NOT changed: close it without saving."
}
foreach i {m_axi_a m_axi_b m_axi_c} {
    set ip [get_bd_intf_pins -quiet teranova_core_0/$i]
    if {$ip eq ""} {
        error "teranova_core_0 has no AXI interface $i. Close the block design WITHOUT saving."
    }
    puts "teranova_core_0/$i recognised as [get_property VLNV $ip] ([get_property MODE $ip])"
}

# remember the GPIO address so it stays the same
set ps_data  [get_bd_addr_spaces zynq_ultra_ps_e_0/Data]
set gpio_seg [get_bd_addr_segs -quiet -of_objects $ps_data -filter {NAME =~ *axi_gpio_0*}]
set gpio_off ""; set gpio_rng ""
if {$gpio_seg ne ""} {
    set gpio_off [get_property OFFSET $gpio_seg]
    set gpio_rng [get_property RANGE  $gpio_seg]
    puts "GPIO is at $gpio_off (range $gpio_rng)"
}

set clk_pin  [get_bd_pins ddr4_0/addn_ui_clkout1]
set rst_pin  [get_bd_pins rst_ps8_0_99M/peripheral_reset]
set rstn_pin [get_bd_pins rst_ps8_0_99M/peripheral_aresetn]

# --- 2. remove the old data path -------------------------------------------------
# interface nets of the two interconnects that lose a port
foreach p {axi_smc/S01_AXI axi_gpio_0/S_AXI} {
    set n [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins $p]]
    if {$n ne ""} { delete_bd_objs $n }
}
# the 'done' net (RAM_INTERFACE_0/done -> GPIO2, IRQ, ILA): made again from the new core
set n [get_bd_nets -quiet -of_objects [get_bd_pins axi_gpio_0/gpio2_io_i]]
if {$n ne ""} { delete_bd_objs $n }
set gone {matrix_partitioner_B_0 Part0 Part1 Part2 Part3
          axi_bram_ctrl_0 axi_bram_ctrl_1 axi_bram_ctrl_2 axi_bram_ctrl_3
          smartconnect_0 mult_gen_0 mult_gen_1 ReadEnable WriteEnable
          Cezars_pin_paradise RAM_INTERFACE_0 system_ila_0}
foreach c $gone {
    set cell [get_bd_cells -quiet /$c]
    if {$cell ne ""} { delete_bd_objs $cell; puts "removed $c" }
}
# nets left with at most one end
foreach n [get_bd_nets -quiet] {
    if {[llength [get_bd_pins -quiet -of_objects $n]] + [llength [get_bd_ports -quiet -of_objects $n]] <= 1} {
        delete_bd_objs $n
    }
}
set_property CONFIG.NUM_MI 1 [get_bd_cells axi_smc_1]
connect_bd_intf_net [get_bd_intf_pins axi_smc_1/M00_AXI] [get_bd_intf_pins axi_gpio_0/S_AXI]
set_property CONFIG.NUM_SI 1 [get_bd_cells axi_smc]

# --- 3. PS: high-performance slave ports HP0 and HP1, 128 bit ------------------
set_property -dict [list CONFIG.PSU__USE__S_AXI_GP2 {1} CONFIG.PSU__SAXIGP2__DATA_WIDTH {128} \
                         CONFIG.PSU__USE__S_AXI_GP3 {1} CONFIG.PSU__SAXIGP3__DATA_WIDTH {128}] \
    [get_bd_cells zynq_ultra_ps_e_0]
connect_bd_net $clk_pin [get_bd_pins zynq_ultra_ps_e_0/saxihp0_fpd_aclk]
connect_bd_net $clk_pin [get_bd_pins zynq_ultra_ps_e_0/saxihp1_fpd_aclk]
puts "PS: S_AXI_HP0_FPD and S_AXI_HP1_FPD enabled (128 bit, 100 MHz PL clock)"

# --- 4. the new core -----------------------------------------------------------------
connect_bd_net $clk_pin [get_bd_pins teranova_core_0/clk]
connect_bd_net $rst_pin [get_bd_pins teranova_core_0/rst]
connect_bd_net [get_bd_pins toggle2pulse_0/pulse] [get_bd_pins teranova_core_0/start]
connect_bd_net [get_bd_pins teranova_core_0/done] [get_bd_pins axi_gpio_0/gpio2_io_i]
connect_bd_net [get_bd_pins teranova_core_0/done] [get_bd_pins zynq_ultra_ps_e_0/pl_ps_irq0]

set ca [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconstant:1.0 A_BASE]
set_property -dict [list CONFIG.CONST_WIDTH {64} CONFIG.CONST_VAL $A_ADDR] $ca
set cb [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconstant:1.0 B_BASE]
set_property -dict [list CONFIG.CONST_WIDTH {64} CONFIG.CONST_VAL $B_ADDR] $cb
set_property -dict [list CONFIG.CONST_WIDTH {64} CONFIG.CONST_VAL $C_ADDR] [get_bd_cells DDR_BASEADDRESS]
connect_bd_net [get_bd_pins A_BASE/dout]          [get_bd_pins teranova_core_0/a_base]
connect_bd_net [get_bd_pins B_BASE/dout]          [get_bd_pins teranova_core_0/b_base]
connect_bd_net [get_bd_pins DDR_BASEADDRESS/dout] [get_bd_pins teranova_core_0/c_base]

# --- 5. A + C -> SmartConnect -> HP0, B -> SmartConnect -> HP1 ----------------------
set s0 [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_smc_hp0]
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1} CONFIG.NUM_CLKS {1}] $s0
set s1 [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_smc_hp1]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1} CONFIG.NUM_CLKS {1}] $s1
foreach s {axi_smc_hp0 axi_smc_hp1} {
    connect_bd_net $clk_pin  [get_bd_pins $s/aclk]
    connect_bd_net $rstn_pin [get_bd_pins $s/aresetn]
}
connect_bd_intf_net [get_bd_intf_pins teranova_core_0/m_axi_a] [get_bd_intf_pins axi_smc_hp0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins teranova_core_0/m_axi_c] [get_bd_intf_pins axi_smc_hp0/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc_hp0/M00_AXI] [get_bd_intf_pins zynq_ultra_ps_e_0/S_AXI_HP0_FPD]
connect_bd_intf_net [get_bd_intf_pins teranova_core_0/m_axi_b] [get_bd_intf_pins axi_smc_hp1/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_smc_hp1/M00_AXI] [get_bd_intf_pins zynq_ultra_ps_e_0/S_AXI_HP1_FPD]

# --- 6. a new ILA on the handshakes (optional: the design is complete without it) ---
if {[catch {
    set ila [create_bd_cell -type ip -vlnv xilinx.com:ip:system_ila:1.1 system_ila_0]
    set_property -dict [list CONFIG.C_MON_TYPE {NATIVE} CONFIG.C_NUM_OF_PROBES {8} \
                             CONFIG.C_DATA_DEPTH {1024}] $ila
    connect_bd_net $clk_pin [get_bd_pins system_ila_0/clk]
    set probes [list $rst_pin [get_bd_pins toggle2pulse_0/pulse] [get_bd_pins teranova_core_0/done] \
                     [get_bd_pins teranova_core_0/dbg_pair_valid]  [get_bd_pins teranova_core_0/dbg_pair_ready] \
                     [get_bd_pins teranova_core_0/dbg_block_valid] [get_bd_pins teranova_core_0/dbg_block_ready] \
                     [get_bd_pins teranova_core_0/overflow]]
    for {set k 0} {$k < 8} {incr k} {
        connect_bd_net [lindex $probes $k] [get_bd_pins system_ila_0/probe$k]
    }
} msg]} {
    puts "WARNING: could not add the ILA ($msg) - removing it, the design works without it"
    catch {delete_bd_objs [get_bd_cells -quiet system_ila_0]}
} else {
    puts "Added system_ila_0 (8 probes: rst, start, done, pair valid/ready, block valid/ready, overflow)"
}

# NOTE: Vivado gives the three AXI ports of the module reference the default of
# 2 outstanding transactions (NUM_READ/WRITE_OUTSTANDING), whatever the HDL
# attribute says, and overrides set_property on them. SmartConnect then accepts
# 2 at a time: correct, and the simulation never had more than 2 writes in flight
# at L = 20 (reads are only 2 bursts per port).

# --- 7. addresses ----------------------------------------------------------------
# each master of the core sees ONLY the PS DDR high (32 GB .. 34 GB) of its HP port
proc hp_ddr_high {gp hp} {
    set seg [get_bd_addr_segs -quiet zynq_ultra_ps_e_0/$gp/${hp}_DDR_HIGH]
    if {$seg eq ""} {
        foreach x [get_bd_addr_segs -quiet zynq_ultra_ps_e_0/$gp/*] {
            if {[string match "*DDR_HIGH*" [get_property NAME $x]]} { set seg $x }
        }
    }
    if {$seg eq ""} { error "No DDR_HIGH segment found behind $gp ($hp). Close the block design WITHOUT saving." }
    return $seg
}
proc assign_only {intf seg} {
    set as [get_bd_addr_spaces -of_objects [get_bd_cells teranova_core_0] -filter "NAME == $intf"]
    if {[llength $as] != 1} { error "Address space $intf of teranova_core_0 not found. Close WITHOUT saving." }
    foreach s [get_bd_addr_segs -quiet -of_objects $as] { delete_bd_objs $s }
    assign_bd_address -target_address_space $as $seg
    foreach s [get_bd_addr_segs -quiet -of_objects $as] {
        puts "teranova_core_0/$intf sees [get_property NAME $s] at [get_property OFFSET $s] (range [get_property RANGE $s])"
    }
}
assign_only m_axi_a [hp_ddr_high SAXIGP2 HP0]
assign_only m_axi_c [hp_ddr_high SAXIGP2 HP0]
assign_only m_axi_b [hp_ddr_high SAXIGP3 HP1]
if {$gpio_off ne "" && [llength [get_bd_addr_segs -quiet -of_objects $ps_data -filter {NAME =~ *axi_gpio_0*}]] == 0} {
    assign_bd_address -offset $gpio_off -range $gpio_rng -target_address_space $ps_data \
        [get_bd_addr_segs axi_gpio_0/S_AXI/Reg]
}
set gpio_now [get_property OFFSET [get_bd_addr_segs -of_objects $ps_data -filter {NAME =~ *axi_gpio_0*}]]
puts "GPIO is at $gpio_now (was $gpio_off)"
if {$gpio_now ne $gpio_off} { error "The GPIO address changed. Close the block design WITHOUT saving." }

# --- 8. check and save ----------------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design
# the HDL wrapper lives in the (not committed) .gen folder; make sure it exists,
# is in the project and is the TOP again. (In a fresh checkout the wrapper is
# missing when the project opens, and Vivado then picks a new top by itself:
# on 3 Dec it picked teranova_core, which would synthesise only the core.)
if {[catch {make_wrapper -files [get_files accu_to_DDR.bd] -top -force} msg]} {
    puts "NOTE: make_wrapper: $msg"
}
set w [file normalize $root/S7_integration/S7_integration.gen/sources_1/bd/accu_to_DDR/hdl/accu_to_DDR_wrapper.vhd]
if {[llength [get_files -quiet *accu_to_DDR_wrapper.vhd]] == 0} { add_files -norecurse -fileset sources_1 $w }
update_compile_order -fileset sources_1
set_property top accu_to_DDR_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
if {[get_property TOP [get_filesets sources_1]] ne "accu_to_DDR_wrapper"} {
    error "The top of the design sources is [get_property TOP [get_filesets sources_1]], not accu_to_DDR_wrapper."
}
puts "Top of the design: accu_to_DDR_wrapper (ok)"
puts ""
puts "Done. teranova_core is in the block design:"
puts "  A at $A_ADDR (HP0), B at $B_ADDR (HP1), C at $C_ADDR (HP0), PS DDR high"
puts "Check the Messages: validate_bd_design must show no errors and no critical warnings."
