import os, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab import *

SYMS = ['BTCUSDT', 'ETHUSDT', 'SOLUSDT']
DAYMS = 86_400_000
FEE = 0.0007          # one side (Jupiter 0.06 % + impact/slippage)
BORROW_LONG, BORROW_SHORT = 0.000015 * 24, 0.000007 * 24   # per day, on the size (perps)

# Align the three on common days.
data, reads = {}, {}
for s in SYMS:
    se = series(s, '1d'); data[s] = {x.openTime: x for x in se.candles}
    reads[s] = fires('trend', se)[1]
days = sorted(set.intersection(*(set(d) for d in data.values())))
start = ms(date(2020, 9, 1))
days = [t for t in days if t >= start]
th = ms(HOLDOUT)
k = next(i for i, t in enumerate(days) if t >= th)
mid = k // 2
PERIODS = [('2020-09→' , 0, mid), ('→2025', mid, k), ('2026', k, len(days))]

def closes(s): return [data[s][t].close for t in days]
CL = {s: closes(s) for s in SYMS}

def realized_vol(xs, i, n=30):
    if i < n + 1: return None
    rs = [math.log(xs[j] / xs[j - 1]) for j in range(i - n + 1, i + 1)]
    m = sum(rs) / n
    return math.sqrt(sum((r - m) ** 2 for r in rs) / (n - 1)) * math.sqrt(365)

def state(s, i):
    r = reads[s].get(days[i]); c = CL[s][i]
    if r is None or r.close is None: return 0
    if r.up and c > r.close: return 1
    if (not r.up) and c < r.close: return -1
    return 0

def backtest(weight_fn, perps=False):
    """weight_fn(s, i) -> exposure of asset s decided at day i's close (fraction of the sleeve)."""
    out = []
    for label, a, b in PERIODS:
        eq, peak, dd = 1.0, 1.0, 0.0
        prev = {s: 0.0 for s in SYMS}
        for i in range(max(a, 40), b - 1):
            day_ret = 0.0
            for s in SYMS:
                w = weight_fn(s, i)
                turn = abs(w - prev[s]); prev[s] = w
                r = CL[s][i + 1] / CL[s][i] - 1
                carry = (BORROW_LONG if w > 0 else BORROW_SHORT) * abs(w) if perps else 0.0
                day_ret += (w * r - turn * FEE - carry) / len(SYMS)
            eq *= 1 + day_ret
            peak = max(peak, eq); dd = min(dd, eq / peak - 1)
        years = (days[b - 1] - days[max(a, 40)]) / (365.25 * DAYMS)
        cagr = eq ** (1 / years) - 1 if eq > 0 else -1
        out.append((label, eq, cagr, dd))
    return out

def show(name, res):
    cells = []
    for label, eq, cagr, dd in res:
        cells.append(f'{label} {cagr*100:+5.0f}%/an dd{dd*100:4.0f}%' if label != '2026' else f'2026 {(eq-1)*100:+5.0f}% dd{dd*100:4.0f}%')
    print(f'{name:44} ' + ' | '.join(cells))

print('Portefeuille BTC+ETH+SOL (1/3 chacun), décision à la clôture journalière, frais Jupiter')
show('achat-conservation', backtest(lambda s, i: 1.0))
show('long si tendance ↑ (spot)', backtest(lambda s, i: 1.0 if state(s, i) == 1 else 0.0))
show('long si tendance ↑ (perp x1, emprunt)', backtest(lambda s, i: 1.0 if state(s, i) == 1 else 0.0, perps=True))
show('long ↑ / short ↓ (perp x1)', backtest(lambda s, i: float(state(s, i)), perps=True))
show('long ↑ / short ↓ ×0.5 (perp)', backtest(lambda s, i: 1.0 if state(s, i) == 1 else (-0.5 if state(s, i) == -1 else 0.0), perps=True))
for target in (0.3, 0.5, 0.8):
    def vt(s, i, target=target):
        if state(s, i) != 1: return 0.0
        v = realized_vol(CL[s], i)
        return min(1.0, target / v) if v else 0.0
    show(f'long ↑, volatilité visée {int(target*100)}%/an (spot)', backtest(vt))
for target in (0.5, 0.8):
    def vt2(s, i, target=target):
        if state(s, i) != 1: return 0.0
        v = realized_vol(CL[s], i)
        return min(2.0, target / v) if v else 0.0
    show(f'long ↑, vol visée {int(target*100)}%, levier ≤ x2 (perp)', backtest(vt2, perps=True))
