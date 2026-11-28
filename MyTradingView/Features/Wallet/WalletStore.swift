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
            restart()
        }
    }
    private(set) var snapshot: WalletSnapshot?
    private(set) var problem: String?

    @ObservationIgnored private let client = SolanaWalletClient()
    @ObservationIgnored private let notifier: AlertNotifier
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isActive = true
    /// Positions already warned about a liquidation drawing near.
    @ObservationIgnored private var warned: Set<String> = []

    /// Under this distance to liquidation, a position is flagged and notified once.
    static let liquidationWarning = 0.03

    private enum Keys {
        static let address = "wallet.address"
    }

    init(notifier: AlertNotifier) {
        self.notifier = notifier
        address = UserDefaults.standard.string(forKey: Keys.address) ?? ""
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

    static func price(_ value: Double) -> String {
        PriceFormat.infer(fromPrice: value, assetClass: .crypto).string(value)
    }
}
