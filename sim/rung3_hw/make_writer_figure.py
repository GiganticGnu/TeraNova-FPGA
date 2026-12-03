"""Writer v3 figure: HLS writer fix vs writer v3 (no wait per tile), board model of rung 3.

    python make_writer_figure.py <sweep folder>

The sweep folder holds the tb_rung3_hw logs old_L<lat>.log (HLS writer) and
new_L<lat>.log (writer v3), e.g. made with run_rung3_hw.bat sweep / sweep v3
(rename xsim_L*.log to old_L*.log / new_L*.log) or with GHDL.
Writes writer_v3_compare.png / .pdf into the sweep folder.
Panel a: PL stages of one run at L = 40 (the board's latency), both writers.
Panel b: PL time vs DDR4 write-response latency, both writers.
"""
import sys, os, glob, re
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

d = sys.argv[1] if len(sys.argv) > 1 else "sweep"

def stages(path):
    st = {}
    for line in open(path):
        p = line.strip().split(",")
        if len(p) == 6 and p[:3] == ["CSV", "stage", "1"]:
            st[p[3]] = (int(p[4]), int(p[5]))
    return st

def pl_us(path):
    for line in open(path):
        if "PL total" in line:
            return float(line.split()[-4])

def sweep(prefix):
    pts = []
    for f in glob.glob(os.path.join(d, prefix + "_L*.log")):
        m = re.search(r"_L(\d+)\.log$", f)
        if m:
            pts.append((int(m.group(1)), pl_us(f)))
    return sorted(pts)

INK, INK2, GRID, SURF = "#0b0b0b", "#52514e", "#e4e3df", "#fcfcfb"
OLD, NEW = "#2a78d6", "#eb6834"          # categorical slots 1 and 2 (validated)
plt.rcParams.update({"font.size": 9, "axes.edgecolor": GRID, "axes.labelcolor": INK2,
                     "xtick.color": INK2, "ytick.color": INK2, "figure.facecolor": SURF,
                     "axes.facecolor": SURF})
fig, axs = plt.subplots(1, 2, figsize=(11, 4.2), gridspec_kw={"width_ratios": [1.25, 1], "wspace": 0.42})

# ---------------- a: PL stages at L = 40
ax = axs[0]
so, sn = stages(os.path.join(d, "old_L40.log")), stages(os.path.join(d, "new_L40.log"))
def parts(st):
    return [(st["C_onchip_copy"][1] - st["C_onchip_copy"][0]) / 1000,
            (st["D_mult_acc"][1] - st["D_mult_acc"][0]) / 1000,
            (st["G_last_write_done"][1] - st["D_mult_acc"][1]) / 1000]
labels = ["on-chip copy of A, B", "multiply + accumulate", "last block -> done"]
y = [1, 0]
for yy, st, col, name in ((1, so, OLD, "HLS writer fix (rung 3)"), (0, sn, NEW, "writer v3")):
    left = 0
    for k, v in enumerate(parts(st)):
        ax.barh(yy, v, left=left, color=col, height=0.55, alpha=[0.55, 1.0, 0.8][k],
                edgecolor=SURF, linewidth=2)
        if v > 8:
            ax.text(left + v / 2, yy, f"{v:.1f}", ha="center", va="center", fontsize=8, color="white")
        left += v
    ax.text(left + 2, yy, f"{left:.1f} µs", va="center", fontsize=9, color=INK, fontweight="bold")
ax.set_yticks(y); ax.set_yticklabels(["HLS writer fix\n(rung 3 now)", "writer v3\n(no wait per tile)"])
ax.set_xlim(0, 145); ax.set_xlabel("µs after the start pulse (DDR4 write latency 40 cycles)")
ax.grid(axis="x", color=GRID, lw=0.8); ax.set_axisbelow(True)
for s in ("top", "right"): ax.spines[s].set_visible(False)
ax.text(0, -0.27, "segments, left to right: " + "  |  ".join(labels), fontsize=8, color=INK2, transform=ax.transAxes)
ax.set_title("a  One PL run: the multiply phase no longer waits for the writer",
             loc="left", color=INK, fontsize=10.5, fontweight="bold")

# ---------------- b: latency sweep
ax = axs[1]
for pts, col, name, mk in ((sweep("old"), OLD, "HLS writer fix", "o"), (sweep("new"), NEW, "writer v3", "s")):
    L, T = zip(*pts)
    ax.plot(L, T, color=col, lw=2, marker=mk, ms=7, label=name)
    for l, t in zip(L, T):
        ax.annotate(f"{t:.0f}", (l, t), textcoords="offset points",
                    xytext=(0, 8 if col == OLD else -14), ha="center", fontsize=8, color=INK)
ax.axvline(40, color=INK2, lw=1, ls=(0, (3, 3)))
ax.text(43, 20, "board (~40 cycles)", fontsize=8, color=INK2, va="center")
ax.set_xlabel("DDR4 write-response latency (cycles of 10 ns)")
ax.set_ylabel("PL time, start -> done (µs)")
ax.set_ylim(0, 300)
ax.legend(frameon=False, fontsize=8.5, loc="upper left")
ax.grid(color=GRID, lw=0.8); ax.set_axisbelow(True)
for s in ("top", "right"): ax.spines[s].set_visible(False)
ax.set_title("b  The run time no longer grows with the latency", loc="left",
             color=INK, fontsize=10.5, fontweight="bold")

out = os.path.join(d, "writer_v3_compare")
fig.savefig(out + ".png", dpi=170, bbox_inches="tight")
fig.savefig(out + ".pdf", bbox_inches="tight")
print("wrote", out + ".png/.pdf")
