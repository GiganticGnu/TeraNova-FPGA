#!/usr/bin/env python3
"""
TeraNova-FPGA Reusable RTL Integration Regression Runner.

Single-command entry point for compiling, simulating, and verifying the full
PL matrix-multiplication accelerator chain (BRAM -> matrix_partitioner_B ->
MatMul5x5_PAR_IF -> MatMul5x5_Accumulator -> RAM_INTERFACE -> AXI4 slave)
using Vivado XSim.

Zero third-party Python dependencies (standard library only).
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
RTL_TB_DIR = SCRIPT_DIR / "rtl_tb"
TCL_DIR = SCRIPT_DIR / "tcl"
CONFIGS_DIR = SCRIPT_DIR / "configs"

COMMON_VIVADO_SETTINGS = (
    r"D:\Xilinx\2025.1.1\Vivado\settings64.bat",
    r"C:\Xilinx\2025.1.1\Vivado\settings64.bat",
    r"D:\Xilinx\Vivado\2025.1\settings64.bat",
    r"C:\Xilinx\Vivado\2025.1\settings64.bat",
    "/tools/Xilinx/Vivado/2025.1/settings64.sh",
    "/opt/Xilinx/Vivado/2025.1/settings64.sh",
)


def discover_vivado_settings(explicit: Optional[str]) -> Optional[str]:
    """Locate Vivado settings script, preferring explicit arg, env var, PATH, then common installs."""
    if explicit:
        return explicit
    env_val = os.environ.get("VIVADO_SETTINGS64")
    if env_val:
        return env_val
    if shutil.which("xsim") and shutil.which("xvhdl") and shutil.which("xelab"):
        return None
    for cand in COMMON_VIVADO_SETTINGS:
        if Path(cand).exists():
            return cand
    return None

N = 50
NUM_ELEMS = N * N
POISON_WORD = 0xDEADBEEFDEADBEEF
MASK64 = (1 << 64) - 1


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def generate_matrices(mode: str, seed: int) -> Tuple[List[int], List[int]]:
    """Generate 50x50 matrices A and B (row-major flat lists of 2500 ints).

    Safe arithmetic range:
      MatMul5x5 uses signed 64-bit multiplication while MatMul5x5_Accumulator
      accumulates unsigned 64-bit truncated sums. Non-negative 28-bit values
      [0, 2^28 - 1] guarantee every element sum is <= 50 * 2^56 < 2^62 < 2^63,
      exercising all 64 bits (both upper and lower 32-bit BRAM splits) with
      zero signed/unsigned overflow.
    """
    rng = random.Random(seed)
    if mode == "all_ones":
        A = [1] * NUM_ELEMS
        B = [1] * NUM_ELEMS
    elif mode == "zero":
        A = [0] * NUM_ELEMS
        B = [rng.randint(1, (1 << 24) - 1) for _ in range(NUM_ELEMS)]
    elif mode == "identity":
        # Non-trivial A (distinct upper & lower 32-bit values) x Identity B -> C == A
        A = [((i + 1) << 20) + (i * 13 + 7) for i in range(NUM_ELEMS)]
        B = [1 if (r == c) else 0 for r in range(N) for c in range(N)]
    elif mode == "incremental":
        # Matches hardware validation pattern: A[k] = k + 1, B[k] = k + 2 -> C[0][0] = 2085050
        A = [i + 1 for i in range(NUM_ELEMS)]
        B = [i + 2 for i in range(NUM_ELEMS)]
    elif mode == "random":
        max_val = (1 << 28) - 1
        A = [rng.randint(0, max_val) for _ in range(NUM_ELEMS)]
        B = [rng.randint(0, max_val) for _ in range(NUM_ELEMS)]
    else:
        raise ValueError(f"Unsupported matrix_mode: {mode}")
    return A, B


def matmul_golden(A: List[int], B: List[int]) -> List[int]:
    """Independent pure-Python 64-bit golden reference: C = (A * B) mod 2^64."""
    # Transpose B once for faster inner-loop locality
    BT = [[B[k * N + j] for k in range(N)] for j in range(N)]
    C = [0] * NUM_ELEMS
    for i in range(N):
        row_a = A[i * N : (i + 1) * N]
        base = i * N
        for j in range(N):
            col_b = BT[j]
            s = 0
            for k in range(N):
                s += row_a[k] * col_b[k]
            C[base + j] = s & MASK64
    return C


def write_ab_hex(path: Path, A: List[int], B: List[int]) -> None:
    with path.open("w", encoding="utf-8", newline="\n") as f:
        for v in A:
            f.write(f"{v & MASK64:016X}\n")
        for v in B:
            f.write(f"{v & MASK64:016X}\n")


def read_c_hex(path: Path) -> List[int]:
    vals: List[int] = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if s:
                vals.append(int(s, 16))
    return vals


def compare_matrix(actual: List[int], golden: List[int]) -> Dict[str, Any]:
    if len(actual) != NUM_ELEMS:
        return {
            "length_ok": False,
            "actual_len": len(actual),
            "mismatches": NUM_ELEMS,
            "poison_remaining": sum(1 for v in actual if v == POISON_WORD),
            "first_mismatch": {"index": 0, "reason": f"expected {NUM_ELEMS} words, got {len(actual)}"},
        }
    mismatches = 0
    poison_cnt = 0
    first_mm = None
    for idx in range(NUM_ELEMS):
        a = actual[idx]
        g = golden[idx]
        if a == POISON_WORD and g != POISON_WORD:
            poison_cnt += 1
        if a != g:
            mismatches += 1
            if first_mm is None:
                first_mm = {
                    "index": idx,
                    "row": idx // N,
                    "col": idx % N,
                    "actual_hex": f"0x{a:016X}",
                    "actual_dec": a,
                    "expected_hex": f"0x{g:016X}",
                    "expected_dec": g,
                }
    return {
        "length_ok": True,
        "actual_len": len(actual),
        "mismatches": mismatches,
        "poison_remaining": poison_cnt,
        "c00_actual": actual[0],
        "c00_expected": golden[0],
        "c_last_actual": actual[-1],
        "c_last_expected": golden[-1],
        "first_mismatch": first_mm,
    }


def run_vivado_cmd(
    tool_cmd: str,
    cwd: Path,
    vivado_bat: Optional[str],
    extra_env: Optional[Dict[str, str]] = None,
    timeout_sec: int = 600,
) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    if extra_env:
        env.update(extra_env)

    if os.name == "nt":
        if vivado_bat and Path(vivado_bat).exists():
            full_cmd = f'call "{vivado_bat}" >nul 2>&1 && {tool_cmd}'
        else:
            full_cmd = tool_cmd
        return subprocess.run(
            full_cmd,
            shell=True,
            cwd=str(cwd),
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout_sec,
        )
    else:
        if vivado_bat and Path(vivado_bat).exists():
            full_cmd = f'source "{vivado_bat}" >/dev/null 2>&1 && {tool_cmd}'
        else:
            full_cmd = tool_cmd
        return subprocess.run(
            ["bash", "-lc", full_cmd],
            cwd=str(cwd),
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout_sec,
        )


def parse_metrics(stdout_text: str) -> Dict[int, Dict[str, int]]:
    metrics: Dict[int, Dict[str, int]] = {}
    pat = re.compile(r"METRIC\s+run=(\d+)\s+([A-Za-z0-9_]+)=(-?\d+)")
    for line in stdout_text.splitlines():
        m = pat.search(line)
        if m:
            r = int(m.group(1))
            k = m.group(2)
            v = int(m.group(3))
            metrics.setdefault(r, {})[k] = v
    return metrics


def resolve_path(base_dir: Path, raw_path: str) -> Path:
    p = Path(raw_path)
    if p.is_absolute():
        return p.resolve()
    return (base_dir / p).resolve()


def evaluate_run(
    run_idx: int,
    m: Dict[str, int],
    cmp_res: Dict[str, Any],
    cfg: Dict[str, Any],
    is_error_run: bool,
) -> List[str]:
    """Return list of human-readable failure reasons (empty == PASS)."""
    fails: List[str] = []

    if m.get("timeout_hit", 1) != 0:
        fails.append("simulation_timeout")

    # Transfer accounting
    if m.get("block_pairs") != cfg["expected_block_pairs"]:
        fails.append(f"block_pairs={m.get('block_pairs')} != {cfg['expected_block_pairs']}")
    if m.get("products") != cfg["expected_products"]:
        fails.append(f"products={m.get('products')} != {cfg['expected_products']}")
    if m.get("output_blocks") != cfg["expected_output_blocks"]:
        fails.append(f"output_blocks={m.get('output_blocks')} != {cfg['expected_output_blocks']}")
    if m.get("axi_beats") != cfg["expected_axi_beats"]:
        fails.append(f"axi_beats={m.get('axi_beats')} != {cfg['expected_axi_beats']}")
    if cfg.get("expected_axi_bursts") is not None and m.get("axi_bursts") != cfg["expected_axi_bursts"]:
        fails.append(f"axi_bursts={m.get('axi_bursts')} != {cfg['expected_axi_bursts']}")
    if m.get("axi_bresp") != m.get("axi_bursts"):
        fails.append(f"axi_bresp={m.get('axi_bresp')} != axi_bursts={m.get('axi_bursts')}")

    # Protocol & monitor assertions
    if m.get("axi_proto_errors", 0) != 0:
        fails.append(f"axi_proto_errors={m.get('axi_proto_errors')}")
    if m.get("axi_oob_errors", 0) != 0:
        fails.append(f"axi_oob_errors={m.get('axi_oob_errors')}")
    if m.get("arvalid_errors", 0) != 0:
        fails.append(f"arvalid_errors={m.get('arvalid_errors')}")
    if m.get("hs_stability_errors", 0) != 0:
        fails.append(f"hs_stability_errors={m.get('hs_stability_errors')}")
    if cfg.get("check_post_hs_hold", 1) == 1 and m.get("post_hs_hold_errors", 0) != 0:
        fails.append(f"post_hs_hold_errors={m.get('post_hs_hold_errors')}")
    if m.get("premature_done_errors", 0) != 0:
        fails.append(f"premature_done_errors={m.get('premature_done_errors')}")
    if run_idx > 1:
        if m.get("run2_done_dropped", 0) != 1:
            fails.append("run2_done_never_dropped")
        if m.get("stale_done_run2_errors", 0) != 0:
            fails.append(f"stale_done_run2_errors={m.get('stale_done_run2_errors')}")

    # Multiple outstanding check (for nominal/backpressure runs where supported)
    min_out = cfg.get("min_expected_outstanding", 1)
    if m.get("axi_max_outstanding", 0) < min_out:
        fails.append(f"axi_max_outstanding={m.get('axi_max_outstanding')} < {min_out}")

    # Completion & error response semantics
    if is_error_run:
        if m.get("axi_bresp_err", 0) < 1:
            fails.append("injected_axi_error_not_observed")
        if m.get("done_asserted", 0) != 0:
            fails.append(f"false_done_after_axi_error (done_cycle={m.get('done_cycle')})")
    else:
        if m.get("axi_bresp_err", 0) != 0:
            fails.append(f"unexpected_axi_bresp_err={m.get('axi_bresp_err')}")
        if m.get("done_asserted", 0) != 1:
            fails.append("done_not_asserted")
        elif m.get("done_minus_final_b", -1) < 0:
            fails.append(f"done_before_final_b (delta={m.get('done_minus_final_b')})")

    # Numerical & poison verification (even on injected error runs, slave still wrote beats cleanly)
    if not cmp_res["length_ok"]:
        fails.append(f"output_length={cmp_res['actual_len']} != {NUM_ELEMS}")
    elif cmp_res["mismatches"] != 0:
        mm = cmp_res["first_mismatch"]
        fails.append(
            f"matrix_mismatches={cmp_res['mismatches']} "
            f"(first at [{mm['row']}][{mm['col']}]: got {mm['actual_hex']}, exp {mm['expected_hex']})"
        )
    if cmp_res["poison_remaining"] != 0:
        fails.append(f"poison_words_remaining={cmp_res['poison_remaining']}")

    return fails


def main() -> int:
    parser = argparse.ArgumentParser(description="TeraNova-FPGA Reusable RTL Integration Regression Suite")
    parser.add_argument("--config", type=str, default=None, help="Path to JSON variant config file")
    parser.add_argument(
        "--variant",
        type=str,
        default="cumulative_v6_fixed",
        help="Preset config name in configs/ (ignored if --config is given)",
    )
    parser.add_argument("--ip-repo", type=str, default=None, help="Override ip_repo_root from config")
    parser.add_argument("--tests", type=str, default=None, help="Comma-separated list of test names to run")
    parser.add_argument(
        "--waves",
        choices=["config", "all", "none"],
        default="config",
        help="Waveform .wdb capture mode (default: config)",
    )
    parser.add_argument("--out", type=str, default=None, help="Output directory for build/logs/reports/waves")
    parser.add_argument(
        "--xsim-bat",
        type=str,
        default=None,
        help="Path to Vivado settings64.bat / settings64.sh (optional if xsim is on PATH or VIVADO_SETTINGS64 is set)",
    )
    parser.add_argument(
        "--allow-failures",
        action="store_true",
        help="Return exit code 0 even when tests fail (useful for negative-control validation)",
    )
    args = parser.parse_args()

    cfg_path = Path(args.config).resolve() if args.config else (CONFIGS_DIR / f"{args.variant}.json").resolve()
    if not cfg_path.exists():
        print(f"[ERROR] Config file not found: {cfg_path}", file=sys.stderr)
        return 2

    cfg_data = json.loads(cfg_path.read_text(encoding="utf-8"))
    variant = cfg_data["variant"]
    vivado_settings = discover_vivado_settings(args.xsim_bat)
    env_key = cfg_data.get("ip_repo_env")
    env_repo = os.environ.get(env_key) if env_key else None
    if args.ip_repo:
        ip_repo_root = Path(os.path.expandvars(args.ip_repo)).resolve()
    elif env_repo:
        ip_repo_root = Path(os.path.expandvars(env_repo)).resolve()
    else:
        ip_repo_root = resolve_path(cfg_path.parent, os.path.expandvars(cfg_data["ip_repo_root"]))
    out_dir = Path(args.out).resolve() if args.out else (SCRIPT_DIR / "work" / variant).resolve()
    compile_dir = out_dir / "xsim_lib"
    waves_dir = out_dir / "waves"
    out_dir.mkdir(parents=True, exist_ok=True)
    compile_dir.mkdir(parents=True, exist_ok=True)
    waves_dir.mkdir(parents=True, exist_ok=True)

    # Resolve & hash all RTL and TB source files
    m2p_path = resolve_path(SCRIPT_DIR, cfg_data["matrix_to_ports"])
    adapter_path = (RTL_TB_DIR / cfg_data["writer_adapter"]).resolve()
    mem_model_path = (RTL_TB_DIR / "axi4_slave_mem_model.vhd").resolve()
    tb_path = (RTL_TB_DIR / "tb_accel_regression.vhd").resolve()
    tcl_path = (TCL_DIR / "run_xsim.tcl").resolve()

    vhdl_sources: List[Path] = []
    for rel in cfg_data["rtl_files"]:
        p = (ip_repo_root / rel).resolve()
        if not p.exists():
            print(f"[ERROR] Missing RTL file: {p}", file=sys.stderr)
            return 2
        vhdl_sources.append(p)
    for extra in (m2p_path, adapter_path, mem_model_path, tb_path):
        if not extra.exists():
            print(f"[ERROR] Missing TB/support file: {extra}", file=sys.stderr)
            return 2
        vhdl_sources.append(extra)

    source_hashes = [{"path": str(p), "sha256": sha256_file(p)} for p in vhdl_sources]

    # Query simulator tool version
    ver_res = run_vivado_cmd("xsim --version", compile_dir, vivado_settings)
    xsim_version = (ver_res.stdout or ver_res.stderr).strip()
    if ver_res.returncode != 0:
        print(f"[ERROR] Failed to invoke xsim: {xsim_version}", file=sys.stderr)
        return 2

    print("=" * 88)
    print(f"TeraNova-FPGA RTL Integration Regression  |  Variant: {variant}")
    print(f"Config      : {cfg_path}")
    print(f"IP Repo     : {ip_repo_root}")
    print(f"Output Dir  : {out_dir}")
    print(f"Simulator   : {xsim_version.splitlines()[0] if xsim_version else 'unknown'}")
    print("=" * 88)

    # Step 1: Compile all VHDL sources once into shared work library
    print(f"[1/2] Compiling {len(vhdl_sources)} VHDL sources with xvhdl...")
    # Clean previous xsim.dir to guarantee clean compilation
    xsim_dir = compile_dir / "xsim.dir"
    if xsim_dir.exists():
        shutil.rmtree(xsim_dir)

    compile_log_lines: List[str] = []
    t_comp_start = time.time()
    quoted_files = " ".join(f'"{p}"' for p in vhdl_sources)
    comp_cmd = f"xvhdl --2008 --work work {quoted_files}"
    comp_res = run_vivado_cmd(comp_cmd, compile_dir, vivado_settings)
    compile_log_lines.append(comp_res.stdout)
    if comp_res.stderr:
        compile_log_lines.append(comp_res.stderr)
    (out_dir / "compile.log").write_text("\n".join(compile_log_lines), encoding="utf-8")

    if comp_res.returncode != 0:
        print("[ERROR] xvhdl compilation failed! See compile.log:", file=sys.stderr)
        print(comp_res.stdout[-2000:], file=sys.stderr)
        print(comp_res.stderr[-2000:], file=sys.stderr)
        return 1
    print(f"      Compilation succeeded in {time.time() - t_comp_start:.1f}s.")

    # Filter tests if --tests specified
    selected_names = set(args.tests.split(",")) if args.tests else None
    tests = [t for t in cfg_data["tests"] if selected_names is None or t["name"] in selected_names]
    if not tests:
        print("[ERROR] No tests matched selection.", file=sys.stderr)
        return 2

    defaults = cfg_data["defaults"]
    results: List[Dict[str, Any]] = []

    print(f"[2/2] Running {len(tests)} integration tests...")
    for idx, tspec in enumerate(tests, start=1):
        tname = tspec["name"]
        tcfg = {**defaults, **tspec}
        tdir = out_dir / "tests" / tname
        if tdir.exists():
            shutil.rmtree(tdir)
        tdir.mkdir(parents=True, exist_ok=True)

        # Copy compiled work library symlink/dir reference via xsim.ini or run in compile_dir?
        # Running xelab with -L work pointing at compile_dir/xsim.dir/work via xsim.ini is cleanest!
        (tdir / "xsim.ini").write_text(f"work={compile_dir / 'xsim.dir' / 'work'}\n", encoding="utf-8")

        # Generate input matrices & golden reference(s)
        runs = int(tcfg["runs"])
        golden_by_run: Dict[int, List[int]] = {}
        seeds_by_run: Dict[int, Dict[str, Any]] = {}

        A1, B1 = generate_matrices(tcfg["matrix_mode"], int(tcfg["seed"]))
        write_ab_hex(tdir / "run1_ab.hex", A1, B1)
        golden_by_run[1] = matmul_golden(A1, B1)
        seeds_by_run[1] = {"matrix_mode": tcfg["matrix_mode"], "seed": int(tcfg["seed"])}

        if runs >= 2:
            r2_mode = tcfg.get("run2_matrix_mode", "random")
            r2_seed = int(tcfg.get("run2_seed", int(tcfg["seed"]) + 1000))
            A2, B2 = generate_matrices(r2_mode, r2_seed)
            write_ab_hex(tdir / "run2_ab.hex", A2, B2)
            golden_by_run[2] = matmul_golden(A2, B2)
            seeds_by_run[2] = {"matrix_mode": r2_mode, "seed": r2_seed}

        want_wdb = (args.waves == "all") or (args.waves == "config" and bool(tcfg.get("dump_wdb", False)))
        debug_flag = "-debug typical" if want_wdb else ""
        snap_name = f"snap_{tname}"

        generics = {
            "BRAM_LATENCY": int(tcfg["bram_latency"]),
            "BASE_ADDR_HI": int(tcfg["base_addr_hi"]),
            "BASE_ADDR_LO": int(tcfg["base_addr_lo"]),
            "B_LATENCY_MIN": int(tcfg["b_latency_min"]),
            "B_LATENCY_MAX": int(tcfg["b_latency_max"]),
            "AW_STALL_MODE": int(tcfg["aw_stall_mode"]),
            "AW_STALL_PERIOD": int(tcfg["aw_stall_period"]),
            "W_STALL_MODE": int(tcfg["w_stall_mode"]),
            "W_STALL_PERIOD": int(tcfg["w_stall_period"]),
            "STALL_SEED": int(tcfg["stall_seed"]),
            "INJECT_ERR_CODE": int(tcfg["inject_err_code"]),
            "INJECT_ERR_BURST": int(tcfg["inject_err_burst"]) if int(tcfg["inject_err_burst"]) >= 0 else 999999,
            "INJECT_ERR_RUN": int(tcfg["inject_err_run"]),
            "RUNS": runs,
            "EXPECT_DONE": int(tcfg["expect_done"]),
            "DRAIN_WAIT_CYCLES": int(tcfg["drain_wait_cycles"]),
            "MAX_CYCLES": int(tcfg["max_cycles"]),
            "CHECK_POST_HS_HOLD": int(tcfg["check_post_hs_hold"]),
            "MAX_RUN2_DONE_DROP_CYC": int(tcfg["max_run2_done_drop_cyc"]),
        }
        gen_flags = " ".join(f'--generic_top "{k}={v}"' for k, v in generics.items())

        t0 = time.time()
        lib_dir_posix = str((compile_dir / "xsim.dir" / "work").resolve()).replace("\\", "/")
        elab_cmd = f'xelab {debug_flag} -L "work={lib_dir_posix}" {gen_flags} work.tb_accel_regression -s {snap_name}'
        elab_res = run_vivado_cmd(elab_cmd, tdir, vivado_settings)
        (tdir / "elab.log").write_text(elab_res.stdout + "\n" + elab_res.stderr, encoding="utf-8")

        if elab_res.returncode != 0:
            dur = time.time() - t0
            print(f"  [{idx:02d}/{len(tests):02d}] {tname:<26s} ELAB_FAIL ({dur:.1f}s)")
            results.append(
                {
                    "name": tname,
                    "description": tcfg.get("description", ""),
                    "passed": False,
                    "duration_sec": round(dur, 2),
                    "generics": generics,
                    "seeds": seeds_by_run,
                    "failures": ["xelab_failed"],
                    "runs": {},
                }
            )
            continue

        wdb_path = waves_dir / f"{variant}_{tname}.wdb"
        wdb_flag = f'-wdb "{wdb_path.as_posix()}"' if want_wdb else ""
        sim_env = {"REGRESSION_LOG_WAVES": "1" if want_wdb else "0"}
        sim_cmd = f'xsim {snap_name} {wdb_flag} -tclbatch "{tcl_path.as_posix()}"'
        sim_res = run_vivado_cmd(sim_cmd, tdir, vivado_settings, extra_env=sim_env)
        sim_out = sim_res.stdout + ("\n" + sim_res.stderr if sim_res.stderr else "")
        (tdir / "sim.log").write_text(sim_out, encoding="utf-8")
        dur = time.time() - t0

        metrics_by_run = parse_metrics(sim_out)
        run_reports: Dict[int, Any] = {}
        all_failures: List[str] = []

        if sim_res.returncode != 0:
            all_failures.append(f"xsim_returncode={sim_res.returncode}")

        for r in range(1, runs + 1):
            rm = metrics_by_run.get(r, {})
            out_hex = tdir / f"c_out_run{r}.hex"
            if out_hex.exists():
                actual = read_c_hex(out_hex)
                cmp_res = compare_matrix(actual, golden_by_run[r])
            else:
                cmp_res = {
                    "length_ok": False,
                    "actual_len": 0,
                    "mismatches": NUM_ELEMS,
                    "poison_remaining": 0,
                    "first_mismatch": {"index": 0, "reason": "missing output hex dump"},
                }
            is_err_run = (int(tcfg["expect_done"]) == 0) and (int(tcfg["inject_err_run"]) == r)
            r_fails = evaluate_run(r, rm, cmp_res, tcfg, is_err_run)
            for fmsg in r_fails:
                all_failures.append(f"run{r}:{fmsg}")
            run_reports[r] = {
                "metrics": rm,
                "comparison": cmp_res,
                "failures": r_fails,
            }

        passed = len(all_failures) == 0
        status_str = "PASS" if passed else "FAIL"
        r1m = metrics_by_run.get(1, {})
        cyc_str = f"cyc={r1m.get('done_cycle') or r1m.get('total_run_cycles', 0)}"
        b_str = f"bursts={r1m.get('axi_bursts', 0)}/out={r1m.get('axi_max_outstanding', 0)}"
        mm_str = f"mm={run_reports[1]['comparison']['mismatches']}"
        extra = "" if passed else f"  --> {'; '.join(all_failures[:3])}"
        print(f"  [{idx:02d}/{len(tests):02d}] {tname:<26s} {status_str:<4s}  {cyc_str:<12s}  {b_str:<18s}  {mm_str:<6s} ({dur:.1f}s){extra}", flush=True)

        results.append(
            {
                "name": tname,
                "description": tcfg.get("description", ""),
                "passed": passed,
                "duration_sec": round(dur, 2),
                "generics": generics,
                "seeds": seeds_by_run,
                "wdb_path": str(wdb_path) if (want_wdb and wdb_path.exists()) else None,
                "failures": all_failures,
                "runs": run_reports,
            }
        )

    n_pass = sum(1 for r in results if r["passed"])
    n_fail = len(results) - n_pass

    summary = {
        "timestamp": datetime.datetime.now().isoformat(),
        "variant": variant,
        "description": cfg_data.get("description", ""),
        "config_path": str(cfg_path),
        "ip_repo_root": str(ip_repo_root),
        "xsim_version": xsim_version,
        "source_hashes": source_hashes,
        "total_tests": len(results),
        "passed_tests": n_pass,
        "failed_tests": n_fail,
        "results": results,
    }

    json_out = out_dir / "regression_summary.json"
    json_out.write_text(json.dumps(summary, indent=2), encoding="utf-8")

    # Also write concise Markdown summary
    md_lines = [
        f"# RTL Integration Regression Report — `{variant}`",
        "",
        f"- **Timestamp**: `{summary['timestamp']}`",
        f"- **Simulator**: `{xsim_version.splitlines()[0] if xsim_version else 'unknown'}`",
        f"- **IP Repo**: `{ip_repo_root}`",
        f"- **Result**: **{n_pass}/{len(results)} PASS** ({n_fail} FAIL)",
        "",
        "| Test | Status | Runs | Done / Total Cyc | Final B Cyc | Delta (Done-B) | Bursts / Beats / MaxOut | Tiles (P/M/C) | Mismatches | Failures |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |",
    ]
    for r in results:
        r1 = r["runs"].get(1, {})
        m1 = r1.get("metrics", {})
        c1 = r1.get("comparison", {})
        cyc_disp = (
            f"{m1.get('done_cycle', 0)} / {m1.get('total_run_cycles', 0)}"
            if m1.get("done_asserted", 0)
            else f"- / {m1.get('total_run_cycles', 0)}"
        )
        delta_disp = str(m1.get("done_minus_final_b", "-")) if m1.get("done_asserted", 0) else "N/A"
        axi_disp = f"{m1.get('axi_bursts', 0)} / {m1.get('axi_beats', 0)} / {m1.get('axi_max_outstanding', 0)}"
        tile_disp = f"{m1.get('block_pairs', 0)} / {m1.get('products', 0)} / {m1.get('output_blocks', 0)}"
        mm_total = sum(rr["comparison"]["mismatches"] for rr in r["runs"].values())
        fail_disp = "; ".join(r["failures"]) if r["failures"] else "None"
        md_lines.append(
            f"| `{r['name']}` | **{'PASS' if r['passed'] else 'FAIL'}** | {len(r['runs'])} | "
            f"{cyc_disp} | {m1.get('final_b_cycle', 0)} | {delta_disp} | {axi_disp} | "
            f"{tile_disp} | {mm_total} | {fail_disp} |"
        )
    md_out = out_dir / "regression_summary.md"
    md_out.write_text("\n".join(md_lines) + "\n", encoding="utf-8")

    print("=" * 88)
    print(f"SUMMARY ({variant}): {n_pass}/{len(results)} PASSED, {n_fail} FAILED")
    print(f"JSON Report : {json_out}")
    print(f"MD Report   : {md_out}")
    print("=" * 88)

    if n_fail > 0 and not args.allow_failures:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
