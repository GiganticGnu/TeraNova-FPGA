# sim/board_steps: checks of the board steps (branch `teranova-steps`)

See `STEPS.md` in the repository root for the steps themselves.

| File | What it is |
|---|---|
| `tb_board_step.vhd` | Testbench of the board top `hdl/core/teranova_core.vhd` with the real board addresses (from `sim/final/tb_teranova_core.vhd` of `teranova-final`) |
| `axi_wr_mem_model.vhd` | AXI4 write memory, 128-bit, accepts narrow (8-byte) and full (16-byte) beats and checks the byte lanes |
| `run_board_step.py` | Runs all cases for the step in `hdl/core/` (GHDL) and checks C, addresses, ports and cycles against the ladder |
| `results/step-N.json` | The results of step N, committed with that step |
| `app_host_test/` | Off-board test of the app for every step (gcc, a mock of the board) |
| `vivado_check/` | Vivado synthesis and post-synthesis simulation of every step tag (licence-free xczu7ev) |

The read memory model is `sim/axi_rd_mem_model.vhd`, and the Q8.8 data and model come from
`sim/run_rtl_fx.py`. The data sets are the same as in the ladder.
