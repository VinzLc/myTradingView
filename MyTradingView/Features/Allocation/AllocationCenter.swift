import Foundation
import Observation
import TradingCore

/// The trend portfolio on BTC, ETH and SOL (see `TrendAllocation`): which of them to hold after
/// each daily close and how much, its replay since 2020, and a notification when an asset
/// enters or leaves its trend.
@MainActor
@Observable
final class AllocationCenter {
    static let instruments: [Instrument] = [
        Instrument(symbol: "BTCUSDT", name: "Bitcoin / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "ETHUSDT", name: "Ethereum / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "SOLUSDT", name: "Solana / TetherUS", source: .binance, assetClass: .crypto,
                   exchange: "Binance", currency: "USDT"),
    ]
    /// Volatility targets offered: lower is calmer, higher earns and swings more.
    static let volatilityTargets: [Double] = [0.2, 0.3, 0.5]
    /// The replay starts here, when SOL had enough history for its trend.
    static let replayStart = ISO8601DateFormatter().date(from: "2020-09-01T00:00:00Z")!.timeIntervalSince1970

    /// Capital the amounts are computed for, in USD.
    var capital: Double {
        didSet { UserDefaults.standard.set(capital, forKey: Keys.capital) }
    }
    var volatilityTarget: Double {
        didSet {
            guard volatilityTarget != oldValue else { return }
            UserDefaults.standard.set(volatilityTarget, forKey: Keys.volatilityTarget)
            recompute()
        }
    }
    /// Notify when an asset enters or leaves its trend.
    var notifies: Bool {
        didSet { UserDefaults.standard.set(notifies, forKey: Keys.notifies) }
    }
    /// The capital is the wallet's cash, SOL, BTC and ETH rather than the amount typed in.
    var usesWalletCapital: Bool {
        didSet { UserDefaults.standard.set(usesWalletCapital, forKey: Keys.usesWallet) }
    }
    /// Value of the wallet's cash, SOL, BTC and ETH, when a wallet is read.
    @ObservationIgnored var walletValue: () -> Double? = { nil }

    /// The capital the amounts are computed for.
    var effectiveCapital: Double {
        usesWalletCapital ? (walletValue() ?? capital) : capital
    }

    /// Positions decided at the last daily close, by instrument.
    private(set) var positions: [Instrument.ID: TrendAllocation.Position] = [:]
    private(set) var backtest: TrendAllocation.Backtest?
    /// Open time of the last closed day the positions are decided on.
    private(set) var decidedDay: TimeInterval?
    private(set) var isLoading = false
    private(set) var problem: String?

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var candles: [Instrument.ID: [Candle]] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    private enum Keys {
        static let capital = "allocation.capital"
        static let volatilityTarget = "allocation.volatilityTarget"
        static let notifies = "allocation.notifies"
        static let states = "allocation.states"
        static let usesWallet = "allocation.usesWallet"
    }

    init(providers: ProviderRegistry, notifier: AlertNotifier) {
        self.providers = providers
        self.notifier = notifier
        let defaults = UserDefaults.standard
        capital = defaults.object(forKey: Keys.capital) as? Double ?? 1_000
        volatilityTarget = defaults.object(forKey: Keys.volatilityTarget) as? Double ?? 0.3
        notifies = defaults.object(forKey: Keys.notifies) as? Bool ?? true
        usesWalletCapital = defaults.object(forKey: Keys.usesWallet) as? Bool ?? false
    }

    var settings: AllocationSettings { AllocationSettings(volatilityTarget: volatilityTarget) }

    /// Share of the capital to hold in one asset (its sleeve is a third of it).
    func share(of instrument: Instrument) -> Double {
        (positions[instrument.id]?.weight ?? 0) / Double(Self.instruments.count)
    }

    /// Share of the capital invested in all, the rest in cash (USDC).
    var invested: Double {
        Self.instruments.reduce(0) { $0 + share(of: $1) }
    }

