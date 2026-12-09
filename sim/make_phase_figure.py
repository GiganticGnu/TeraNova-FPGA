"""Phases of the PL run for the later rungs (from ladder_results.json, L = nominal).

    python make_phase_figure.py            -> ladder_phases.pdf in FIG_OUT (default: report figures)

load      = start -> first block pair handed to the multiplier (A and B read into the PL)
compute   = first block pair -> last 5x5 output block taken by the writer
            (multiply, accumulate and most of the writing overlap here)
finish    = last block taken -> done (last writes + their responses)
"""
import json, os
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.environ.get('FIG_OUT', os.path.join(HERE, '..', 'report', 'TeraNova', 'simulation_report', 'figures', ''))
R = {r['id']: r for r in json.load(open(os.path.join(HERE, 'ladder_results.json')))}
ids = [i for i in ['4_burst_datapath', '5_writer_no_wait', '6_pipelined_compute', '7_writer_128', '8_parallel_load', '9_fixed_point'] if i in R]
names = {'4_burst_datapath': '4 Burst data path', '5_writer_no_wait': '5 Writer v3',
         '6_pipelined_compute': '6 Pipelined compute', '7_writer_128': '7 Writer v4 (128-bit)',
         '8_parallel_load': '8 Parallel load', '9_fixed_point': '9 Fixed point Q8.8'}
INK, INK2, GRID = '#0b0b0b', '#52514e', '#e4e3df'
COL = ['#2a78d6', '#eb6834', '#8a8984']       # load, compute+write, finish
plt.rcParams.update({'font.size': 8, 'font.family': 'serif'})
fig, ax = plt.subplots(figsize=(6.6, 2.8))
for row, i in enumerate(ids):
    p = R[i]['nominal']
    load = p['first_pair_cycle']
    comp = p['last_block_accepted_cycle'] - p['first_pair_cycle']
    fin = R[i]['cycles_nominal'] - p['last_block_accepted_cycle']
    left = 0
    for k, (v, c) in enumerate(zip((load, comp, fin), COL)):
        ax.barh(row, v, left=left, color=c, height=0.62, edgecolor='white', linewidth=1.5,
                label=['load A and B', 'compute + write (overlapped)', 'last writes -> done'][k] if row == 0 else None)
        if v > 400:
            ax.text(left + v / 2, row, '%d' % v, ha='center', va='center', fontsize=7, color='white')
        left += v
    ax.text(left + 80, row, '%d cycles' % left, va='center', fontsize=7.5, color=INK)
ax.set_yticks(range(len(ids))); ax.set_yticklabels([names[i] for i in ids])
ax.invert_yaxis()
ax.set_xlabel('clock cycles from start (100 MHz, L = 20)')
ax.set_xlim(0, 12000)
ax.xaxis.grid(True, color=GRID, lw=0.6); ax.set_axisbelow(True)
for s in ('top', 'right'): ax.spines[s].set_visible(False)
ax.legend(frameon=False, fontsize=7.5, loc='lower right')
fig.tight_layout(); fig.savefig(OUT + 'ladder_phases.pdf'); fig.savefig(OUT + 'ladder_phases.png', dpi=160)
print('written', OUT + 'ladder_phases.pdf')
