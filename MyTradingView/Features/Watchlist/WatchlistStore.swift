import Foundation
import Observation
import TradingCore

/// Persisted list of followed instruments. Live quotes come from the shared `QuoteHub`.
@MainActor
@Observable
final class WatchlistStore {
    static let storageKey = "watchlist.v1"

    private(set) var items: [Instrument] {
        didSet {
            Persistence.save(items, forKey: Self.storageKey)
            hub.subscribe("watchlist", to: items)
        }
    }

    @ObservationIgnored private let hub: QuoteHub

    init(hub: QuoteHub) {
        self.hub = hub
        items = Persistence.load([Instrument].self, forKey: Self.storageKey) ?? Self.defaults
        hub.subscribe("watchlist", to: items)
    }

    var quotes: [Instrument.ID: Quote] { hub.quotes }

    func contains(_ instrument: Instrument) -> Bool {
        items.contains { $0.id == instrument.id }
    }

    func instrument(withID id: Instrument.ID) -> Instrument? {
        items.first { $0.id == id }
    }

    func add(_ instrument: Instrument) {
        guard !contains(instrument) else { return }
        items.append(instrument)
    }

    func remove(_ instrument: Instrument) {
        items.removeAll { $0.id == instrument.id }
    }

    func toggle(_ instrument: Instrument) {
        if contains(instrument) { remove(instrument) } else { add(instrument) }
    }

    func remove(atOffsets offsets: IndexSet) {
        items.remove(atOffsets: offsets)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
    }

    /// Re-reads the saved list (after an iCloud update, for instance).
    func reload() {
        guard let saved = Persistence.load([Instrument].self, forKey: Self.storageKey), saved != items else { return }
        items = saved
    }

    static let defaults: [Instrument] = [
        Instrument(symbol: "BTCUSDT", name: "Bitcoin / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "ETHUSDT", name: "Ethereum / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "SOLUSDT", name: "Solana / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "^FCHI", name: "CAC 40", source: .yahoo, assetClass: .index, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "^GSPC", name: "S&P 500", source: .yahoo, assetClass: .index, exchange: "SNP", currency: "USD"),
        Instrument(symbol: "^NDX", name: "Nasdaq 100", source: .yahoo, assetClass: .index, exchange: "Nasdaq", currency: "USD"),
        Instrument(symbol: "AAPL", name: "Apple Inc.", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "NVDA", name: "NVIDIA Corporation", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "MC.PA", name: "LVMH", source: .yahoo, assetClass: .stock, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "EURUSD=X", name: "Euro / Dollar US", source: .yahoo, assetClass: .forex, exchange: "Forex", currency: "USD"),
        Instrument(symbol: "GC=F", name: "Or (future)", source: .yahoo, assetClass: .future, exchange: "COMEX", currency: "USD"),
    ]
}
