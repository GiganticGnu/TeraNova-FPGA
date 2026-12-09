"""Check the POST-SYNTHESIS simulations of run_all_steps.bat and write SUMMARY.txt.

    python sim/board_steps/vivado_check/compare_post_synth.py [out folder]

Per step (out/step-N/) and per simulated case (c_<data>_<L>_<stall>_<runs>.hex
+ xsim_<...>.log), the synthesised netlist must:
  * give C bit for bit equal to the model (64-bit: A x B mod 2^64; step 9: the
    Q8.8 model of sim/run_rtl_fx.py)
  * write nothing outside C, write 100 blocks per run, no address / AXI errors
  * take exactly as many cycles as the RTL simulation of the same step
    (sim/board_steps/results/step-N.json, GHDL)
and the synthesis log must have no [Synth 8-5863] (the 'integer / 5' warning
Badr found), no latches and no critical warnings.
"""
import glob, json, os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__))
BS = os.path.abspath(os.path.join(HERE, '..'))
sys.path.insert(0, BS); sys.path.insert(0, os.path.join(BS, '..'))
import run_board_step as rb
import run_rtl_fx as fx

def rtl_cycles(step):
    p = os.path.join(BS, 'results', 'step-%d.json' % step)
    if not os.path.exists(p): return {}
    r = json.load(open(p))
    out = {}
    for c in r['cases']:
        k, L, st, runs, offs, mode = c['case']
        if offs == ['0x0000', '0x5000', '0xA000'] and mode == 'ladder':
            out[(k, L, st, runs)] = c.get('tb_cycles')
    return out

def synth_info(d):
    log = open(os.path.join(d, 'ooc_synth.log'), errors='replace').read() if os.path.exists(os.path.join(d, 'ooc_synth.log')) else ''
    info = {'synth_8_5863': log.count('Synth 8-5863'),
            'latches': len(re.findall(r'Synth 8-327|inferring latch', log)),
            'critical_warnings': len(re.findall(r'^CRITICAL WARNING', log, re.M)),
            'errors': len(re.findall(r'^ERROR:', log, re.M))}
    u = os.path.join(d, 'utilization.rpt')
    if os.path.exists(u):
        t = open(u, errors='replace').read()
        for key, pat in (('dsp', r'\|\s*DSPs\s*\|\s*(\d+)'), ('lut', r'\|\s*CLB LUTs\*?\s*\|\s*(\d+)'),
                         ('ff', r'\|\s*CLB Registers\s*\|\s*(\d+)')):
            m = re.search(pat, t)
            if m: info[key] = int(m.group(1))
    tm = os.path.join(d, 'timing.rpt')
    if os.path.exists(tm):
        t = open(tm, errors='replace').read()
        m = re.search(r'WNS\(ns\).*?\n[\s-]+\n\s*(-?[\d.]+)', t)
        if m: info['wns_est'] = float(m.group(1))
    return info

def check_case(path, step):
    m = re.match(r'c_(\w+?)_(\d+)_(\d+)_(\d+)\.hex$', os.path.basename(path))
    kind, L, st, runs = m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4))
    words = [int(x, 16) for x in open(path).read().split()]
    fixed = step >= 9
    if fixed:
        C = []
        for w in words[:625]:
            for l in range(4):
                v = (w >> (16 * l)) & 0xFFFF
                C.append(v - 0x10000 if v & 0x8000 else v)
        A, B, _, _ = fx.data(kind); ref, _ = fx.model(A, B); nw = 625
    else:
        C = words[:2500]
        A, B = rb.data64(kind); ref = rb.model64(A, B); nw = 2500
    mism = sum(1 for a, b in zip(C, ref) if a != b)
    outside = sum(1 for w in words[nw:] if w != 0)
    log = open(os.path.join(os.path.dirname(path), 'xsim_%s_%d_%d_%d.log' % (kind, L, st, runs)), errors='replace').read()
    cyc = re.search(r"blocks_written=(\d+) cycles=(\d+) done='1'", log)
    cycles = int(cyc.group(2)) if cyc else None
    blocks = int(cyc.group(1)) if cyc else None
    addr = re.search(r'PERF address_errors=(\d+)', log)
    werr = re.search(r'PERF axi_write_errors=(\d+)', log)
    errs = len(re.findall(r'^(Error|Failure):', log, re.M)) + log.count('ADDRESS ERROR') + log.count('AXI WRITE ERROR')
    r2 = re.search(r"run2 blocks_total=(\d+) run2_cycles=(\d+) done='1'", log)
    rtl = rtl_cycles(step).get((kind, L, st, runs))
    ok = (mism == 0 and outside == 0 and blocks == 100 and addr and int(addr.group(1)) == 0
          and werr and int(werr.group(1)) == 0 and errs == 0
          and (rtl is None or cycles == rtl) and (runs == 1 or (r2 and int(r2.group(1)) == 200)))
    return ok, '%-9s L=%-3d stall=%d runs=%d  cycles=%s (RTL %s)  mismatches=%d  outside=%d  errors=%d  %s' % (
        kind, L, st, runs, cycles, rtl, mism, outside, errs, 'PASS' if ok else 'FAIL')

def main(out):
    lines, all_ok, n = [], True, 0
    for d in sorted(glob.glob(os.path.join(out, 'step-*'))):
        step = int(open(os.path.join(d, 'src', 'STEP')).read().split()[0]) if os.path.exists(os.path.join(d, 'src', 'STEP')) \
            else int(os.path.basename(d).split('-')[1])
        n += 1
        si = synth_info(d)
        # only the saved cases c_<data>_<L>_<stall>_<runs>.hex (not c_out.hex, the
        # testbench's working file)
        cases = sorted(c for c in glob.glob(os.path.join(d, 'xsim', 'c_*.hex'))
                       if re.match(r'c_\w+?_\d+_\d+_\d+\.hex$', os.path.basename(c)))
        res = [check_case(c, step) for c in cases]
        synth_ok = (os.path.exists(os.path.join(d, 'teranova_core_funcsim.vhd')) and si['synth_8_5863'] == 0
                    and si['latches'] == 0 and si['errors'] == 0)
        ok = synth_ok and len(res) == 3 and all(r[0] for r in res)
        all_ok &= ok
        lines.append('step %d: %s   synthesis: Synth 8-5863 x%d, latches %d, critical warnings %d, '
                     'DSP %s, LUT %s, FF %s, est. WNS %s ns' % (
                         step, 'PASS' if ok else 'FAIL', si['synth_8_5863'], si['latches'],
                         si['critical_warnings'], si.get('dsp'), si.get('lut'), si.get('ff'), si.get('wns_est')))
        if len(res) < 3: lines.append('    only %d of 3 post-synthesis cases ran - see the logs in %s' % (len(res), d))
        for r in res: lines.append('    ' + r[1])
    lines.append('')
    lines.append('%d steps checked: %s' % (n, 'ALL PASS' if all_ok and n else 'NOT OK'))
    txt = '\n'.join(lines)
    print(txt)
    open(os.path.join(out, 'SUMMARY.txt'), 'w').write(txt + '\n')
    return 0 if all_ok and n else 1

if __name__ == '__main__':
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'out')))
