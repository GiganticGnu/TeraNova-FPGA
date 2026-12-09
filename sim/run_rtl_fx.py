"""Run tb_chain_rtl for the FIXED-POINT rung (ladder step 9 and later, 2 Dec 2026).

usage: python3 run_rtl_fx.py [hello|random|saturate] [B_LATENCY] [W_STALL_N] [RUNS]

Number format: signed Q8.8 (16 bits, 8 fraction bits), 48-bit accumulator,
result rounded to nearest (ties up) and saturated to 16 bits.

Two checks per run:
  * mismatches : the 2500 values of C compared BIT FOR BIT with a Python model
                 of the same arithmetic (exact sum of the 16-bit products,
                 + 1/2 LSB, arithmetic shift by 8, saturation). Must be 0.
  * accuracy   : C compared with the exact real-valued product.
      - vs the quantised inputs  : only the final rounding, at most 0.5 LSB
      - vs the original real data (data set 'random' only): rounding of the
        inputs to Q8.8 + final rounding; reported as max / RMS error in LSB
        and relative to the largest |C|
Data sets:
  hello    : small integer pattern in Q8.8 (deterministic, like helloworld)
  random   : real values uniform in [-1, 1), rounded to Q8.8 (seed 1)
  saturate : real values uniform in [-8, 8), rounded to Q8.8; about half of
             the results lie outside -128 .. +128 and saturate -> checks
             saturation, rounding and the overflow flag in the same run
"""
import math, random, subprocess, sys, json
N = 50
W, FRAC = 16, 8
LSB = 2.0 ** -FRAC
QMAX, QMIN = 2 ** (W - 1) - 1, -2 ** (W - 1)
WORDS64 = 2500          # lines per matrix in a_b.hex (read model unchanged)

def q(x):
    """real -> Q8.8 raw integer (round to nearest, saturate)"""
    return max(QMIN, min(QMAX, int(math.floor(x / LSB + 0.5))))

def data(kind):
    """returns (A_raw, B_raw, A_real, B_real) ; *_real is None if the data are exact"""
    if kind == 'hello':
        A = [((k % 23) - 11) * 8 for k in range(N * N)]          # -0.34 .. +0.34
        B = [((k % 19) - 9) * 12 for k in range(N * N)]          # -0.42 .. +0.42
        return A, B, None, None
    random.seed(1)
    if kind == 'random':
        Ar = [random.uniform(-1, 1) for _ in range(N * N)]
        Br = [random.uniform(-1, 1) for _ in range(N * N)]
        return [q(x) for x in Ar], [q(x) for x in Br], Ar, Br
    if kind == 'saturate':
        A = [q(random.uniform(-8, 8)) for _ in range(N * N)]
        B = [q(random.uniform(-8, 8)) for _ in range(N * N)]
        return A, B, None, None
    raise ValueError(kind)

def pack(vals):
    """16-bit values -> 64-bit words, little endian (value 0 in bits 15..0)"""
    words = []
    for i in range(0, len(vals), 4):
        w = 0
        for l, v in enumerate(vals[i:i + 4]):
            w |= (v & 0xFFFF) << (16 * l)
        words.append(w)
    return words + [0] * (WORDS64 - len(words))

def write_hex(A, B):
    open('a_b.hex', 'w').write(''.join('%016X\n' % w for w in pack(A) + pack(B)))

def model(A, B):
    """bit-exact model of the hardware: exact sum, +1/2 LSB, >> FRAC, saturate"""
    C, sat = [], 0
    for i in range(N):
        for j in range(N):
            s = sum(A[i * N + k] * B[k * N + j] for k in range(N))
            v = (s + (1 << (FRAC - 1))) >> FRAC          # Python >> = floor
            if v > QMAX: v, sat = QMAX, sat + 1
            elif v < QMIN: v, sat = QMIN, sat + 1
            C.append(v)
    return C, sat

def read_c():
    words = [int(x, 16) for x in open('c_out.hex').read().split()]
    vals = []
    for w in words:
        for l in range(4):
            v = (w >> (16 * l)) & 0xFFFF
            vals.append(v - 0x10000 if v & 0x8000 else v)
    return vals[:N * N]

def accuracy(C, A, B, Ar, Br):
    acc = {}
    # vs the exact product of the quantised inputs (only the output rounding)
    e = [C[i * N + j] - sum(A[i * N + k] * B[k * N + j] for k in range(N)) / 2.0 ** FRAC
         for i in range(N) for j in range(N)]
    inr = [abs(x) for x, c in zip(e, C) if QMIN < c < QMAX]       # results that did not saturate
    acc['err_vs_quantised_max_lsb'] = round(max(inr), 4) if inr else None
    if Ar is not None:
        ex = [sum(Ar[i * N + k] * Br[k * N + j] for k in range(N)) for i in range(N) for j in range(N)]
        d = [C[t] * LSB - ex[t] for t in range(N * N)]
        acc['err_vs_real_max_lsb'] = round(max(abs(x) for x in d) / LSB, 3)
        acc['err_vs_real_rms_lsb'] = round(math.sqrt(sum(x * x for x in d) / len(d)) / LSB, 3)
        acc['c_real_max_abs'] = round(max(abs(x) for x in ex), 3)
        acc['err_vs_real_max_rel_pct'] = round(100 * max(abs(x) for x in d) / max(abs(x) for x in ex), 4)
    return acc

def run(kind='hello', blat=20, wstall=0, runs=1):
    A, B, Ar, Br = data(kind)
    write_hex(A, B)
    r = subprocess.run(['ghdl', '-r', '--std=08', '-frelaxed', 'tb_chain_rtl', '-gB_LATENCY=%d' % blat,
                        '-gW_STALL_N=%d' % wstall, '-gRUNS=%d' % runs, '--ieee-asserts=disable'],
                       capture_output=True, text=True)
    perf = {}
    for line in r.stdout.splitlines():
        if line.startswith('PERF '):
            k, v = line[5:].split('='); perf[k] = int(v)
        if 'blocks_written=' in line:
            perf['tb_cycles'] = int(line.split('cycles=')[1].split()[0])
            perf['done'] = "done='1'" in line
        if 'run2 blocks_total=' in line:
            perf['run2_blocks_total'] = int(line.split('blocks_total=')[1].split()[0])
            perf['run2_cycles'] = int(line.split('run2_cycles=')[1].split()[0])
            perf['run2_done'] = "done='1'" in line
    perf['errors_reported'] = (r.stdout + r.stderr).count('(report error)')
    C = read_c()
    ref, nsat = model(A, B)
    perf['mismatches'] = sum(1 for t in range(N * N) if C[t] != ref[t])
    perf['saturated_values'] = nsat
    perf['overflow_ok'] = (perf.get('overflow', -1) == (1 if nsat else 0))
    perf.update(accuracy(C, A, B, Ar, Br))
    perf.update(data=kind, b_latency=blat, w_stall_n=wstall, runs=runs, fixed_point='Q8.8')
    return perf

if __name__ == '__main__':
    a = sys.argv[1:] + [None] * 4
    print(json.dumps(run(a[0] or 'hello', int(a[1] or 20), int(a[2] or 0), int(a[3] or 1))))
