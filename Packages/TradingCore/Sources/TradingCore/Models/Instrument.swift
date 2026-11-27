import Foundation

public enum DataSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case binance
    case yahoo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .binance: "Binance"
        case .yahoo: "Yahoo Finance"
        }
    }

    /// Whether the provider pushes updates in real time (otherwise it is polled).
    public var isRealtime: Bool { self == .binance }
}

public enum AssetClass: String, Codable, Sendable, CaseIterable {
    case crypto, stock, etf, index, forex, future, fund, other

    public var displayName: String {
        switch self {
        case .crypto: "Crypto"
        case .stock: "Action"
        case .etf: "ETF"
        case .index: "Indice"
        case .forex: "Forex"
        case .future: "Future"
        case .fund: "Fonds"
        case .other: "Autre"
        }
    }

    /// Maps Yahoo's `quoteType` / `instrumentType`.
    public init(yahooType: String?) {
        switch yahooType?.uppercased() {
        case "EQUITY": self = .stock
        case "ETF": self = .etf
        case "INDEX": self = .index
        case "CURRENCY": self = .forex
        case "CRYPTOCURRENCY": self = .crypto
        case "FUTURE": self = .future
        case "MUTUALFUND", "MONEYMARKET": self = .fund
        default: self = .other
        }
    }
}

/// A tradable symbol from a given data source.
public struct Instrument: Hashable, Codable, Sendable, Identifiable {
    /// Symbol as understood by the provider: "BTCUSDT", "AAPL", "^FCHI", "EURUSD=X"…
    public var symbol: String
    public var name: String
    public var source: DataSource
    public var assetClass: AssetClass
    public var exchange: String?
    public var currency: String?

    public init(
        symbol: String,
        name: String,
        source: DataSource,
        assetClass: AssetClass,
        exchange: String? = nil,
        currency: String? = nil
    ) {
        self.symbol = symbol
        self.name = name
        self.source = source
        self.assetClass = assetClass
        self.exchange = exchange
        self.currency = currency
    }

    public var id: String { "\(source.rawValue):\(symbol)" }

    /// Symbol cleaned up for display: "^FCHI" → "FCHI", "EURUSD=X" → "EURUSD", "GC=F" → "GC".
    public var displaySymbol: String {
        var s = symbol
        if s.hasPrefix("^") { s.removeFirst() }
        if s.hasSuffix("=X") || s.hasSuffix("=F") { s.removeLast(2) }
        return s
    }
}
