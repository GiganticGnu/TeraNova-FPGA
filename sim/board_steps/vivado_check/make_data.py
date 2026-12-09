"""Write the input data of the post-synthesis simulation (a_b.hex per data set)
into data/: 64-bit integers (steps 4..8) and Q8.8 (step 9), the same data as
sim/board_steps/run_board_step.py uses."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..')); sys.path.insert(0, os.path.join(HERE, '..', '..'))
import run_board_step as rb
import run_rtl_fx as fx
d = os.path.join(HERE, 'data'); os.makedirs(d, exist_ok=True)
for kind in ('hello', 'random'):
    A, B = rb.data64(kind)
    open(os.path.join(d, 'a_b_%s_8.hex' % kind), 'w').write(''.join('%016X\n' % v for v in A + B))
for kind in ('hello', 'random', 'saturate'):
    A, B, _, _ = fx.data(kind)
    w = fx.pack(A) + fx.pack(B)
    open(os.path.join(d, 'a_b_%s_2.hex' % kind), 'w').write(''.join('%016X\n' % x for x in w))
print('data written to', d)
