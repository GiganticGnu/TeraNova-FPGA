"""Off-board test of the board app (helloworld.c) for EVERY board step, on a PC with gcc.

    python sim/board_steps/app_host_test/run_app_test.py

For TN_STEP = 4..9 the app is built against mock.c (a fake PS + PL, see there)
with gcc -Wall -Wextra -Werror, and must:
  1. pass a normal run (all validation and timing runs, SIM-MATCH YES)
  2. FAIL when the fake PL corrupts one value of C in run 3 (TN_FAULT_RUN=3)
  3. pass with a stale done interrupt pending from before the GIC was set up
  4. have a CPU reference equal to the Python model for every data set it uses
     (steps 4..8: A x B mod 2^64; step 9: sim/run_rtl_fx.py model)
"""
import os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.abspath(os.path.join(HERE, '..', '..')))
import run_rtl_fx as fx
M64 = (1 << 64) - 1
N = 50

def run(cmd, env=None):
    e = dict(os.environ); e.update(env or {})
    r = subprocess.run(cmd, cwd=HERE, capture_output=True, text=True, env=e)
    return r.returncode, r.stdout + r.stderr

def main():
    all_ok = True
    for s in range(4, 10):
        exe = os.path.join(HERE, 'harness_%d' % s)
        rc, out = run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-DSDT', '-DTN_STEP=%d' % s,
                       '-Istubs', '-o', exe, 'harness.c', 'mock.c'])
        if rc != 0:
            print('step %d: BUILD FAILED\n%s' % (s, out[-2000:])); all_ok = False; continue
        rc1, o1 = run([exe])
        ok1 = rc1 == 0 and ('*** STEP %d OVERALL: PASS ***' % s) in o1 and 'SIM-MATCH: YES' in o1
        rc2, o2 = run([exe], {'TN_FAULT_RUN': '3'})
        ok2 = (rc2 & 1) == 1 and 'OVERALL: FAIL' in o2
        rc3, o3 = run([exe], {'TN_STALE': '1'})
        ok3 = rc3 == 0 and 'thrown away' in o3
        rc4, o4 = run([exe, 'ref'])
        bad, sets = 0, 0
        lines = o4.splitlines(); i = 0
        while i < len(lines):
            if lines[i].startswith('MODE'):
                sets += 1
                rows = [list(map(int, l.split())) for l in lines[i + 1:i + 1 + N * N]]
                A = [r[0] for r in rows]; B = [r[1] for r in rows]; C = [r[2] for r in rows]
                if s >= 9:
                    ref, nsat = fx.model(A, B)
                    bad += sum(1 for a, b in zip(C, ref) if a != b)
                    bad += int(lines[i].split()[2]) != nsat
                else:
                    A = [a & M64 for a in A]; B = [b & M64 for b in B]
                    ref = [sum(A[r * N + k] * B[k * N + c] for k in range(N)) & M64 for r in range(N) for c in range(N)]
                    bad += sum(1 for a, b in zip(C, ref) if (a & M64) != b)
                i += 1 + N * N
            else:
                i += 1
        ok4 = rc4 == 0 and sets == 6 and bad == 0
        ok = ok1 and ok2 and ok3 and ok4
        all_ok &= ok
        print('step %d: normal run %s | fault caught %s | stale IRQ %s | reference = model (%d data sets) %s  -> %s'
              % (s, 'PASS' if ok1 else 'FAIL', 'yes' if ok2 else 'NO', 'ok' if ok3 else 'NOT OK', sets,
                 'yes' if ok4 else 'NO', 'PASS' if ok else 'FAIL'))
        for f in [exe]:
            if os.path.exists(f): os.remove(f)
    print('ALL STEPS PASS' if all_ok else 'NOT OK')
    return 0 if all_ok else 1

if __name__ == '__main__':
    sys.exit(main())
