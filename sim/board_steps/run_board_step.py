"""Simulate the BOARD top of the current board step (hdl/core/) in GHDL.

    python sim/board_steps/run_board_step.py            all cases of the step in hdl/core
    python sim/board_steps/run_board_step.py --quick    only the nominal case
    python sim/board_steps/run_board_step.py --write    also write results/step-N.json
    python sim/board_steps/run_board_step.py --hdl DIR  another hdl/core folder

The step is read from hdl/core/STEP. Per case it checks:
  * C bit for bit: steps 4..8 against C = A x B modulo 2^64 (64-bit integers),
    step 9 against the Python model of the Q8.8 arithmetic (sim/run_rtl_fx.py)
  * every AXI address on all 64 bits, with the real board addresses
    (tb_board_step.vhd), 4 KB boundaries, burst types, beat sizes, byte lanes
  * nothing written before or after C; 100 blocks per run, 1000 block pairs
  * which read port read what: steps 4..7 read A and B through port A (port B
    idle), steps 8 and 9 read A through port A and B through port B
  * the cycle count against the simulated ladder (sim/ladder_results.json and
    sim/steps/results_*): it must be EQUAL where the step uses the same blocks
    as the ladder rung; where it uses the board versions of v6 (step 4: Badr's
    HLS writer and accumulator) the difference is reported.
Also: every file of hdl/core must compile as plain VHDL-93 (Vivado reads the
module reference files as VHDL, not VHDL-2008).
"""
import glob, json, os, random, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.abspath(os.path.join(HERE, '..'))
ROOT = os.path.abspath(os.path.join(SIM, '..'))
sys.path.insert(0, SIM)
import run_rtl_fx as fx          # Q8.8 data and model (step 9)

OPT = ['--std=08', '-frelaxed']
N = 50
M64 = (1 << 64) - 1
BUILD = os.path.join(HERE, 'build')

# ladder cycle counts per step: (data, L, stall, runs) -> cycles, same RTL as the rung
LADDER = {
 4: {('hello', 20, 0, 1): 10073, ('random', 20, 0, 1): 10073, ('hello', 20, 0, 2): 10073,
     ('hello', 100, 0, 1): 18153},
 5: {('hello', 20, 0, 1): 8577, ('random', 20, 0, 1): 8577, ('hello', 20, 0, 2): 8577,
     ('hello', 100, 0, 1): 8737},
 6: {('hello', 20, 0, 1): 5363, ('random', 20, 0, 1): 5363, ('hello', 20, 0, 2): 5363,
     ('hello', 100, 0, 1): 6101, ('hello', 5, 0, 1): 5333, ('hello', 200, 0, 1): 9401,
     ('hello', 20, 3, 1): 6613, ('random', 100, 3, 1): 6773, ('random', 20, 2, 1): 7764},
 7: {('hello', 20, 0, 1): 3925, ('random', 20, 0, 1): 3925, ('hello', 20, 0, 2): 3925,
     ('hello', 100, 0, 1): 4420, ('hello', 5, 0, 1): 3895, ('hello', 200, 0, 1): 6120,
     ('hello', 20, 3, 1): 4525, ('random', 100, 3, 1): 4685, ('random', 20, 2, 1): 5174},
 8: {('hello', 20, 0, 1): 2675, ('random', 20, 0, 1): 2675, ('hello', 20, 0, 2): 2675,
     ('hello', 100, 0, 1): 3170, ('hello', 5, 0, 1): 2645, ('hello', 200, 0, 1): 4870,
     ('hello', 20, 3, 1): 3276, ('random', 100, 3, 1): 3435, ('random', 20, 2, 1): 3924},
 9: {('hello', 20, 0, 1): 1402, ('random', 20, 0, 1): 1402, ('saturate', 20, 0, 1): 1402,
     ('hello', 20, 0, 2): 1402, ('hello', 100, 0, 1): 1562, ('random', 5, 0, 1): 1372,
     ('random', 200, 0, 1): 1762, ('random', 20, 3, 1): 1417, ('random', 100, 5, 1): 1569,
     ('saturate', 100, 2, 2): 1594},
}
# steps whose blocks are NOT the ones of the ladder rung (board versions of v6)
NOT_LADDER_RTL = {4: 'HLS writer and accumulator as on the board in v6 (Badr), writer on a 128-bit port'}

def step_of(hdl):
    first = open(os.path.join(hdl, 'STEP')).read().split('\n')[0].split()
    return int(first[0]), first[1]

def sh(cmd, cwd):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout[-3000:] + r.stderr[-3000:]); sys.exit('failed: ' + ' '.join(cmd))

def check_vhdl93(hdl):
    d = os.path.join(BUILD, 'vhdl93')
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    files = [os.path.join(hdl, f) for f in ['tn_m2p.vhd', 'tn_partitioner.vhd', 'tn_matmul.vhd',
                                            'tn_acc.vhd', 'tn_writer.vhd', 'teranova_core.vhd']]
    r = subprocess.run(['ghdl', '-a', '--std=93c', '-Wno-hide'] + files, cwd=d, capture_output=True, text=True)
    return r.returncode == 0, (r.stdout + r.stderr)[-2000:]

