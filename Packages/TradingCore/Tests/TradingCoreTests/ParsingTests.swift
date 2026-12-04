import Foundation
import Testing
@testable import TradingCore

@Suite("Parsing")
struct ParsingTests {
    @Test func binanceKlines() throws {
        let json = """
        [[1795806000000,"59913.05000000","60047.24000000","59832.00000000","59910.33000000","326.87836000",1795809599999,"19592732.55978440",96612,"158.09411000","9475517.45317840","0"]]
        """
        let rows = try JSONDecoder().decode([BinanceKline].self, from: Data(json.utf8))
        #expect(rows.count == 1)
        #expect(rows[0].candle.time == 1_795_806_000)
        #expect(rows[0].candle.high == 60_047.24)
        #expect(rows[0].candle.volume == 326.87836)
    }

    @Test func binanceStreamEvents() throws {
        let kline = """
        {"e":"kline","E":1672515782136,"s":"BTCUSDT","k":{"t":1672515780000,"T":1672515839999,"s":"BTCUSDT","i":"1m","o":"0.0010","c":"0.0020","h":"0.0025","l":"0.0015","v":"1000","x":false}}
        """
        let event = try JSONDecoder().decode(BinanceKlineEvent.self, from: Data(kline.utf8))
        #expect(event.k.candle.close == 0.002)
        #expect(event.k.candle.time == 1_672_515_780)

        let ticker = """
        {"stream":"btcusdt@miniTicker","data":{"e":"24hrMiniTicker","E":1672515782136,"s":"BTCUSDT","c":"110","o":"100","h":"120","l":"90","v":"1","q":"1"}}
        """
        let message = try JSONDecoder().decode(BinanceStreamMessage<BinanceMiniTicker>.self, from: Data(ticker.utf8))
        #expect(message.data.quote?.price == 110)
        #expect(abs((message.data.quote?.changePercent ?? 0) - 10) < 1e-9)
    }

    @Test func tickSizeDecimals() {
        #expect(BinanceProvider.decimals(fromTickSize: "0.01000000") == 2)
        #expect(BinanceProvider.decimals(fromTickSize: "1.00000000") == 0)
        #expect(BinanceProvider.decimals(fromTickSize: "0.00000001") == 8)
    }

    @Test func yahooChartWithNulls() throws {
        let json = """
        {"chart":{"result":[{"meta":{"currency":"USD","symbol":"AAPL","exchangeTimezoneName":"America/New_York","priceHint":2,"regularMarketPrice":358.54},
        "timestamp":[1795185000,1795444200,1795530600],
        "indicators":{"quote":[{"open":[352.87,null,348.06],"high":[354.34,null,354.4],"low":[340.56,null,345.88],"close":[342.56,null,354.07],"volume":[80692500,null,41270400]}]}}],"error":null}}
        """
        let response = try JSONDecoder().decode(YahooChartResponse.self, from: Data(json.utf8))
        let result = try #require(response.chart.result?.first)
        let candles = YahooFinanceProvider.candles(from: result)
        #expect(candles.count == 2)
        #expect(candles[1].close == 354.07)
        #expect(result.meta.timeZone.identifier == "America/New_York")
        #expect(result.meta.priceHint == 2)
    }

    @Test func yahooExtendedHours() throws {
        // A New York stock (EST, UTC−5) on 2026-12-04: session 9:30–16:00 (14:30–21:00 UTC).
        func result(lastBarUTC: String, close: Double, prePost: Bool = true) throws -> YahooChartResponse.Result {
            let formatter = ISO8601DateFormatter()
            let last = formatter.date(from: lastBarUTC)!.timeIntervalSince1970
            let json = """
            {"chart":{"result":[{"meta":{"symbol":"AAPL","exchangeTimezoneName":"America/New_York",
              "regularMarketPrice":100,"hasPrePostMarketData":\(prePost),
              "currentTradingPeriod":{"regular":{"start":1796394600,"end":1796418000}}},
              "timestamp":[\(last - 300),\(last)],
              "indicators":{"quote":[{"open":[99,99],"high":[99,99],"low":[99,99],"close":[99.5,\(close)],"volume":[1,1]}]}}]}}
            """
            return try #require(try JSONDecoder().decode(YahooChartResponse.self, from: Data(json.utf8)).chart.result?.first)
        }
        let pre = try #require(YahooFinanceProvider.extendedHours(try result(lastBarUTC: "2026-12-04T13:00:00Z", close: 102)))
        #expect(pre.session == .preMarket && pre.price == 102 && abs(pre.changePercent - 2) < 1e-9)
        #expect(YahooFinanceProvider.extendedHours(try result(lastBarUTC: "2026-12-04T17:00:00Z", close: 101)) == nil)
        let post = try #require(YahooFinanceProvider.extendedHours(try result(lastBarUTC: "2026-12-04T23:55:00Z", close: 99)))
        #expect(post.session == .postMarket && abs(post.changePercent + 1) < 1e-9)
        // Indices, currencies, crypto: no extended hours.
        #expect(YahooFinanceProvider.extendedHours(try result(lastBarUTC: "2026-12-04T13:00:00Z", close: 102, prePost: false)) == nil)
    }

