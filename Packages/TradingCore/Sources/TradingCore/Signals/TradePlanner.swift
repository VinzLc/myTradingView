import Foundation

/// What followed a signal, bar after bar, in Trend units of the signal bar and from its
/// close (positive = in the trade's favor). Past signals are replayed from these paths.
public struct SignalPath: Codable, Hashable, Sendable, Identifiable {
    public var symbol: String
    public var side: TradeSignal.Side
    public var level: Int
    public var barTime: TimeInterval
    public var entry: Double
    public var unit: Double
    /// Distance to the opposite liquidity target, in units, when one was ahead.
    public var target: Double?
    /// For each bar after the signal: furthest point in favor, furthest against, close.
    public var favorable: [Double]
    public var adverse: [Double]
    public var close: [Double]

    public var id: String { "\(symbol)|\(side.rawValue)|\(Int(barTime))" }
    public var bars: Int { close.count }

    public init(symbol: String, side: TradeSignal.Side, level: Int, barTime: TimeInterval, entry: Double, unit: Double,
                target: Double?, favorable: [Double], adverse: [Double], close: [Double]) {
        self.symbol = symbol
        self.side = side
        self.level = level
        self.barTime = barTime
        self.entry = entry
        self.unit = unit
        self.target = target
        self.favorable = favorable
        self.adverse = adverse
        self.close = close
    }

    /// Path of `signal` over the bars that followed it; nil without a Trend unit.
    public init?(signal: TradeSignal, symbol: String, unit: Double, after bars: ArraySlice<Candle>) {
        let entry = signal.price
        guard unit.isFinite, unit > 0, entry > 0 else { return nil }
        let isLong = signal.side == .long
        self.init(symbol: symbol, side: signal.side, level: signal.level, barTime: signal.barTime, entry: entry, unit: unit,
                  target: signal.targetPrice.flatMap { price in
                      let distance = (isLong ? price - entry : entry - price) / unit
                      return distance > 0 ? distance : nil
                  },
                  favorable: bars.map { ((isLong ? $0.high - entry : entry - $0.low) / unit) },
                  adverse: bars.map { ((isLong ? entry - $0.low : $0.high - entry) / unit) },
                  close: bars.map { ((isLong ? $0.close - entry : entry - $0.close) / unit) })
    }
}

/// How a position ended.
public struct TradeOutcome: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case target, liquidated, expired
    }

    public var kind: Kind
    /// Result on the deposit (−1 = all of it lost).
    public var returnOnDeposit: Double
    /// Bars after the entry when it ended.
    public var bars: Int
    /// Price move at the exit, as a share of the entry, positive in the trade's favor.
    public var move: Double

    public init(kind: Kind, returnOnDeposit: Double, bars: Int, move: Double) {
        self.kind = kind
        self.returnOnDeposit = returnOnDeposit
        self.bars = bars
        self.move = move
    }
}

public enum TradeSimulator {
    /// Plays a position over the bars after its entry: take profit at `target`, liquidation,
    /// or exit at the close of bar `horizon`. Moves are shares of the entry (positive in the
    /// trade's favor), multiplied by `scale`. A bar reaching both the TP and the liquidation
    /// counts as a liquidation (the order inside a bar is unknown). Nil while still running.
    public static func play(favorable: [Double], adverse: [Double], close: [Double], scale: Double = 1, target: Double,
                            side: TradeSignal.Side, leverage: Double, market: PerpMarket,
                            horizon: Int, barHours: Double) -> TradeOutcome? {
        let count = min(horizon, favorable.count, adverse.count, close.count)
        for j in 0..<max(0, count) {
            let hours = Double(j + 1) * barHours
            let liquidation = market.liquidationDistance(side: side, leverage: leverage, hours: hours)
            if adverse[j] * scale >= liquidation {
                return TradeOutcome(kind: .liquidated, returnOnDeposit: market.liquidationReturn(side: side, leverage: leverage),
                                    bars: j + 1, move: -liquidation)
            }
            if favorable[j] * scale >= target {
                return TradeOutcome(kind: .target, returnOnDeposit: market.returnOnDeposit(move: target, leverage: leverage, hours: hours),
                                    bars: j + 1, move: target)
            }
        }
        guard horizon > 0, count >= horizon else { return nil }
        let move = close[count - 1] * scale
        return TradeOutcome(kind: .expired,
                            returnOnDeposit: market.returnOnDeposit(move: move, leverage: leverage, hours: Double(count) * barHours),
                            bars: count, move: move)
    }

    /// Same, from the bars that followed an entry at `entry`, with the TP at `targetPrice`.
    public static func play(entry: Double, side: TradeSignal.Side, after bars: ArraySlice<Candle>, targetPrice: Double,
                            leverage: Double, market: PerpMarket, horizon: Int, barHours: Double) -> TradeOutcome? {
        guard entry > 0 else { return nil }
        let isLong = side == .long
        return play(favorable: bars.map { (isLong ? $0.high - entry : entry - $0.low) / entry },
                    adverse: bars.map { (isLong ? entry - $0.low : $0.high - entry) / entry },
                    close: bars.map { (isLong ? $0.close - entry : entry - $0.close) / entry },
                    target: (isLong ? targetPrice - entry : entry - targetPrice) / entry,
                    side: side, leverage: leverage, market: market, horizon: horizon, barHours: barHours)
    }
}

