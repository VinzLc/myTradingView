import Foundation

/// Stocks, ETFs, indices, forex and futures from Yahoo Finance's public chart API.
/// Unofficial and without API key: fine for personal use, polled (no push).
public struct YahooFinanceProvider: MarketDataProvider {
    public let source: DataSource = .yahoo

    private let http: HTTPClient
    private static let base = "https://query1.finance.yahoo.com"

    public init(session: URLSession = .shared) {
        // A short generic User-Agent is accepted; full browser UAs are often rate-limited (429).
        http = HTTPClient(session: session, headers: ["User-Agent": "Mozilla/5.0", "Accept": "application/json"])
    }

    /// How each timeframe maps onto Yahoo's API and its history limits.
    struct Plan: Sendable {
        let interval: String
        let initialRange: String
        let aggregateHours: Int?
        let historyChunk: TimeInterval
        /// Yahoo only serves intraday data for a limited look-back window.
        let maxLookback: TimeInterval?
        let pollRange: String
        let pollEvery: Duration
    }

    static func plan(for timeframe: Timeframe) -> Plan {
        let day = 86_400.0
        switch timeframe {
        case .m1: return Plan(interval: "1m", initialRange: "5d", aggregateHours: nil, historyChunk: 5 * day, maxLookback: 29 * day, pollRange: "1d", pollEvery: .seconds(10))
        case .m5: return Plan(interval: "5m", initialRange: "1mo", aggregateHours: nil, historyChunk: 20 * day, maxLookback: 59 * day, pollRange: "1d", pollEvery: .seconds(15))
        case .m15: return Plan(interval: "15m", initialRange: "1mo", aggregateHours: nil, historyChunk: 20 * day, maxLookback: 59 * day, pollRange: "5d", pollEvery: .seconds(20))
        case .m30: return Plan(interval: "30m", initialRange: "1mo", aggregateHours: nil, historyChunk: 20 * day, maxLookback: 59 * day, pollRange: "5d", pollEvery: .seconds(30))
        case .h1: return Plan(interval: "60m", initialRange: "6mo", aggregateHours: nil, historyChunk: 120 * day, maxLookback: 729 * day, pollRange: "5d", pollEvery: .seconds(30))
        case .h4: return Plan(interval: "60m", initialRange: "1y", aggregateHours: 4, historyChunk: 180 * day, maxLookback: 729 * day, pollRange: "1mo", pollEvery: .seconds(60))
        case .d1: return Plan(interval: "1d", initialRange: "2y", aggregateHours: nil, historyChunk: 5 * 365 * day, maxLookback: nil, pollRange: "5d", pollEvery: .seconds(60))
        case .w1: return Plan(interval: "1wk", initialRange: "10y", aggregateHours: nil, historyChunk: 20 * 365 * day, maxLookback: nil, pollRange: "3mo", pollEvery: .seconds(120))
        case .mn1: return Plan(interval: "1mo", initialRange: "max", aggregateHours: nil, historyChunk: 50 * 365 * day, maxLookback: nil, pollRange: "1y", pollEvery: .seconds(300))
        }
    }

    // MARK: Candles

    public func candles(symbol: String, timeframe: Timeframe) async throws -> CandleSeries {
        let plan = Self.plan(for: timeframe)
        let result = try await fetchChart(symbol: symbol, interval: plan.interval, range: plan.initialRange)
        let timeZone = result.meta.timeZone
        let candles = Self.process(Self.candles(from: result), plan: plan, timeframe: timeframe, timeZone: timeZone)
        guard !candles.isEmpty else { throw MarketDataError.noData }
        return CandleSeries(candles: candles, timeZone: timeZone, pricePrecision: result.meta.priceHint, currency: result.meta.currency)
    }

    public func candles(symbol: String, timeframe: Timeframe, before date: Date) async throws -> [Candle] {
        let plan = Self.plan(for: timeframe)
        let end = date.timeIntervalSince1970
        let day = 86_400.0
        var start = ((end - plan.historyChunk) / day).rounded(.down) * day
        if let maxLookback = plan.maxLookback {
            let earliest = ((Date().timeIntervalSince1970 - maxLookback) / day).rounded(.up) * day
            start = max(start, earliest)
        }
        guard start < end - 60 else { return [] }

        let result: YahooChartResponse.Result
        do {
            result = try await fetchChart(symbol: symbol, interval: plan.interval, period: (start, end))
        } catch MarketDataError.http(let status, _) where (400..<500).contains(status) && status != 429 {
            return [] // Outside of what Yahoo serves for this interval.
        } catch MarketDataError.noData {
            return []
        }
        let candles = Self.process(Self.candles(from: result), plan: plan, timeframe: timeframe, timeZone: result.meta.timeZone)
        return candles.filter { $0.time < end }
    }

