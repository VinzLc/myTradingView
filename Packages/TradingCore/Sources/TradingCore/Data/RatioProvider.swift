import Foundation

/// Pairs such as BTC/SOL or TSLA/SPCX: the price of one instrument in units of another, as
/// TradingView charts "BTCUSDT/SOLUSDT". Each leg comes from its own source (Binance, Yahoo);
/// the bars are their ratio, bar for bar, and so are the quotes.
///
/// Bars only tell the ratio at their open and close (the legs' highs and lows need not
/// happen at the same moment), so a pair's bar has its high and low at those two values —
/// pairs are drawn as a line of their closes.
public struct RatioProvider: MarketDataProvider {
    public let source: DataSource = .ratio

    let binance: BinanceProvider
    let yahoo: YahooFinanceProvider

    public init(binance: BinanceProvider, yahoo: YahooFinanceProvider) {
        self.binance = binance
        self.yahoo = yahoo
    }

    private func provider(_ leg: RatioSymbol.Leg) -> any MarketDataProvider {
        leg.source == .yahoo ? yahoo : binance
    }

    /// Intervals both Binance and Yahoo serve.
    public var nativeIntervals: [Timeframe] {
        binance.nativeIntervals.filter(yahoo.nativeIntervals.contains)
    }

    public func nativeIntervals(for symbol: String) -> [Timeframe] {
        guard let pair = RatioSymbol(symbol) else { return nativeIntervals }
        let quoteIntervals = provider(pair.quote).nativeIntervals
        return provider(pair.base).nativeIntervals.filter(quoteIntervals.contains)
    }

    // MARK: Candles

    public func candles(symbol: String, interval: Timeframe, count: Int) async throws -> CandleSeries {
        guard let pair = RatioSymbol(symbol) else { throw MarketDataError.invalidRequest }
        async let baseSeries = provider(pair.base).candles(symbol: pair.base.symbol, interval: interval, count: count)
        async let quoteSeries = provider(pair.quote).candles(symbol: pair.quote.symbol, interval: interval, count: count)
        let (base, quote) = try await (baseSeries, quoteSeries)
        let candles = Self.combine(base.candles, quote.candles, interval: interval)
        guard !candles.isEmpty else { throw MarketDataError.noData }
        // The sessions of the leg that has some (a stock against a crypto trades in its hours).
        let session = base.sessionEnd != nil || quote.sessionEnd == nil ? base : quote
        return CandleSeries(candles: candles, timeZone: session.timeZone, sessionStart: session.sessionStart,
                            sessionEnd: session.sessionEnd)
    }

    public func candles(symbol: String, interval: Timeframe, before date: Date, count: Int) async throws -> [Candle] {
        guard let pair = RatioSymbol(symbol) else { throw MarketDataError.invalidRequest }
        async let baseBars = provider(pair.base).candles(symbol: pair.base.symbol, interval: interval, before: date, count: count)
        async let quoteBars = provider(pair.quote).candles(symbol: pair.quote.symbol, interval: interval, before: date, count: count)
        let (base, quote) = try await (baseBars, quoteBars)
        return Self.combine(base, quote, interval: interval)
    }

    /// The pair's bars: each bar of `base` divided by the bar of `quote` at the same time or,
    /// when the legs keep different hours, by the last one opened less than a bar earlier.
    /// Bars without such a partner are left out.
    public static func combine(_ base: [Candle], _ quote: [Candle], interval: Timeframe) -> [Candle] {
        var result: [Candle] = []
        result.reserveCapacity(base.count)
        var j = 0
        for bar in base {
            while j + 1 < quote.count, quote[j + 1].time <= bar.time { j += 1 }
            guard j < quote.count, quote[j].time <= bar.time, bar.time - quote[j].time < interval.seconds else { continue }
            let partner = quote[j]
            guard partner.open > 0, partner.close > 0 else { continue }
            let open = bar.open / partner.open
            let close = bar.close / partner.close
            guard open.isFinite, close.isFinite else { continue }
            result.append(Candle(time: bar.time, open: open, high: max(open, close), low: min(open, close), close: close))
        }
        return result
    }

