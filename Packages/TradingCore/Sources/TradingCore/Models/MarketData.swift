import Foundation

/// Last price of an instrument, as shown in the watchlist.
public struct Quote: Hashable, Sendable {
    public var price: Double
    /// Daily change in percent (e.g. 1.25 means +1.25 %).
    public var changePercent: Double?
    public var time: Date
    /// Price out of the regular session (US stocks before the open or after the close), as
    /// TradingView shows it beside the day's change.
    public var extended: ExtendedHoursQuote?

    public init(price: Double, changePercent: Double?, time: Date, extended: ExtendedHoursQuote? = nil) {
        self.price = price
        self.changePercent = changePercent
        self.time = time
        self.extended = extended
    }
}

/// Last price traded before the regular session opens (pre-market) or after it closes
/// (post-market, shown until the next pre-market), against the last regular close.
public struct ExtendedHoursQuote: Hashable, Sendable {
    public enum Session: String, Hashable, Sendable {
        case preMarket, postMarket

        /// "Pré" / "Post"
        public var shortTitle: String { self == .preMarket ? "Pré" : "Post" }
    }

    public var session: Session
    public var price: Double
    /// Change from the last regular close, in percent.
    public var changePercent: Double

    public init(session: Session, price: Double, changePercent: Double) {
        self.session = session
        self.price = price
        self.changePercent = changePercent
    }
}

/// Result of an initial chart load.
public struct CandleSeries: Sendable {
    public var candles: [Candle]
    /// Time zone of the exchange (used for sessions, daily bars and VWAP resets).
    public var timeZone: TimeZone
    /// Number of decimals advertised by the provider, if any.
    public var pricePrecision: Int?
    public var currency: String?
    /// Session opening time, in seconds after local midnight (0 for 24/7 markets).
    /// Custom intraday timeframes are anchored on it.
    public var sessionStart: TimeInterval
    /// Session closing time, in seconds after local midnight; nil for 24/7 markets.
    public var sessionEnd: TimeInterval?

    public init(candles: [Candle], timeZone: TimeZone, pricePrecision: Int? = nil, currency: String? = nil,
                sessionStart: TimeInterval = 0, sessionEnd: TimeInterval? = nil) {
        self.candles = candles
        self.timeZone = timeZone
        self.pricePrecision = pricePrecision
        self.currency = currency
        self.sessionStart = sessionStart
        self.sessionEnd = sessionEnd
    }
}

public enum MarketDataError: LocalizedError, Sendable, Equatable {
    case invalidRequest
    case http(status: Int, message: String?)
    case provider(String)
    case decoding(String)
    case noData

    public var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return "Requête invalide."
        case .http(let status, let message):
            if status == 429 { return "Trop de requêtes (HTTP 429). Réessaie dans un instant." }
            if let message, !message.isEmpty { return "Erreur HTTP \(status) — \(message)" }
            return "Erreur HTTP \(status)."
        case .provider(let message):
            return message
        case .decoding(let message):
            return "Réponse illisible : \(message)"
        case .noData:
            return "Aucune donnée pour ce symbole / cette unité de temps."
        }
    }
}
