# -----------------------------------------------------------------------------
# 7_writer_v3.tcl
# Ladder step 5_writer_no_wait (simulated 27 Nov 2026): replaces the HLS
# RAM_INTERFACE by writer v3, which no longer waits for the AXI write responses
# after every 5x5 tile (it only counts them, and raises 'done' after the last
# one). Simulated: PL time 100.7 -> 85.8 us at L = 20, 181.5 -> 87.4 us at L = 100;
# board model of rung 3 at the board's ~40 cycles: 120.5 -> 85.8 us.
#
# What this script changes in accu_to_DDR.bd (and nothing else):
#   replaces RAM_INTERFACE_0 (HLS IP xilinx.com:hls:RAM_INTERFACE) by an RTL
#            module reference to C:/PLD/hdl/writer_v3.vhd with the SAME cell
#            name RAM_INTERFACE_0 and the SAME port names, so every connection
#            (data_dout, data_empty_n, data_read, DDR, done -> GPIO2 / IRQ / ILA,
#            ap_clk, ap_rst_n, m_axi_gmem) is put back exactly as it was
#   keeps    the address the writer sees (same segment, offset and range)
# It works on the rung-4 design (burst-datapath: C in PS DDR via axi_smc_hp0)
# and also on the rung-3 design (C in the PL DDR4 via axi_smc); it reads the
# existing connections instead of assuming them.
#
# Needs no licence. Run ONLY on git branch "writer-no-wait" (made from
# burst-datapath), in the Vivado 2025.1.1 Tcl console with S7_integration.xpr
# open:
#   source C:/PLD/scripts/7_writer_v3.tcl
# The application does not change (same 'done' behaviour, same addresses).
# -----------------------------------------------------------------------------
set root   C:/PLD
set hdl    $root/hdl/writer_v3.vhd
set branch_needed writer-no-wait
set cell   RAM_INTERFACE_0

# --- safety: only Vivado 2025.1.1 (2025.1 locks every IP of this project) ---
set vivado_dir ""
catch {set vivado_dir $::env(XILINX_VIVADO)}
if {![string match "*2025.1.1*" $vivado_dir]} {
    error "This is not Vivado 2025.1.1 (running from '$vivado_dir'). Close it without saving and start C:/Xilinx/2025.1.1/Vivado/bin/vivado.bat. Nothing was changed."
}
puts "Vivado: $vivado_dir (ok)"

# --- safety: never change Baseline 1 or an earlier rung ---------------------
if {[catch {exec git -C $root rev-parse --abbrev-ref HEAD} branch]} {
    puts "WARNING: could not ask git for the current branch ($branch)."
    puts "         Make sure you are on branch $branch_needed before continuing."
} elseif {$branch ne $branch_needed} {
    error "You are on git branch '$branch'. Make the branch first (git checkout burst-datapath, then git checkout -b $branch_needed). Nothing was changed."
} else {
    puts "Git branch: $branch (ok)"
}
if {![file exists $hdl]} { error "Not found: $hdl. Nothing was changed." }

open_bd_design [get_files accu_to_DDR.bd]
set old [get_bd_cells -quiet /$cell]
if {$old eq ""} { error "Block design cell $cell not found. Nothing was changed." }
if {[get_property TYPE $old] eq "module_ref"} {
    error "$cell is already a module reference (writer v3 already in?). Nothing was changed."
}

# --- 1. remember every connection of the old writer -------------------------
# for every pin: the OTHER pins on its net (the new pin joins that net again)
set conns {}
foreach p [get_bd_pins -of_objects $old] {
    set pname [get_property NAME $p]
    set net [get_bd_nets -quiet -of_objects $p]
    if {$net eq ""} { continue }
    set others {}
    foreach q [get_bd_pins -quiet -of_objects $net] {
        if {[get_property PATH $q] ne [get_property PATH $p]} { lappend others $q }
    }
    foreach q [get_bd_ports -quiet -of_objects $net] { lappend others $q }
    if {[llength $others] > 0} { lappend conns [list $pname $others] }
}
set intf_peer ""
set ip [get_bd_intf_pins -quiet $cell/m_axi_gmem]
if {$ip ne ""} {
    set inet [get_bd_intf_nets -quiet -of_objects $ip]
    if {$inet ne ""} {
        foreach q [get_bd_intf_pins -quiet -of_objects $inet] {
            if {[get_property PATH $q] ne [get_property PATH $ip]} { set intf_peer $q }
        }
    }
}
if {$intf_peer eq ""} { error "$cell/m_axi_gmem is not connected to anything. Nothing was changed." }
# the address window(s) the writer sees now
set segs {}
foreach as [get_bd_addr_spaces -quiet -of_objects $old] {
    foreach s [get_bd_addr_segs -quiet -of_objects $as] {
        set slave [get_bd_addr_segs -quiet -of_objects $s]
        lappend segs [list $slave [get_property OFFSET $s] [get_property RANGE $s]]
        puts "Old writer sees [get_property NAME $s] at [get_property OFFSET $s] (range [get_property RANGE $s])"
    }
}
puts "Old writer: [llength $conns] connected pins, m_axi_gmem -> [get_property PATH $intf_peer]"
foreach c $conns { puts "  [lindex $c 0] -> [join [lmap q [lindex $c 1] {get_property PATH $q}] {, }]" }

