"""Check the POST-SYNTHESIS simulation results of vivado_check/run_ooc_check.bat.

    python sim/final/compare_ooc.py [folder with c_*.hex and xsim_*.log]

Every c_<data>_<L>_<stall>_<runs>.hex must equal the bit-exact model of the Q8.8
arithmetic (sim/run_rtl_fx.py), nothing may be written outside C, and the cycle
count must equal the RTL simulation (tb_teranova_core in GHDL / ladder step 9).
"""
import glob, os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..'))
import run_rtl_fx as fx

RTL_CYCLES = {('hello', 20, 0, 1): 1402, ('random', 20, 0, 2): 1402,
              ('saturate', 100, 3, 2): 1578, ('random', 200, 0, 1): 1762}

def main(folder):
    ok_all, n = True, 0
    for path in sorted(glob.glob(os.path.join(folder, 'c_*.hex'))):
        m = re.match(r'c_(\w+?)_(\d+)_(\d+)_(\d+)\.hex$', os.path.basename(path))
        if not m: continue
        kind, L, st, runs = m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4))
        words = [int(x, 16) for x in open(path).read().split()]
        C = []
        for w in words[:625]:                      # C_OFF = 0xA000 is 4 KB aligned: C starts at word 0
            for l in range(4):
                v = (w >> (16 * l)) & 0xFFFF
                C.append(v - 0x10000 if v & 0x8000 else v)
        A, B, _, _ = fx.data(kind)
        ref, nsat = fx.model(A, B)
        mism = sum(1 for a, b in zip(C, ref) if a != b)
        outside = sum(1 for w in words[625:] if w != 0)
        log = open(os.path.join(folder, 'xsim_%s_%d_%d_%d.log' % (kind, L, st, runs))).read()
        cyc = re.search(r'blocks_written=(\d+) cycles=(\d+) done=\'1\'', log)
        cycles = int(cyc.group(2)) if cyc else None
        blocks = int(cyc.group(1)) if cyc else None
        addr = re.search(r'PERF address_errors=(\d+)', log)
        errs = log.count('Error:') + log.count('(report error)') + log.count('ADDRESS ERROR')
        r2 = re.search(r'run2 blocks_total=(\d+) run2_cycles=(\d+) done=\'1\'', log)
        ok = (mism == 0 and outside == 0 and blocks == 100 and addr and int(addr.group(1)) == 0
              and errs == 0 and cycles == RTL_CYCLES.get((kind, L, st, runs), cycles)
              and (runs == 1 or (r2 and int(r2.group(1)) == 200)))
        n += 1; ok_all &= bool(ok)
        print('%-10s L=%-3d stall=%d runs=%d  cycles=%s (RTL %s)  mismatches=%d  outside=%d  saturated=%d  %s'
              % (kind, L, st, runs, cycles, RTL_CYCLES.get((kind, L, st, runs)), mism, outside, nsat,
                 'PASS' if ok else 'FAIL'))
    print('%d cases, %s' % (n, 'ALL PASS' if ok_all and n else 'NOT OK'))
    return 0 if ok_all and n else 1

if __name__ == '__main__':
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'vivado_check', 'out', 'xsim')))
