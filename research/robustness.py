import os, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import portfolio as P
from stratlab import fires, series

def with_reads(length, ha, smoothing='EMA'):
    for s in P.SYMS:
        P.reads[s] = fires('trend', series(s, '1d'), {'directLength': length, 'heikinAshi': ha, 'directSmoothing': smoothing})[1]

def vt(target, every=1, lag=0):
    cache = {}
    def f(s, i):
        j = i - lag
        if every > 1: j = j - (j % every)
        key = (s, j)
        if key not in cache:
            if P.state(s, j) != 1: cache[key] = 0.0
            else:
                v = P.realized_vol(P.CL[s], j)
                cache[key] = min(1.0, target / v) if v else 0.0
        return cache[key]
    return f

print('Robustesse — portefeuille BTC+ETH+SOL, long si tendance ↑, volatilité visée 30 % (spot)')
for length in (20, 30, 50, 80):
    for ha in (True, False):
        with_reads(length, ha)
        P.show(f'EMA{length} {"HA" if ha else "  "} quotidien', P.backtest(vt(0.3)))
with_reads(30, True)
P.show('EMA30 HA, décision hebdo', P.backtest(vt(0.3, every=7)))
P.show('EMA30 HA, entrée un jour plus tard', P.backtest(vt(0.3, lag=1)))
P.show('EMA30 HA, frais ×3', (lambda: (setattr(P, 'FEE', 0.0021), P.backtest(vt(0.3)))[1])())
P.FEE = 0.0007
with_reads(30, True, 'SMA')
P.show('SMA30 HA quotidien', P.backtest(vt(0.3)))
