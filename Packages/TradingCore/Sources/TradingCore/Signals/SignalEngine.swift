import Foundation

/// A potential entry found by `SignalEngine` on a closed bar.
///
/// LONG: the bar's low reached a deep lower Trend zone, estimated long liquidations
/// were swept there, and short liquidations wait above as a target. SHORT mirrors it.
public struct TradeSignal: Codable, Hashable, Sendable {
    public enum Side: String, Codable, Sendable {
        case long, short
    }

    public var side: Side
    /// Strength, from 1 (weak) to 5 (every condition met, strongly).
    public var level: Int
    /// Start time of the signal bar.
    public var barTime: TimeInterval
    /// Close of the signal bar.
    public var price: Double
    /// Deepest Trend zone reached by the wick (−4…−2 for a long, +2…+4 for a short).
    public var zone: Int
    /// Liquidations of the signal's side swept by the bar (USD), relative to a typical sweep.
    public var swept: Double
    public var sweepRatio: Double
    /// The wick was rejected: the bar closed back away from its extreme.
    public var rejection: Bool
    /// Opposite liquidations within reach of the close (USD), relative to a typical amount,
    /// and the price of their biggest concentration.
    public var target: Double
    public var targetRatio: Double
    public var targetPrice: Double?
    /// Trend unit (distance between two bands) at the signal bar, which scales its trade plan.
    /// Nil for signals recorded before it was kept.
    public var unit: Double?

    public init(side: Side, level: Int, barTime: TimeInterval, price: Double, zone: Int, swept: Double,
                sweepRatio: Double, rejection: Bool, target: Double, targetRatio: Double, targetPrice: Double?,
                unit: Double? = nil) {
        self.side = side
        self.level = level
        self.barTime = barTime
        self.price = price
        self.zone = zone
        self.swept = swept
        self.sweepRatio = sweepRatio
        self.rejection = rejection
        self.target = target
        self.targetRatio = targetRatio
        self.targetPrice = targetPrice
        self.unit = unit
    }
}

/// Thresholds of the scoring (see `SignalEngine`).
public struct SignalSettings: Codable, Hashable, Sendable {
    /// Trend zone the wick must reach (2 = the ±2 band); one zone deeper scores more.
    public var minZone = 2
    /// Swept liquidations, as a share of a typical sweep, for 1 and 2 points.
    public var sweepRatio = 0.5
    public var strongSweepRatio = 1.0
    /// Share of the bar's range taken by the rejection wick.
    public var rejectionWick = 0.4
    /// How far to look for the opposite liquidations, in Trend units from the close.
    public var targetReach = 4.0
    /// Opposite liquidations within reach, as a share of a typical amount, for the point.
    public var targetRatio = 1.0
    /// Bars over which a sweep must be the biggest to count as a climax (2 points).
    public var climaxLookback = 16
    /// Without a rejection wick, the level stays at or below this.
    public var levelWithoutRejection = 2
    /// Riding the band: closes beyond the zone in `ridingLookback` bars before the signal
    /// from which a strong trend costs a point.
    public var ridingLookback = 8
    public var ridingCloses = 5

    public init() {}
}

/// Liquidity seen by each bar of a chart, from a liquidation heatmap.
public struct BarLiquidity: Sendable {
    /// Liquidations swept during each bar.
    public var sweptLongs: [Double]
    public var sweptShorts: [Double]
    /// Pending shorts above and longs below each bar's close, within reach.
    public var pendingAbove: [Double]
    public var pendingBelow: [Double]
    /// Price of the biggest pending concentration within reach, above and below.
    public var targetAbove: [Double?]
    public var targetBelow: [Double?]
    /// Whether the heatmap covers the bar.
    public var covered: [Bool]
    /// Typical amounts over the window: 90th percentile of the sweeps, median of the pending.
    public var sweepReference: Double
    public var pendingReference: Double
}

