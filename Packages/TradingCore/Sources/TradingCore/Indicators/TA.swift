import Foundation

/// Technical-analysis primitives. Outputs are aligned with the input;
/// undefined values (warm-up period) are `.nan`.
/// Conventions follow Pine Script: EMA/RMA are seeded with the SMA of the first `length` values.
public enum TA {
    public static func sma(_ source: [Double], _ length: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: source.count)
        guard length > 0, let start = source.firstIndex(where: \.isFinite) else { return out }
        var sum = 0.0
        for i in start..<source.count {
            sum += source[i]
            if i - start >= length { sum -= source[i - length] }
            if i - start >= length - 1 { out[i] = sum / Double(length) }
        }
        return out
    }

    public static func ema(_ source: [Double], _ length: Int) -> [Double] {
        smoothed(source, length, alpha: 2.0 / Double(length + 1))
    }

    /// Wilder's moving average (used by RSI and ATR).
    public static func rma(_ source: [Double], _ length: Int) -> [Double] {
        smoothed(source, length, alpha: 1.0 / Double(max(length, 1)))
    }

    static func smoothed(_ source: [Double], _ length: Int, alpha: Double) -> [Double] {
        var out = [Double](repeating: .nan, count: source.count)
        guard length > 0, let start = source.firstIndex(where: \.isFinite), source.count - start >= length else {
            return out
        }
        var seed = 0.0
        for i in start..<(start + length) { seed += source[i] }
        var previous = seed / Double(length)
        out[start + length - 1] = previous
        for i in (start + length)..<source.count {
            previous = alpha * source[i] + (1 - alpha) * previous
            out[i] = previous
        }
        return out
    }

    /// Population standard deviation over a rolling window, given its rolling mean.
    public static func stdev(_ source: [Double], _ length: Int, mean: [Double]) -> [Double] {
        var out = [Double](repeating: .nan, count: source.count)
        guard length > 0 else { return out }
        for i in 0..<source.count where mean[i].isFinite && i >= length - 1 {
            var acc = 0.0
            for j in (i - length + 1)...i {
                let d = source[j] - mean[i]
                acc += d * d
            }
            out[i] = (acc / Double(length)).squareRoot()
        }
        return out
    }

    public static func bollinger(_ source: [Double], _ length: Int, _ multiplier: Double) -> (basis: [Double], upper: [Double], lower: [Double]) {
        let basis = sma(source, length)
        let deviation = stdev(source, length, mean: basis)
        var upper = basis
        var lower = basis
        for i in 0..<source.count {
            upper[i] = basis[i] + multiplier * deviation[i]
            lower[i] = basis[i] - multiplier * deviation[i]
        }
        return (basis, upper, lower)
    }

    public static func rsi(_ source: [Double], _ length: Int) -> [Double] {
        let n = source.count
        var out = [Double](repeating: .nan, count: n)
        guard n > 1 else { return out }
        var gains = [Double](repeating: .nan, count: n)
        var losses = [Double](repeating: .nan, count: n)
        for i in 1..<n {
            let change = source[i] - source[i - 1]
            gains[i] = max(change, 0)
            losses[i] = max(-change, 0)
        }
        let up = rma(gains, length)
        let down = rma(losses, length)
        for i in 0..<n where up[i].isFinite && down[i].isFinite {
            if down[i] == 0 {
                out[i] = 100
            } else if up[i] == 0 {
                out[i] = 0
            } else {
                out[i] = 100 - 100 / (1 + up[i] / down[i])
            }
        }
        return out
    }

    public static func macd(_ source: [Double], fast: Int, slow: Int, signal: Int) -> (macd: [Double], signal: [Double], histogram: [Double]) {
        let fastEMA = ema(source, fast)
        let slowEMA = ema(source, slow)
        var line = [Double](repeating: .nan, count: source.count)
        for i in 0..<source.count { line[i] = fastEMA[i] - slowEMA[i] }
        let signalLine = ema(line, signal)
        var histogram = line
        for i in 0..<source.count { histogram[i] = line[i] - signalLine[i] }
        return (line, signalLine, histogram)
    }

    public static func stochastic(_ candles: [Candle], length: Int, smoothK: Int, smoothD: Int) -> (k: [Double], d: [Double]) {
        let n = candles.count
        var raw = [Double](repeating: .nan, count: n)
        if length > 0, n >= length {
            for i in (length - 1)..<n {
                var highest = -Double.infinity
                var lowest = Double.infinity
                for j in (i - length + 1)...i {
                    highest = max(highest, candles[j].high)
                    lowest = min(lowest, candles[j].low)
                }
                raw[i] = highest > lowest ? 100 * (candles[i].close - lowest) / (highest - lowest) : 50
            }
        }
        let k = smoothK > 1 ? sma(raw, smoothK) : raw
        return (k, sma(k, smoothD))
    }

    public static func atr(_ candles: [Candle], _ length: Int) -> [Double] {
        var trueRange = [Double](repeating: .nan, count: candles.count)
        for i in candles.indices {
            let c = candles[i]
            if i == 0 {
                trueRange[i] = c.high - c.low
            } else {
                let previousClose = candles[i - 1].close
                trueRange[i] = max(c.high - c.low, abs(c.high - previousClose), abs(c.low - previousClose))
            }
        }
        return rma(trueRange, length)
    }

    /// Trend bands: a simple moving mean and a volatility unit (EMA of the absolute
    /// distance between price and mean). Band k is `mean ± k × unit`.
    public static func trendBands(_ source: [Double], meanLength: Int, deviationLength: Int, multiplier: Double) -> (mean: [Double], unit: [Double]) {
        let mean = sma(source, meanLength)
        var distance = [Double](repeating: .nan, count: source.count)
        for i in source.indices where mean[i].isFinite {
            distance[i] = abs(source[i] - mean[i])
        }
        var unit = ema(distance, deviationLength)
        for i in unit.indices { unit[i] *= multiplier }
        return (mean, unit)
    }

    /// Session VWAP, reset at the start of each day in the given time zone.
    public static func vwap(_ candles: [Candle], timeZone: TimeZone) -> [Double] {
        let calendar = Calendar.exchange(timeZone)
        var out = [Double](repeating: .nan, count: candles.count)
        var currentDay: Date?
        var priceVolume = 0.0
        var volume = 0.0
        for (i, c) in candles.enumerated() {
            let day = calendar.startOfDay(for: c.date)
            if day != currentDay {
                currentDay = day
                priceVolume = 0
                volume = 0
            }
            let typical = (c.high + c.low + c.close) / 3
            priceVolume += typical * c.volume
            volume += c.volume
            out[i] = volume > 0 ? priceVolume / volume : typical
        }
        return out
    }
}
