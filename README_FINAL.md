# TeraNova final branch (`teranova-final`): rung 9 on the ZCU102

This branch is **Badr's hardware-validated v6** (tag `badr-zcu102-v6-fixed`) with the
**complete rung-9 data path** put in its place. Everything after v6 is in it at once:
burst data path, writer that does not wait per tile, pipelined compute, 128-bit writer,
parallel loading of A and B, and fixed-point Q8.8 numbers.

| | PL time (simulated, 100 MHz, memory latency 20 cycles) |
|---|---|
| Baseline (rung 0) | 101 186 cycles = 1011.9 µs |
| **This branch (rung 9)** | **1 402 cycles = 14.0 µs (72× faster)** |

The board will give the real number. Real DDR latency is higher than 20 cycles,
so expect somewhat more than 14 µs (the simulation gives 15.6 µs at 100 cycles).

## What changed compared with `badr-zcu102-v6-fixed`

**Block design (`accu_to_DDR.bd`)**, made by `scripts/final_rung9_bd.tcl`:
- The BRAM data path is gone: `Part0..3`, `axi_bram_ctrl_0..3`, `smartconnect_0`,
  `mult_gen_0/1`, `ReadEnable`, `WriteEnable`, `matrix_partitioner_B_0`,
  the hierarchy `Cezars_pin_paradise` and `RAM_INTERFACE_0`.
- In their place, **one** RTL module reference `teranova_core_0` (`hdl/rung9/`).
  It contains partitioner v10, multiplier v3, accumulator v3 and writer v5, wired
  exactly as in the simulation.
- A, B and C are `int16_t` arrays in the **PS DDR high**:
  A `0x8_0000_0000`, B `0x8_0000_5000`, C `0x8_0000_A000`.
  - A (read) and C (write) go through `axi_smc_hp0` to **S_AXI_HP0_FPD**.
  - B (read) goes through `axi_smc_hp1` to **S_AXI_HP1_FPD**.
  - Both ports are 128 bit, on the same 100 MHz clock.
- **Unchanged**:
  - the clock (`ddr4_0/addn_ui_clkout1`, 100 MHz), all resets and the DDR4 MIG
  - the PS settings except HP0/HP1
  - the GPIO, at the same address
  - `toggle2pulse`
  - `done` → GPIO channel 2 and `pl_ps_irq0` (IRQ 121)
- A new `system_ila_0` with 8 one-bit probes:

  | Probe | Signal |
  |---|---|
  | 0 | rst |
  | 1 | start |
  | 2 | done |
  | 3 / 4 | block pair valid / ready |
  | 5 / 6 | finished block valid / ready |
  | 7 | overflow |

**Vitis app** (`S7_integration_vit/interrupt_rerun_test/src/`):
- `helloworld.c` is the rung-9 app. It runs a validation part (6 runs in a row
  without reset, bit-exact checks) and a timing part (10 runs).
- `bram_write.c/.h` are removed (there are no BRAMs any more), and also from
  `UserConfig.cmake`.
- `lscript.ld` (1 MiB heap) is unchanged.
- The GPIO, GIC and timer calls are the same as in your validated app.

**Not used any more** (left in place): the packaged IPs in `ip_repo/` and `matrix_to_ports.vhd`.

**Warnings you will see, all harmless:**

| Warning | Why it is harmless |
|---|---|
| `[BD 41-237]` AWUSER/ARUSER width mismatch at the HP ports and `axi_smc`→DDR4 | Same kind as in v6 |
| `[BD 41-3281]` "connected on both sides by SmartConnects" | The SmartConnects adapt the interfaces |
| `[BD 41-1287]`/`[BD 41-2121]` SLOT_0_AXI / resetn of `system_ila_0` | Native probes only |
| `[BD 5-699]` LMB segments | Inside the DDR4 MIG, as before |

Vivado also gives the core's AXI ports the default of **2 outstanding transactions**
(it ignores the HDL attribute). SmartConnect then accepts 2 at a time. This is correct,
and the simulation never needed more than 2 at L = 20. If the board time is much
higher than expected, this is one thing to look at.

## Build and run (licence PC)

1. `git fetch` and `git checkout teranova-final`. Your existing clone is fine.
2. Open `S7_integration/S7_integration.xpr` in **Vivado 2025.1.1**.
   - If Vivado says `accu_to_DDR_wrapper.vhd` is missing: right-click `accu_to_DDR.bd`,
     choose *Create HDL Wrapper* and let Vivado manage it.
3. Run *Generate Bitstream*. Check that **WNS ≥ 0** and that there are no critical warnings.
4. Run *File → Export → Export Hardware* (include the bitstream), as for v6.
5. In Vitis:
   - Update the platform `interrupt_rerun_plat` with the new XSA (and `.bit`/`.ltx` in `hw/`).
   - Rebuild the platform. The BSP loses the BRAM-controller driver, which is expected.
   - Build `interrupt_rerun_test`.
