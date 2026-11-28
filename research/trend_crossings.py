import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab import *

SYMS = ['SOLUSDT', 'ETHUSDT', 'BTCUSDT', 'JUPUSDT']
tf = sys.argv[1] if len(sys.argv) > 1 else '1d'
data = {s: series(s, tf) for s in SYMS}
sig = {s: fires('trend', data[s])[0] for s in SYMS}
print(f'trend crossings {tf}: risk 2%/trade compounding · first half | second half | 2026 holdout')
for side in ('short', 'long'):
    for stop_atr, target_r, max_bars in [(1.5, 1, 10), (2, 1, 10), (2, 0.5, 10), (3, 0.5, 10), (2, 2, 20), (2, 0, 10), (3, 0, 20), (1, 3, 30)]:
        allt = []
        for s in SYMS:
            allt += simulate(s, data[s], [x for x in sig[s] if x[1] == side], stop_atr, target_r, max_bars)
        a, b, h = split(allt)
        print(f'{side:5} stop {stop_atr}ATR tgt {target_r}R {max_bars:2}b | ' + ' | '.join(line(l, x) for l, x in (('1re', a), ('2e', b), ('2026', h))))
