"""Figures for the precision study (reads results.json, writes ../figures/*.pdf)."""
import json
import os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "figures")
os.makedirs(OUT, exist_ok=True)
r = json.load(open(os.path.join(HERE, "results.json")))

plt.rcParams.update({"font.size": 9, "font.family": "serif", "axes.spines.top": False,
                     "axes.spines.right": False, "axes.grid": True, "grid.color": "#e6e6e6",
                     "legend.frameon": False})
STY = {
    "Q8.8":    dict(color="#E07A5F", marker="o", label="Q8.8 (16 bit)"),
    "Q16.16":  dict(color="#2E86AB", marker="s", label="Q16.16 (32 bit)"),
    "Q32.32":  dict(color="#3D9970", marker="^", label="Q32.32 (64 bit)"),
    "int64":   dict(color="#7f7f7f", marker="x", label="64-bit integer (rungs 0-8)"),
    "float32": dict(color="#8E44AD", marker="", linestyle="--", label="float32 on the CPU"),
}

# ---- figure 1: error against the size of the input values
fig, ax = plt.subplots(figsize=(6.3, 3.0))
scales = [row["scale"] for row in r["E1_range"]]
for k, s in STY.items():
    ax.plot(scales, [max(row[k]["rel"], 1e-14) for row in r["E1_range"]], **s, lw=1.4, ms=4)
ax.set_xscale("log"); ax.set_yscale("log")
ax.set_xlabel(r"range of the input values: uniform in $\pm s$")
ax.set_ylabel("relative error of $C$")
ax.set_ylim(1e-14, 3)
ax.axhline(1, color="black", lw=0.6)
ax.text(1.1e-3, 0.5, "100 % = useless", fontsize=7.5, va="top")
ax.legend(loc="center left", bbox_to_anchor=(1.0, 0.5), fontsize=8)
fig.tight_layout()
fig.savefig(os.path.join(OUT, "format_range.pdf"))
plt.close(fig)

# ---- figure 2: chained multiplications
fig, ax = plt.subplots(figsize=(6.3, 2.7))
for k in ["Q8.8", "Q16.16", "Q32.32", "float32"]:
    c = r["E4_chain"][k]
    ks = sorted(int(x) for x in c)
    ax.plot(ks, [c[str(x)] for x in ks], **STY[k], lw=1.4, ms=4)
ax.set_xscale("log"); ax.set_yscale("log")
ax.set_xlabel("number of chained multiplications $k$ ($X_{k}=X_{k-1}\\cdot M$)")
ax.set_ylabel("relative error of $X_k$")
ax.legend(loc="center left", bbox_to_anchor=(1.0, 0.5), fontsize=8)
fig.tight_layout()
fig.savefig(os.path.join(OUT, "chain_error.pdf"))
plt.close(fig)
print("figures written to", os.path.normpath(OUT))
