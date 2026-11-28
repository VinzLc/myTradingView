"""Strategy lab on candl's harness: full trades (stop, target, time exit) with Jupiter costs,
fixed-fractional risk sizing (compounding), halves and a 2026 holdout kept for last.

    python3 research/portfolio.py      (each experiment imports this file)
"""
import math
import os
import sys
from dataclasses import dataclass
from datetime import date

# candl's research harness (github.com/neuralabs-team/candl, tradingview/research): its Binance
# archive cache and its indicator ports, each confirmed against TradingView.
CANDL = os.environ.get('CANDL_RESEARCH', os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                       '..', '..', 'candl', 'tradingview', 'research'))
sys.path.insert(0, os.path.abspath(CANDL))
import fetch          # noqa: E402
import indicators     # noqa: E402

HOLDOUT = date(2026, 1, 1)
END     = date(2026, 11, 26)
COST    = 0.0014       # Jupiter round trip: 0.06 % + 0.06 % + impact/slippage margin
BORROW  = 0.000015     # per hour, on the size (perps-api: 0.0015 %/h long, 0.0007 %/h short)

_cache = {}


def series(sym, tf, start=None):
    key = (sym, tf)
    if key not in _cache:
        s, _ = fetch.series(sym, 'um', tf, fetch.listed(sym, 'um'), END)
        _cache[key] = s
    return _cache[key]


def atr(c, n=14):
    out = [None] * len(c)
    trs = []
    prev = None
    a = None
    for i, x in enumerate(c):
        tr = x.high - x.low if prev is None else max(x.high - x.low, abs(x.high - prev), abs(x.low - prev))
        prev = x.close
        trs.append(tr)
        if i + 1 == n:
            a = sum(trs) / n
        elif i + 1 > n:
            a = (a * (n - 1) + tr) / n
        out[i] = a
    return out


def ema(xs, n):
    out = [None] * len(xs)
    k = 2 / (n + 1)
    e = None
    for i, x in enumerate(xs):
        if x is None:
            continue
        e = x if e is None else e + k * (x - e)
        out[i] = e
    return out


def fires(name, s, params=None):
    p = {k: v[0] for k, v in indicators.params_of(name).items()}
    p.update(params or {})
    if name in ('williams-vix-fix', 'exhaustion'):
        p['mode'] = 'history'
    f, readings, _ = indicators.build(name, s, None, p)
    return [(x.barTime, x.side) for x in f], readings


@dataclass
class Trade:
    sym: str
    side: str
    t: int            # entry bar open time (ms)
    r: float          # result in R (risk units), costs included
    ret: float        # price return in the trade's favour, costs included
    bars: int
    why: str


def simulate(sym, s, sigs, stop_atr, target_r, max_bars, atr_n=14, filt=None, cost=COST):
    """One position at a time. Entry at the signal bar's close; stop `stop_atr` ATR away, target
    `target_r` × the stop distance (0 = none), exit at the close after `max_bars` bars.
    A bar touching both stop and target counts as a stop (unknown order: the worse one)."""
    c = s.candles
    at = {x.openTime: i for i, x in enumerate(c)}
    a = atr(c, atr_n)
    hours = s.span / 3_600_000 if hasattr(s, 'span') else 24
    trades = []
    busy_until = -1
    for t, side in sorted(sigs):
        i = at.get(t)
        if i is None or i <= busy_until or a[i] is None or i + 1 >= len(c):
            continue
        if filt and not filt(i, side):
            continue
        e = c[i].close
        d = stop_atr * a[i]
        if d <= 0:
            continue
        sgn = 1 if side == 'long' else -1
        stop = e - sgn * d
        tgt = e + sgn * target_r * d if target_r > 0 else None
        res = None
        for j in range(i + 1, min(len(c), i + 1 + max_bars)):
            b = c[j]
            hit_stop = (b.low <= stop) if sgn > 0 else (b.high >= stop)
            hit_tgt = tgt is not None and ((b.high >= tgt) if sgn > 0 else (b.low <= tgt))
            if hit_stop:
                res = (-d / e, j, 'stop')
                break
            if hit_tgt:
                res = (target_r * d / e, j, 'target')
                break
        if res is None:
            j = min(len(c) - 1, i + max_bars)
            res = (sgn * (c[j].close - e) / e, j, 'time')
        move, j, why = res
        held_h = (j - i) * hours
        net = move - cost - BORROW * held_h
        trades.append(Trade(sym, side, t, net / (d / e), net, j - i, why))
        busy_until = j
    return trades


def stats(trades):
    n = len(trades)
    if n == 0:
        return None
    wins = sum(1 for x in trades if x.r > 0)
    rs = [x.r for x in trades]
    m = sum(rs) / n
    sd = math.sqrt(sum((r - m) ** 2 for r in rs) / (n - 1)) if n > 1 else 0
    return dict(n=n, win=wins / n, avgR=m, t=m / (sd / math.sqrt(n)) if sd else 0)


def compound(trades, risk):
    """Equity after the trades in time order, risking `risk` of equity per trade, and max drawdown."""
    eq, peak, dd = 1.0, 1.0, 0.0
    for x in sorted(trades, key=lambda x: x.t):
        eq *= max(0.0, 1 + risk * x.r)
        peak = max(peak, eq)
        dd = min(dd, eq / peak - 1)
    return eq, dd


def ms(d):
    return fetch._ms(d)


def split(trades, start=date(2020, 1, 1)):
    t0, th = ms(start), ms(HOLDOUT)
    ins = [x for x in trades if t0 <= x.t < th]
    if not ins:
        return [], [], []
    mid = sorted(x.t for x in ins)[len(ins) // 2]
    return [x for x in ins if x.t < mid], [x for x in ins if x.t >= mid], [x for x in trades if x.t >= th]


def line(label, trades):
    s = stats(trades)
    if not s:
        return f'{label:9} —'
    eq, dd = compound(trades, 0.02)
    return (f'{label:9} n{s["n"]:4} win {s["win"]*100:3.0f}% R {s["avgR"]:+.2f} t{s["t"]:+4.1f}'
            f'  ×{eq:5.2f} dd {dd*100:4.0f}%')
