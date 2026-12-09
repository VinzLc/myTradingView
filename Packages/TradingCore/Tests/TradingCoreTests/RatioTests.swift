import Foundation
import Testing
@testable import TradingCore

@Suite("Pairs")
struct RatioTests {
    private let btc = Instrument(symbol: "BTCUSDT", name: "Bitcoin / TetherUS", source: .binance, assetClass: .crypto,
                                 exchange: "Binance", currency: "USDT")
    private let sol = Instrument(symbol: "SOLUSDT", name: "SOL / USDT", source: .binance, assetClass: .crypto,
                                 exchange: "Binance", currency: "USDT")
    private let tesla = Instrument(symbol: "TSLA", name: "Tesla, Inc.", source: .yahoo, assetClass: .stock, exchange: "NASDAQ")
    private let spacex = Instrument(symbol: "SPCX", name: "Space Exploration Technologies Corp.", source: .yahoo,
                                    assetClass: .stock, exchange: "NASDAQ")

    @Test func pairInstrument() {
        let pair = Instrument.ratio(btc, sol)
        #expect(pair.symbol == "binance:BTCUSDT/binance:SOLUSDT")
        #expect(pair.id == "ratio:binance:BTCUSDT/binance:SOLUSDT")
        #expect(pair.displaySymbol == "BTC/SOL")
        #expect(pair.name == "Bitcoin / SOL")
        #expect(pair.exchange == "Binance")
        #expect(pair.isRealtime)
        #expect(!pair.usesYahoo)
        #expect(pair.ratioLegs?.base.symbol == "BTCUSDT")
        #expect(pair.ratioLegs?.quote.assetClass == .crypto)

        let stocks = Instrument.ratio(tesla, spacex)
        #expect(stocks.displaySymbol == "TSLA/SPCX")
        #expect(stocks.name == "Tesla, Inc. / Space Exploration Technologies Corp.")
        #expect(!stocks.isRealtime)
        #expect(stocks.usesYahoo)
        #expect(stocks.sourcesDisplayName == "Yahoo Finance")
        #expect(Instrument.ratio(btc, tesla).sourcesDisplayName == "Binance et Yahoo Finance")
        #expect(Instrument.ratio(btc, tesla).exchange == "Binance / NASDAQ")

        // The symbol alone gives the legs back (saved watchlists, alerts, links).
        let parsed = RatioSymbol("yahoo:^GSPC/binance:BTCUSDT")
        #expect(parsed?.base == RatioSymbol.Leg(source: .yahoo, symbol: "^GSPC"))
        #expect(parsed?.quote.displaySymbol == "BTC")
        #expect(RatioSymbol("BTCUSDT") == nil)
        #expect(RatioSymbol("binance:BTCUSDT/ratio:X") == nil)
        #expect(RatioSymbol("binance:/yahoo:TSLA") == nil)
    }

    @Test func barsAreTheRatioOfTheLegs() {
        let base = [Candle(time: 0, open: 100, high: 130, low: 90, close: 120),
                    Candle(time: 60, open: 120, high: 125, low: 110, close: 110),
                    Candle(time: 120, open: 110, high: 112, low: 100, close: 105)]
        let quote = [Candle(time: 0, open: 50, high: 55, low: 45, close: 40),
                     Candle(time: 120, open: 10, high: 12, low: 9, close: 7)]
        let bars = RatioProvider.combine(base, quote, interval: .m1)
        // The bar at 60 has no partner (the quote's bar at 0 is a full bar older): left out.
        #expect(bars.map(\.time) == [0, 120])
        #expect(bars[0].open == 2)
        #expect(bars[0].close == 3)
        #expect(bars[0].high == 3)
        #expect(bars[0].low == 2)
        #expect(bars[1].close == 15)
        #expect(bars[1].volume == 0)
    }

    @Test func legsKeepingOtherHoursAreMatchedWithinABar() {
        // Bitcoin's day starts at 00:00 UTC, a US stock's at 14:30 UTC.
        let day = 86_400.0
        let crypto = (0..<4).map { Candle(time: Double($0) * day, open: 10, high: 10, low: 10, close: 10) }
        let stock = [Candle(time: 14.5 * 3_600, open: 5, high: 5, low: 5, close: 5),
                     Candle(time: day + 14.5 * 3_600, open: 2, high: 2, low: 2, close: 2)]
        let bars = RatioProvider.combine(crypto, stock, interval: .d1)
        #expect(bars.map(\.time) == [day, 2 * day])
        #expect(bars.map(\.close) == [2, 5])
        // The other way round, the stock's days meet the crypto's.
        #expect(RatioProvider.combine(stock, crypto, interval: .d1).map(\.close) == [0.5, 0.2])
    }