    public func liveCandles(symbol: String, interval: Timeframe) -> AsyncStream<[Candle]> {
        guard let pair = RatioSymbol(symbol) else { return AsyncStream { $0.finish() } }
        let baseStream = provider(pair.base).liveCandles(symbol: pair.base.symbol, interval: interval)
        let quoteStream = provider(pair.quote).liveCandles(symbol: pair.quote.symbol, interval: interval)
        return AsyncStream { continuation in
            let task = Task {
                let book = LiveRatio(interval: interval)
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await batch in baseStream {
                            let bars = await book.update(base: batch)
                            if !bars.isEmpty { continuation.yield(bars) }
                        }
                    }
                    group.addTask {
                        for await batch in quoteStream {
                            let bars = await book.update(quote: batch)
                            if !bars.isEmpty { continuation.yield(bars) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Quotes

    public func quotes(symbols: [String]) -> AsyncStream<[String: Quote]> {
        let pairs = symbols.compactMap { symbol in RatioSymbol(symbol).map { (symbol, $0) } }
        var legs: [DataSource: Set<String>] = [:]
        for (_, pair) in pairs {
            legs[pair.base.source, default: []].insert(pair.base.symbol)
            legs[pair.quote.source, default: []].insert(pair.quote.symbol)
        }
        let streams = legs.map { source, symbols in
            (source, provider(RatioSymbol.Leg(source: source, symbol: "")).quotes(symbols: symbols.sorted()))
        }
        return AsyncStream { continuation in
            guard !pairs.isEmpty else {
                continuation.finish()
                return
            }
            let task = Task {
                let book = RatioQuotes(pairs: pairs)
                await withTaskGroup(of: Void.self) { group in
                    for (source, stream) in streams {
                        group.addTask {
                            for await batch in stream {
                                let quotes = await book.update(source: source, batch)
                                if !quotes.isEmpty { continuation.yield(quotes) }
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The pair's quote from its legs': the day's change of one against the other, and the
    /// pre- / post-market ratio when a leg trades out of its session.
    public static func quote(_ base: Quote, _ quote: Quote) -> Quote? {
        guard quote.price > 0, base.price > 0 else { return nil }
        let price = base.price / quote.price
        var change: Double?
        if let a = base.changePercent, let b = quote.changePercent, b > -100 {
            change = ((1 + a / 100) / (1 + b / 100) - 1) * 100
        }
        var extended: ExtendedHoursQuote?
        if let session = (base.extended ?? quote.extended)?.session {
            let outside = (base.extended?.price ?? base.price) / (quote.extended?.price ?? quote.price)
            if outside.isFinite, outside > 0 {
                extended = ExtendedHoursQuote(session: session, price: outside, changePercent: (outside / price - 1) * 100)
            }
        }
        return Quote(price: price, changePercent: change, time: max(base.time, quote.time), extended: extended)
    }

    // MARK: Search

    public func search(_ query: String) async throws -> [Instrument] {
        await searchPairs(query)
    }

    /// Pairs named by a query: "BTC/SOL", "TSLA:SPCX", or two Binance assets written together
    /// ("BTCSOL", which Binance does not list). Each side is looked up on Binance (its dollar
    /// pair) and on Yahoo; pairs from a single source come first.
    public func searchPairs(_ query: String) async -> [Instrument] {
        let catalog = (try? await binance.catalogEntries()) ?? []
        let dollarBases = Set(catalog.filter { $0.quote == "USDT" }.map(\.base))
        let listed = Set(catalog.map(\.symbol))
        let sides: [(String, String)]
        if let written = RatioQuery.sides(of: query) {
            sides = [written]
        } else {
            sides = RatioQuery.splits(of: query, bases: dollarBases, listed: listed)
        }
        var results: [Instrument] = []
        for (first, second) in sides.prefix(3) {
            async let a = legs(for: first, catalog: catalog)
            async let b = legs(for: second, catalog: catalog)
            let (bases, quotes) = await (a, b)
            for combination in RatioQuery.combinations(bases, quotes) {
                let pair = Instrument.ratio(combination.0, combination.1)
                if !results.contains(where: { $0.id == pair.id }) { results.append(pair) }
            }
        }
        return Array(results.prefix(4))
    }

    /// What a side of a pair can be: Binance's dollar pair of that asset (or that very
    /// Binance symbol), and Yahoo's symbol of that name (or its first result).
    private func legs(for token: String, catalog: [BinanceCatalog.Entry]) async -> [Instrument] {
        var found: [Instrument] = []
        let entry = catalog.first { $0.symbol == token }
            ?? catalog.filter { $0.base == token }.min { BinanceProvider.quoteRank($0.quote) < BinanceProvider.quoteRank($1.quote) }
        if let entry, BinanceProvider.quoteRank(entry.quote) < 3 || entry.symbol == token {
            found.append(Instrument(symbol: entry.symbol, name: "\(entry.base) / \(entry.quote)", source: .binance,
                                    assetClass: .crypto, exchange: "Binance", currency: entry.quote))
        }
        if let results = try? await yahoo.search(token) {
            let exact = results.first { $0.symbol.uppercased() == token || $0.displaySymbol.uppercased() == token }
            if let match = exact ?? (found.isEmpty ? results.first : nil) { found.append(match) }
        }
        return found
    }
}

/// Reading a pair out of what is typed in the search.
public enum RatioQuery {
    /// "BTC/SOL", "TSLA:SPCX", "tsla / spcx" → the two sides, upper-cased.
    public static func sides(of query: String) -> (String, String)? {
        guard let separator = query.firstIndex(where: { $0 == "/" || $0 == ":" }) else { return nil }
        let clean: (Substring) -> String = { $0.uppercased().filter { !$0.isWhitespace } }
        let first = clean(query[..<separator])
        let second = clean(query[query.index(after: separator)...])
        guard !first.isEmpty, !second.isEmpty, !second.contains("/"), !second.contains(":") else { return nil }
        return (first, second)
    }

    /// "BTCSOL" → [("BTC", "SOL")]: the ways to cut the query into two assets that both have a
    /// dollar pair on Binance, unless the query is a pair Binance lists itself (SOLBTC).
    public static func splits(of query: String, bases: Set<String>, listed: Set<String>) -> [(String, String)] {
        let text = query.uppercased().filter { $0.isLetter || $0.isNumber }
        guard text.count >= 4, !listed.contains(text) else { return [] }
        var result: [(String, String)] = []
        for cut in 2...(text.count - 2) {
            let first = String(text.prefix(cut))
            let second = String(text.dropFirst(cut))
            if bases.contains(first), bases.contains(second) { result.append((first, second)) }
        }
        return result
    }

    /// Pairs of candidates in order: both from Binance, both from Yahoo, then mixed.
    static func combinations(_ bases: [Instrument], _ quotes: [Instrument]) -> [(Instrument, Instrument)] {
        var result: [(Instrument, Instrument)] = []
        for (a, b) in [(DataSource.binance, DataSource.binance), (.yahoo, .yahoo), (.binance, .yahoo), (.yahoo, .binance)] {
            if let base = bases.first(where: { $0.source == a }), let quote = quotes.first(where: { $0.source == b }),
               base.id != quote.id {
                result.append((base, quote))
            }
        }
        return result
    }
}

/// The legs' latest bars, to turn each live update of either into bars of the pair.
private actor LiveRatio {
    let interval: Timeframe
    private var base: [Candle] = []
    private var quote: [Candle] = []
    private static let kept = 1_000

    init(interval: Timeframe) {
        self.interval = interval
    }

    /// The pair's bars over the updated stretch of the base.
    func update(base batch: [Candle]) -> [Candle] {
        guard let first = batch.first else { return [] }
        base.mergeTail(batch)
        if base.count > Self.kept * 2 { base.removeFirst(base.count - Self.kept) }
        return RatioProvider.combine(base.filter { $0.time >= first.time }, quote, interval: interval)
    }

    /// The pair's bars over the updated stretch of the quote.
    func update(quote batch: [Candle]) -> [Candle] {
        guard let first = batch.first else { return [] }
        quote.mergeTail(batch)
        if quote.count > Self.kept * 2 { quote.removeFirst(quote.count - Self.kept) }
        return RatioProvider.combine(base.filter { $0.time >= first.time }, quote, interval: interval)
    }
}

/// The legs' latest quotes, to turn each update of either into quotes of the pairs.
private actor RatioQuotes {
    private let pairs: [(symbol: String, pair: RatioSymbol)]
    private var legs: [String: Quote] = [:]

    init(pairs: [(String, RatioSymbol)]) {
        self.pairs = pairs.map { (symbol: $0.0, pair: $0.1) }
    }

    func update(source: DataSource, _ batch: [String: Quote]) -> [String: Quote] {
        var touched = Set<String>()
        for (symbol, quote) in batch {
            let id = RatioSymbol.Leg(source: source, symbol: symbol).id
            legs[id] = quote
            touched.insert(id)
        }
        var result: [String: Quote] = [:]
        for (symbol, pair) in pairs where touched.contains(pair.base.id) || touched.contains(pair.quote.id) {
            if let base = legs[pair.base.id], let quote = legs[pair.quote.id], let ratio = RatioProvider.quote(base, quote) {
                result[symbol] = ratio
            }
        }
        return result
    }
}