# --- 2. the v3 source as a design source (for the module reference) ---------
if {[llength [get_files -quiet $hdl]] == 0} {
    add_files -norecurse -fileset sources_1 $hdl
}
# plain VHDL: Vivado does not allow a VHDL-2008 file as the top of a module
# reference (the file is VHDL-93 compatible, checked with GHDL --std=93c)
set_property file_type {VHDL} [get_files $hdl]
update_compile_order -fileset sources_1
puts "Added $hdl to the design sources"

# --- 3. swap the cell -----------------------------------------------------------
delete_bd_objs $old
if {[catch {create_bd_cell -type module -reference writer_v3 $cell} msg]} {
    error "Could not create $cell from writer_v3 ($msg). The old writer is already deleted: close the block design WITHOUT saving, nothing on disk was changed."
}
set newif [get_bd_intf_pins -quiet $cell/m_axi_gmem]
if {$newif eq ""} {
    error "The new $cell has no AXI interface m_axi_gmem. Close the block design WITHOUT saving."
}
puts "$cell is now writer_v3; m_axi_gmem recognised as [get_property VLNV $newif] ([get_property MODE $newif])"

# --- 4. put every connection back -------------------------------------------
connect_bd_intf_net $newif $intf_peer
foreach c $conns {
    set pname [lindex $c 0]
    set np [get_bd_pins -quiet $cell/$pname]
    if {$np eq ""} { puts "WARNING: pin $pname does not exist on writer_v3, not reconnected"; continue }
    if {[catch {connect_bd_net $np {*}[lindex $c 1]} msg]} {
        # the peers may already share a net (fan-out): join that net
        foreach q [lindex $c 1] {
            catch {connect_bd_net [get_bd_nets -of_objects $q] $np}
            break
        }
    }
}
foreach c $conns {
    set np [get_bd_pins -quiet $cell/[lindex $c 0]]
    if {$np ne "" && [get_bd_nets -quiet -of_objects $np] eq ""} {
        error "Pin [lindex $c 0] of the new $cell could not be reconnected. Close the block design WITHOUT saving."
    }
}
puts "All [llength $conns] connections restored"

# --- 5. same address window as before ----------------------------------------
set as [get_bd_addr_spaces -of_objects [get_bd_cells $cell]]
foreach s [get_bd_addr_segs -quiet -of_objects $as] { delete_bd_objs $s }
foreach sg $segs {
    lassign $sg slave off rng
    if {$slave ne ""} {
        assign_bd_address -offset $off -range $rng -target_address_space $as $slave
    }
}
if {[llength [get_bd_addr_segs -quiet -of_objects $as]] == 0} { assign_bd_address -target_address_space $as }
foreach s [get_bd_addr_segs -quiet -of_objects $as] {
    puts "writer_v3 sees [get_property NAME $s] at [get_property OFFSET $s] (range [get_property RANGE $s])"
}

# --- 6. check and save ----------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design
report_ip_status -name ip_status_writer_v3
puts ""
puts "Done. RAM_INTERFACE_0 is writer v3 (C:/PLD/hdl/writer_v3.vhd)."
puts "The address above must be the same as the old one (rung 4: C in PS DDR, DDR_HIGH)."
puts "Look at the Messages tab: validate_bd_design must show no errors / critical warnings."
puts "Do NOT run Generate Output Products or synthesis here (needs the licence)."
