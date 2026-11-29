import Foundation
import Observation
import TradingCore

/// The trade plan given with a signal, as it was when the signal came.
struct PlanSnapshot: Codable, Hashable {
    var leverage: Double
    var targetPrice: Double
    var liquidationPrice: Double

    init(_ plan: TradePlan) {
        leverage = plan.chosen.leverage
        targetPrice = plan.chosen.targetPrice
        liquidationPrice = plan.chosen.liquidationPrice
    }
}

/// A signal found on a watched symbol, kept in the journal with what followed it.
struct SignalRecord: Codable, Hashable, Identifiable {
    var instrumentID: String
    var symbol: String
    var timeframe: Timeframe
    var signal: TradeSignal
    var foundAt: Date
    /// Best and worst move since the signal, in % in the signal's direction
    /// (positive = in favor), over the bars followed so far.
    var bestMove: Double?
    var worstMove: Double?
    var barsFollowed = 0
    /// Plan given with the signal, and how it ended (nil while it runs).
    var plan: PlanSnapshot?
    var outcome: TradeOutcome?
    /// Whether the signal was notified: the end of its plan is then notified too.
    var notified = false

    var id: String { "\(instrumentID)|\(timeframe.label)|\(signal.side.rawValue)|\(Int(signal.barTime))" }
}

extension SignalRecord {
    /// Journals saved before the plans existed lack their fields.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instrumentID = try container.decode(String.self, forKey: .instrumentID)
        symbol = try container.decode(String.self, forKey: .symbol)
        timeframe = try container.decode(Timeframe.self, forKey: .timeframe)
        signal = try container.decode(TradeSignal.self, forKey: .signal)
        foundAt = try container.decode(Date.self, forKey: .foundAt)
        bestMove = try container.decodeIfPresent(Double.self, forKey: .bestMove)
        worstMove = try container.decodeIfPresent(Double.self, forKey: .worstMove)
        barsFollowed = try container.decodeIfPresent(Int.self, forKey: .barsFollowed) ?? 0
        plan = try container.decodeIfPresent(PlanSnapshot.self, forKey: .plan)
        outcome = try container.decodeIfPresent(TradeOutcome.self, forKey: .outcome)
        notified = try container.decodeIfPresent(Bool.self, forKey: .notified) ?? false
    }
}

/// Watches BTC, SOL and JUP for sniper entries (see `SignalEngine`): each symbol gets
/// a live candle feed on the signal timeframe and its own liquidation heatmap, and
/// every closed bar is scored. New signals go to the journal with a Jupiter trade plan
/// (see `TradePlanner`), measured on what followed the signals of the last 30 days,
/// and are notified from the chosen level; the end of their plan is followed too.
@MainActor
@Observable
final class SignalCenter {
    static let instruments: [Instrument] = [
        Instrument(symbol: "BTCUSDT", name: "Bitcoin / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "SOLUSDT", name: "Solana / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "JUPUSDT", name: "Jupiter / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
    ]
    /// Bars after a signal over which its outcome is measured, and its plan lasts.
    nonisolated static let followedBars = 8
    static let neverNotify = 6
    static let storageKey = "signals.journal.v1"
    /// Leverages offered for the plans.
    static let leverageChoices: [Double] = [2, 3, 5, 7, 10, 15, 20, 25, 30, 40, 50]

    struct SymbolState: Equatable {
        /// Signals of the analyzed window, oldest first.
        var signals: [TradeSignal] = []
        /// Trend zone of the last price.
        var zone: Int?
        var isReady = false
        var problem: String?
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            restart()
        }
    }
    var timeframe: Timeframe {
        didSet {
            guard timeframe != oldValue else { return }
            UserDefaults.standard.set(timeframe.label, forKey: Keys.timeframe)
            restart()
        }
    }
    /// Notifications for signals of this level and above (`neverNotify` = none).
    var notifyFromLevel: Int {
        didSet { UserDefaults.standard.set(notifyFromLevel, forKey: Keys.notifyFrom) }
    }
    /// Leverage of the plans; nil follows the history (x10 when it shows no edge).
    var preferredLeverage: Double? {
        didSet { UserDefaults.standard.set(preferredLeverage ?? 0, forKey: Keys.leverage) }
    }
    /// Notifies how the plan of a notified signal ends: TP, liquidation or last bar.
    var followsPlans: Bool {
        didSet { UserDefaults.standard.set(followsPlans, forKey: Keys.followPlans) }
    }

