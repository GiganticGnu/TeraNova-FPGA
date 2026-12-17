"""Bit-exact model of the TeraNova fixed-point data path, for any signed Qm.f.

Same arithmetic as rung 9 (sim/run_rtl_fx.py, MatMul5x5_Accumulator_v3.vhd):
  inputs  : real -> raw integer, round to nearest (ties up), saturate to W bits
  products: exact (2W bits), summed EXACTLY (wide accumulator, no rounding inside)
  output  : + 1/2 LSB, arithmetic shift right by f, saturate to W bits
Python integers are used, so Q32.32 (128-bit products) is exact too.
"""
import math
import random
import numpy as np


class Fmt:
    def __init__(self, m, f):
        self.m, self.f = m, f          # m integer bits (incl. sign), f fraction bits
        self.W = m + f
        self.lsb = 2.0 ** -f
        self.qmax = 2 ** (self.W - 1) - 1
        self.qmin = -2 ** (self.W - 1)
        self.name = f"Q{m}.{f}" if f else f"int{self.W}"

    def quant(self, X):
        """real array -> raw integer array (object dtype, Python ints), count saturations"""
        flat = np.asarray(X, dtype=float).ravel()
        out, sat = [], 0
        for x in flat:
            v = math.floor(x * (2 ** self.f) + 0.5)
            if v > self.qmax:
                v, sat = self.qmax, sat + 1
            elif v < self.qmin:
                v, sat = self.qmin, sat + 1
            out.append(int(v))
        return np.array(out, dtype=object).reshape(np.shape(X)), sat

    def out_round(self, S, shift):
        """exact sum S (scale 2^shift) -> raw output: +1/2 LSB, >> , saturate"""
        flat, out, sat = S.ravel(), [], 0
        half = 1 << (shift - 1) if shift > 0 else 0
        for s in flat:
            v = (int(s) + half) >> shift
            if v > self.qmax:
                v, sat = self.qmax, sat + 1
            elif v < self.qmin:
                v, sat = self.qmin, sat + 1
            out.append(v)
        return np.array(out, dtype=object).reshape(S.shape), sat

    def to_real(self, R):
        return np.array([int(v) for v in R.ravel()], dtype=float).reshape(R.shape) * self.lsb


def hw_matmul(A, B, fa, fo=None, tile=None, round_per_tile=False):
    """C = A x B as the hardware does it.
    fa: input format (A and B); fo: output format (default = fa).
    tile/round_per_tile: optional variant that rounds every tile's partial sum
    to the output format before adding (NOT what the design does) - used to
    show what exact accumulation buys."""
    fo = fo or fa
    Ar, sa = fa.quant(A)
    Br, sb = fa.quant(B)
    shift = 2 * fa.f - fo.f
    if not round_per_tile:
        S = Ar.dot(Br)                         # exact integer sum
        Cr, sc = fo.out_round(S, shift)
    else:
        n = A.shape[1]
        acc = None
        sc = 0
        for p in range(0, n, tile):
            S = Ar[:, p:p + tile].dot(Br[p:p + tile, :])
            Pr, s = fo.out_round(S, shift)       # rounded tile partial sum
            sc += s
            acc = Pr if acc is None else acc + Pr
        # final saturation of the sum of rounded partials
        flat = [max(fo.qmin, min(fo.qmax, int(v))) for v in acc.ravel()]
        Cr = np.array(flat, dtype=object).reshape(acc.shape)
    return fo.to_real(Cr), sa + sb + sc


def errors(Cq, Cref, fo=None):
    d = Cq - Cref
    e = {
        "max_abs": float(np.max(np.abs(d))),
        "rms": float(np.sqrt(np.mean(d * d))),
        "rel_fro": float(np.linalg.norm(d) / np.linalg.norm(Cref)),
        "c_max": float(np.max(np.abs(Cref))),
    }
    if fo is not None:
        e["max_lsb"] = e["max_abs"] / fo.lsb
        e["rms_lsb"] = e["rms"] / fo.lsb
    return e


def repo_random_data(N=50):
    """the 'random' data set of sim/run_rtl_fx.py (seed 1, uniform [-1, 1))"""
    random.seed(1)
    Ar = [random.uniform(-1, 1) for _ in range(N * N)]
    Br = [random.uniform(-1, 1) for _ in range(N * N)]
    return np.array(Ar).reshape(N, N), np.array(Br).reshape(N, N)
