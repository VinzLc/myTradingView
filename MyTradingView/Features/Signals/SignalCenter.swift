import Foundation
import Observation
import TradingCore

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

    var id: String { "\(instrumentID)|\(timeframe.label)|\(signal.side.rawValue)|\(Int(signal.barTime))" }
}

/// Watches BTC, SOL and JUP for sniper entries (see `SignalEngine`): each symbol gets
/// a live candle feed on the signal timeframe and its own liquidation heatmap, and
/// every closed bar is scored. New signals go to the journal, and are notified from
/// the chosen level. Signals of the last days are kept for the chart's markers.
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
    /// Bars after a signal over which its outcome is measured.
    static let followedBars = 8
    static let neverNotify = 6
    static let storageKey = "signals.journal.v1"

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

    /// Settings of the chart's Trend indicator, so that signals match what is on screen.
    @ObservationIgnored var trendSettings: () -> TrendSettings = { TrendSettings() }

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var feeds: [Instrument.ID: CandleFeed] = [:]
    @ObservationIgnored private var heatmapTasks: [Instrument.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var candles: [Instrument.ID: [Candle]] = [:]
    @ObservationIgnored private var heatmaps: [Instrument.ID: LiquidationHeatmap] = [:]
    @ObservationIgnored private var statsBySymbol: [Instrument.ID: [Int: LevelStats]] = [:]
    @ObservationIgnored private var isActive = true

    private enum Keys {
        static let enabled = "signals.enabled"
        static let timeframe = "signals.timeframe"
        static let notifyFrom = "signals.notifyFrom"
    }

    init(providers: ProviderRegistry, notifier: AlertNotifier) {
        self.providers = providers
        self.notifier = notifier
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        timeframe = Timeframe(label: defaults.string(forKey: Keys.timeframe) ?? "") ?? .m15
        notifyFromLevel = defaults.object(forKey: Keys.notifyFrom) as? Int ?? 3
        journal = Persistence.load([SignalRecord].self, forKey: Self.storageKey) ?? []
    }

    static func isWatched(_ instrument: Instrument?) -> Bool {
        guard let instrument else { return false }
        return instruments.contains { $0.id == instrument.id }
    }

    /// Signals to mark on a chart (only on the signal timeframe).
    func signals(for instrument: Instrument?, timeframe: Timeframe) -> [TradeSignal] {
        guard isEnabled, timeframe == self.timeframe, let instrument else { return [] }
        return states[instrument.id]?.signals ?? []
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
        guard isEnabled, isActive else { return }
        if notifyFromLevel < Self.neverNotify { notifier.requestAuthorizationIfNeeded() }
        let window = Self.liquidityWindow(for: timeframe)
        let bars = min(2_000, Int(window.duration / timeframe.seconds) + trendSettings().warmUpBars * 2 + 10)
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

    /// Open-interest sampling and analysis window for a signal timeframe.
    static func liquidityWindow(for timeframe: Timeframe) -> (period: Timeframe, duration: TimeInterval) {
        if timeframe.seconds < 900 { return (.m5, 3 * 86_400) }
        if timeframe.seconds <= 3_600 { return (.m15, 7 * 86_400) }
        return (.h1, 29.5 * 86_400)
    }

    // MARK: Data

    private func received(_ bars: [Candle], for instrument: Instrument) {
        let isNewBar = candles[instrument.id]?.last?.time != bars.last?.time
        candles[instrument.id] = bars
        if isNewBar {
            evaluate(instrument)
        } else if let last = bars.last, var state = states[instrument.id] {
            // Between bars, only the zone of the last price changes.
            let (mean, unit) = trendSettings().bands(Array(bars.suffix(trendSettings().warmUpBars * 3)))
            let zone = mean.last.flatMap { m in unit.last.map { Trend.level(of: last.close, mean: m, unit: $0) } }
            if zone != state.zone {
                state.zone = zone
                states[instrument.id] = state
            }
        }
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
        followOutcomes(of: instrument, bars: bars)
    }

    private func record(_ signal: TradeSignal, for instrument: Instrument) {
        let record = SignalRecord(instrumentID: instrument.id, symbol: instrument.displaySymbol, timeframe: timeframe,
                                  signal: signal, foundAt: Date())
        if let index = journal.firstIndex(where: { $0.id == record.id }) {
            // Same bar seen again (fresher liquidity data): keep the stronger reading.
            let previous = journal[index].signal.level
            guard signal.level > previous else { return }
            journal[index].signal = signal
            if previous < notifyFromLevel { notify(signal, instrument: instrument) }
            return
        }
        journal.insert(record, at: 0)
        if journal.count > 300 { journal.removeLast(journal.count - 300) }
        notify(signal, instrument: instrument)
    }

    private func notify(_ signal: TradeSignal, instrument: Instrument) {
        guard signal.level >= notifyFromLevel else { return }
        let format = PriceFormat.infer(fromPrice: signal.price, assetClass: instrument.assetClass)
        notifier.send(signal, instrument: instrument, timeframe: timeframe,
                      detail: SignalText.reasons(signal, format: format).joined(separator: " · "))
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
        var index: [TimeInterval: Int] = [:]
        for (i, bar) in closed.enumerated() { index[bar.time] = i }
        var stats: [Int: LevelStats] = [:]
        for signal in signals {
            guard let at = index[signal.barTime], at + Self.followedBars < closed.count else { continue }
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
    private func followOutcomes(of instrument: Instrument, bars: [Candle]) {
        let closed = bars.dropLast()
        guard let first = closed.first else { return }
        var updated = journal
        for (index, record) in updated.enumerated()
        where record.instrumentID == instrument.id && record.timeframe == timeframe
            && record.barsFollowed < Self.followedBars && record.signal.barTime >= first.time {
            guard let at = closed.firstIndex(where: { $0.time == record.signal.barTime }) else { continue }
            let after = closed[(at + 1)...].prefix(Self.followedBars)
            guard !after.isEmpty, after.count != record.barsFollowed else { continue }
            let (best, worst) = Self.outcome(of: record.signal, after: after)
            updated[index].bestMove = best
            updated[index].worstMove = worst
            updated[index].barsFollowed = after.count
        }
        if updated != journal { journal = updated }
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