    public func liveCandles(symbol: String, timeframe: Timeframe) -> AsyncStream<[Candle]> {
        let plan = Self.plan(for: timeframe)
        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if let result = try? await fetchChart(symbol: symbol, interval: plan.interval, range: plan.pollRange) {
                        let candles = Self.process(Self.candles(from: result), plan: plan, timeframe: timeframe, timeZone: result.meta.timeZone)
                        if !candles.isEmpty { continuation.yield(candles) }
                    }
                    try? await Task.sleep(for: plan.pollEvery)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func quotes(symbols: [String]) -> AsyncStream<[String: Quote]> {
        AsyncStream { continuation in
            guard !symbols.isEmpty else {
                continuation.finish()
                return
            }
            let task = Task {
                while !Task.isCancelled {
                    for chunk in symbols.chunked(into: 10) {
                        if let quotes = try? await fetchSpark(symbols: chunk), !quotes.isEmpty {
                            continuation.yield(quotes)
                        }
                    }
                    try? await Task.sleep(for: .seconds(20))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func search(_ query: String) async throws -> [Instrument] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let url = URL.build(Self.base + "/v1/finance/search", [
            ("q", trimmed), ("quotesCount", "20"), ("newsCount", "0"), ("listsCount", "0"), ("enableFuzzyQuery", "false"),
        ])
        let response = try await http.decode(YahooSearchResponse.self, from: url)
        return (response.quotes ?? []).compactMap { quote in
            guard let symbol = quote.symbol, quote.quoteType?.uppercased() != "OPTION" else { return nil }
            return Instrument(
                symbol: symbol,
                name: quote.longname ?? quote.shortname ?? symbol,
                source: .yahoo,
                assetClass: AssetClass(yahooType: quote.quoteType),
                exchange: quote.exchDisp ?? quote.exchange
            )
        }
    }

    // MARK: Requests

    func fetchChart(symbol: String, interval: String, range: String? = nil, period: (TimeInterval, TimeInterval)? = nil) async throws -> YahooChartResponse.Result {
        var query = [("interval", interval), ("includePrePost", "false")]
        if let range { query.append(("range", range)) }
        if let period {
            query.append(("period1", String(Int(period.0))))
            query.append(("period2", String(Int(period.1))))
        }
        let path = Self.base + "/v8/finance/chart/" + URL.percentEncode(symbol)
        let response = try await http.decode(YahooChartResponse.self, from: .build(path, query))
        if let error = response.chart.error {
            throw MarketDataError.provider(error.description ?? error.code ?? "Erreur Yahoo Finance")
        }
        guard let result = response.chart.result?.first else { throw MarketDataError.noData }
        return result
    }

    func fetchSpark(symbols: [String]) async throws -> [String: Quote] {
        let url = URL.build(Self.base + "/v7/finance/spark", [
            ("symbols", symbols.joined(separator: ",")), ("range", "1d"), ("interval", "1d"),
        ])
        let response = try await http.decode(YahooSparkResponse.self, from: url)
        var quotes: [String: Quote] = [:]
        for item in response.spark.result ?? [] {
            guard let meta = item.response?.first?.meta, let price = meta.regularMarketPrice else { continue }
            let previous = meta.chartPreviousClose ?? meta.previousClose
            let change = meta.regularMarketChangePercent ?? previous.flatMap { $0 > 0 ? (price - $0) / $0 * 100 : nil }
            let time = meta.regularMarketTime.map { Date(timeIntervalSince1970: $0) } ?? Date()
            quotes[item.symbol] = Quote(price: price, changePercent: change, time: time)
        }
        return quotes
    }

    // MARK: Parsing

    static func candles(from result: YahooChartResponse.Result) -> [Candle] {
        guard let timestamps = result.timestamp, let quote = result.indicators.quote?.first else { return [] }
        var candles: [Candle] = []
        candles.reserveCapacity(timestamps.count)
        for (i, time) in timestamps.enumerated() {
            guard let open = value(quote.open, i), let high = value(quote.high, i),
                  let low = value(quote.low, i), let close = value(quote.close, i) else { continue }
            candles.append(Candle(time: time, open: open, high: high, low: low, close: close, volume: value(quote.volume, i) ?? 0))
        }
        return candles
    }

    static func process(_ raw: [Candle], plan: Plan, timeframe: Timeframe, timeZone: TimeZone) -> [Candle] {
        if let hours = plan.aggregateHours {
            let hourly = CandleProcessing.normalize(raw, timeframe: .h1, timeZone: timeZone)
            return CandleProcessing.aggregate(hourly, hours: hours, timeZone: timeZone)
        }
        return CandleProcessing.normalize(raw, timeframe: timeframe, timeZone: timeZone)
    }

    private static func value(_ array: [Double?]?, _ index: Int) -> Double? {
        guard let array, index < array.count else { return nil }
        return array[index]
    }
}

// MARK: - Wire formats

struct YahooChartResponse: Decodable {
    struct Chart: Decodable {
        let result: [Result]?
        let error: APIError?
    }

    struct APIError: Decodable {
        let code: String?
        let description: String?
    }

    struct Result: Decodable {
        let meta: Meta
        let timestamp: [Double]?
        let indicators: Indicators
    }

    struct Meta: Decodable {
        let symbol: String?
        let currency: String?
        let exchangeTimezoneName: String?
        let instrumentType: String?
        let priceHint: Int?
        let regularMarketPrice: Double?
        let regularMarketChangePercent: Double?
        let regularMarketTime: Double?
        let chartPreviousClose: Double?
        let previousClose: Double?

        var timeZone: TimeZone {
            exchangeTimezoneName.flatMap(TimeZone.init(identifier:)) ?? .gmt
        }
    }

    struct Indicators: Decodable {
        let quote: [QuoteArrays]?
    }

    struct QuoteArrays: Decodable {
        let open: [Double?]?
        let high: [Double?]?
        let low: [Double?]?
        let close: [Double?]?
        let volume: [Double?]?
    }

    let chart: Chart
}

struct YahooSparkResponse: Decodable {
    struct Spark: Decodable {
        let result: [Item]?
    }

    struct Item: Decodable {
        let symbol: String
        let response: [YahooChartResponse.Result]?
    }

    let spark: Spark
}

struct YahooSearchResponse: Decodable {
    struct Item: Decodable {
        let symbol: String?
        let shortname: String?
        let longname: String?
        let quoteType: String?
        let exchange: String?
        let exchDisp: String?
    }

    let quotes: [Item]?
}