    // MARK: Lifecycle

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // A minute and a half after the next daily close (00:00 UTC), when Binance has it.
                let now = Date().timeIntervalSince1970
                let next = ((now / 86_400).rounded(.down) + 1) * 86_400 + 90
                try? await Task.sleep(for: .seconds(next - now))
            }
        }
    }

    /// iOS suspends the app in the background: catch up on a missed daily close.
    func setActive(_ active: Bool) {
        guard active, let decidedDay else { return }
        let lastClosedDay = (Date().timeIntervalSince1970 / 86_400).rounded(.down) * 86_400 - 86_400
        if decidedDay < lastClosedDay {
            Task { await refresh() }
        }
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        let provider = providers.provider(for: .binance)
        do {
            var loaded: [Instrument.ID: [Candle]] = [:]
            try await withThrowingTaskGroup(of: (Instrument.ID, [Candle]).self) { group in
                for instrument in Self.instruments {
                    group.addTask {
                        let series = try await provider.candles(symbol: instrument.symbol, interval: .d1, count: 2_600)
                        return (instrument.id, series.candles)
                    }
                }
                for try await (id, bars) in group { loaded[id] = bars }
            }
            // Closed days only: the last bar is still forming until 00:00 UTC.
            let now = Date().timeIntervalSince1970
            candles = loaded.mapValues { bars in bars.filter { $0.time + 86_400 <= now } }
            problem = nil
            recompute()
            notifyChanges()
        } catch {
            problem = "Historique indisponible : \(error.localizedDescription)"
        }
    }

    private func recompute() {
        let settings = settings
        var latest: [Instrument.ID: TrendAllocation.Position] = [:]
        for instrument in Self.instruments {
            if let position = candles[instrument.id].flatMap({ TrendAllocation.positions($0, settings: settings).last ?? nil }) {
                latest[instrument.id] = position
            }
        }
        positions = latest
        decidedDay = latest.values.map(\.time).max()
        let assets = Self.instruments.compactMap { candles[$0.id] }
        backtest = assets.count == Self.instruments.count
            ? TrendAllocation.backtest(assets, settings: settings, from: Self.replayStart)
            : nil
    }

    /// An asset entering or leaving its trend since the last notified state.
    private func notifyChanges() {
        let defaults = UserDefaults.standard
        var known = defaults.dictionary(forKey: Keys.states) as? [String: Bool] ?? [:]
        for instrument in Self.instruments {
            guard let position = positions[instrument.id] else { continue }
            let previous = known[instrument.id]
            known[instrument.id] = position.inTrend
            guard let previous, previous != position.inTrend, notifies else { continue }
            notifier.requestAuthorizationIfNeeded()
            let asset = AllocationText.asset(instrument)
            let amount = effectiveCapital * share(of: instrument)
            let title = position.inTrend
                ? "Portefeuille tendance : \(asset) passe en tendance haussière"
                : "Portefeuille tendance : \(asset) sort de sa tendance"
            let body = position.inTrend
                ? "Vise \(AllocationText.percent(share(of: instrument))) du capital, soit \(AllocationText.dollars(amount)) de \(asset). Investi au total : \(AllocationText.percent(invested))."
                : "Vends ton \(asset) et repasse en USDC. Investi au total : \(AllocationText.percent(invested))."
            notifier.post(title: title, body: body, instrumentID: instrument.id, timeframe: .d1,
                          identifier: "allocation-\(instrument.id)-\(Int(position.time))")
        }
        defaults.set(known, forKey: Keys.states)
    }
}

/// Words and numbers for the trend portfolio.
enum AllocationText {
    static func asset(_ instrument: Instrument) -> String {
        String(instrument.symbol.dropLast(4))
    }

    /// "23 %"
    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded())) %"
    }

    /// "+12 %", "−4 %"
    static func signedPercent(_ fraction: Double) -> String {
        let value = (fraction * 100).rounded()
        return (value > 0 ? "+" : value < 0 ? "−" : "") + "\(Int(abs(value))) %"
    }

    /// "1 234 $"
    static func dollars(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " $"
    }
}