    /// What followed the signals of one level.
    struct LevelStats: Equatable {
        var count = 0
        var favorable = 0.0
        var adverse = 0.0

        var averageFavorable: Double { count > 0 ? favorable / Double(count) : 0 }
        var averageAdverse: Double { count > 0 ? adverse / Double(count) : 0 }
    }

    private(set) var states: [Instrument.ID: SymbolState] = [:]
    /// Outcomes of the signals of the analyzed window, by level, all symbols together.
    private(set) var levelStats: [Int: LevelStats] = [:]
    private(set) var journal: [SignalRecord] {
        didSet { Persistence.save(journal, forKey: Self.storageKey) }
    }
    /// What followed the analyzed window's signals over a whole plan, all symbols,
    /// oldest first: the history the plans are measured on.
    private(set) var history: [SignalPath] = []

    /// Settings of the chart's Trend indicator, so that signals match what is on screen.
    @ObservationIgnored var trendSettings: () -> TrendSettings = { TrendSettings() }

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var feeds: [Instrument.ID: CandleFeed] = [:]
    @ObservationIgnored private var heatmapTasks: [Instrument.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var candles: [Instrument.ID: [Candle]] = [:]
    @ObservationIgnored private var heatmaps: [Instrument.ID: LiquidationHeatmap] = [:]
    @ObservationIgnored private var statsBySymbol: [Instrument.ID: [Int: LevelStats]] = [:]
    @ObservationIgnored private var pathsBySymbol: [Instrument.ID: [SignalPath]] = [:]
    /// Plans already computed for the current history and settings.
    @ObservationIgnored private var planCache: [String: TradePlan] = [:]
    @ObservationIgnored private var isActive = true

    private enum Keys {
        static let enabled = "signals.enabled"
        static let timeframe = "signals.timeframe"
        static let notifyFrom = "signals.notifyFrom"
        static let leverage = "signals.leverage"
        static let followPlans = "signals.followPlans"
    }

    init(providers: ProviderRegistry, notifier: AlertNotifier) {
        self.providers = providers
        self.notifier = notifier
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        timeframe = Timeframe(label: defaults.string(forKey: Keys.timeframe) ?? "") ?? .m15
        notifyFromLevel = defaults.object(forKey: Keys.notifyFrom) as? Int ?? 3
        let leverage = defaults.double(forKey: Keys.leverage)
        preferredLeverage = leverage > 0 ? leverage : nil
        followsPlans = defaults.object(forKey: Keys.followPlans) as? Bool ?? true
        journal = Persistence.load([SignalRecord].self, forKey: Self.storageKey) ?? []
    }

    static func isWatched(_ instrument: Instrument?) -> Bool {
        guard let instrument else { return false }
        return instruments.contains { $0.id == instrument.id }
    }

    /// Jupiter's market for a watched symbol.
    static func market(for instrumentID: Instrument.ID) -> PerpMarket? {
        guard let instrument = instruments.first(where: { $0.id == instrumentID }) else { return nil }
        let symbol = instrument.symbol.uppercased()
        return PerpMarket.jupiter(asset: symbol.hasSuffix("USDT") ? String(symbol.dropLast(4)) : symbol)
    }

    /// Signals to mark on a chart (only on the signal timeframe).
    func signals(for instrument: Instrument?, timeframe: Timeframe) -> [TradeSignal] {
        guard isEnabled, timeframe == self.timeframe, let instrument else { return [] }
        return states[instrument.id]?.signals ?? []
    }

    /// Last price received for a watched symbol.
    func lastPrice(of instrumentID: Instrument.ID) -> Double? {
        candles[instrumentID]?.last?.close
    }

    // MARK: Plans

    /// Past signals a plan is measured on: those whose plan had ended when `signal` came,
    /// at or above the level from which signals are notified (the ones the user trades),
    /// or of every level when these are too few. Also returns that level.
    func planHistory(for signal: TradeSignal, timeframe: Timeframe) -> (paths: [SignalPath], minLevel: Int) {
        guard timeframe == self.timeframe else { return ([], 1) }
        let end = signal.barTime + timeframe.seconds
        let past = history.filter { $0.barTime + Double(Self.followedBars + 1) * timeframe.seconds <= end }
        let minLevel = notifyFromLevel < Self.neverNotify ? min(signal.level, notifyFromLevel) : 1
        let similar = past.filter { $0.level >= minLevel }
        return similar.count >= TradePlanner.minimumSamples || minLevel == 1 ? (similar, minLevel) : (past, 1)
    }

    /// Jupiter plan of a signal (nil for signals saved before plans, or not on Jupiter).
    func plan(for signal: TradeSignal, instrumentID: Instrument.ID, timeframe: Timeframe,
              leverage: Double? = nil, targetUnits: Double? = nil) -> TradePlan? {
        guard let unit = signal.unit, let market = Self.market(for: instrumentID) else { return nil }
        let leverage = leverage ?? preferredLeverage
        let key = "\(instrumentID)|\(timeframe.label)|\(signal.side.rawValue)|\(signal.barTime)|\(signal.level)|\(signal.price)|\(leverage ?? 0)|\(targetUnits ?? 0)|\(notifyFromLevel)|\(self.timeframe.label)"
        if let cached = planCache[key] { return cached }
        let plan = TradePlanner.plan(side: signal.side, entry: signal.price, unit: unit, liquidityTarget: signal.targetPrice,
                                     market: market, history: planHistory(for: signal, timeframe: timeframe).paths,
                                     horizon: Self.followedBars, barSeconds: timeframe.seconds,
                                     leverage: leverage, targetUnits: targetUnits)
        if planCache.count > 500 { planCache = [:] }
        planCache[key] = plan
        return plan
    }

    /// Levels of the plan of a chart's last signal.
    struct RunningPlan: Equatable {
        var signal: TradeSignal
        var leverage: Double
        var targetPrice: Double
        var liquidationPrice: Double
        /// How it ended, if it did.
        var outcome: TradeOutcome?
    }

    /// The displayed symbol's last signal until its plan's last bar closes, with the plan
    /// as it was given (or as the history gives it, for a signal found before the app ran).
    func runningPlan(for instrument: Instrument?, timeframe: Timeframe) -> RunningPlan? {
        guard let instrument, let signal = signals(for: instrument, timeframe: timeframe).last,
              let bars = candles[instrument.id], let last = bars.last,
              last.time <= signal.barTime + Double(Self.followedBars) * timeframe.seconds else { return nil }
        let record = journal.first {
            $0.instrumentID == instrument.id && $0.timeframe == timeframe
                && $0.signal.barTime == signal.barTime && $0.signal.side == signal.side
        }
        if let record, let given = record.plan {
            return RunningPlan(signal: record.signal, leverage: given.leverage, targetPrice: given.targetPrice,
                               liquidationPrice: given.liquidationPrice, outcome: record.outcome)
        }
        guard let plan = plan(for: signal, instrumentID: instrument.id, timeframe: timeframe),
              let at = Self.index(of: signal.barTime, in: bars) else { return nil }
        var outcome = TradeSimulator.play(entry: signal.price, side: signal.side, after: bars[(at + 1)...],
                                          targetPrice: plan.chosen.targetPrice, leverage: plan.chosen.leverage,
                                          market: plan.market, horizon: Self.followedBars, barHours: timeframe.seconds / 3_600)
        if outcome?.kind == .expired { outcome = nil } // its last bar is still forming
        return RunningPlan(signal: signal, leverage: plan.chosen.leverage, targetPrice: plan.chosen.targetPrice,
                           liquidationPrice: plan.chosen.liquidationPrice, outcome: outcome)
    }

    // MARK: Lifecycle

    func start() {
        restart()
    }

    /// iOS: watch while the app is on screen. The Mac keeps watching in the background.
    func setActive(_ active: Bool) {
        #if os(iOS)
        guard active != isActive else { return }
        isActive = active
        restart()
        #endif
    }

    func clearJournal() {
        journal = []
    }

    private func restart() {
        for feed in feeds.values { feed.stop() }
        for task in heatmapTasks.values { task.cancel() }
        feeds = [:]
        heatmapTasks = [:]
        candles = [:]
        heatmaps = [:]
        states = [:]
        statsBySymbol = [:]
        levelStats = [:]
        pathsBySymbol = [:]
        history = []
        planCache = [:]
        guard isEnabled, isActive else { return }
        if notifyFromLevel < Self.neverNotify { notifier.requestAuthorizationIfNeeded() }
        let window = Self.liquidityWindow(for: timeframe)
        let bars = min(3_000, Int(window.duration / timeframe.seconds) + trendSettings().warmUpBars * 2 + 10)
        for instrument in Self.instruments {
            states[instrument.id] = SymbolState()
            let feed = CandleFeed(instrument: instrument, timeframe: timeframe,
                                  provider: providers.provider(for: instrument.source), bars: bars)
            feed.onUpdate = { [weak self] bars in
                self?.received(bars, for: instrument)
            }
            feeds[instrument.id] = feed
            feed.start()
            heatmapTasks[instrument.id] = refreshHeatmap(of: instrument, window: window)
        }
    }

    /// Open-interest sampling and analysis window for a signal timeframe: as much history
    /// as Binance keeps (30 days), so that plans are measured on many signals.
    static func liquidityWindow(for timeframe: Timeframe) -> (period: Timeframe, duration: TimeInterval) {
        if timeframe.seconds < 900 { return (.m5, 10 * 86_400) }
        return (timeframe.seconds <= 3_600 ? .m15 : .h1, BinanceFuturesProvider.maxHistory)
    }

    // MARK: Data

    private func received(_ bars: [Candle], for instrument: Instrument) {
        let isNewBar = candles[instrument.id]?.last?.time != bars.last?.time
        candles[instrument.id] = bars
        if isNewBar {
            evaluate(instrument)
            return
        }
        if let last = bars.last, var state = states[instrument.id] {
            // Between bars, only the zone of the last price changes.
            let (mean, unit) = trendSettings().bands(Array(bars.suffix(trendSettings().warmUpBars * 3)))
            let zone = mean.last.flatMap { m in unit.last.map { Trend.level(of: last.close, mean: m, unit: $0) } }
            if zone != state.zone {
                state.zone = zone
                states[instrument.id] = state
            }
        }
        // A TP or a liquidation can be reached before the bar closes.
        followPlans(of: instrument, bars: bars)
    }

    /// Rebuilds the heatmap a minute after each open-interest period closes (when Binance
    /// has published it), so that a closed bar is scored about a minute after it closes.
    private func refreshHeatmap(of instrument: Instrument, window: (period: Timeframe, duration: TimeInterval)) -> Task<Void, Never> {
        let futures = providers.futures
        let symbol = instrument.symbol
        return Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                do {
                    let end = Date()
                    let start = end.addingTimeInterval(-window.duration)
                    async let interest = futures.openInterest(symbol: symbol, period: window.period, from: start, to: end)
                    async let bars = futures.candles(symbol: symbol, interval: window.period, from: start, to: end)
                    let (points, futuresBars) = try await (interest, bars)
                    let map = await Task.detached(priority: .utility) {
                        LiquidationHeatmapBuilder.build(candles: futuresBars, openInterest: points,
                                                        period: window.period.seconds, bins: 400)
                    }.value
                    guard let self, !Task.isCancelled else { return }
                    failures = 0
                    self.heatmaps[instrument.id] = map
                    self.states[instrument.id]?.problem = map == nil ? "Pas assez de données de futures" : nil
                    self.evaluate(instrument)
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    failures += 1
                    if self.heatmaps[instrument.id] == nil {
                        self.states[instrument.id]?.problem = "Liquidations indisponibles : \(error.localizedDescription)"
                    }
                }
                let period = window.period.seconds
                let now = Date().timeIntervalSince1970
                let next = ((now / period).rounded(.down) + 1) * period + 60
                let delay = failures > 0 ? min(300, 30 * Double(failures)) : next - now
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    // MARK: Scoring

    private func evaluate(_ instrument: Instrument) {
        guard let bars = candles[instrument.id], bars.count > 2, var state = states[instrument.id] else { return }
        let settings = trendSettings()
        let (mean, unit) = settings.bands(bars)
        let closed = Array(bars.dropLast())
        if let map = heatmaps[instrument.id] {
            let liquidity = map.barLiquidity(candles: closed, barSeconds: timeframe.seconds, unit: unit,
                                             reach: SignalSettings().targetReach)
            state.signals = SignalEngine.evaluateAll(closed, mean: mean, unit: unit, liquidity: liquidity)
            state.isReady = true
            updatePaths(of: instrument, signals: state.signals, closed: closed)
        }
        if let last = bars.last, let m = mean.last, let u = unit.last {
            state.zone = Trend.level(of: last.close, mean: m, unit: u)
        }
        if state != states[instrument.id] { states[instrument.id] = state }
        updateStats(of: instrument, signals: state.signals, closed: closed)
        // A signal on the bar that just closed is news.
        if let newest = closed.last, let signal = state.signals.last, signal.barTime == newest.time {
            record(signal, for: instrument)
        }
        followMoves(of: instrument, bars: bars)
        followPlans(of: instrument, bars: bars)
    }

    /// What followed each signal of the window over a whole plan, for the history.
    private func updatePaths(of instrument: Instrument, signals: [TradeSignal], closed: [Candle]) {
        pathsBySymbol[instrument.id] = signals.compactMap { signal in
            guard let unit = signal.unit, let at = Self.index(of: signal.barTime, in: closed) else { return nil }
            let after = closed[(at + 1)...].prefix(Self.followedBars)
            guard after.count == Self.followedBars else { return nil }
            return SignalPath(signal: signal, symbol: instrument.id, unit: unit, after: after)
        }
        let merged = pathsBySymbol.values.flatMap { $0 }.sorted { $0.barTime < $1.barTime }
        if merged != history {
            history = merged
            planCache = [:]
        }
    }

    private func record(_ signal: TradeSignal, for instrument: Instrument) {
        let plan = plan(for: signal, instrumentID: instrument.id, timeframe: timeframe)
        let notifies = signal.level >= notifyFromLevel
        var record = SignalRecord(instrumentID: instrument.id, symbol: instrument.displaySymbol, timeframe: timeframe,
                                  signal: signal, foundAt: Date())
        if let index = journal.firstIndex(where: { $0.id == record.id }) {
            // Same bar seen again (fresher liquidity data): keep the stronger reading.
            guard signal.level > journal[index].signal.level else { return }
            let wasNotified = journal[index].notified
            journal[index].signal = signal
            journal[index].plan = plan.map(PlanSnapshot.init)
            journal[index].notified = wasNotified || notifies
            if notifies, !wasNotified { notify(signal, plan: plan, instrument: instrument) }
            return
        }
        record.plan = plan.map(PlanSnapshot.init)
        record.notified = notifies
        journal.insert(record, at: 0)
        if journal.count > 300 { journal.removeLast(journal.count - 300) }
        if notifies { notify(signal, plan: plan, instrument: instrument) }
    }

    private func notify(_ signal: TradeSignal, plan: TradePlan?, instrument: Instrument) {
        let format = PriceFormat.infer(fromPrice: signal.price, assetClass: instrument.assetClass)
        var lines: [String] = []
        if let plan {
            lines.append(PlanText.summary(plan, format: format))
            lines.append(PlanText.verdict(plan))
        }
        lines.append(SignalText.reasons(signal, format: format).joined(separator: " · "))
        notifier.send(signal, instrument: instrument, timeframe: timeframe, detail: lines.joined(separator: "\n"))
    }

    /// Best and worst move (%, in the signal's direction) over the bars that followed it.
    static func outcome(of signal: TradeSignal, after bars: ArraySlice<Candle>) -> (best: Double, worst: Double) {
        let price = signal.price
        let high = bars.map(\.high).max() ?? price
        let low = bars.map(\.low).min() ?? price
        return signal.side == .long
            ? ((high / price - 1) * 100, (low / price - 1) * 100)
            : ((1 - low / price) * 100, (1 - high / price) * 100)
    }

    /// Outcomes of the window's signals that have been followed long enough.
    private func updateStats(of instrument: Instrument, signals: [TradeSignal], closed: [Candle]) {
        var stats: [Int: LevelStats] = [:]
        for signal in signals {
            guard let at = Self.index(of: signal.barTime, in: closed), at + Self.followedBars < closed.count else { continue }
            let (best, worst) = Self.outcome(of: signal, after: closed[(at + 1)...(at + Self.followedBars)])
            stats[signal.level, default: LevelStats()].count += 1
            stats[signal.level, default: LevelStats()].favorable += best
            stats[signal.level, default: LevelStats()].adverse += worst
        }
        statsBySymbol[instrument.id] = stats
        var total: [Int: LevelStats] = [:]
        for symbolStats in statsBySymbol.values {
            for (level, value) in symbolStats {
                total[level, default: LevelStats()].count += value.count
                total[level, default: LevelStats()].favorable += value.favorable
                total[level, default: LevelStats()].adverse += value.adverse
            }
        }
        if total != levelStats { levelStats = total }
    }

    /// Best and worst move after each recent signal of this symbol, bar after bar.
    private func followMoves(of instrument: Instrument, bars: [Candle]) {
        let closed = bars.dropLast()
        guard let first = closed.first else { return }
        var updated = journal
        for (index, record) in updated.enumerated()
        where record.instrumentID == instrument.id && record.timeframe == timeframe
            && record.barsFollowed < Self.followedBars && record.signal.barTime >= first.time {
            guard let at = Self.index(of: record.signal.barTime, in: bars), at < closed.count else { continue }
            let after = closed[(at + 1)...].prefix(Self.followedBars)
            guard !after.isEmpty, after.count != record.barsFollowed else { continue }
            let (best, worst) = Self.outcome(of: record.signal, after: after)
            updated[index].bestMove = best
            updated[index].worstMove = worst
            updated[index].barsFollowed = after.count
        }
        if updated != journal { journal = updated }
    }

    /// Ends the running plans of this symbol: TP or liquidation as soon as the price gets
    /// there (even inside the forming bar), or the close of their last bar.
    private func followPlans(of instrument: Instrument, bars: [Candle]) {
        guard let market = Self.market(for: instrument.id), let first = bars.first else { return }
        let barHours = timeframe.seconds / 3_600
        var updated = journal
        var ended: [SignalRecord] = []
        for (index, record) in journal.enumerated()
        where record.outcome == nil && record.instrumentID == instrument.id && record.timeframe == timeframe
            && record.signal.barTime >= first.time {
            guard let plan = record.plan, let at = Self.index(of: record.signal.barTime, in: bars) else { continue }
            guard let outcome = TradeSimulator.play(entry: record.signal.price, side: record.signal.side, after: bars[(at + 1)...],
                                                    targetPrice: plan.targetPrice, leverage: plan.leverage, market: market,
                                                    horizon: Self.followedBars, barHours: barHours) else { continue }
            // Without a TP, the plan ends when its last bar has closed (the last of `bars` is forming).
            let closedAfter = bars.count - at - 2
            if outcome.kind == .expired, closedAfter < Self.followedBars { continue }
            updated[index].outcome = outcome
            let end = record.signal.barTime + Double(outcome.bars + 1) * timeframe.seconds
            if record.notified, followsPlans, Date().timeIntervalSince1970 - end < 2 * timeframe.seconds {
                ended.append(updated[index])
            }
        }
        if updated != journal { journal = updated }
        for record in ended {
            notifyEnd(of: record, market: market)
        }
    }

    private func notifyEnd(of record: SignalRecord, market: PerpMarket) {
        guard let plan = record.plan, let outcome = record.outcome else { return }
        let format = PriceFormat.infer(fromPrice: record.signal.price, assetClass: .crypto)
        let text = PlanText.end(of: record, plan: plan, outcome: outcome, market: market, format: format)
        notifier.post(title: text.title, body: text.body, instrumentID: record.instrumentID, timeframe: record.timeframe,
                      identifier: "plan-\(record.id)")
    }

    /// Index of the bar starting at `time` (bars sorted by time).
    static func index(of time: TimeInterval, in bars: [Candle]) -> Int? {
        var low = 0
        var high = bars.count - 1
        while low <= high {
            let middle = (low + high) / 2
            if bars[middle].time == time { return middle }
            if bars[middle].time < time { low = middle + 1 } else { high = middle - 1 }
        }
        return nil
    }
}

/// Words for a signal, shared by the notifications, the journal and the chart.
enum SignalText {
    static func title(_ signal: TradeSignal) -> String {
        "\(signal.side == .long ? "LONG" : "SHORT") potentiel niveau \(signal.level)"
    }

    static func reasons(_ signal: TradeSignal, format: PriceFormat) -> [String] {
        var reasons = ["zone \(Trend.title(level: signal.zone)) touchée"]
        if signal.sweepRatio >= SignalSettings().sweepRatio {
            let side = signal.side == .long ? "longs" : "shorts"
            let strength = signal.sweepRatio >= SignalSettings().strongSweepRatio ? " (cascade)" : ""
            reasons.append("\(PriceFormat.abbreviated(signal.swept))$ de \(side) liquidés\(strength)")
        }
        if signal.rejection { reasons.append("mèche de rejet") }
        if signal.targetRatio >= SignalSettings().targetRatio {
            let side = signal.side == .long ? "shorts au-dessus" : "longs en dessous"
            let place = signal.targetPrice.map { " vers \(format.coarse($0))" } ?? ""
            reasons.append("cible : \(PriceFormat.abbreviated(signal.target))$ de \(side)\(place)")
        }
        return reasons
    }
}

/// Words for the trade plans.
enum PlanText {
    /// "x10", "x2.5".
    static func leverage(_ value: Double) -> String {
        "x" + (value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value))
    }

    /// A share of the deposit or of the price: "+12 %", "−0.8 %", "−100 %".
    static func share(_ fraction: Double) -> String {
        let value = fraction * 100
        guard value.isFinite else { return "—" }
        let sign = value > 0.05 ? "+" : (value < -0.05 ? "−" : "")
        let magnitude = abs(value)
        return sign + String(format: magnitude >= 10 ? "%.0f %%" : "%.1f %%", magnitude)
    }

    /// "12.40 $", "1 000 $": cents under 100 $, a point for decimals like every number on the chart.
    static func dollars(_ value: Double) -> String {
        let text = String(format: abs(value) < 100 ? "%.2f" : "%.0f", abs(value))
        let digits = text.prefix { $0 != "." }
        let grouped = digits.reversed().enumerated()
            .map { index, digit in index > 0 && index % 3 == 0 ? "\(digit) " : "\(digit)" }
            .reversed().joined()
        return (value < 0 ? "−" : "") + grouped + text.dropFirst(digits.count) + " $"
    }

    /// "+12.40 $", "−1 548 $".
    static func signedDollars(_ value: Double) -> String {
        (value > 0 ? "+" : value < 0 ? "−" : "") + dollars(abs(value))
    }

    /// " · à 4.8 % du cours", or nothing without a price.
    static func distance(_ price: Double, from last: Double?) -> String {
        guard let last, last > 0 else { return "" }
        return " · à \(String(format: "%.1f %%", abs(price - last) / last * 100)) du cours"
    }

    /// Move to a price, as a share of the entry: "+0.27 %".
    static func move(_ fraction: Double) -> String {
        PriceFormat.percent(fraction * 100)
    }

    /// "TP 184.10 (+0.27 %) · x10 → liq. 166.50"
    static func summary(_ plan: TradePlan, format: PriceFormat) -> String {
        let choice = plan.chosen
        return "TP \(format.string(choice.targetPrice)) (\(move(choice.targetMove))) · \(leverage(choice.leverage)) → liq. \(format.string(choice.liquidationPrice))"
    }

    /// What the history says of the plan, in one line.
    static func verdict(_ plan: TradePlan) -> String {
        let stats = plan.chosen.stats
        switch plan.verdict {
        case .edge:
            return "Historique : \(share(stats.averageReturn)) de la mise par trade, \(Int((stats.targetRate * 100).rounded())) % de TP (\(plan.sampleCount) signaux)"
        case .noEdge:
            return "Historique : pas d'avantage, \(share(stats.averageReturn)) de la mise par trade (\(plan.sampleCount) signaux)"
        case .tooFewSignals:
            return "Historique : trop peu de signaux pour juger (\(plan.sampleCount))"
        }
    }

    /// Short state of a plan: "TP touché · +8 %".
    static func result(_ outcome: TradeOutcome) -> String {
        switch outcome.kind {
        case .target: return "TP touché · \(share(outcome.returnOnDeposit))"
        case .liquidated: return "Liquidé · \(share(outcome.returnOnDeposit))"
        case .expired: return "Fin du plan · \(share(outcome.returnOnDeposit))"
        }
    }

    static func end(of record: SignalRecord, plan: PlanSnapshot, outcome: TradeOutcome, market: PerpMarket,
                    format: PriceFormat) -> (title: String, body: String) {
        let side = record.signal.side == .long ? "LONG" : "SHORT"
        let name = "\(record.symbol) · \(side) niveau \(record.signal.level)"
        let atLeverage = "de la mise à \(leverage(plan.leverage))"
        let bars = outcome.bars > 1 ? "\(outcome.bars) bougies" : "1 bougie"
        switch outcome.kind {
        case .target:
            let close = market.hasTakeProfitOrders
                ? "Avec un TP posé sur Jupiter, la position est fermée ; sinon, ferme-la."
                : "Pas de TP automatique sur \(market.asset) chez Jupiter : ferme la position."
            return ("\(name) : TP touché",
                    "\(format.string(plan.targetPrice)) atteint après \(bars) : \(share(outcome.returnOnDeposit)) \(atLeverage). \(close)")
        case .liquidated:
            return ("\(name) : liquidation touchée",
                    "Le prix a atteint \(format.string(plan.liquidationPrice)) : à \(leverage(plan.leverage)), la position est liquidée (\(share(outcome.returnOnDeposit)) de la mise).")
        case .expired:
            return ("\(name) : fin du plan",
                    "\(SignalCenter.followedBars) bougies sans TP : ferme la position. Résultat : \(move(outcome.move)), soit \(share(outcome.returnOnDeposit)) \(atLeverage).")
        }
    }
}