6. Program the FPGA and run the app (UART 115200).

**Expected output**
- Part 1: 6 × `PASS`, and `SIM-MATCH: YES` for the two HELLO runs.
  HELLO uses the same data as the simulation, so the board result must equal it bit for bit.
- Part 2: 10 × `PASSED`, with *PL compute* around 15–20 µs.
- The last line: `*** OVERALL: PASS ***`.

**Please send back**
- the complete UART output
- WNS and utilisation of the implementation
- any critical warnings

## If something fails

The tag `badr-zcu102-v6-fixed` is unchanged and stays the known-good fallback.

- **No `done`** (timeout): look at the ILA. If start comes but no block pair is
  valid, the reads of A/B do not complete. Check the Address Editor:
  `teranova_core_0/m_axi_a` and `m_axi_c` → HP0 DDR_HIGH, `m_axi_b` → HP1 DDR_HIGH.
- **C "never written"**: the writes do not reach the DDR. Check `m_axi_c` in the Address Editor.
- **Mismatches** while C is written: send the log. The first five wrong values are printed.
- **"buffer check failed"**: the CPU cannot use DDR high. This is a BSP/MMU issue, not the PL.

## A note about the timing of the earlier board runs

`toggle2pulse` makes a start pulse on **every** change of the GPIO level. The v5b/v6
app writes 0, waits 10 µs, then writes 1. From run 2 on, the write of 0 therefore
already starts the PL, and the timer only starts at the write of 1.

This **probably** explains why those runs measured about 10 µs less than the
simulation (v5b 261 µs vs 272 µs simulated, v6 86 µs best / 88.2 µs average).
Run 1 starts from level 0 and is not affected. The final app toggles **once** per run.

## How this branch was checked (3 Dec 2026, before the board)

1. **Division and modulo removed.** Partitioner v10 and writer v5 no longer divide
   or take the modulo of signals. Vivado 2025.1.1 miscompiled `integer / 5` in v6
   (Badr's `[Synth 8-5863]` finding). The ladder still gives exactly the same results:
   - 1 402 / 1 562 cycles
   - all 10 extra cases identical: latency 5…200, back-pressure, restart without reset, saturation
2. **The exact board top with the real 64-bit addresses** (`sim/final/run_final.py`, GHDL).
   - 14 of 14 cases pass, bit-exact against the Python model of the Q8.8 arithmetic.
   - Every AXI address is checked on all 64 bits.
   - No burst crosses 4 KB, and nothing is written outside C.
   - The cycle counts equal the ladder.
3. **Vivado synthesis + post-synthesis simulation** (`sim/final/vivado_check/`, on a
   licence-free xczu3eg): 
   - Synthesis: 0 errors, 0 critical warnings, no latches, no `[Synth 8-5863]`.
   - Resources: 127 DSP48E2, about 23 200 LUTs (2 000 of them as LUT-RAM),
     13 500 flip-flops and 0 BRAM. The xczu9eg has 2 520 DSPs and 274k LUTs.
   - Estimated post-synthesis WNS: **+5.18 ns at 100 MHz** (xczu3eg, speed grade -1).
   - The **synthesised netlist** was simulated with the same testbench.
     All 4 of 4 cases are bit-exact with identical cycle counts:
     - hello at L = 20
     - random with a second run without reset
     - saturate at L = 100 with back-pressure and a restart
     - random at L = 200
4. **Block design**: `final_rung9_bd.tcl` ran in Vivado 2025.1.1. 
   - `validate_bd_design`: 0 errors, 0 critical warnings.
   - Only the intended IP settings changed:
     - PS: HP0/HP1 on, at 100 MHz
     - `axi_smc`: 1 slave port
     - `axi_smc_1`: 1 master port
     - DDR4, GPIO and toggle2pulse settings are identical to v6.
   - All three AXI ports of `teranova_core_0` are on the 100 MHz clock domain.
   - Address map: A/C → HP0 DDR_HIGH and B → HP1 DDR_HIGH (both at 0x8_0000_0000);
     GPIO at 0xB000_0000 and the PL DDR4 at 0x4_0000_0000, both unchanged.
   - Top: `accu_to_DDR_wrapper`.
5. **App**:
   - Compiles for ARM64 with `-Wall -Wextra -O2` without warnings.
   - Its CPU reference is bit-exact against the model for all data sets.
   - Against a model of the board (`sim/final/app_host_test/`) it passes, it catches
     a corrupted result, and it handles a stale interrupt.

What only the board can tell: synthesis and timing on the xczu9eg, the real DDR
latency, the CPU-side times, and that the cache maintenance is right on the real A53.
