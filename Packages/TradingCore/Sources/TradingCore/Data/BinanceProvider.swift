import Foundation

/// Crypto spot market data from Binance's public endpoints (no API key).
/// REST for history, WebSocket for real-time candles and watchlist tickers.
public struct BinanceProvider: MarketDataProvider {
    public let source: DataSource = .binance

    private let session: URLSession
    private let http: HTTPClient
    private let catalog = BinanceCatalog()
    private static let restBase = "https://data-api.binance.vision/api/v3/"
    private static let streamBase = "wss://data-stream.binance.vision/"

    public init(session: URLSession = .shared) {
        self.session = session
        self.http = HTTPClient(session: session)
    }

    static func interval(_ timeframe: Timeframe) -> String {
        switch timeframe {
        case .m1: "1m"
        case .m5: "5m"
        case .m15: "15m"
        case .m30: "30m"
        case .h1: "1h"
        case .h4: "4h"
        case .d1: "1d"
        case .w1: "1w"
        case .mn1: "1M"
        }
    }

    // MARK: Candles

    public func candles(symbol: String, timeframe: Timeframe) async throws -> CandleSeries {
        async let klines = fetchKlines(symbol: symbol, timeframe: timeframe)
        async let info = catalog.info(for: symbol, provider: self)
        let candles = try await klines
        guard !candles.isEmpty else { throw MarketDataError.noData }
        let meta = await info
        return CandleSeries(candles: candles, timeZone: .gmt, pricePrecision: meta?.pricePrecision, currency: meta?.quote)
    }

    public func candles(symbol: String, timeframe: Timeframe, before date: Date) async throws -> [Candle] {
        let endTime = Int64((date.timeIntervalSince1970 * 1000).rounded()) - 1
        return try await fetchKlines(symbol: symbol, timeframe: timeframe, endTimeMs: endTime)
    }

    func fetchKlines(symbol: String, timeframe: Timeframe, endTimeMs: Int64? = nil, limit: Int = 1000) async throws -> [Candle] {
        var query = [
            ("symbol", symbol.uppercased()),
            ("interval", Self.interval(timeframe)),
            ("limit", String(limit)),
        ]
        if let endTimeMs { query.append(("endTime", String(endTimeMs))) }
        let rows = try await http.decode([BinanceKline].self, from: .build(Self.restBase + "klines", query))
        return rows.map(\.candle)
    }

    // MARK: Streaming

