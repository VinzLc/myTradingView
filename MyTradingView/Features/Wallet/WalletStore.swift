import Foundation
import Observation
import TradingCore

/// The user's Solana wallet, read without any key: balances, prices and open Jupiter perps,
/// refreshed every 30 s while the app is active. The address travels to the user's other devices
/// through the sync folder (never in the repository), so their charts show the same positions.
@MainActor
@Observable
final class WalletStore {
    /// Synced key of the address.
    static let storageKey = "wallet.v1"

    private struct Saved: Codable, Equatable {
        var address: String
    }

    var address: String {
        didSet {
            guard address != oldValue else { return }
            Persistence.save(Saved(address: address), forKey: Self.storageKey)
            snapshot = nil
            problem = nil
            warned = []
            history = []
            historyFetched = nil
            restart()
        }
    }
    private(set) var snapshot: WalletSnapshot?
    private(set) var problem: String?
    /// Positions closed, most recent first, rebuilt from the wallet's last trades.
    private(set) var history: [ClosedPerpPosition] = []
    /// Draw the open positions, and the last one closed, on the chart of their symbol.
    var showsOnChart: Bool {
        didSet { UserDefaults.standard.set(showsOnChart, forKey: Keys.showsOnChart) }
    }

    @ObservationIgnored private let client = SolanaWalletClient()
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isActive = true
    /// Positions already warned about a liquidation drawing near.
    @ObservationIgnored private var warned: Set<String> = []
    /// When the trades were last read; they are read again when the open positions change.
    @ObservationIgnored private var historyFetched: Date?

    /// Under this distance to liquidation, a position is flagged and notified once.
    static let liquidationWarning = 0.03

    private enum Keys {
        /// Where versions before the sync kept the address, on the device only.
        static let legacyAddress = "wallet.address"
        static let showsOnChart = "wallet.showsOnChart"
    }

    init(notifier: AlertNotifier) {
        self.notifier = notifier
        let defaults = UserDefaults.standard
        address = Persistence.load(Saved.self, forKey: Self.storageKey)?.address
            ?? defaults.string(forKey: Keys.legacyAddress) ?? ""
        showsOnChart = defaults.object(forKey: Keys.showsOnChart) as? Bool ?? true
        // A previous version kept the open positions here to notice a close: the trade history does it now.
        defaults.removeObject(forKey: "wallet.knownPositions")
    }

    /// Open positions to draw on a chart of `instrument`.
    func positions(on instrument: Instrument) -> [JupiterPerpPosition] {
        guard showsOnChart, let snapshot else { return [] }
        return snapshot.positions.filter { $0.isTraded(on: instrument) }
    }

    /// The last position closed on `instrument`'s market, to draw on its chart.
    func lastClosed(on instrument: Instrument) -> ClosedPerpPosition? {
        guard showsOnChart else { return nil }
        return history.first { $0.isTraded(on: instrument) }
    }

    var isValid: Bool { SolanaWalletClient.isValidAddress(address) }

    /// "7xZh…12To"
    var shortAddress: String {
        address.count > 10 ? "\(address.prefix(4))…\(address.suffix(4))" : address
    }

    /// Value of the assets the trend portfolio deals in: cash, SOL, BTC and ETH.
    var portfolioValue: Double? {
        guard let snapshot else { return nil }
        return [WalletAsset.usdc, .usdt, .sol, .btc, .eth].reduce(0) { $0 + snapshot.value(of: $1) }
    }

    func start() {
        // The address of a version without sync joins the synced key now that the sync watches the
        // saves: stamped as a change of this device, it reaches the others.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Keys.legacyAddress) != nil {
            if defaults.data(forKey: Self.storageKey) == nil {
                Persistence.save(Saved(address: address), forKey: Self.storageKey)
            }
            defaults.removeObject(forKey: Keys.legacyAddress)
        }
        restart()
    }

    /// Re-reads the address after another device changed it.
    func reload() {
        guard let saved = Persistence.load(Saved.self, forKey: Self.storageKey), saved.address != address else { return }
        address = saved.address
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        restart()
    }

    func refresh() async {
        guard isValid else { return }
        do {
            var fresh = try await client.snapshot(address: address)
            if fresh.orderBookUnavailable, let snapshot {
                // GUM did not answer this time: keep the order-book positions last seen.
                fresh.positions += snapshot.positions.filter { $0.venue == .orderBook }
            }
            let changed = Self.signature(fresh.positions) != snapshot.map { Self.signature($0.positions) }
            snapshot = fresh
            problem = nil
            warn(about: fresh.positions)
            if changed || historyFetched.map({ Date().timeIntervalSince($0) > 120 }) ?? true {
                await refreshHistory()
            }
        } catch {
            problem = "Wallet illisible : \(error.localizedDescription)"
        }
    }

    private func restart() {
        task?.cancel()
        task = nil
        guard isValid, isActive else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func warn(about positions: [JupiterPerpPosition]) {
        for position in positions where position.liquidationDistance < Self.liquidationWarning && !warned.contains(position.id) {
            warned.insert(position.id)
            notifier.requestAuthorizationIfNeeded()
            let side = position.side == .long ? "LONG" : "SHORT"
            notifier.post(title: "Jupiter : \(side) \(position.market) proche de la liquidation",
                          body: "Prix \(Self.price(position.markPrice)), liquidation à \(Self.price(position.liquidationPrice)) (\(PlanText.share(-position.liquidationDistance))). Ajoute de la marge ou ferme la position.",
                          instrumentID: "binance:\(position.market)USDT", timeframe: nil,
                          identifier: "liquidation-\(position.id)")
        }
        warned.formIntersection(positions.map(\.id))
    }

    /// The last 100 trades, read every 2 minutes and as soon as a position opens, grows, shrinks
    /// or closes. Without them the rest of the wallet still shows.
    private func refreshHistory() async {
        guard let trades = try? await client.trades(address: address) else { return }
        history = JupiterHistory.closedPositions(trades)
        historyFetched = Date()
    }

    private static func signature(_ positions: [JupiterPerpPosition]) -> [String] {
        positions.map { "\($0.id)-\($0.openedAt?.timeIntervalSince1970 ?? 0)-\($0.sizeUsd)" }
    }

    static func price(_ value: Double) -> String {
        PriceFormat.infer(fromPrice: value, assetClass: .crypto).string(value)
    }
}
