import Foundation
import Observation
import TradingCore

/// Debounced search across Binance (crypto) and Yahoo Finance (everything else), and of the
/// pairs a query names ("BTC/SOL", "TSLA:SPCX", "BTCSOL").
@MainActor
@Observable
final class SymbolSearchModel {
    enum Scope: String, CaseIterable, Identifiable {
        case all, crypto, markets

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "Tout"
            case .crypto: "Crypto"
            case .markets: "Bourse & forex"
            }
        }
    }

    var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    var scope: Scope = .all
    private(set) var cryptoResults: [Instrument] = []
    private(set) var marketResults: [Instrument] = []
    private(set) var pairResults: [Instrument] = []
    private(set) var isSearching = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private var task: Task<Void, Never>?

    init(providers: ProviderRegistry) {
        self.providers = providers
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func schedule() {
        task?.cancel()
        let query = trimmedQuery
        guard !query.isEmpty else {
            cryptoResults = []
            marketResults = []
            pairResults = []
            isSearching = false
            errorMessage = nil
            return
        }
        isSearching = true
        let providers = self.providers
        task = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            async let crypto = Self.attempt { try await providers.binance.search(query) }
            async let markets = Self.attempt { try await providers.yahoo.search(query) }
            async let pairs = providers.ratio.searchPairs(query)
            let (cryptoOutcome, marketOutcome, pairOutcome) = await (crypto, markets, pairs)
            guard !Task.isCancelled else { return }
            cryptoResults = cryptoOutcome.results
            marketResults = marketOutcome.results
            pairResults = pairOutcome
            let bothEmpty = cryptoOutcome.results.isEmpty && marketOutcome.results.isEmpty && pairOutcome.isEmpty
            errorMessage = bothEmpty ? (cryptoOutcome.error ?? marketOutcome.error) : nil
            isSearching = false
        }
    }

    private nonisolated static func attempt(_ work: @Sendable () async throws -> [Instrument]) async -> (results: [Instrument], error: String?) {
        do {
            return (try await work(), nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    static let suggestions: [Instrument] = [
        Instrument(symbol: "BTCUSDT", name: "Bitcoin / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "ETHUSDT", name: "Ethereum / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "SOLUSDT", name: "Solana / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "XRPUSDT", name: "XRP / TetherUS", source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"),
        Instrument(symbol: "^FCHI", name: "CAC 40", source: .yahoo, assetClass: .index, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "^STOXX50E", name: "Euro Stoxx 50", source: .yahoo, assetClass: .index, exchange: "Zurich", currency: "EUR"),
        Instrument(symbol: "^GDAXI", name: "DAX", source: .yahoo, assetClass: .index, exchange: "XETRA", currency: "EUR"),
        Instrument(symbol: "^GSPC", name: "S&P 500", source: .yahoo, assetClass: .index, exchange: "SNP", currency: "USD"),
        Instrument(symbol: "^NDX", name: "Nasdaq 100", source: .yahoo, assetClass: .index, exchange: "Nasdaq", currency: "USD"),
        Instrument(symbol: "AAPL", name: "Apple Inc.", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "MSFT", name: "Microsoft Corporation", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "NVDA", name: "NVIDIA Corporation", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "TSLA", name: "Tesla, Inc.", source: .yahoo, assetClass: .stock, exchange: "NasdaqGS", currency: "USD"),
        Instrument(symbol: "MC.PA", name: "LVMH", source: .yahoo, assetClass: .stock, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "TTE.PA", name: "TotalEnergies", source: .yahoo, assetClass: .stock, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "AIR.PA", name: "Airbus", source: .yahoo, assetClass: .stock, exchange: "Paris", currency: "EUR"),
        Instrument(symbol: "EURUSD=X", name: "Euro / Dollar US", source: .yahoo, assetClass: .forex, exchange: "Forex", currency: "USD"),
        Instrument(symbol: "GC=F", name: "Or (future)", source: .yahoo, assetClass: .future, exchange: "COMEX", currency: "USD"),
        Instrument(symbol: "CL=F", name: "Pétrole WTI (future)", source: .yahoo, assetClass: .future, exchange: "NYMEX", currency: "USD"),
    ]
}
