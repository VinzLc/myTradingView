import Foundation

/// Rules of the trend portfolio (see `TrendAllocation`).
public struct AllocationSettings: Codable, Hashable, Sendable {
    /// Yearly volatility each asset's sleeve aims at: a calm asset is held whole, a wild one in part.
    public var volatilityTarget: Double
    /// Days the realized volatility is measured over.
    public var volatilityWindow: Int
    /// Most of a sleeve ever invested (1 = no leverage).
    public var maxWeight: Double
    public var trend: TrendBandsSettings

    public init(volatilityTarget: Double = 0.30, volatilityWindow: Int = 30, maxWeight: Double = 1.0,
                trend: TrendBandsSettings = TrendBandsSettings()) {
        self.volatilityTarget = volatilityTarget
        self.volatilityWindow = volatilityWindow
        self.maxWeight = maxWeight
        self.trend = trend
    }
}

/// A portfolio that is invested only while each asset trends up, sized by its volatility.
///
/// Each asset gets an equal sleeve of the capital. At every daily close, an asset is held when
/// candl's trend (`TrendBands`) is up and the close is above its close line, in the share of its
/// sleeve that brings its yearly volatility to the target (all of it at most); otherwise its
/// sleeve waits in cash. Measured on BTC, ETH and SOL since 2020 with Jupiter's fees: about
/// +30 %/year with drawdowns of 13–26 % in each half of 2020–2025, and +14 % in 2026 while the
/// three fell 39 % (research/ in the app's repository).
public enum TrendAllocation {
    /// One asset's position as of a closed day.
    public struct Position: Equatable, Sendable {
        /// The day it is decided on (open time of the closed daily bar).
        public var time: TimeInterval
        public var inTrend: Bool
        /// Share of the asset's sleeve to hold, 0…maxWeight.
        public var weight: Double
        public var volatility: Double
        public var close: Double
        public var closeLine: Double
        /// Close against the close line, as a fraction.
        public var stretch: Double
        /// Open time of the day the trend state last changed.
        public var since: TimeInterval?
    }

    /// Realized yearly volatility of daily log returns over `window` days, per bar.
    public static func volatility(_ closes: [Double], window: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: closes.count)
        guard window > 1, closes.count > window else { return out }
        var returns = [Double](repeating: .nan, count: closes.count)
        for i in 1..<closes.count where closes[i] > 0 && closes[i - 1] > 0 {
            returns[i] = log(closes[i] / closes[i - 1])
        }
        for i in window..<closes.count {
            let slice = returns[(i - window + 1)...i]
            guard slice.allSatisfy(\.isFinite) else { continue }
            let mean = slice.reduce(0, +) / Double(window)
            let variance = slice.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(window - 1)
            out[i] = (variance * 365).squareRoot()
        }
        return out
    }

    /// Target position of one asset at each daily bar (decided at its close).
    public static func positions(_ candles: [Candle], settings: AllocationSettings = AllocationSettings()) -> [Position?] {
        guard !candles.isEmpty else { return [] }
        let trend = TrendBands(candles, settings: settings.trend)
        let vol = volatility(candles.map(\.close), window: settings.volatilityWindow)
        var since: TimeInterval?
        var previous: Bool?
        return candles.indices.map { i in
            guard i >= settings.trend.warmUpBars, trend.closeLine[i].isFinite, vol[i].isFinite, vol[i] > 0 else {
                return nil
            }
            let inTrend = trend.isLong(at: i, candles: candles)
            if inTrend != previous { since = candles[i].time }
            previous = inTrend
            let weight = inTrend ? min(settings.maxWeight, settings.volatilityTarget / vol[i]) : 0
            return Position(time: candles[i].time, inTrend: inTrend, weight: weight, volatility: vol[i],
                            close: candles[i].close, closeLine: trend.closeLine[i], stretch: trend.stretch[i],
                            since: since)
        }
    }

    /// A replay of the portfolio over aligned daily history.
    public struct Backtest: Sendable {
        /// Open times of the days, and the portfolio's value at each close (1 at the start).
        public var times: [TimeInterval]
        public var equity: [Double]
        /// The same assets held in equal parts all along, for comparison.
        public var benchmark: [Double]
        /// Average share of the capital invested.
        public var exposure: Double
    }

    /// Replays the portfolio over the days every asset has, from `start`. A position decided at a
    /// close is held over the next day; changing it costs `fee` of the amount traded.
    public static func backtest(_ assets: [[Candle]], settings: AllocationSettings = AllocationSettings(),
                                from start: TimeInterval = 0, fee: Double = 0.0007) -> Backtest {
        guard !assets.isEmpty else { return Backtest(times: [], equity: [], benchmark: [], exposure: 0) }
        let positions = assets.map { positions($0, settings: settings) }
        let byTime = assets.map { candles in Dictionary(candles.enumerated().map { ($1.time, $0) }, uniquingKeysWith: { a, _ in a }) }
        let common = assets[0].map(\.time).filter { t in t >= start && byTime.allSatisfy { $0[t] != nil } }
        var times: [TimeInterval] = []
        var equity: [Double] = []
        var benchmark: [Double] = []
        var value = 1.0
        var held = 1.0
        var weights = [Double](repeating: 0, count: assets.count)
        var invested = 0.0
        var started = false
        for (k, t) in common.enumerated() {
            let index = byTime.map { $0[t]! }
            if started, k > 0 {
                let previous = byTime.map { $0[common[k - 1]]! }
                var day = 0.0
                var market = 0.0
                for a in assets.indices {
                    let r = assets[a][index[a]].close / assets[a][previous[a]].close - 1
                    day += weights[a] * r
                    market += r
                }
                value *= 1 + day / Double(assets.count)
                held *= 1 + market / Double(assets.count)
            }
            // Recorded from the first day every asset has a position.
            if !started {
                guard assets.indices.allSatisfy({ positions[$0][index[$0]] != nil }) else { continue }
                started = true
            }
            // Today's close decides tomorrow.
            let next = assets.indices.map { a in positions[a][index[a]]?.weight ?? 0 }
            let traded = zip(next, weights).reduce(0) { $0 + abs($1.0 - $1.1) }
            value *= 1 - fee * traded / Double(assets.count)
            weights = next
            invested += next.reduce(0, +) / Double(assets.count)
            times.append(t)
            equity.append(value)
            benchmark.append(held)
        }
        return Backtest(times: times, equity: equity, benchmark: benchmark,
                        exposure: times.isEmpty ? 0 : invested / Double(times.count))
    }

    /// Return, yearly growth and worst drawdown of a value series between two indices.
    public struct Performance: Equatable, Sendable {
        public var totalReturn: Double
        public var yearly: Double
        public var maxDrawdown: Double
    }

    public static func performance(_ values: [Double], times: [TimeInterval], from a: Int, to b: Int) -> Performance? {
        guard a >= 0, b < values.count, b > a, values[a] > 0 else { return nil }
        var peak = values[a]
        var worst = 0.0
        for v in values[a...b] {
            peak = max(peak, v)
            worst = min(worst, v / peak - 1)
        }
        let total = values[b] / values[a] - 1
        let years = (times[b] - times[a]) / (365.25 * 86_400)
        let yearly = years > 0 && values[b] > 0 ? pow(values[b] / values[a], 1 / years) - 1 : 0
        return Performance(totalReturn: total, yearly: yearly, maxDrawdown: worst)
    }
}
