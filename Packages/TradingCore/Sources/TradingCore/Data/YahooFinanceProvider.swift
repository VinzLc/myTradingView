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

    public let nativeIntervals: [Timeframe] = [.m1, .m2, .m5, .m15, .m30, .h1, .d1, .w1, .mn1]

    static func interval(_ timeframe: Timeframe) -> String {
        switch timeframe {
        case .m1: "1m"
        case .m2: "2m"
        case .m5: "5m"
        case .m15: "15m"
        case .m30: "30m"
        case .h1: "60m"
        case .w1: "1wk"
        case .mn1: "1mo"
        default: "1d"
        }
    }

    /// What Yahoo serves for each native interval.
    struct Limits: Sendable {
        /// How far back the interval is available (intraday data is limited).
        let maxLookback: TimeInterval?
        /// Longest window per request (1-minute data: 7 days).
        let maxSpanPerRequest: TimeInterval?
        let pollRange: String
        let pollEvery: Duration
    }

    static func limits(for interval: Timeframe) -> Limits {
        let day = 86_400.0
        switch interval {
        case .m1: return Limits(maxLookback: 29 * day, maxSpanPerRequest: 7 * day, pollRange: "1d", pollEvery: .seconds(10))
        case .m2, .m5: return Limits(maxLookback: 59 * day, maxSpanPerRequest: nil, pollRange: "1d", pollEvery: .seconds(15))
        case .m15, .m30: return Limits(maxLookback: 59 * day, maxSpanPerRequest: nil, pollRange: "5d", pollEvery: .seconds(20))
        case .h1: return Limits(maxLookback: 729 * day, maxSpanPerRequest: nil, pollRange: "5d", pollEvery: .seconds(30))
        case .w1: return Limits(maxLookback: nil, maxSpanPerRequest: nil, pollRange: "3mo", pollEvery: .seconds(120))
        case .mn1: return Limits(maxLookback: nil, maxSpanPerRequest: nil, pollRange: "1y", pollEvery: .seconds(300))
        default: return Limits(maxLookback: nil, maxSpanPerRequest: nil, pollRange: "5d", pollEvery: .seconds(60))
        }
    }

    /// Calendar time needed for `count` bars, assuming the shortest sessions
    /// (stocks: 6.5 trading hours a day, 5 days a week). 24/7 markets get more bars.
    static func span(for count: Int, interval: Timeframe) -> TimeInterval {
        let bars = Double(max(count, 1))
        switch interval.unit {
        case .minute, .hour: return bars * interval.seconds * (24 / 6.5) * (7.0 / 5.0) + 3 * 86_400
        case .day: return bars * interval.seconds * (7.0 / 5.0) + 5 * 86_400
        case .week, .month: return bars * interval.seconds + 31 * 86_400
        }
    }

    // MARK: Candles

    public func candles(symbol: String, interval: Timeframe, count: Int) async throws -> CandleSeries {
        let now = Date().timeIntervalSince1970
        var start = now - Self.span(for: count, interval: interval)
        if let maxLookback = Self.limits(for: interval).maxLookback {
            start = max(start, now - maxLookback + 3_600)
        }
        let (candles, meta) = try await fetchWindow(symbol: symbol, interval: interval, from: start, to: now + 60, tolerant: false)
        guard let meta, !candles.isEmpty else { throw MarketDataError.noData }
        return CandleSeries(candles: candles, timeZone: meta.timeZone, pricePrecision: meta.priceHint,
                            currency: meta.currency, sessionStart: meta.sessionStart, sessionEnd: meta.sessionEnd)
    }

    public func candles(symbol: String, interval: Timeframe, before date: Date, count: Int) async throws -> [Candle] {
        let end = date.timeIntervalSince1970
        var start = end - Self.span(for: count, interval: interval)
        if let maxLookback = Self.limits(for: interval).maxLookback {
            start = max(start, Date().timeIntervalSince1970 - maxLookback + 3_600)
        }
        guard start < end - 60 else { return [] }
        let (candles, _) = try await fetchWindow(symbol: symbol, interval: interval, from: start, to: end, tolerant: true)
        return candles.filter { $0.time < end }
    }

    public func liveCandles(symbol: String, interval: Timeframe) -> AsyncStream<[Candle]> {
        let limits = Self.limits(for: interval)
        let name = Self.interval(interval)
        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if let result = try? await fetchChart(symbol: symbol, interval: name, range: limits.pollRange) {
                        let candles = CandleProcessing.normalize(Self.candles(from: result), timeframe: interval, timeZone: result.meta.timeZone)
                        if !candles.isEmpty { continuation.yield(candles) }
                    }
                    try? await Task.sleep(for: limits.pollEvery)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Candles between two dates, split in several requests when Yahoo limits the window.
    /// `tolerant`: windows Yahoo refuses (too old for the interval) are skipped instead of failing.
    func fetchWindow(symbol: String, interval: Timeframe, from start: TimeInterval, to end: TimeInterval,
                     tolerant: Bool) async throws -> (candles: [Candle], meta: YahooChartResponse.Meta?) {
        var windows: [(TimeInterval, TimeInterval)] = []
        if let chunk = Self.limits(for: interval).maxSpanPerRequest {
            var cursor = end
            while cursor > start {
                windows.append((max(start, cursor - chunk), cursor))
                cursor -= chunk
            }
        } else {
            windows = [(start, end)]
        }
        let name = Self.interval(interval)
        let lenient = tolerant || windows.count > 1
        let results = try await withThrowingTaskGroup(of: (Int, YahooChartResponse.Result?).self) { group in
            for (index, window) in windows.enumerated() {
                group.addTask {
                    do {
                        return (index, try await fetchChart(symbol: symbol, interval: name, period: window))
                    } catch MarketDataError.http(let status, _) where lenient && (400..<500).contains(status) && status != 429 {
                        return (index, nil)
                    } catch MarketDataError.noData where lenient {
                        return (index, nil)
                    }
                }
            }
            var collected: [(Int, YahooChartResponse.Result?)] = []
            for try await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        guard let meta = results.first?.meta else { return ([], nil) }
        var raw: [Candle] = []
        for result in results { raw.append(contentsOf: Self.candles(from: result)) }
        raw.sort { $0.time < $1.time }
        return (CandleProcessing.normalize(raw, timeframe: interval, timeZone: meta.timeZone), meta)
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

    /// Quotes of the day, with the pre- or post-market price when there is one: five-minute
    /// bars including the extended hours, whose last one tells the latest price.
    func fetchSpark(symbols: [String]) async throws -> [String: Quote] {
        let url = URL.build(Self.base + "/v7/finance/spark", [
            ("symbols", symbols.joined(separator: ",")), ("range", "1d"), ("interval", "5m"), ("includePrePost", "true"),
        ])
        let response = try await http.decode(YahooSparkResponse.self, from: url)
        var quotes: [String: Quote] = [:]
        for item in response.spark.result ?? [] {
            guard let result = item.response?.first, let price = result.meta.regularMarketPrice else { continue }
            let meta = result.meta
            let previous = meta.chartPreviousClose ?? meta.previousClose
            let change = meta.regularMarketChangePercent ?? previous.flatMap { $0 > 0 ? (price - $0) / $0 * 100 : nil }
            let time = meta.regularMarketTime.map { Date(timeIntervalSince1970: $0) } ?? Date()
            quotes[item.symbol] = Quote(price: price, changePercent: change, time: time, extended: Self.extendedHours(result))
        }
        return quotes
    }

    /// The pre- or post-market price of `result` (bars fetched with the extended hours): the
    /// last bar's close when it lies before the regular session (pre-market) or after it
    /// (post-market, until the next pre-market), against the last regular close. Nil for what
    /// has no extended hours (indices, currencies, crypto) and during the regular session.
    static func extendedHours(_ result: YahooChartResponse.Result) -> ExtendedHoursQuote? {
        let meta = result.meta
        guard meta.hasPrePostMarketData == true, let regular = meta.regularMarketPrice, regular > 0,
              let end = meta.sessionEnd, let times = result.timestamp,
              let closes = result.indicators.quote?.first?.close else { return nil }
        guard let index = closes.indices.last(where: { $0 < times.count && closes[$0] != nil }),
              let price = closes[index] else { return nil }
        let timeOfDay = meta.localTimeOfDay(times[index])
        let session: ExtendedHoursQuote.Session
        if timeOfDay < meta.sessionStart {
            session = .preMarket
        } else if timeOfDay >= end {
            session = .postMarket
        } else {
            return nil
        }
        return ExtendedHoursQuote(session: session, price: price, changePercent: (price - regular) / regular * 100)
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
        let currentTradingPeriod: TradingPeriods?
        /// US stocks and ETFs: bars before the open and after the close come with `includePrePost`.
        let hasPrePostMarketData: Bool?

        struct TradingPeriods: Decodable {
            struct Period: Decodable {
                let start: Double
                let end: Double?
            }
            let regular: Period?
        }

        var timeZone: TimeZone {
            exchangeTimezoneName.flatMap(TimeZone.init(identifier:)) ?? .gmt
        }

        /// Regular session opening, in seconds after local midnight (9:30 → 34 200).
        var sessionStart: TimeInterval {
            guard let start = currentTradingPeriod?.regular?.start else { return 0 }
            return localTimeOfDay(start)
        }

        /// Regular session close, in seconds after local midnight (16:00 → 57 600);
        /// nil for markets open around the clock (crypto on Yahoo).
        var sessionEnd: TimeInterval? {
            guard let period = currentTradingPeriod?.regular, let end = period.end,
                  end - period.start < 86_400 - 600 else { return nil }
            return localTimeOfDay(end)
        }

        func localTimeOfDay(_ time: TimeInterval) -> TimeInterval {
            let offset = TimeInterval(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: time)))
            let local = (time + offset).truncatingRemainder(dividingBy: 86_400)
            return local < 0 ? local + 86_400 : local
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