    @Test func quoteOfAPair() {
        let now = Date()
        let a = Quote(price: 300, changePercent: 10, time: now)
        let b = Quote(price: 150, changePercent: -50, time: now.addingTimeInterval(-5),
                      extended: ExtendedHoursQuote(session: .postMarket, price: 100, changePercent: -33))
        let pair = RatioProvider.quote(a, b)
        #expect(pair?.price == 2)
        #expect(abs((pair?.changePercent ?? 0) - 120) < 1e-9)
        #expect(pair?.time == now)
        #expect(pair?.extended?.session == .postMarket)
        #expect(pair?.extended?.price == 3)
        #expect(abs((pair?.extended?.changePercent ?? 0) - 50) < 1e-9)
        #expect(RatioProvider.quote(a, Quote(price: 0, changePercent: nil, time: now)) == nil)
        #expect(RatioProvider.quote(a, Quote(price: 2, changePercent: nil, time: now))?.changePercent == nil)
    }

    @Test func queriesNamingAPair() {
        #expect(RatioQuery.sides(of: "BTC/SOL")! == ("BTC", "SOL"))
        #expect(RatioQuery.sides(of: "tsla:spcx")! == ("TSLA", "SPCX"))
        #expect(RatioQuery.sides(of: " TSLA / SPCX ")! == ("TSLA", "SPCX"))
        #expect(RatioQuery.sides(of: "BTC/") == nil)
        #expect(RatioQuery.sides(of: "BTCSOL") == nil)
        #expect(RatioQuery.sides(of: "A/B/C") == nil)

        let bases: Set = ["BTC", "SOL", "ETH", "S"]
        #expect(RatioQuery.splits(of: "BTCSOL", bases: bases, listed: []).map { "\($0.0)/\($0.1)" } == ["BTC/SOL"])
        #expect(RatioQuery.splits(of: "btc sol", bases: bases, listed: []).count == 1)
        // A pair Binance lists is its own symbol, not a ratio.
        #expect(RatioQuery.splits(of: "SOLBTC", bases: bases, listed: ["SOLBTC"]).isEmpty)
        // Sides of one letter are too short to tell (BTC + "S").
        #expect(RatioQuery.splits(of: "BTCS", bases: bases, listed: []).isEmpty)
    }

    @Test func candidatesFromOneSourceComeFirst() {
        let bitcoinETF = Instrument(symbol: "BTC", name: "Grayscale Bitcoin Mini Trust", source: .yahoo, assetClass: .etf)
        let pairs = RatioQuery.combinations([btc, bitcoinETF], [tesla])
        #expect(pairs.map { "\($0.0.id)/\($0.1.id)" } == ["yahoo:BTC/yahoo:TSLA", "binance:BTCUSDT/yahoo:TSLA"])
        #expect(RatioQuery.combinations([btc], [btc]).isEmpty)
    }

    @Test func pairPlansUseWhatBothLegsServe() {
        let providers = ProviderRegistry()
        let crypto = Instrument.ratio(btc, sol).symbol
        // Binance serves 4h bars: a crypto pair gets them as they are.
        #expect(providers.ratio.plan(for: .h4, symbol: crypto).isNative)
        // Yahoo does not: a stock pair builds them from hours.
        let stocks = Instrument.ratio(tesla, spacex).symbol
        #expect(providers.ratio.plan(for: .h4, symbol: stocks).base == .h1)
        #expect(providers.provider(for: .ratio).nativeIntervals(for: Instrument.ratio(btc, tesla).symbol).contains(.m5))
    }
}

@Suite("Live pairs", .enabled(if: ProcessInfo.processInfo.environment["LIVE_TESTS"] != nil))
struct LiveRatioTests {
    let providers = ProviderRegistry()

    @Test func cryptoPair() async throws {
        let series = try await providers.ratio.candles(symbol: "binance:BTCUSDT/binance:SOLUSDT", interval: .h1, count: 200)
        #expect(series.candles.count >= 190)
        let last = try #require(series.candles.last)
        // Bitcoin is worth hundreds of Solana.
        #expect(last.close > 50 && last.close < 10_000)
        let older = try await providers.ratio.candles(symbol: "binance:BTCUSDT/binance:SOLUSDT", interval: .h1,
                                                      before: series.candles[0].date, count: 100)
        #expect(older.count >= 90)
        #expect(older.last!.time < series.candles[0].time)
    }

    @Test func stockPairAndSearch() async throws {
        let series = try await providers.ratio.candles(symbol: "yahoo:TSLA/yahoo:SPCX", interval: .d1, count: 60)
        #expect(series.candles.count >= 20)
        #expect(series.sessionEnd != nil)

        let found = await providers.ratio.searchPairs("TSLA:SPCX")
        #expect(found.first?.id == "ratio:yahoo:TSLA/yahoo:SPCX")
        let glued = await providers.ratio.searchPairs("BTCSOL")
        #expect(glued.first?.id == "ratio:binance:BTCUSDT/binance:SOLUSDT")
    }

    @Test func pairQuotesAndLiveBars() async throws {
        let symbol = "binance:BTCUSDT/binance:SOLUSDT"
        for await batch in providers.ratio.quotes(symbols: [symbol]) {
            let quote = try #require(batch[symbol])
            #expect(quote.price > 50)
            #expect(quote.changePercent != nil)
            break
        }
        for await bars in providers.ratio.liveCandles(symbol: symbol, interval: .m1) {
            #expect(!bars.isEmpty)
            #expect(bars.last!.close > 50)
            break
        }
    }
}
