#!/bin/zsh
cd "${CANDL_RESEARCH:-$(dirname $0)/../../candl/tradingview/research}"
OUT=${OUT:-/tmp/screen.txt}
: > $OUT
for tf in 1d 4h 1h; do
  for ind in trend exhaustion z-score williams-vix-fix stochastics hunter-candles accumulations weis-wave; do
    echo "### $ind $tf" >> $OUT
    python3 layer0.py $ind --tf $tf --symbols SOLUSDT,ETHUSDT,BTCUSDT,JUPUSDT >> $OUT 2>&1
  done
done
echo DONE >> $OUT