    public func liveCandles(symbol: String, timeframe: Timeframe) -> AsyncStream<[Candle]> {
        let url = URL(string: Self.streamBase + "ws/\(symbol.lowercased())@kline_\(Self.interval(timeframe))")!
        let session = self.session
        return AsyncStream { continuation in
            let task = Task {
                var attempt = 0
                while !Task.isCancelled {
                    do {
                        // Catch up via REST on every (re)connection, then stream.
                        let recent = try await fetchKlines(symbol: symbol, timeframe: timeframe, limit: 500)
                        continuation.yield(recent)
                        try await WebSocketReader.read(url: url, session: session) { data in
                            if let event = try? JSONDecoder().decode(BinanceKlineEvent.self, from: data) {
                                attempt = 0
                                continuation.yield([event.k.candle])
                            }
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }
                    attempt += 1
                    await Task.backoff(attempt: attempt)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func quotes(symbols: [String]) -> AsyncStream<[String: Quote]> {
        let streams = symbols.map { "\($0.lowercased())@miniTicker" }.joined(separator: "/")
        let url = URL(string: Self.streamBase + "stream?streams=\(streams)")!
        let session = self.session
        return AsyncStream { continuation in
            guard !symbols.isEmpty else {
                continuation.finish()
                return
            }
            let task = Task {
                var attempt = 0
                while !Task.isCancelled {
                    do {
                        continuation.yield(try await tickerSnapshot(symbols: symbols))
                        var pending: [String: Quote] = [:]
                        var lastFlush = Date.distantPast
                        try await WebSocketReader.read(url: url, session: session) { data in
                            guard let message = try? JSONDecoder().decode(BinanceStreamMessage<BinanceMiniTicker>.self, from: data) else { return }
                            attempt = 0
                            pending[message.data.s] = message.data.quote
                            // Throttle UI updates to ~1 per second.
                            if Date().timeIntervalSince(lastFlush) >= 1 {
                                continuation.yield(pending)
                                pending.removeAll()
                                lastFlush = Date()
                            }
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }
                    attempt += 1
                    await Task.backoff(attempt: attempt)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func tickerSnapshot(symbols: [String]) async throws -> [String: Quote] {
        let list = "[" + symbols.map { "\"\($0.uppercased())\"" }.joined(separator: ",") + "]"
        let url = URL.build(Self.restBase + "ticker/24hr", [("symbols", list), ("type", "MINI")])
        let rows = try await http.decode([BinanceTicker24h].self, from: url)
        var result: [String: Quote] = [:]
        for row in rows {
            guard let last = Double(row.lastPrice) else { continue }
            let open = Double(row.openPrice) ?? 0
            result[row.symbol] = Quote(
                price: last,
                changePercent: open > 0 ? (last - open) / open * 100 : nil,
                time: Date(timeIntervalSince1970: row.closeTime / 1000)
            )
        }
        return result
    }

    // MARK: Search

    public func search(_ query: String) async throws -> [Instrument] {
        let q = query.uppercased().filter { $0.isLetter || $0.isNumber }
        guard !q.isEmpty else { return [] }
        let entries = try await catalog.entries(provider: self)
        let scored: [(entry: BinanceCatalog.Entry, score: Int)] = entries.compactMap { entry in
            let score: Int
            if entry.symbol == q { score = 0 }
            else if entry.base == q { score = 1 }
            else if entry.symbol.hasPrefix(q) { score = 2 }
            else if entry.base.hasPrefix(q) { score = 3 }
            else if entry.symbol.contains(q) { score = 4 }
            else { return nil }
            return (entry, score)
        }
        let sorted = scored.sorted { a, b in
            if a.score != b.score { return a.score < b.score }
            let qa = Self.quoteRank(a.entry.quote), qb = Self.quoteRank(b.entry.quote)
            if qa != qb { return qa < qb }
            return a.entry.symbol < b.entry.symbol
        }
        return sorted.prefix(40).map { item in
            Instrument(
                symbol: item.entry.symbol,
                name: "\(item.entry.base) / \(item.entry.quote)",
                source: .binance,
                assetClass: .crypto,
                exchange: "Binance",
                currency: item.entry.quote
            )
        }
    }

    static func quoteRank(_ quote: String) -> Int {
        ["USDT", "USDC", "FDUSD", "EUR", "BTC", "ETH", "BNB"].firstIndex(of: quote) ?? 99
    }

    func fetchCatalog() async throws -> [BinanceCatalog.Entry] {
        let url = URL.build(Self.restBase + "exchangeInfo", [("symbolStatus", "TRADING"), ("showPermissionSets", "false")])
        let info = try await http.decode(BinanceExchangeInfo.self, from: url)
        return info.symbols.map(\.entry)
    }

    func fetchSymbolInfo(_ symbol: String) async throws -> BinanceCatalog.Entry? {
        let url = URL.build(Self.restBase + "exchangeInfo", [("symbol", symbol.uppercased()), ("showPermissionSets", "false")])
        return try await http.decode(BinanceExchangeInfo.self, from: url).symbols.first?.entry
    }

    /// "0.01000000" → 2
    static func decimals(fromTickSize tickSize: String) -> Int? {
        guard Double(tickSize) != nil else { return nil }
        guard let dot = tickSize.firstIndex(of: ".") else { return 0 }
        return tickSize[tickSize.index(after: dot)...].reversed().drop(while: { $0 == "0" }).count
    }
}

// MARK: - Symbol catalog (cached in memory and on disk for 24 h)

actor BinanceCatalog {
    struct Entry: Codable, Sendable {
        let symbol: String
        let base: String
        let quote: String
        let pricePrecision: Int?
    }

    private var entries: [Entry]?
    private var bySymbol: [String: Entry] = [:]
    private var loading: Task<[Entry], Error>?

    private static var cacheURL: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "TradingCore", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("binance-symbols.json")
    }

    func entries(provider: BinanceProvider) async throws -> [Entry] {
        if let entries { return entries }
        if let cached = Self.readCache() {
            store(cached)
            return cached
        }
        if let loading { return try await loading.value }
        let task = Task { try await provider.fetchCatalog() }
        loading = task
        defer { loading = nil }
        let fetched = try await task.value
        store(fetched)
        Self.writeCache(fetched)
        return fetched
    }

    func info(for symbol: String, provider: BinanceProvider) async -> Entry? {
        let key = symbol.uppercased()
        if let entry = bySymbol[key] { return entry }
        guard let entry = try? await provider.fetchSymbolInfo(key) else { return nil }
        bySymbol[key] = entry
        return entry
    }

    private func store(_ list: [Entry]) {
        entries = list
        for entry in list { bySymbol[entry.symbol] = entry }
    }

    private static func readCache() -> [Entry]? {
        guard let url = cacheURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 86_400,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }

    private static func writeCache(_ list: [Entry]) {
        guard let url = cacheURL, let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Wire formats

struct BinanceKline: Decodable {
    let candle: Candle

    init(from decoder: any Decoder) throws {
        var row = try decoder.unkeyedContainer()
        let openTime = try row.decode(Double.self)
        let open = try row.decode(String.self)
        let high = try row.decode(String.self)
        let low = try row.decode(String.self)
        let close = try row.decode(String.self)
        let volume = try row.decode(String.self)
        candle = Candle(
            time: openTime / 1000,
            open: Double(open) ?? .nan,
            high: Double(high) ?? .nan,
            low: Double(low) ?? .nan,
            close: Double(close) ?? .nan,
            volume: Double(volume) ?? 0
        )
    }
}

struct BinanceKlineEvent: Decodable {
    struct Kline: Decodable {
        let t: Double
        let o: String
        let h: String
        let l: String
        let c: String
        let v: String

        var candle: Candle {
            Candle(time: t / 1000, open: Double(o) ?? .nan, high: Double(h) ?? .nan,
                   low: Double(l) ?? .nan, close: Double(c) ?? .nan, volume: Double(v) ?? 0)
        }
    }
    let k: Kline
}

struct BinanceStreamMessage<Payload: Decodable>: Decodable {
    let stream: String
    let data: Payload
}

struct BinanceMiniTicker: Decodable {
    let s: String
    let c: String
    let o: String
    let E: Double

    var quote: Quote? {
        guard let last = Double(c) else { return nil }
        let open = Double(o) ?? 0
        return Quote(price: last, changePercent: open > 0 ? (last - open) / open * 100 : nil,
                     time: Date(timeIntervalSince1970: E / 1000))
    }
}

struct BinanceTicker24h: Decodable {
    let symbol: String
    let lastPrice: String
    let openPrice: String
    let closeTime: Double
}

struct BinanceExchangeInfo: Decodable {
    struct Symbol: Decodable {
        struct Filter: Decodable {
            let filterType: String
            let tickSize: String?
        }
        let symbol: String
        let baseAsset: String
        let quoteAsset: String
        let filters: [Filter]

        var entry: BinanceCatalog.Entry {
            let tick = filters.first { $0.filterType == "PRICE_FILTER" }?.tickSize
            return BinanceCatalog.Entry(
                symbol: symbol,
                base: baseAsset,
                quote: quoteAsset,
                pricePrecision: tick.flatMap(BinanceProvider.decimals(fromTickSize:))
            )
        }
    }
    let symbols: [Symbol]
}