public extension LiquidationHeatmap {
    /// What each bar of `candles` swept, and what waits within `reach` Trend units
    /// (`unit`, one value per bar) of its close, at the end of the bar.
    func barLiquidity(candles: [Candle], barSeconds: TimeInterval, unit: [Double], reach: Double) -> BarLiquidity {
        let count = candles.count
        var result = BarLiquidity(sweptLongs: Array(repeating: 0, count: count), sweptShorts: Array(repeating: 0, count: count),
                                  pendingAbove: Array(repeating: 0, count: count), pendingBelow: Array(repeating: 0, count: count),
                                  targetAbove: Array(repeating: nil, count: count), targetBelow: Array(repeating: nil, count: count),
                                  covered: Array(repeating: false, count: count), sweepReference: 0, pendingReference: 0)
        guard count > 0, columns > 0 else { return result }
        // Columns falling in each bar (both are sorted by time).
        var lastColumn = [Int?](repeating: nil, count: count)
        var bar = 0
        for column in 0..<columns {
            let time = times[column]
            while bar < count {
                let end = bar + 1 < count ? candles[bar + 1].time : candles[bar].time + barSeconds
                if time < end { break }
                bar += 1
            }
            guard bar < count else { break }
            guard time >= candles[bar].time else { continue }
            result.sweptLongs[bar] += Double(sweptLongs[column])
            result.sweptShorts[bar] += Double(sweptShorts[column])
            lastColumn[bar] = column
        }
        for i in 0..<count {
            guard let column = lastColumn[i] else { continue }
            result.covered[i] = true
            let close = candles[i].close
            guard i < unit.count, unit[i].isFinite, unit[i] > 0 else { continue }
            let distance = reach * unit[i]
            (result.pendingAbove[i], result.targetAbove[i]) = pending(shortValues, column: column, from: close, to: close + distance)
            (result.pendingBelow[i], result.targetBelow[i]) = pending(longValues, column: column, from: close - distance, to: close)
        }
        let sweeps = (result.sweptLongs + result.sweptShorts).filter { $0 > 0 }.sorted()
        if !sweeps.isEmpty {
            result.sweepReference = sweeps[min(sweeps.count - 1, Int(Double(sweeps.count) * 0.9))]
        }
        let pendings = zip(result.pendingAbove + result.pendingBelow, result.covered + result.covered)
            .compactMap { value, covered in covered && value > 0 ? value : nil }
            .sorted()
        if !pendings.isEmpty {
            result.pendingReference = pendings[pendings.count / 2]
        }
        return result
    }

    /// Sum of one side's pending liquidations between two prices after `column`,
    /// and the price of the biggest bin among them.
    private func pending(_ values: [Float], column: Int, from low: Double, to high: Double) -> (Double, Double?) {
        guard high > low, binSize > 0 else { return (0, nil) }
        let first = max(0, Int(((low - priceMin) / binSize).rounded(.down)))
        let last = min(bins - 1, Int(((high - priceMin) / binSize).rounded(.down)))
        guard first <= last else { return (0, nil) }
        var total = 0.0
        var biggest: (bin: Int, value: Float)?
        for bin in first...last {
            let value = values[column * bins + bin]
            total += Double(value)
            if value > 0, value > (biggest?.value ?? 0) { biggest = (bin, value) }
        }
        return (total, biggest.map { price(ofBin: $0.bin) })
    }
}

/// Scores closed bars for potential long / short entries: a sniper looks for the
/// rejection that follows a liquidation sweep into a deep Trend zone.
///
/// Points, LONG side (SHORT mirrors it):
/// - Trend zone: the low reached zone −2 → 1 point, −3 → 2 points, −4 → 3 points.
/// - Liquidations swept (by this bar or the previous one): ≥ half a typical sweep
///   (90th percentile of the window) → 1 point; a climax — at least a typical sweep,
///   and the biggest of the last 16 bars → 2 points.
/// - Rejection: lower wick ≥ 40 % of the range and close in the upper half → 1 point.
/// - Target: short liquidations within 4 Trend units above ≥ the typical amount → 1 point.
/// - Riding the band: 5 of the 8 previous closes already in the zone (strong trend) → −1 point.
///
/// A signal needs the zone and at least one liquidity point (swept or target).
/// Level = points − 1, from 1 to 5. The color leads: zone ±2 gives at most level 3,
/// ±3 at most 4, only ±4 reaches 5; and at most 2 without a rejection wick. In a run
/// of signals on the same side, a bar only signals when its level goes up.
public enum SignalEngine {
    /// Signal of bar `i`, or nil. Looks back at the bars before it.
    public static func evaluate(at i: Int, candles: [Candle], mean: [Double], unit: [Double], liquidity: BarLiquidity,
                                settings: SignalSettings = SignalSettings()) -> TradeSignal? {
        guard candles.indices.contains(i), i < mean.count, i < unit.count, i < liquidity.covered.count else { return nil }
        let bar = candles[i]
        guard mean[i].isFinite, unit[i].isFinite, unit[i] > 0, liquidity.covered[i], bar.high > bar.low else { return nil }
        let candidates = [TradeSignal.Side.long, .short].compactMap { side in
            score(side, at: i, candles: candles, mean: mean, unit: unit, liquidity: liquidity, settings: settings)
        }
        guard let best = candidates.max(by: { $0.points < $1.points }) else { return nil }
        // A bar that qualifies both ways equally says nothing.
        if candidates.count == 2, candidates[0].points == candidates[1].points { return nil }
        return best.signal
    }

