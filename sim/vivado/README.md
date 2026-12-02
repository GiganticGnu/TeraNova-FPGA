# TeraNova improvement ladder in the Vivado simulator (XSim)

Simulation-only setup (Nov 2026; rung 5 added 27 Nov, rungs 6-9 on 2 Dec 2026). Runs all ten rungs **side by side in one
Vivado simulation**: same clock, same start pulse, so in the wave window you
see directly how much sooner each rung finishes. No licence needed (no synthesis).

| File | What it is |
|---|---|
| `create_ladder_project.tcl` | Creates the Vivado project `project/teranova_ladder.xpr`. In the Vivado Tcl Console: `source C:/PLD/sim/vivado/create_ladder_project.tcl`, then *Run Simulation > Run Behavioral Simulation* |
| `ladder_waves.tcl` | Builds the wave view (overview + one group per rung, markers at every *done*). Runs by itself after the simulation |
| `run_ladder_batch.bat` | Same simulation without a project: `run_ladder_batch.bat [L] [gui]` (xvhdl, xelab, xsim) |
| `batch_gui.tcl` | Used by `run_ladder_batch.bat ... gui` |
| `src/tb_ladder.vhd` | Top level: ten `rung_core` instances (libraries `rung0`..`rung9`), prints the summary table |
| `src/rung_core_bram.vhd` | One rung, rungs 0-3 (copy of `sim/tb_chain_rtl.vhd` with ports and a built-in result check) |
| `src/rung_core_axi.vhd` | One rung, rungs 4-6 (copy of `sim/tb_chain_axi.vhd`, same changes) |
| `src/rung_core_axi_w128.vhd` | Rung 7 (128-bit writer; copy of `sim/tb_chain_axi_w128.vhd`) |
| `src/rung_core_axi2.vhd` | Rung 8 (two read ports; copy of `sim/tb_chain_axi2.vhd`) |
| `src/axi_mem_model128_v.vhd` | 128-bit write memory model with read-back port (rungs 7-9) |
| `src/rung_core_fx.vhd` | Rung 9, fixed point Q8.8 (copy of `sim/tb_chain_fx.vhd`) |
| `src/axi_rd_mem_model_fx_v.vhd` | Read memory model with the Q8.8 test data of `tn_pkg` (rung 9) |
| `src/axi_mem_model_v.vhd`, `src/axi_rd_mem_model_v.vhd` | Memory models with a read-back port / built-in data instead of files |
| `src/tn_pkg.vhd` | Hello data set (as in `helloworld.c`) and the exact expected result; Q8.8 hello data and expected result for rung 9 |

The design RTL is **not** copied into `src/`: the scripts take it from `C:\PLD\sim`
(same files as `ladder.json`). `project/`, `lib/` and `batch/` are generated
and can be deleted at any time.

Expected summary (identical to `sim/ladder.md`, checked with GHDL):

    L = 20 : 101186 / 27186 / 27071 / 10052 / 10073 / 8577 / 5363 / 3925 / 2675 / 1402 cycles, all PASS
    L = 100: 101586 / 58576 / 27151 / 18052 / 18153 / 8737 / 6101 / 4420 / 3170 / 1562 cycles, all PASS
