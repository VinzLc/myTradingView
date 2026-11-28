import Foundation

/// Settings of candl's `trend` v1.3 in Direct mode (tradingview/pine/indicators/trend), at its
/// defaults: an EMA 30 of each Heikin Ashi series, bands over a 100-bar spread.
public struct TrendBandsSettings: Codable, Hashable, Sendable {
    public var length: Int
    public var heikinAshi: Bool
    /// Bars the typical stretch is averaged over.
    public var bandWindow: Int
    /// Inner and outer edges of each band, in typical stretches.
    public var bandInner: Double
    public var bandOuter: Double

    public init(length: Int = 30, heikinAshi: Bool = true, bandWindow: Int = 100,
                bandInner: Double = 1.0, bandOuter: Double = 1.8) {
        self.length = length
        self.heikinAshi = heikinAshi
        self.bandWindow = bandWindow
        self.bandInner = bandInner
        self.bandOuter = bandOuter
    }

    /// Bars before the lines are usable: three lengths past the EMA's seed, which then weighs
    /// about 2 %.
    public var warmUpBars: Int { 3 * length }
}

/// candl's `trend` v1.3, Direct mode with an EMA, ported from its research harness (`trend.py`,
/// itself confirmed against TradingView's Data Window):
/// - a smoothed candle, the EMA of each of the Heikin Ashi open, high, low and close;
/// - its colour, the trend: up when the smoothed close is above the smoothed open;
/// - self-scaling bands: the log stretch of the (Heikin Ashi) close from the close line, averaged
///   over `bandWindow` bars, drawn `bandInner` and `bandOuter` of those averages away;
/// - the chart's close crossing the close line.
/// Outputs are aligned with the candles; undefined values are `.nan`.
public struct TrendBands: Sendable {
    public var openLine: [Double]
    public var highLine: [Double]
    public var lowLine: [Double]
    public var closeLine: [Double]
    public var isUp: [Bool]
    public var upperOuter: [Double]
    public var upperInner: [Double]
    public var lowerInner: [Double]
    public var lowerOuter: [Double]
    /// The (Heikin Ashi) close against the close line, as a fraction (0.05 = 5 % above): the
    /// script's Stretch %.
    public var stretch: [Double]
    public var crossUp: [Bool]
    public var crossDown: [Bool]

    public init(_ candles: [Candle], settings: TrendBandsSettings = TrendBandsSettings()) {
        let bars = settings.heikinAshi ? Self.heikinAshi(candles) : candles
        let length = max(1, settings.length)
        let open = TA.ema(bars.map(\.open), length)
        let high = TA.ema(bars.map(\.high), length)
        let low = TA.ema(bars.map(\.low), length)
        let close = TA.ema(bars.map(\.close), length)
        let count = candles.count
        let up = (0..<count).map { i -> Bool in
            let range = high[i] - low[i]
            guard range.isFinite, range > 0, close[i].isFinite, open[i].isFinite else { return false }
            return close[i] > open[i]
        }
        // The stretch is the requested series' own close -- the Heikin Ashi one when it is on --
        // against the close line, as the script's request returns it.
        let logStretch = (0..<count).map { i -> Double in
            guard bars[i].close > 0, close[i] > 0 else { return .nan }
            return log(bars[i].close / close[i])
        }
        let spread = Self.sma(logStretch.map(abs), max(1, settings.bandWindow))
        func edge(_ k: Double) -> [Double] {
            (0..<count).map { i in close[i].isFinite && spread[i].isFinite ? close[i] * exp(k * spread[i]) : .nan }
        }
        var crossesUp = [Bool](repeating: false, count: count)
        var crossesDown = [Bool](repeating: false, count: count)
        if count > 1 {
            for i in 1..<count where close[i - 1].isFinite && close[i].isFinite {
                crossesUp[i] = candles[i].close > close[i] && candles[i - 1].close <= close[i - 1]
                crossesDown[i] = candles[i].close < close[i] && candles[i - 1].close >= close[i - 1]
            }
        }
        openLine = open
        highLine = high
        lowLine = low
        closeLine = close
        isUp = up
        upperOuter = edge(settings.bandOuter)
        upperInner = edge(settings.bandInner)
        lowerInner = edge(-settings.bandInner)
        lowerOuter = edge(-settings.bandOuter)
        stretch = logStretch.map { $0.isFinite ? exp($0) - 1 : .nan }
        crossUp = crossesUp
        crossDown = crossesDown
    }

    /// In the trend: the colour is up and the chart's close is above the close line.
    public func isLong(at i: Int, candles: [Candle]) -> Bool {
        guard candles.indices.contains(i), closeLine[i].isFinite else { return false }
        return isUp[i] && candles[i].close > closeLine[i]
    }

    /// Heikin Ashi bars as TradingView's `ticker.heikinashi()` serves them: the close is the
    /// OHLC average, the open the midpoint of the previous Heikin Ashi body (the bar's own
    /// (open + close) / 2 on the first), and the extremes widened to take both.
    public static func heikinAshi(_ candles: [Candle]) -> [Candle] {
        var out: [Candle] = []
        out.reserveCapacity(candles.count)
        var previous: Candle?
        for bar in candles {
            let close = (bar.open + bar.high + bar.low + bar.close) / 4
            let open = previous.map { ($0.open + $0.close) / 2 } ?? (bar.open + bar.close) / 2
            let candle = Candle(time: bar.time, open: open, high: max(bar.high, open, close),
                                low: min(bar.low, open, close), close: close, volume: bar.volume)
            out.append(candle)
            previous = candle
        }
        return out
    }

    /// `ta.sma` as Pine runs it: na while any value of the window is na.
    static func sma(_ values: [Double], _ length: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: values.count)
        guard length > 0 else { return out }
        var sum = 0.0
        var missing = 0
        for i in values.indices {
            if values[i].isFinite { sum += values[i] } else { missing += 1 }
            if i >= length {
                let old = values[i - length]
                if old.isFinite { sum -= old } else { missing -= 1 }
            }
            if i >= length - 1, missing == 0 { out[i] = sum / Double(length) }
        }
        return out
    }
}
