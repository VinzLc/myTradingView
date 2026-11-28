import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab import *
SYMS = ['SOLUSDT', 'ETHUSDT', 'BTCUSDT', 'JUPUSDT']
data = {s: series(s, '4h') for s in SYMS}
print('4h candidats du tri, trades complets, frais Jupiter, risque 2 % · 1re | 2e | 2026')
for name in ('accumulations', 'williams-vix-fix', 'weis-wave'):
    sig = {s: fires(name, data[s])[0] for s in SYMS}
    for stop_atr, target_r, max_bars in [(2, 0.5, 12), (2, 1, 12), (2, 0, 6), (2, 0, 24), (3, 1, 24)]:
        allt = []
        for s in SYMS:
            allt += simulate(s, data[s], [x for x in sig[s] if x[1] == 'long'], stop_atr, target_r, max_bars)
        a, b, h = split(allt)
        print(f'{name:16} long {stop_atr}ATR {target_r}R {max_bars:2}b | ' + ' | '.join(line(l, x) for l, x in (('1re', a), ('2e', b), ('2026', h))))
