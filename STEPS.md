# TeraNova board steps (branch `teranova-steps`)

Every improvement after Badr's hardware-validated v6 has its own commit and tag,
and each one can be built and run on the ZCU102 on its own. Build them in order,
step 4 → step 9. If step N fails and step N−1 passed, the cause is in
`git diff step-<N−1> step-N`, and that diff is one feature.

- Start: tag `badr-zcu102-v6-fixed` (rung 3, BRAM data path).
- End: `step-9`, the same design as branch `teranova-final` (same RTL, same block design).

## The steps

| Tag | What this step adds | Files that change | Simulated PL time, L = 20 | L = 100 | Board-like estimate, L = 40 / 100 |
|---|---|---|---:|---:|---:|
| `badr-zcu102-v6-fixed` | v6 (rung 3). Measured on the board: 86 µs best, 88.2 µs average | – | 100.5 µs | 180.5 µs | – |
| `step-4` | Burst data path: the PL reads A and B from the PS DDR itself and writes C there | block design, all of `hdl/core/`, app | 97.8 µs | 178.6 µs | 188.0 µs / 368.6 µs |
| `step-5` | Writer v3: no wait per tile (write responses are only counted) | `tn_writer.vhd` | 85.8 µs | 87.4 µs | 144.5 µs / 296.3 µs |
| `step-6` | Pipelined compute: a new block pair every clock cycle | `tn_partitioner.vhd`, `tn_matmul.vhd`, `tn_acc.vhd` | 53.6 µs | 61.0 µs | 144.1 µs / 295.9 µs |
| `step-7` | Writer v4: 128-bit beats, two values per beat | `tn_writer.vhd` | 39.2 µs | 44.2 µs | 85.5 µs / 162.2 µs |
| `step-8` | Parallel load: B through port B (HP1) while A comes through port A (HP0) | `tn_partitioner.vhd`, `teranova_core.vhd` | 26.8 µs | 31.7 µs | 73.0 µs / 149.8 µs |
| `step-9` | Fixed point Q8.8: 16-bit values, eight per beat | all of `hdl/core/` | 14.0 µs | 15.6 µs | 14.4 µs / 15.7 µs |

Every step also changes `hdl/core/STEP` and the one line in the app's `tn_step.h`.

- **L** is the memory latency in the simulation, in cycles of the 100 MHz clock.
- **Board-like**: the simulation with what the block design really does. SmartConnect
  takes only 2 transactions at a time from each port of `teranova_core_0` (Vivado gives
  module-reference ports `NUM_READ/WRITE_OUTSTANDING = 2`). Steps 4–8 write C in
  hundreds of short bursts, so they wait for write responses much more than in the plain
  simulation. Step 9 writes C in 11 bursts and hardly notices.
- Step 4 does not make the **PL** faster. Its gain is on the CPU side: no more 10 000 single
  writes into BRAMs (about 1.5 ms in v6), only a cache flush. In the board-like case its PL
  time can even be longer than v6's.
- Expect the board somewhere between the columns, depending on the real latency of the PS DDR.
  If steps 4–8 are much slower on the board than the L = 20 column, this is the reason,
  not a fault.

## Why this is easier to debug

- **One block design for all steps.** It comes in step 4 and does not change after that.
  Every step's `teranova_core` has exactly the same ports; only the inside is different.
- **Fixed file names.** `hdl/core/` always holds the same six files. A step changes only
  the files of its feature, so `git diff step-6 step-7` shows only the new writer.
- **Your board-proven blocks are reused.** Step 4 uses exactly the multiplier, accumulator
  and HLS writer that ran in your v6 (from `ip_repo` of `badr-zcu102-v6-fixed`). Only the
  partitioner is new there, because it now reads from DDR.
- **No division of signals.** Partitioners v7/v8/v9 and writers v3/v4 use counters instead
  of `/ 5` and `mod 5` (the same fix as your partitioner rev 7), so Vivado's
  `[Synth 8-5863]` problem cannot come back. In simulation, every counter is checked
  against the division on every beat.

## Running a step (licence PC)

Do this for step 4, then 5, and so on up to 9. Stop at the first step that fails.

1. **Check out the step**

   ```
   git fetch
   git checkout step-4
   ```

   If git refuses because Vivado or Vitis changed project files during the previous step,
   run `git stash push -m "tool files"` first, then check out the step.

2. **Build in Vivado 2025.1.1.** In the Tcl console (project open or not):

   ```
   source <your clone>/scripts/build_step.tcl
   ```

   - The script refreshes the module reference, builds the bitstream and puts everything
     in `build/step-N/`: the XSA (with bitstream), the `.bit` and `.ltx` files, and
     `summary.txt` (WNS/WHS, DSP and LUT use).
   - Doing it by hand also works: *Refresh Changed Modules* if Vivado offers it, then
     *Generate Bitstream*, then *Export Hardware* (include the bitstream).
   - **WNS and WHS must be ≥ 0.**