    /// Signals of every bar (pass closed bars only), aligned with `mean` and `unit`.
    /// Within a run (same side, at most one bar apart), only rising levels are kept.
    public static func evaluateAll(_ candles: [Candle], mean: [Double], unit: [Double], liquidity: BarLiquidity,
                                   settings: SignalSettings = SignalSettings()) -> [TradeSignal] {
        var result: [TradeSignal] = []
        var run: (side: TradeSignal.Side, index: Int, level: Int)?
        for i in candles.indices {
            guard let signal = evaluate(at: i, candles: candles, mean: mean, unit: unit, liquidity: liquidity, settings: settings) else {
                continue
            }
            if let current = run, current.side == signal.side, i - current.index <= 2 {
                run = (signal.side, i, max(current.level, signal.level))
                if signal.level <= current.level { continue }
            } else {
                run = (signal.side, i, signal.level)
            }
            result.append(signal)
        }
        return result
    }

    private static func score(_ side: TradeSignal.Side, at i: Int, candles: [Candle], mean: [Double], unit: [Double],
                              liquidity: BarLiquidity, settings: SignalSettings) -> (points: Int, signal: TradeSignal)? {
        let isLong = side == .long
        let bar = candles[i]
        let range = bar.high - bar.low
        // Zone reached by the wick.
        let zone = Trend.level(of: isLong ? bar.low : bar.high, mean: mean[i], unit: unit[i])
        let depth = isLong ? -zone : zone
        let zonePoints = min(3, max(0, depth - settings.minZone + 1))
        guard zonePoints > 0 else { return nil }
        // Liquidations swept on that side, by this bar or the one before (the cascade).
        let sweeps = isLong ? liquidity.sweptLongs : liquidity.sweptShorts
        let swept = max(sweeps[i], i > 0 ? sweeps[i - 1] : 0)
        let sweepRatio = liquidity.sweepReference > 0 ? swept / liquidity.sweepReference : 0
        let window = sweeps[max(0, i - settings.climaxLookback + 1)...i]
        let isClimax = sweepRatio >= settings.strongSweepRatio && swept >= (window.max() ?? 0)
        let sweepPoints = isClimax ? 2 : (sweepRatio >= settings.sweepRatio ? 1 : 0)
        // Rejection of the extreme.
        let wick = isLong ? min(bar.open, bar.close) - bar.low : bar.high - max(bar.open, bar.close)
        let closeAway = isLong ? (bar.close - bar.low) / range : (bar.high - bar.close) / range
        let rejection = wick / range >= settings.rejectionWick && closeAway >= 0.5
        // Opposite liquidations within reach: where the price could be pulled to.
        let target = isLong ? liquidity.pendingAbove[i] : liquidity.pendingBelow[i]
        let targetRatio = liquidity.pendingReference > 0 ? target / liquidity.pendingReference : 0
        let targetPoints = targetRatio >= settings.targetRatio ? 1 : 0
        guard sweepPoints + targetPoints > 0 else { return nil }
        // Riding the band: closes already deep in the zone, bar after bar.
        let previous = max(0, i - settings.ridingLookback)..<i
        let riding = previous.filter { j in
            guard mean[j].isFinite, unit[j].isFinite, unit[j] > 0 else { return false }
            let level = Trend.level(of: candles[j].close, mean: mean[j], unit: unit[j])
            return (isLong ? -level : level) >= settings.minZone
        }.count >= settings.ridingCloses

        let points = zonePoints + sweepPoints + (rejection ? 1 : 0) + targetPoints - (riding ? 1 : 0)
        guard points >= 2 else { return nil }
        var level = min(5, points - 1, zonePoints + 2)
        if !rejection { level = min(level, settings.levelWithoutRejection) }
        let signal = TradeSignal(side: side, level: level, barTime: bar.time, price: bar.close,
                                 zone: zone, swept: swept, sweepRatio: sweepRatio, rejection: rejection,
                                 target: target, targetRatio: targetRatio,
                                 targetPrice: isLong ? liquidity.targetAbove[i] : liquidity.targetBelow[i],
                                 unit: unit[i])
        return (points, signal)
    }
}