/// What a plan did on past signals.
public struct PlanStats: Hashable, Sendable {
    public var count = 0
    public var targets = 0
    public var liquidations = 0
    public var expiries = 0
    /// Sum of the results on the deposit, and of their squares.
    public var totalReturn = 0.0
    public var totalSquares = 0.0

    public init() {}

    public mutating func add(_ outcome: TradeOutcome) {
        count += 1
        totalReturn += outcome.returnOnDeposit
        totalSquares += outcome.returnOnDeposit * outcome.returnOnDeposit
        switch outcome.kind {
        case .target: targets += 1
        case .liquidated: liquidations += 1
        case .expired: expiries += 1
        }
    }

    /// Average result per trade, on the deposit.
    public var averageReturn: Double { count > 0 ? totalReturn / Double(count) : 0 }
    public var targetRate: Double { count > 0 ? Double(targets) / Double(count) : 0 }
    public var liquidationRate: Double { count > 0 ? Double(liquidations) / Double(count) : 0 }
    public var expiryRate: Double { count > 0 ? Double(expiries) / Double(count) : 0 }

    /// Average result minus two standard errors: still positive when the gain is unlikely
    /// to be luck.
    public var cautiousReturn: Double {
        guard count > 1 else { return averageReturn }
        let n = Double(count)
        let variance = max(0, (totalSquares - totalReturn * totalReturn / n) / (n - 1))
        return averageReturn - 2 * (variance / n).squareRoot()
    }
}

/// A position to take on a signal: TP, leverage and liquidation, with what the same plan
/// did on the past signals (see `TradePlanner`).
public struct TradePlan: Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable {
        /// The best plan made money on the past signals, by more than luck would explain,
        /// on the older and on the newer ones.
        case edge
        /// No plan made money on them clearly enough.
        case noEdge
        /// Too few past signals to judge.
        case tooFewSignals
    }

    public struct Choice: Hashable, Sendable {
        public var leverage: Double
        /// TP distance in Trend units; nil for the liquidity target.
        public var targetUnits: Double?
        public var targetPrice: Double
        public var liquidationPrice: Double
        /// Moves from the entry as shares of it: to the TP (positive), to the liquidation (negative).
        public var targetMove: Double
        public var liquidationMove: Double
        /// Result on the deposit at the TP (fees for half the plan's duration included) and when liquidated.
        public var returnAtTarget: Double
        public var returnIfLiquidated: Double
        /// What this choice did on the past signals.
        public var stats: PlanStats
    }

    public var side: TradeSignal.Side
    public var entry: Double
    public var unit: Double
    public var market: PerpMarket
    /// Bars after which the position is closed if nothing happened.
    public var horizon: Int
    public var barSeconds: TimeInterval
    /// Past signals the plan was measured on.
    public var sampleCount: Int
    /// Highest leverage that liquidated at most 5 % of the past signals before their exit.
    public var safeLeverage: Double
    /// Leverage of the best plan on the past signals; nil when none clearly made money.
    public var recommendedLeverage: Double?
    public var verdict: Verdict
    public var chosen: Choice
    /// Leverage choices at the chosen TP, and TP choices at the chosen leverage.
    public var leverages: [Choice]
    public var targets: [Choice]
    /// TP on the opposite liquidation cluster, measured on the past signals that had one.
    public var liquidityTarget: Choice?
}

/// Builds the plan of a signal by replaying the same position on past signals.
///
/// Past moves are measured in Trend units and scaled to the signal's own unit, so that
/// BTC, SOL and JUP share their history and a calm market asks for a closer TP than a
/// wild one. Each replayed trade ends at the TP, at the liquidation (Jupiter's rules,
/// counted first when a bar reaches both) or at the close of the plan's last bar.
/// - Safe leverage: the highest that liquidated at most 5 % of the past signals.
/// - Recommended leverage and TP: the pair, up to the safe leverage, with the best
///   average result per trade, when it is positive over at least 50 signals even after
///   taking two standard errors off, and positive on the older and on the newer half of
///   them (the best of many pairs often looks good by luck).
public enum TradePlanner {
    public static let targetChoices: [Double] = [0.5, 0.75, 1, 1.5, 2, 3]
    public static let leverageLadder: [Double] = [2, 3, 5, 7, 10, 15, 20, 25, 30, 40, 50, 75, 100]
    public static let liquidationTolerance = 0.05
    public static let minimumSamples = 50
    /// Leverage of a plan without an edge, unless the user picked one.
    public static let defaultLeverage = 10.0