3. **Vitis**
   - Platform `interrupt_rerun_plat` → *Update Hardware Specification* →
     `build/step-N/teranova_stepN.xsa`, then build the platform.
   - Step 4 only: the BSP loses the BRAM-controller driver. That is expected, because
     there are no BRAMs any more.
   - Build `interrupt_rerun_test`, program the FPGA and run it (UART 115200).

4. **Check the UART output**
   - The header says `TeraNova-FPGA board STEP N`. If N is not the step you checked out,
     the app was not rebuilt.
   - Part 1: 6 × `PASS`, and `SIM-MATCH: YES` for both HELLO runs.
   - Part 2: 10 × `PASSED`.
   - Last line: `*** STEP N OVERALL: PASS ***`.

5. **Send back** the complete UART output (save it as `build/step-N/uart.txt`) and
   `build/step-N/summary.txt`.

## If a step fails

The previous step is the known-good fallback, and `git diff step-<N−1> step-N` is
everything that changed.

| Step | What is new on the board | Where to look first |
|---|---|---|
| 4 | The block design (HP0/HP1, two SmartConnects), the PL reading the PS DDR, cache flush/invalidate in the app, the HLS writer on a 128-bit port | **No `done`:** in the ILA, check whether a block pair comes (probes 3/4). If not, the reads of A/B do not complete; check the Address Editor: `teranova_core_0/m_axi_a` → HP0 DDR_HIGH. **"never written":** check `m_axi_c` → HP0 DDR_HIGH. **"buffer check failed":** BSP/MMU, not the PL. |
| 5 | Writer v3 with NARROW bursts (8 bytes on the 128-bit port) | Wrong values in C while step 4 passed: in the block design, `teranova_core_0/m_axi_c` must have `SUPPORTS_NARROW_BURST = 1` (the committed design has it). |
| 6 | 125 parallel 64×64 multipliers, pipelined | Timing (WNS) and DSP use in `summary.txt`. |
| 7 | Writer v4: full 128-bit beats | Compare with step 6: only the writer changed. |
| 8 | Port B is used for the first time (HP1) | Address Editor: `teranova_core_0/m_axi_b` → HP1 DDR_HIGH; ILA probes 3/4. |
| 9 | 16-bit Q8.8 data (A, B and C are 5000 bytes), rounding and saturation | `overflow` (ILA probe 7) must rise in the SATURATE run. |

## How this branch was checked before the board

1. **Simulation of the exact board files.** `sim/board_steps/run_board_step.py` (GHDL)
   simulates `hdl/core/` at the real 64-bit board addresses. 96 cases over
   the six steps, all PASS:
   - C is checked bit for bit: steps 4–8 against A × B mod 2^64, step 9 against the Q8.8 model.
   - Every AXI address is checked on all 64 bits, and no burst crosses a 4 KB boundary.
   - The byte lanes of every narrow beat are checked, and nothing is written outside C.
   - The cases cover latency 5 to 200, write back-pressure, a second run without reset,
     A/B/C at other alignments, and the board-like cases.
   - **Steps 5–9 take exactly as many cycles as the simulated ladder rungs**, in every
     reference case of the ladder, so the rewrite without division changed nothing.
   - Step 4 is faster than ladder rung 4 (9777 vs 10 073 cycles) because it uses your
     board HLS writer on a 128-bit port.
   - Results: `sim/board_steps/results/step-N.json`.
   - Two deliberate faults (a wrong byte lane in writer v3, an off-by-one in a partitioner
     counter) were caught as FAIL, so the testbench really catches such mistakes.
2. **Plain VHDL-93.** In every step, every file of `hdl/core/` compiles as VHDL-93.
   Vivado reads module-reference files as VHDL, not VHDL-2008.
3. **Step 9 = `teranova-final`.** The code in `hdl/core/` of step 9 is identical to
   `hdl/rung9/` of `teranova-final`; only the entity names differ.
4. **The app.** `sim/board_steps/app_host_test/run_app_test.py` checks every step:
   - it compiles with `-Wall -Wextra -Werror`
   - it passes against a model of the board, catches a corrupted result, and handles a
     stale interrupt
   - its CPU reference equals the Python model
5. **Vivado synthesis + simulation of the synthesised netlist** of every step, on a
   licence-free xczu7ev: `sim\board_steps\vivado_check\run_all_steps.bat`. Kai runs
   this before the branch is pushed. It catches mistakes like the `integer / 5` one
   before they reach the board.

What only the board can tell: timing on the xczu9eg, the real latency of the PS DDR
through HP0/HP1, and the CPU-side times.

## Running the checks again

```
python sim/board_steps/run_board_step.py --write        (the step that is checked out)
python sim/board_steps/app_host_test/run_app_test.py    (all steps; needs gcc)
sim\board_steps\vivado_check\run_all_steps.bat          (all tags step-4 .. step-9; Vivado, no licence)
```
