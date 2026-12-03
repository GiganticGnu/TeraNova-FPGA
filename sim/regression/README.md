# TeraNova-FPGA Reusable RTL Integration Regression Suite

Self-contained, automated RTL integration verification framework for the TeraNova-FPGA 50x50 matrix-multiplication accelerator datapath (`BRAM -> matrix_partitioner_B -> matrix_to_ports x2 -> MatMul5x5_PAR_IF -> MatMul5x5_Accumulator -> RAM_INTERFACE -> AXI4 slave memory`).

Designed to be reusable across accelerator variants (e.g., `cumulative_v6_fixed`, `cumulative_v6_orig`, `v5b_fixed`, and future `v7` / burst-datapath iterations) via a JSON configuration interface and a single Python entry point.

---

## Prerequisites

- **AMD/Xilinx Vivado (XSim)** (`xvhdl`, `xelab`, `xsim`) — tested with Vivado 2025.1.1 on Windows and compatible with Linux (`settings64.sh` or `xsim` on `PATH`).
- **Python 3.9+** — standard library only (no `pip` packages required).

Vivado tool discovery order:
1. `--xsim-bat <path>` CLI argument
2. `VIVADO_SETTINGS64` environment variable
3. Existing `xvhdl`/`xelab`/`xsim` on `PATH`
4. Common default install paths (`settings64.bat` / `settings64.sh`)

---

## Directory Structure

```text
sim/regression/
├── run_regression.py                    # Single-command regression runner & golden checker
├── README.md                            # This guide
├── configs/
│   ├── cumulative_v6_fixed.json         # Full 11-test suite for cumulative v6 fixed
│   ├── cumulative_v6_orig.json          # Negative-control suite exposing unfixed v6 defects
│   └── v5b_fixed.json                   # Reference sanity config for hardware-validated v5b_fixed
├── rtl_tb/
│   ├── tb_accel_regression.vhd          # Reusable full-chain integration testbench & monitors
│   ├── axi4_slave_mem_model.vhd         # Protocol-checking AXI4 write slave (poison/stalls/errors)
│   ├── ram_if_adapter_ap_fifo.vhd       # Wrapper for ap_fifo RAM_INTERFACE (v6 / writer-fix)
│   └── ram_if_adapter_valid_ready.vhd   # Wrapper for valid/ready_r RAM_INTERFACE (v5b)
└── tcl/
    ├── run_xsim.tcl                     # XSim batch runner + optional native .wdb logging
    └── v6_wave.wcfg                     # Pre-grouped Vivado waveform configuration
```

---

## Quick Start (Single Entry Point)

All variant configs default to repo-relative `../../../ip_repo` and can target any out-of-tree IP repository via `--ip-repo <path>` or the config's `ip_repo_env` variable (`TERANOVA_V6_FIXED_IP_REPO`, `TERANOVA_V6_ORIG_IP_REPO`).

Run the full 11-test regression against an isolated `cumulative_v6_fixed` IP repo:

```powershell
python sim/regression/run_regression.py `
  --variant cumulative_v6_fixed `
  --ip-repo /path/to/S7_integration_cumulative_v6_fixed/ip_repo
```

Run against the repository's tracked `ip_repo/` (`v5b_fixed` checkpoint):

```powershell
python sim/regression/run_regression.py --variant v5b_fixed
```

Run with an explicit Vivado settings script and a subset of tests:

```powershell
python sim/regression/run_regression.py `
  --config sim/regression/configs/cumulative_v6_fixed.json `
  --ip-repo /path/to/your/ip_repo `
  --xsim-bat /path/to/Vivado/2025.1.1/settings64.bat `
  --tests all_ones,axi_backpressure_stress --waves all
```

Run the negative-control suite against unfixed cumulative v6 (confirming defect detection):

```powershell
python sim/regression/run_regression.py `
  --variant cumulative_v6_orig `
  --ip-repo /path/to/S7_integration_cumulative_v6/ip_repo `
  --allow-failures