def build(hdl):
    for f in glob.glob(os.path.join(BUILD, '*')):
        if os.path.isfile(f): os.remove(f)
    os.makedirs(BUILD, exist_ok=True)
    files = sorted(glob.glob(os.path.join(hdl, '*.vhd'))) + \
        [os.path.join(SIM, 'axi_rd_mem_model.vhd'), os.path.join(HERE, 'axi_wr_mem_model.vhd'),
         os.path.join(HERE, 'tb_board_step.vhd')]
    for f in files: shutil.copy(f, BUILD)
    sh(['ghdl', '-i'] + OPT + sorted(glob.glob(os.path.join(BUILD, '*.vhd'))), BUILD)
    sh(['ghdl', '-m'] + OPT + ['tb_board_step'], BUILD)

def data64(kind):
    if kind == 'hello':
        return [i * N + j + 1 for i in range(N) for j in range(N)], [i * N + j + 2 for i in range(N) for j in range(N)]
    random.seed(1)
    return [random.getrandbits(64) for _ in range(N * N)], [random.getrandbits(64) for _ in range(N * N)]

def model64(A, B):
    return [sum(A[i * N + k] * B[k * N + j] for k in range(N)) & M64 for i in range(N) for j in range(N)]

def run(step, kind, blat=20, wstall=0, runs=1, offs=(0x0000, 0x5000, 0xA000), board=False):
    fixed = step >= 9
    vb = 2 if fixed else 8
    if fixed:
        A, B, _, _ = fx.data(kind)
    else:
        A, B = data64(kind)
    cwd = os.getcwd(); os.chdir(BUILD)
    try:
        if os.path.exists('c_out.hex'): os.remove('c_out.hex')
        if fixed:
            fx.write_hex(A, B)
        else:
            open('a_b.hex', 'w').write(''.join('%016X\n' % v for v in A + B))
        r = subprocess.run(['ghdl', '-r'] + OPT + ['tb_board_step',
                            '-gB_LATENCY=%d' % blat, '-gW_STALL_N=%d' % wstall, '-gRUNS=%d' % runs,
                            '-gA_OFF=%d' % offs[0], '-gB_OFF=%d' % offs[1], '-gC_OFF=%d' % offs[2],
                            '-gVAL_BYTES=%d' % vb, '-gWR_OUT=%d' % (2 if board else 0),
                            '-gRD_OUT=%d' % (2 if board else 8),
                            '--ieee-asserts=disable'], capture_output=True, text=True)
        out = r.stdout + r.stderr
        res = {'case': [kind, blat, wstall, runs, ['0x%04X' % o for o in offs], 'board-like' if board else 'ladder']}
        for line in r.stdout.splitlines():
            if line.startswith('PERF '):
                k, v = line[5:].split('='); res[k] = int(v)
            if 'blocks_written=' in line:
                res['tb_cycles'] = int(line.split('cycles=')[1].split()[0])
                res['blocks'] = int(line.split('blocks_written=')[1].split()[0])
                res['done'] = "done='1'" in line
            if 'run2 blocks_total=' in line:
                res['run2_blocks_total'] = int(line.split('blocks_total=')[1].split()[0])
                res['run2_cycles'] = int(line.split('run2_cycles=')[1].split()[0])
                res['run2_done'] = "done='1'" in line
        res['errors_reported'] = out.count('(report error)') + out.count('(assertion error)') + \
            out.count('(assertion failure)') + out.count('(report failure)')
        if r.returncode != 0:
            res['errors_reported'] += 1
            res['ghdl_tail'] = out[-800:]
        if not os.path.exists('c_out.hex'):           # the simulation stopped early (assert failure)
            res.update({'mismatches': N * N, 'stopped': True, 'ghdl_tail': out[-800:],
                        'read_ports_ok': False, 'pass': False})
            return res
        words = [int(x, 16) for x in open('c_out.hex').read().split()]
        w0 = (offs[2] % 4096) // 8                 # C starts here in the write model
        nw = 2500 if not fixed else 625
        res['words_outside_C_nonzero'] = sum(1 for w in words[:w0] + words[w0 + nw:] if w != 0)
        if fixed:
            C = []
            for w in words[w0:w0 + 625]:
                for l in range(4):
                    v = (w >> (16 * l)) & 0xFFFF
                    C.append(v - 0x10000 if v & 0x8000 else v)
            ref, nsat = fx.model(A, B)
            res['saturated_values'] = nsat
            res['overflow_ok'] = (res.get('overflow', -1) == (1 if nsat else 0))
        else:
            C = words[w0:w0 + 2500]
            ref = model64(A, B)
            res['overflow_ok'] = (res.get('overflow', -1) == 0)
        res['mismatches'] = sum(1 for t in range(N * N) if C[t] != ref[t])
    finally:
        os.chdir(cwd)
    # which port read what
    beats = (2500 * vb + 15) // 16            # beats per matrix
    if step <= 7:
        ports_ok = res.get('axi_read_beats_a') == 2 * beats and res.get('axi_read_bursts_b') == 0
    else:
        ports_ok = res.get('axi_read_beats_a') == beats and res.get('axi_read_beats_b') == beats
    if runs == 2:   # the read counters run over both runs
        ports_ok = (res.get('axi_read_beats_a') == 2 * (2 * beats if step <= 7 else beats) and
                    res.get('axi_read_beats_b') == (0 if step <= 7 else 2 * beats))
    res['read_ports_ok'] = bool(ports_ok)
    ok = (res.get('done') and res['mismatches'] == 0 and res['errors_reported'] == 0
          and res.get('address_errors', 1) == 0 and res.get('axi_write_errors', 1) == 0
          and res['words_outside_C_nonzero'] == 0 and res['overflow_ok'] and ports_ok
          and res.get('blocks') == 100 and res.get('block_pairs') in (1000, 2000))
    if runs == 2:
        # the second run starts at another phase of the W_STALL_N back-pressure
        # pattern (a global cycle counter), so it may differ by up to W_STALL_N cycles
        d2 = abs((res.get('run2_cycles') or 0) - (res.get('tb_cycles') or 0))
        ok = ok and res.get('run2_done') and res.get('run2_blocks_total') == 200 and \
             (d2 == 0 if wstall == 0 else d2 <= wstall)
    key = (kind, blat, wstall, runs)
    if offs == (0x0000, 0x5000, 0xA000) and not board and key in LADDER.get(step, {}):
        res['ladder_cycles'] = LADDER[step][key]
        if step not in NOT_LADDER_RTL:
            ok = ok and res['tb_cycles'] == LADDER[step][key]
    res['pass'] = bool(ok)
    return res

