import os, sys, bisect
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab import *

SYMS = ['SOLUSDT', 'ETHUSDT', 'BTCUSDT', 'JUPUSDT']
tf = sys.argv[1] if len(sys.argv) > 1 else '4h'
DAY = 86_400_000

def regime(sym):
    """Daily trend as of the last closed day: +1 when its colour is up and the close is above the
    close line, -1 when both say down, 0 otherwise."""
    d = series(sym, '1d')
    _, rd = fires('trend', d)
    times = [c.openTime for c in d.candles]
    closes = {c.openTime: c.close for c in d.candles}
    def at(t_close):
        k = bisect.bisect_right(times, t_close - DAY) - 1
        if k < 0: return 0
        r = rd.get(times[k])
        if r is None or r.close is None: return 0
        c = closes[times[k]]
        if r.up and c > r.close: return 1
        if not r.up and c < r.close: return -1
        return 0
    return at

span = {'4h': 4 * 3_600_000, '1h': 3_600_000, '30m': 1_800_000, '15m': 900_000}[tf]
data = {s: series(s, tf) for s in SYMS}
reg = {s: regime(s) for s in SYMS}
sources = {
    'trend x': lambda s: fires('trend', data[s])[0],
    'z-score': lambda s: fires('z-score', data[s])[0],
    'stoch': lambda s: fires('stochastics', data[s])[0] if 'stochastics' in indicators.REGISTRY else [],
    'hunter': lambda s: fires('hunter-candles', data[s])[0],
}
print(f'{tf} entries, daily regime filter · risk 2% · 1re | 2e | 2026')
for name, src in sources.items():
    try:
        sig = {s: src(s) for s in SYMS}
    except Exception as e:
        print(name, 'error', e); continue
    for mode in ('with', 'none'):
        for side in ('long', 'short'):
            for stop_atr, target_r, max_bars in [(2, 0.5, 12), (2, 1, 12), (1.5, 1.5, 24), (2, 0, 12)]:
                allt = []
                for s in SYMS:
                    c = data[s].candles
                    idx = {x.openTime: i for i, x in enumerate(c)}
                    want = 1 if side == 'long' else -1
                    filt = (lambda s_: (lambda i, sd: reg[s_](c_[s_][i].openTime + span) == want))(s) if mode == 'with' else None
                    globals().setdefault('c_', {})[s] = c
                    allt += simulate(s, data[s], [x for x in sig[s] if x[1] == side], stop_atr, target_r, max_bars, filt=filt)
                a, b, h = split(allt)
                print(f'{name:8} {mode:4} {side:5} {stop_atr}ATR {target_r}R {max_bars:2}b | ' + ' | '.join(line(l, x) for l, x in (('1re', a), ('2e', b), ('2026', h))))