```

---

## Configuration Interface (`configs/*.json`)

To add a new accelerator variant, copy an existing JSON file in `configs/` and update:

- `variant`: Short identifier used for output folder and report titles.
- `ip_repo_root`: Absolute or config-relative path to the variant's `ip_repo` (overridable via `--ip-repo`).
- `writer_adapter`: `"ram_if_adapter_ap_fifo.vhd"` (for `data_dout`/`data_empty_n`/`data_read`) or `"ram_if_adapter_valid_ready.vhd"` (for `data`/`valid`/`ready_r`).
- `rtl_files`: Ordered list of VHDL source files relative to `ip_repo_root`.
- `defaults`: Default generics (`bram_latency`, `base_addr_hi/lo`, `b_latency_min/max`, `aw_stall_mode`, `w_stall_mode`, `max_cycles`) and expected transfer counts (`expected_block_pairs=1000`, `expected_products=1000`, `expected_output_blocks=100`, `expected_axi_beats=2500`, `expected_axi_bursts=504`, `min_expected_outstanding`).
- `tests`: List of test descriptors overriding any default generic, specifying `matrix_mode` (`all_ones`, `zero`, `identity`, `incremental`, `random`), reproducible `seed`, optional `runs=2` (`run2_matrix_mode`, `run2_seed`), `inject_err_code` (`0`=OKAY, `2`=SLVERR, `3`=DECERR), `inject_err_burst`, `expect_done`, and `dump_wdb`.

---

## Test Coverage & Verification Monitors

### Matrix & Arithmetic Coverage
- **All-ones** (`A=1, B=1 -> C=50`)
- **Zero matrix** (`A=0, B=nonzero -> C=0`, verifying every poisoned `0xDEADBEEFDEADBEEF` word is overwritten)
- **Identity matrix** (`A x I_50 = A`, isolating bank mapping, addressing, and transpose defects)
- **Incremental** (`A[k]=k+1, B[k]=k+2`, matching hardware testbench `C[0][0]=2,085,050`)
- **Seeded 28-bit random** (recorded seeds; max sum `50 * 2^56 < 2^62 < 2^63`, exercising full 64-bit upper+lower BRAM splits without signed/unsigned wrap)

### Protocol, Timing & Fault-Injection Coverage
- **Realistic memory timing**: 1-cycle synchronous split hi/lo 32-bit BRAM port B + realistic variable AXI `B` response latency (default 20–40 cycles; stress test 10–80 cycles) + hardware base address `0x0000_0004_0000_0000` (triggering real 4KB boundary splits -> 504 external bursts for 500 logical HLS bursts).
- **Backpressure & concurrency**: Simultaneous seeded pseudo-random `AWREADY` and `WREADY` stalls (~37.5%) and verification of multiple outstanding writes (`axi_max_outstanding >= 2`).
- **Back-to-back without reset**: Two consecutive full executions with different matrices and re-poisoned output memory, without asserting global `rst`.
- **AXI error injection**: `SLVERR` (`"10"`) on mid-run burst (`#250`) and 4KB-split sub-burst (`#111`), plus `DECERR` (`"11"`) on the final external burst (`#503`).

### Built-in Assertions & Pass/Fail Criteria
A test **PASSES** if and only if **all** of the following hold on every run:
1. **Numerical exactness**: 0/2,500 mismatches against the independent Python 64-bit golden reference and 0 poisoned `0xDEADBEEFDEADBEEF` words remaining.
2. **Exact transfer accounting**: `block_pairs=1000`, `products=1000`, `output_blocks=100`, `axi_beats=2500`, `axi_bursts=504` (at `0x400000000`), `axi_bresp == axi_bursts`.
3. **AXI4 protocol compliance**: Zero 4KB boundary crossings, zero channel instability under `AWREADY=0`/`WREADY=0`, exact `WLAST` beat count, `AWSIZE=011`, `AWBURST=01`, zero out-of-bounds addresses, zero unexpected `ARVALID`.
4. **Data stability**: Zero `C0..C24` changes while `C_valid=1 & C_ready=0`, and zero post-handshake holding-register collapse during the 2-cycle consumption window (`post_hs_hold_errors == 0`).
5. **Completion & error semantics**:
   - Normal (`expect_done=1`): `done` asserts cleanly strictly on or after final external `BVALID & BREADY` (`premature_done_errors == 0`, `done_minus_final_b >= 0`).
   - Error-injected (`expect_done=0`): injected error observed (`axi_bresp_err >= 1`) and `done` stays strictly `'0'` through full write drain + 200-cycle post-drain window.
   - Multi-run (`runs=2`): `done` drops within `<= 2` cycles of Run 2 tile `(0,0)` acceptance (`stale_done_run2_errors == 0`) and Run 2 passes all checks.
6. **No timeout**: Completes cleanly within `max_cycles`.

---

## Expected Outputs

Each invocation writes to `sim/regression/work/<variant>/` (or `--out <dir>`):
- `compile.log` — `xvhdl` compilation transcript.
- `tests/<test_name>/{elab.log, sim.log, run1_ab.hex, c_out_run1.hex}` — per-test logs and hex dumps.
- `waves/<variant>_<test_name>.wdb` — native Vivado XSim waveform databases (open with `vivado -mode gui` or `xsim -gui <file>.wdb -view sim/regression/tcl/v6_wave.wcfg`).
- `regression_summary.json` — full machine-readable telemetry (Vivado version, RTL SHA-256 hashes, seeds, cycle counts, pass/fail details).
- `regression_summary.md` — concise Markdown summary table.