    @Test func yahooErrorMessageIsExtracted() {
        let json = """
        {"chart":{"result":null,"error":{"code":"Unprocessable Entity","description":"5m data not available."}}}
        """
        #expect(HTTPClient.errorMessage(in: Data(json.utf8)) == "5m data not available.")
    }

    @Test func urlEncoding() {
        let url = URL.build("https://example.com/a", [("symbols", "[\"BTCUSDT\"]"), ("q", "^FCHI,EURUSD=X")])
        #expect(url.absoluteString == "https://example.com/a?symbols=%5B%22BTCUSDT%22%5D&q=%5EFCHI%2CEURUSD%3DX")
    }

    @Test func displaySymbol() {
        #expect(Instrument(symbol: "^FCHI", name: "CAC 40", source: .yahoo, assetClass: .index).displaySymbol == "FCHI")
        #expect(Instrument(symbol: "EURUSD=X", name: "EUR/USD", source: .yahoo, assetClass: .forex).displaySymbol == "EURUSD")
        #expect(Instrument(symbol: "BTCUSDT", name: "BTC", source: .binance, assetClass: .crypto).id == "binance:BTCUSDT")
    }
}

/// Hits the real APIs. Run with: `LIVE_TESTS=1 swift test`
@Suite("Live APIs", .enabled(if: ProcessInfo.processInfo.environment["LIVE_TESTS"] != nil))
struct LiveAPITests {
    let providers = ProviderRegistry()

    @Test func binanceCandlesHistoryAndSearch() async throws {
        let series = try await providers.binance.candles(symbol: "BTCUSDT", interval: .h1, count: 1000)
        #expect(series.candles.count == 1000)
        #expect(series.pricePrecision == 2)
        let older = try await providers.binance.candles(symbol: "BTCUSDT", interval: .h1, before: series.candles[0].date, count: 1000)
        #expect(older.count == 1000)
        #expect(older.last!.time < series.candles[0].time)
        let results = try await providers.binance.search("eth")
        #expect(results.first?.symbol == "ETHUSDT")
    }

    @Test func binanceCustomTimeframeFromParallelPages() async throws {
        let plan = providers.binance.plan(for: Timeframe(83, .minute))
        let series = try await providers.binance.candles(symbol: "BTCUSDT", interval: plan.base, count: 120 * plan.factor)
        let times = series.candles.map(\.time)
        #expect(times == times.sorted())
        #expect(Set(times).count == times.count)
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 == 60 }) // contiguous 1-minute bars
        let bars = plan.aggregate(series.candles, timeZone: series.timeZone, sessionStart: series.sessionStart)
        #expect(bars.count >= 118)
    }

    @Test func binanceStreams() async throws {
        var updates = 0
        for await batch in providers.binance.liveCandles(symbol: "BTCUSDT", interval: .m1) {
            #expect(!batch.isEmpty)
            updates += 1
            if updates == 3 { break } // REST catch-up + 2 WebSocket updates
        }
        #expect(updates == 3)
        for await quotes in providers.binance.quotes(symbols: ["BTCUSDT", "ETHUSDT"]) {
            #expect(quotes["BTCUSDT"] != nil)
            break
        }
    }

    @Test(arguments: ["5m", "4h", "D", "W", "184m", "3D"])
    func yahooCandles(label: String) async throws {
        let timeframe = Timeframe(label: label)!
        let plan = providers.yahoo.plan(for: timeframe)
        let series = try await providers.yahoo.candles(symbol: "AAPL", interval: plan.base, count: 200 * plan.factor)
        #expect(series.timeZone.identifier == "America/New_York")
        #expect(series.sessionStart == 9.5 * 3_600)
        // 16:00, or 13:00 on early-close days (e.g. the day after Thanksgiving).
        #expect([13 * 3_600, 16 * 3_600].contains(series.sessionEnd ?? 0))
        let bars = plan.aggregate(series.candles, timeZone: series.timeZone, sessionStart: series.sessionStart)
        #expect(bars.count > 40)
        let times = bars.map(\.time)
        #expect(times == times.sorted())
        let older = try await providers.yahoo.candles(symbol: "AAPL", interval: plan.base, before: series.candles[0].date, count: 200 * plan.factor)
        #expect(older.allSatisfy { $0.time < series.candles[0].time })
    }

    @Test func yahooQuotesAndSearch() async throws {
        let quotes = try await providers.yahoo.fetchSpark(symbols: ["AAPL", "^FCHI", "EURUSD=X"])
        #expect(quotes.count == 3)
        #expect(quotes["^FCHI"]?.changePercent != nil)
        #expect(quotes["^FCHI"]?.extended == nil && quotes["EURUSD=X"]?.extended == nil)
        let results = try await providers.yahoo.search("lvmh")
        #expect(results.contains { $0.symbol == "MC.PA" })
    }
}