def cases(step, quick):
    if quick:
        return [(('hello', 20, 0, 1), {})]
    base = [('hello', 20, 0, 1), ('random', 20, 0, 1), ('hello', 20, 0, 2), ('hello', 100, 0, 1),
            ('hello', 5, 0, 1), ('hello', 200, 0, 1), ('hello', 20, 3, 1), ('random', 100, 3, 1),
            ('random', 20, 2, 1)]
    if step >= 9:
        base += [('saturate', 20, 0, 1), ('saturate', 100, 2, 2), ('random', 5, 0, 1),
                 ('random', 200, 0, 1), ('random', 20, 3, 1), ('random', 100, 5, 1)]
    cs = [(c, {}) for c in base]
    # other alignments: A, B, C not 4 KB aligned, bursts split at other places
    for offs in [(0x0FF0, 0x5FF0, 0xBFF0), (0x2000, 0x7400, 0x9FF0)]:
        cs += [(('random', 20, 0, 1), {'offs': offs}), (('hello', 100, 3, 2), {'offs': offs})]
    # board-like: SmartConnect takes 2 transactions at a time from each port of the
    # core (reads and writes); PS DDR latency 40 and 100 cycles of the 100 MHz clock
    cs += [(('hello', 40, 0, 1), {'board': True}), (('random', 100, 0, 2), {'board': True})]
    return cs

def main():
    args = sys.argv[1:]
    hdl = os.path.join(ROOT, 'hdl', 'core')
    if '--hdl' in args: hdl = os.path.abspath(args[args.index('--hdl') + 1])
    step, name = step_of(hdl)
    print('Board step %d (%s), %s' % (step, name, hdl))
    ok93, msg = check_vhdl93(hdl)
    print('VHDL-93 check of hdl/core: %s' % ('PASS' if ok93 else 'FAIL'))
    if not ok93: print(msg)
    build(hdl)
    results = []
    for (c, kw) in cases(step, '--quick' in args):
        r = run(step, *c, **kw); results.append(r)
        lad = r.get('ladder_cycles')
        print('%-52s %s  cycles=%-6s%s  mism=%d  addr_err=%s  wr_err=%s  narrow=%s' % (
            json.dumps(r['case']), 'PASS' if r['pass'] else 'FAIL', r.get('tb_cycles'),
            ('' if lad is None else ' (ladder %d)' % lad), r['mismatches'], r.get('address_errors'),
            r.get('axi_write_errors'), r.get('axi_narrow_bursts')))
        if not r['pass'] and 'ghdl_tail' in r: print(r['ghdl_tail'])
    n_ok = sum(r['pass'] for r in results) + (1 if ok93 else 0)
    n = len(results) + 1
    print('\n%d of %d checks PASS (%d simulation cases + VHDL-93)' % (n_ok, n, len(results)))
    if step in NOT_LADDER_RTL:
        print('Note: step %d uses %s; its cycle counts are compared with the ladder, not required equal.'
              % (step, NOT_LADDER_RTL[step]))
    if '--write' in args and '--quick' not in args:
        os.makedirs(os.path.join(HERE, 'results'), exist_ok=True)
        json.dump({'step': step, 'name': name, 'vhdl93': ok93, 'cases': results},
                  open(os.path.join(HERE, 'results', 'step-%d.json' % step), 'w'), indent=1)
    return 0 if n_ok == n else 1

if __name__ == '__main__':
    sys.exit(main())
