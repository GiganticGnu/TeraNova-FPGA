"""Check that fxmodel.py is bit-exact with the rung-9 model in C:\\PLD\\sim\\run_rtl_fx.py
and reproduces the recorded accuracy (6.41 / 1.70 LSB). Run from this folder."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "..", "sim")))
import run_rtl_fx as rf
from fxmodel import Fmt, hw_matmul, errors, repo_random_data
q88 = Fmt(8, 8)
A, B = repo_random_data()
Cq, sat = hw_matmul(A, B, q88)
e = errors(Cq, A @ B, q88)
print("max error %.2f LSB, RMS %.2f LSB (recorded: 6.41 / 1.70)" % (e["max_lsb"], e["rms_lsb"]))
Araw, Braw, _, _ = rf.data("random")
Crepo, _ = rf.model(Araw, Braw)
mine = [int(round(x / q88.lsb)) for x in Cq.ravel()]
print("bit-exact with run_rtl_fx.model:", mine == list(Crepo))
