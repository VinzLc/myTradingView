import Foundation

public enum DataSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case binance
    case yahoo
    /// One instrument divided by another (BTC/SOL, TSLA/SPCX), each read from its own source.
    case ratio

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .binance: "Binance"
        case .yahoo: "Yahoo Finance"
        case .ratio: "Ratio"
        }
    }

    /// Whether the provider pushes updates in real time (otherwise it is polled).
    public var isRealtime: Bool { self == .binance }
}

public enum AssetClass: String, Codable, Sendable, CaseIterable {
    case crypto, stock, etf, index, forex, future, fund, ratio, other

    public var displayName: String {
        switch self {
        case .crypto: "Crypto"
        case .stock: "Action"
        case .etf: "ETF"
        case .index: "Indice"
        case .forex: "Forex"
        case .future: "Future"
        case .fund: "Fonds"
        case .ratio: "Paire"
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

    /// Symbol cleaned up for display: "^FCHI" → "FCHI", "EURUSD=X" → "EURUSD", "GC=F" → "GC",
    /// a pair "BTC/SOL" or "TSLA/SPCX".
    public var displaySymbol: String {
        if source == .ratio, let pair = RatioSymbol(symbol) {
            return "\(pair.base.displaySymbol)/\(pair.quote.displaySymbol)"
        }
        return Self.displaySymbol(symbol)
    }

    static func displaySymbol(_ symbol: String) -> String {
        var s = symbol
        if s.hasPrefix("^") { s.removeFirst() }
        if s.hasSuffix("=X") || s.hasSuffix("=F") { s.removeLast(2) }
        return s
    }

    /// Prices pushed as they trade (Binance), rather than polled; a pair when both its legs are.
    public var isRealtime: Bool {
        guard source == .ratio else { return source.isRealtime }
        guard let pair = RatioSymbol(symbol) else { return false }
        return pair.base.source.isRealtime && pair.quote.source.isRealtime
    }

    /// Where the prices come from: "Binance", "Yahoo Finance", or both for a mixed pair.
    public var sourcesDisplayName: String {
        guard source == .ratio, let pair = RatioSymbol(symbol) else { return source.displayName }
        let names = [pair.base.source, pair.quote.source].map(\.displayName)
        return names[0] == names[1] ? names[0] : names.joined(separator: " et ")
    }

    /// Whether some of the prices come from Yahoo (intraday history limited, polled).
    public var usesYahoo: Bool {
        guard source == .ratio else { return source == .yahoo }
        guard let pair = RatioSymbol(symbol) else { return false }
        return pair.base.source == .yahoo || pair.quote.source == .yahoo
    }

    // MARK: Pairs

    /// `base` priced in `quote`, as TradingView's "BTCUSDT/SOLUSDT": a line of the ratio of
    /// their prices. The symbol names both ("binance:BTCUSDT/binance:SOLUSDT").
    public static func ratio(_ base: Instrument, _ quote: Instrument) -> Instrument {
        let exchanges = [base, quote].map { $0.exchange ?? $0.source.displayName }
        return Instrument(symbol: "\(base.id)/\(quote.id)",
                          name: "\(base.shortName) / \(quote.shortName)",
                          source: .ratio,
                          assetClass: .ratio,
                          exchange: exchanges[0] == exchanges[1] ? exchanges[0] : exchanges.joined(separator: " / "))
    }

    /// The two instruments of a pair, enough to show their logos (their names are not kept).
    public var ratioLegs: (base: Instrument, quote: Instrument)? {
        guard source == .ratio, let pair = RatioSymbol(symbol) else { return nil }
        return (pair.base.instrument, pair.quote.instrument)
    }

    /// "Bitcoin" from "Bitcoin / TetherUS", "BTC" from "BTC / USDT" (Binance); the name otherwise.
    var shortName: String {
        guard source == .binance, let range = name.range(of: " / ") else { return name }
        return String(name[..<range.lowerBound])
    }
}

/// The two legs of a pair, as written in its symbol: "binance:BTCUSDT/binance:SOLUSDT".
public struct RatioSymbol: Hashable, Sendable {
    public struct Leg: Hashable, Sendable {
        public var source: DataSource
        public var symbol: String

        public init(source: DataSource, symbol: String) {
            self.source = source
            self.symbol = symbol
        }

        init?(_ text: Substring) {
            guard let colon = text.firstIndex(of: ":"),
                  let source = DataSource(rawValue: String(text[..<colon])), source != .ratio else { return nil }
            let symbol = String(text[text.index(after: colon)...])
            guard !symbol.isEmpty else { return nil }
            self.init(source: source, symbol: symbol)
        }

        public var id: String { "\(source.rawValue):\(symbol)" }

        /// "BTC" for Binance's BTCUSDT (the dollar quote goes without saying), "TSLA", "FCHI".
        public var displaySymbol: String {
            if source == .binance {
                for quote in ["USDT", "USDC", "FDUSD"] where symbol.hasSuffix(quote) && symbol.count > quote.count {
                    return String(symbol.dropLast(quote.count))
                }
            }
            return Instrument.displaySymbol(symbol)
        }

        /// The leg as an instrument: a Binance one is a crypto, a Yahoo one taken for a stock.
        var instrument: Instrument {
            Instrument(symbol: symbol, name: displaySymbol, source: source,
                       assetClass: source == .binance ? .crypto : .stock)
        }
    }

    public var base: Leg
    public var quote: Leg

    public init(base: Leg, quote: Leg) {
        self.base = base
        self.quote = quote
    }

    public init?(_ symbol: String) {
        let parts = symbol.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let base = Leg(parts[0]), let quote = Leg(parts[1]) else { return nil }
        self.init(base: base, quote: quote)
    }

    public var symbol: String { "\(base.id)/\(quote.id)" }
}
