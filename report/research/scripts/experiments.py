"""Precision study for the TeraNova matrix multiplier (Dec 2026).
Compares Q8.8 / Q16.16 / Q32.32 (and the 64-bit integer design, float32 on the
CPU) with a float64 reference. Run:  python3 experiments.py  -> results.json
"""
import json
import time
import numpy as np
from fxmodel import Fmt, hw_matmul, errors, repo_random_data

Q88, Q1616, Q3232, INT64 = Fmt(8, 8), Fmt(16, 16), Fmt(32, 32), Fmt(64, 0)
FX = [Q88, Q1616, Q3232]
res = {}
rng = np.random.default_rng(2026)


def f32(A, B):
    return (A.astype(np.float32) @ B.astype(np.float32)).astype(np.float64)


# ---------------------------------------------------------------- E1 data range
t0 = time.time()
scales = [1e-3, 1e-2, 1e-1, 1, 10, 100, 1000]
e1 = []
for s in scales:
    A = rng.uniform(-s, s, (50, 50))
    B = rng.uniform(-s, s, (50, 50))
    C = A @ B
    row = {"scale": s, "c_max": float(np.max(np.abs(C)))}
    for fm in FX + [INT64]:
        Cq, sat = hw_matmul(A, B, fm)
        row[fm.name] = {"rel": errors(Cq, C)["rel_fro"], "sat": sat}
    row["float32"] = {"rel": errors(f32(A, B), C)["rel_fro"], "sat": 0}
    e1.append(row)
res["E1_range"] = e1
print(f"E1 done {time.time()-t0:.1f}s")

# ------------------------------------------- E1b same data as the repo (rung 9)
A, B = repo_random_data()
C = A @ B
e1b = {}
for fm in FX + [INT64]:
    Cq, sat = hw_matmul(A, B, fm)
    e = errors(Cq, C, fm)
    e["sat"] = sat
    e1b[fm.name] = e
e1b["float32"] = errors(f32(A, B), C)
# same 16 bits, better split: inputs Q1.15 / Q2.14, output Q5.11 (|C| <= 16)
for fi, fo in [(Fmt(2, 14), Fmt(5, 11)), (Fmt(1, 15), Fmt(5, 11)), (Fmt(1, 15), Fmt(6, 10))]:
    Cq, sat = hw_matmul(A, B, fi, fo)
    e = errors(Cq, C, fo)
    e["sat"] = sat
    e1b[f"{fi.name} in / {fo.name} out"] = e
res["E1b_repo_data"] = e1b
print(f"E1b done {time.time()-t0:.1f}s")

# ----------------------------------------------------- E2 matrix size N (sum length)
e2 = []
for N in [10, 25, 50, 100, 200]:
    A = rng.uniform(-1, 1, (N, N))
    B = rng.uniform(-1, 1, (N, N))
    C = A @ B
    row = {"N": N, "c_max": float(np.max(np.abs(C)))}
    for fm in FX:
        Cq, sat = hw_matmul(A, B, fm)
        e = errors(Cq, C, fm)
        row[fm.name] = {"rms_lsb": e["rms_lsb"], "max_lsb": e["max_lsb"], "rel": e["rel_fro"], "sat": sat}
    e2.append(row)
res["E2_size"] = e2
print(f"E2 done {time.time()-t0:.1f}s")

# ------------------------------------------------ E3 tile size and rounding place
A, B = repo_random_data()
C = A @ B
e3 = []
for t in [1, 2, 5, 10, 25, 50]:
    Cex, _ = hw_matmul(A, B, Q88)                       # exact accumulation (the design)
    Cpt, _ = hw_matmul(A, B, Q88, tile=t, round_per_tile=True)
    e3.append({"tile": t, "partials_per_output": 50 // t,
               "exact_rms_lsb": errors(Cex, C, Q88)["rms_lsb"],
               "round_per_tile_rms_lsb": errors(Cpt, C, Q88)["rms_lsb"],
               "round_per_tile_max_lsb": errors(Cpt, C, Q88)["max_lsb"]})
res["E3_tiles"] = e3
print(f"E3 done {time.time()-t0:.1f}s")

# --------------------------------------- E4 chained multiplications (error feedback)
# X_{k+1} = X_k * M, M orthogonal (keeps the size of the values the same),
# each result rounded to the format and fed into the next multiplication
Mq, _ = np.linalg.qr(rng.standard_normal((50, 50)))
X0 = rng.uniform(-1, 1, (50, 50))
checkpoints = [1, 2, 5, 10, 20, 50, 100]
e4 = {}
Xref = X0.copy()
refs = {}
for k in range(1, 101):
    Xref = Xref @ Mq
    if k in checkpoints:
        refs[k] = Xref.copy()
for fm in FX:
    X = X0.copy()
    curve = {}
    for k in range(1, 101):
        X, _ = hw_matmul(X, Mq, fm)
        if k in checkpoints:
            curve[k] = errors(X, refs[k], fm)["rel_fro"]
    e4[fm.name] = curve
X = X0.astype(np.float32)
M32 = Mq.astype(np.float32)
curve = {}
for k in range(1, 101):
    X = X @ M32
    if k in checkpoints:
        curve[k] = errors(X.astype(np.float64), refs[k])["rel_fro"]
e4["float32"] = curve
res["E4_chain"] = e4
print(f"E4 done {time.time()-t0:.1f}s")

json.dump(res, open("results.json", "w"), indent=1)
print("saved results.json")