    public static func plan(side: TradeSignal.Side, entry: Double, unit: Double, liquidityTarget: Double?,
                            market: PerpMarket, history: [SignalPath], horizon: Int, barSeconds: TimeInterval,
                            leverage: Double? = nil, targetUnits: Double? = nil) -> TradePlan? {
        guard entry > 0, unit.isFinite, unit > 0, horizon > 0, barSeconds > 0 else { return nil }
        let paths = history.filter { $0.bars >= horizon && $0.unit > 0 }.sorted { $0.barTime < $1.barTime }
        let scale = unit / entry
        let barHours = barSeconds / 3_600
        let ladder = leverageLadder.filter { $0 <= market.maxLeverage }
        guard let lowest = ladder.first else { return nil }

        func measure(leverage: Double, on subset: ArraySlice<SignalPath>? = nil, target: (SignalPath) -> Double?) -> PlanStats {
            var stats = PlanStats()
            for path in subset ?? paths[...] {
                guard let units = target(path),
                      let outcome = TradeSimulator.play(favorable: path.favorable, adverse: path.adverse, close: path.close,
                                                        scale: scale, target: units * scale, side: side, leverage: leverage,
                                                        market: market, horizon: horizon, barHours: barHours) else { continue }
                stats.add(outcome)
            }
            return stats
        }
        func choice(leverage: Double, targetUnits: Double?, targetMove: Double, stats: PlanStats) -> TradePlan.Choice {
            let liquidation = market.liquidationDistance(side: side, leverage: leverage)
            let sign: Double = side == .long ? 1 : -1
            return TradePlan.Choice(
                leverage: leverage, targetUnits: targetUnits,
                targetPrice: entry * (1 + sign * targetMove), liquidationPrice: entry * (1 - sign * liquidation),
                targetMove: targetMove, liquidationMove: -liquidation,
                returnAtTarget: market.returnOnDeposit(move: targetMove, leverage: leverage, hours: Double(horizon) * barHours / 2),
                returnIfLiquidated: market.liquidationReturn(side: side, leverage: leverage), stats: stats)
        }
        func unitsChoice(_ units: Double, leverage: Double) -> TradePlan.Choice {
            choice(leverage: leverage, targetUnits: units, targetMove: units * scale,
                   stats: measure(leverage: leverage) { _ in units })
        }

        // Leverage that past signals survived: held to the exit, without a TP.
        let safe: Double
        if paths.isEmpty {
            safe = min(defaultLeverage, ladder.last ?? lowest)
        } else {
            safe = ladder.last { measure(leverage: $0) { _ in .infinity }.liquidationRate <= liquidationTolerance } ?? lowest
        }
        // Best pair up to the safe leverage.
        var best: (leverage: Double, units: Double, stats: PlanStats)?
        for candidate in ladder where candidate <= safe {
            for units in targetChoices {
                let stats = measure(leverage: candidate) { _ in units }
                if best == nil || stats.averageReturn > best!.stats.averageReturn {
                    best = (candidate, units, stats)
                }
            }
        }
        let verdict: TradePlan.Verdict
        if paths.count < minimumSamples {
            verdict = .tooFewSignals
        } else if let best, best.stats.cautiousReturn > 0 {
            // It must also have worked on the older and on the newer half of the history.
            let middle = paths.count / 2
            let halves = [paths[..<middle], paths[middle...]].map { half in
                measure(leverage: best.leverage, on: half) { _ in best.units }.averageReturn
            }
            verdict = halves.allSatisfy { $0 > 0 } ? .edge : .noEdge
        } else {
            verdict = .noEdge
        }
        let recommended = verdict == .edge ? best?.leverage : nil

        let chosenLeverage = min(max(leverage ?? recommended ?? min(defaultLeverage, safe), 1.1), market.maxLeverage)
        let targets = targetChoices.map { unitsChoice($0, leverage: chosenLeverage) }
        let chosenUnits: Double
        if let targetUnits {
            chosenUnits = targetUnits
        } else if let best, best.leverage == chosenLeverage {
            chosenUnits = best.units
        } else {
            // Best TP at this leverage; on a tie, the one reached most often.
            chosenUnits = targets.max {
                ($0.stats.averageReturn, $0.stats.targetRate) < ($1.stats.averageReturn, $1.stats.targetRate)
            }?.targetUnits ?? 1
        }
        let chosen = targets.first { $0.targetUnits == chosenUnits } ?? unitsChoice(chosenUnits, leverage: chosenLeverage)
        let leverages = ladder.map { $0 == chosenLeverage ? chosen : unitsChoice(chosenUnits, leverage: $0) }

        var liquidity: TradePlan.Choice?
        if let price = liquidityTarget {
            let move = (side == .long ? price - entry : entry - price) / entry
            if move > 0 {
                liquidity = choice(leverage: chosenLeverage, targetUnits: nil, targetMove: move,
                                   stats: measure(leverage: chosenLeverage) { $0.target })
                liquidity?.targetPrice = price
            }
        }
        return TradePlan(side: side, entry: entry, unit: unit, market: market, horizon: horizon, barSeconds: barSeconds,
                         sampleCount: paths.count, safeLeverage: safe, recommendedLeverage: recommended, verdict: verdict,
                         chosen: chosen, leverages: leverages, targets: targets, liquidityTarget: liquidity)
    }
}
