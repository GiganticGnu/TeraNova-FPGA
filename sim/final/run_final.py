"""Simulate the BOARD top of the final branch (hdl/rung9/teranova_core.vhd) in GHDL.

    python sim/final/run_final.py            all cases, writes sim/final/final_results.json
    python sim/final/run_final.py --quick    only the nominal case

What is checked, per case:
  * the board copies in hdl/rung9/ are exactly the simulated ladder files with
    renamed entities (make_board_hdl.py --check)
  * C bit for bit against the Python model of the Q8.8 arithmetic (run_rtl_fx.model)
  * every AXI address on all 64 bits, with the real board addresses (tb_teranova_core)
  * nothing written before or after C
  * cycle counts identical to ladder step 9_fixed_point (same RTL, same latency)
Uses the data sets and the model of sim/run_rtl_fx.py and the AXI memory models of sim/.
"""
import glob, json, os, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.abspath(os.path.join(HERE, '..'))
ROOT = os.path.abspath(os.path.join(SIM, '..'))
sys.path.insert(0, SIM)
import run_rtl_fx as fx          # data(), write_hex(), model(), read_c(), accuracy()
sys.path.insert(0, HERE)
import make_board_hdl

OPT = ['--std=08', '-frelaxed']
BUILD = os.path.join(HERE, 'build')

# reference: ladder step 9 (sim/steps/results_9/extra_9_fixed_point.txt), same RTL
LADDER = {('hello', 20, 0, 1): 1402, ('random', 20, 0, 1): 1402, ('saturate', 20, 0, 1): 1402,
          ('hello', 20, 0, 2): 1402, ('hello', 100, 0, 1): 1562, ('random', 5, 0, 1): 1372,
          ('random', 200, 0, 1): 1762, ('random', 20, 3, 1): 1417, ('random', 100, 5, 1): 1569,
          ('saturate', 100, 2, 2): 1594}

def sh(cmd, cwd):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout[-3000:] + r.stderr[-3000:]); sys.exit('failed: ' + ' '.join(cmd))

def build():
    shutil.rmtree(BUILD, ignore_errors=True); os.makedirs(BUILD)
    files = sorted(glob.glob(os.path.join(ROOT, 'hdl', 'rung9', '*.vhd'))) + \
        [os.path.join(SIM, 'axi_rd_mem_model.vhd'), os.path.join(SIM, 'axi_mem_model128.vhd'),
         os.path.join(HERE, 'tb_teranova_core.vhd')]
    for f in files: shutil.copy(f, BUILD)
    sh(['ghdl', '-i'] + OPT + sorted(glob.glob(os.path.join(BUILD, '*.vhd'))), BUILD)
    sh(['ghdl', '-m'] + OPT + ['tb_teranova_core'], BUILD)

def run(kind, blat=20, wstall=0, runs=1, offs=(0x0000, 0x5000, 0xA000)):
    A, B, Ar, Br = fx.data(kind)
    cwd = os.getcwd(); os.chdir(BUILD)
    try:
        fx.write_hex(A, B)
        r = subprocess.run(['ghdl', '-r'] + OPT + ['tb_teranova_core',
                            '-gB_LATENCY=%d' % blat, '-gW_STALL_N=%d' % wstall, '-gRUNS=%d' % runs,
                            '-gA_OFF=%d' % offs[0], '-gB_OFF=%d' % offs[1], '-gC_OFF=%d' % offs[2],
                            '--ieee-asserts=disable'], capture_output=True, text=True)
        out = r.stdout + r.stderr
        res = {'case': [kind, blat, wstall, runs, ['0x%04X' % o for o in offs]]}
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
        res['errors_reported'] = out.count('(report error)') + out.count('(assertion error)')
        words = [int(x, 16) for x in open('c_out.hex').read().split()]
        w0 = (offs[2] % 4096) // 8                 # C starts here in the write model
        res['words_outside_C_nonzero'] = sum(1 for w in words[:w0] + words[w0 + 625:] if w != 0)
        C = []
        for w in words[w0:w0 + 625]:
            for l in range(4):
                v = (w >> (16 * l)) & 0xFFFF
                C.append(v - 0x10000 if v & 0x8000 else v)
        ref, nsat = fx.model(A, B)
        res['mismatches'] = sum(1 for t in range(fx.N * fx.N) if C[t] != ref[t])
        res['saturated_values'] = nsat
        res['overflow_ok'] = (res.get('overflow', -1) == (1 if nsat else 0))
    finally:
        os.chdir(cwd)
    ok = (res.get('done') and res['mismatches'] == 0 and res['errors_reported'] == 0
          and res.get('address_errors', 1) == 0 and res['words_outside_C_nonzero'] == 0
          and res['overflow_ok'] and res.get('blocks') == 100 and res.get('block_pairs') in (1000, 2000))
    if runs == 2:
        ok = ok and res.get('run2_done') and res.get('run2_blocks_total') == 200
    key = (kind, blat, wstall, runs)
    if offs == (0x0000, 0x5000, 0xA000) and key in LADDER:
        res['ladder_cycles'] = LADDER[key]
        ok = ok and res['tb_cycles'] == LADDER[key]
    res['pass'] = bool(ok)
    return res

def main():
    bad = make_board_hdl.main(check=True)
    if bad: sys.exit('board copies are out of date')
    build()
    cases = [('hello', 20, 0, 1)] if '--quick' in sys.argv else list(LADDER.keys())
    results = []
    for c in cases:
        r = run(*c); results.append(r)
        print('%-40s %s  cycles=%s (ladder %s)  mismatches=%d  addr_err=%s' % (
            r['case'], 'PASS' if r['pass'] else 'FAIL', r.get('tb_cycles'), r.get('ladder_cycles', '-'),
            r['mismatches'], r.get('address_errors')))
    if '--quick' not in sys.argv:
        # other alignments: A and C cross a 4 KB boundary at a different place, B not 4 KB aligned
        for offs in [(0x0FF0, 0x7010, 0xBFF0), (0x2000, 0x3400, 0x9FF0)]:
            for c in [('random', 20, 0, 1), ('saturate', 100, 3, 2)]:
                r = run(*c, offs=offs); results.append(r)
                print('%-40s %s  cycles=%s  mismatches=%d  addr_err=%s' % (
                    r['case'], 'PASS' if r['pass'] else 'FAIL', r.get('tb_cycles'), r['mismatches'],
                    r.get('address_errors')))
        json.dump(results, open(os.path.join(HERE, 'final_results.json'), 'w'), indent=1)
    n_ok = sum(r['pass'] for r in results)
    print('\n%d of %d cases PASS' % (n_ok, len(results)))
    return 0 if n_ok == len(results) else 1

if __name__ == '__main__':
    sys.exit(main())
