import Foundation
import Observation
import TradingCore

/// The user's Solana wallet, read without any key: balances, prices and open Jupiter perps,
/// refreshed every 30 s while the app is active. The address stays on this device.
@MainActor
@Observable
final class WalletStore {
    var address: String {
        didSet {
            guard address != oldValue else { return }
            UserDefaults.standard.set(address, forKey: Keys.address)
            snapshot = nil
            problem = nil
            warned = []
            known = nil
            UserDefaults.standard.removeObject(forKey: Keys.knownPositions)
            restart()
        }
    }
    private(set) var snapshot: WalletSnapshot?
    private(set) var problem: String?
    /// Draw the open positions on the chart of their symbol.
    var showsOnChart: Bool {
        didSet { UserDefaults.standard.set(showsOnChart, forKey: Keys.showsOnChart) }
    }
    /// Called with a position that was open at the previous reading and is gone (closed or
    /// liquidated), to leave its mark on the chart.
    @ObservationIgnored var onPositionClosed: ((JupiterPerpPosition) -> Void)?

    @ObservationIgnored private let client = SolanaWalletClient()
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isActive = true
    /// Positions already warned about a liquidation drawing near.
    @ObservationIgnored private var warned: Set<String> = []
    /// Positions open at the last reading, saved so that one closed while the app was off is
    /// noticed at the next launch (nil until the first reading of this address).
    @ObservationIgnored private var known: [JupiterPerpPosition]?

    /// Under this distance to liquidation, a position is flagged and notified once.
    static let liquidationWarning = 0.03

    private enum Keys {
        static let address = "wallet.address"
        static let showsOnChart = "wallet.showsOnChart"
        static let knownPositions = "wallet.knownPositions"
    }

    init(notifier: AlertNotifier) {
        self.notifier = notifier
        let defaults = UserDefaults.standard
        address = defaults.string(forKey: Keys.address) ?? ""
        showsOnChart = defaults.object(forKey: Keys.showsOnChart) as? Bool ?? true
        known = defaults.data(forKey: Keys.knownPositions)
            .flatMap { try? JSONDecoder().decode([JupiterPerpPosition].self, from: $0) }
    }

    /// Open positions to draw on a chart of `instrument`.
    func positions(on instrument: Instrument) -> [JupiterPerpPosition] {
        guard showsOnChart, let snapshot else { return [] }
        return snapshot.positions.filter { $0.isTraded(on: instrument) }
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
        restart()
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        restart()
    }

    func refresh() async {
        guard isValid else { return }
        do {
            let fresh = try await client.snapshot(address: address)
            snapshot = fresh
            problem = nil
            warn(about: fresh.positions)
            noticeClosed(among: fresh.positions)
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

    /// A position is the same one while its account and opening time are: Jupiter reuses the
    /// account for the next position on the same market and side.
    private func noticeClosed(among positions: [JupiterPerpPosition]) {
        if let known {
            for gone in known where !positions.contains(where: { $0.id == gone.id && $0.openedAt == gone.openedAt }) {
                onPositionClosed?(gone)
            }
        }
        known = positions
        if let data = try? JSONEncoder().encode(positions) {
            UserDefaults.standard.set(data, forKey: Keys.knownPositions)
        }
    }

    static func price(_ value: Double) -> String {
        PriceFormat.infer(fromPrice: value, assetClass: .crypto).string(value)
    }
}
