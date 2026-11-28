import os, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab import *

SYMS = ['BTCUSDT', 'ETHUSDT', 'SOLUSDT', 'JUPUSDT']
SWITCH = 0.0014     # one round trip per position (spot ~0.1 %, perps 0.12 %)

def periods(c):
    """Index ranges: in-sample first half, second half, holdout 2026."""
    th = ms(HOLDOUT)
    k = next((i for i, x in enumerate(c) if x.openTime >= th), len(c))
    start = next(i for i, x in enumerate(c) if x.openTime >= ms(date(2020, 1, 1)))
    start = max(start, 220)
    mid = (start + k) // 2
    return [('1re', start, mid), ('2e', mid, k), ('2026', k, len(c))]

def run(c, pos, a, b):
    """pos[i] = exposure decided at bar i's close, held over bar i+1. Returns CAGR, maxDD, time in, trades."""
    eq, peak, dd, trades, inside = 1.0, 1.0, 0.0, 0, 0
    for i in range(a, b - 1):
        p = pos[i]
        if p != (pos[i - 1] if i > a else 0):
            eq *= 1 - SWITCH / 2 * abs(p - (pos[i - 1] if i > a else 0))
            trades += 1 if p != 0 else 0
        r = c[i + 1].close / c[i].close - 1
        eq *= 1 + p * r
        inside += p != 0
        peak = max(peak, eq); dd = min(dd, eq / peak - 1)
    years = (c[b - 1].openTime - c[a].openTime) / (365.25 * DAYMS)
    cagr = eq ** (1 / years) - 1 if years > 0 and eq > 0 else -1
    return eq, cagr, dd, inside / max(1, b - 1 - a), trades / max(years, 1e-9)

DAYMS = 86_400_000

def sma(xs, n):
    out = [None] * len(xs); s = 0.0
    for i, x in enumerate(xs):
        s += x
        if i >= n: s -= xs[i - n]
        if i >= n - 1: out[i] = s / n
    return out

rules = {}
def rule(name):
    def deco(f): rules[name] = f; return f
    return deco

@rule('achat-conservation')
def _bh(c, rd): return [1] * len(c)

@rule('trend couleur ↑ (HA EMA30)')
def _color(c, rd): return [1 if (rd.get(x.openTime) and rd[x.openTime].up) else 0 for x in c]

@rule('clôture > ligne trend')
def _line(c, rd): return [1 if (rd.get(x.openTime) and rd[x.openTime].close and x.close > rd[x.openTime].close) else 0 for x in c]

@rule('couleur ↑ ET clôture > ligne')
def _both(c, rd): return [1 if (rd.get(x.openTime) and rd[x.openTime].close and rd[x.openTime].up and x.close > rd[x.openTime].close) else 0 for x in c]

for n in (50, 100, 200):
    def mk(n):
        def f(c, rd):
            m = sma([x.close for x in c], n)
            return [1 if m[i] and c[i].close > m[i] else 0 for i in range(len(c))]
        return f
    rules[f'clôture > SMA{n}'] = mk(n)

def ema_cross(c, rd):
    cl = [x.close for x in c]; f = ema(cl, 20); s = ema(cl, 50)
    return [1 if f[i] and s[i] and f[i] > s[i] else 0 for i in range(len(c))]
rules['EMA20 > EMA50'] = ema_cross

for sym in SYMS:
    s = series(sym, '1d'); c = s.candles
    _, rd = fires('trend', s)
    print(f'\n{sym[:-4]} 1D — CAGR · pire baisse · % du temps investi · trades/an')
    for name, f in rules.items():
        pos = f(c, rd)
        cells = []
        for label, a, b in periods(c):
            if b - a < 30: cells.append(f'{label}: —'); continue
            eq, cagr, dd, tin, tpy = run(c, pos, a, b)
            cells.append(f'{label} {cagr*100:+5.0f}%/an dd{dd*100:4.0f}% in{tin*100:3.0f}% {tpy:4.1f}t' if label != '2026' else f'{label} {(eq-1)*100:+5.0f}% dd{dd*100:4.0f}%')
        print(f'  {name:28} ' + ' | '.join(cells))
