import Foundation
import Testing
@testable import TradingCore

@Suite("Liquidation heatmap")
struct LiquidationTests {
    let settings = LiquidationModelSettings()

    @Test func liquidationPrices() {
        #expect(abs(settings.longLiquidationPrice(entry: 100, leverage: 10) - 90.5) < 1e-9)
        #expect(abs(settings.shortLiquidationPrice(entry: 100, leverage: 10) - 109.5) < 1e-9)
        #expect(abs(settings.longLiquidationPrice(entry: 100, leverage: 100) - 99.5) < 1e-9)
    }

    /// Flat candles at 100 (high 100.1, low 99.9) every 15 minutes: they never reach the
    /// 100x levels (99.5 / 100.5) nor the small smoothing spread around them.
    func flatCandles(_ count: Int) -> [Candle] {
        (0..<count).map { Candle(time: Double($0) * 900, open: 100, high: 100.1, low: 99.9, close: 100, volume: 1) }
    }

    func openInterest(_ values: [Double]) -> [OpenInterestPoint] {
        values.enumerated().map { i, value in OpenInterestPoint(time: Double(i + 1) * 900, contracts: value / 100, notional: value) }
    }

    @Test func newPositionsAccumulateOnBothSides() throws {
        let map = try #require(LiquidationHeatmapBuilder.build(
            candles: flatCandles(10), openInterest: openInterest([1_000, 2_000]), period: 900, settings: settings))
        #expect(abs(map.currentLongs.reduce(0, +) - 1_000) < 1e-6)
        #expect(abs(map.currentShorts.reduce(0, +) - 1_000) < 1e-6)
        // The 10x long cluster sits around 90.5 (30 % of the new longs).
        let longs = map.clusters().filter { $0.side == .long }
        #expect(longs.contains { abs($0.price - 90.5) < map.binSize * 2 && abs($0.notional - 300) < 1 })
        #expect(map.columns == 1)
    }

    @Test func sweptLevelsDisappear() throws {
        var candles = flatCandles(4)
        // The third candle dives to 89: every long level above it is liquidated (10x and more).
        candles[2] = Candle(time: 1_800, open: 100, high: 100.1, low: 89, close: 99, volume: 1)
        let map = try #require(LiquidationHeatmapBuilder.build(
            candles: candles, openInterest: openInterest([1_000, 2_000, 2_000, 2_000]), period: 900, settings: settings))
        // Only the 5x longs (10 % of 1000, around 80.5) survive.
        #expect(abs(map.currentLongs.reduce(0, +) - 100) < 1e-6)
        #expect(abs(map.currentShorts.reduce(0, +) - 1_000) < 1e-6)
        // The column history keeps the state before the sweep.
        let before = (0..<map.bins).reduce(Float(0)) { $0 + map.value(column: 0, bin: $1) }
        #expect(abs(before - 2_000) < 0.5)
        // The dive swept the 10x to 100x longs (90 % of 1 000), and no shorts.
        #expect(abs(Double(map.sweptLongs.reduce(0, +)) - 900) < 0.5)
        #expect(map.sweptShorts.allSatisfy { $0 == 0 })
    }

    @Test func closedPositionsShrinkProportionally() throws {
        let map = try #require(LiquidationHeatmapBuilder.build(
            candles: flatCandles(4), openInterest: openInterest([1_000, 2_000, 1_000]), period: 900, settings: settings))
        // Open interest halves: pending liquidations halve too.
        #expect(abs(map.currentLongs.reduce(0, +) - 500) < 1e-6)
    }

    @Test func clustersAreSortedAndSeparated() throws {
        let map = try #require(LiquidationHeatmapBuilder.build(
            candles: flatCandles(10), openInterest: openInterest([1_000, 2_000]), period: 900, settings: settings))
        let clusters = map.clusters()
        #expect(clusters == clusters.sorted { $0.notional > $1.notional })
        // 5 leverage tiers on each side.
        #expect(clusters.filter { $0.side == .long }.count == 5)
        #expect(clusters.filter { $0.side == .short }.count == 5)
    }

    @Test func intensityScaleIgnoresFarLevels() throws {
        // Candles between 95 and 105: the 5x / 10x levels pile up outside that range.
        let candles = (0..<40).map { i in
            let mid = 100 + 5 * sin(Double(i) / 3)
            return Candle(time: Double(i) * 900, open: mid, high: mid + 0.2, low: mid - 0.2, close: mid, volume: 1)
        }
        let growing = (0..<40).map { 1_000 + Double($0) * 100 }
        let map = try #require(LiquidationHeatmapBuilder.build(
            candles: candles, openInterest: openInterest(growing), period: 900, settings: settings))
        let scale = try #require(map.intensityScale())
        #expect(scale.base > 0)
        #expect(scale.base < scale.reference)
        #expect(map.tradedRange.lowerBound >= 94.7 && map.tradedRange.upperBound <= 105.3)
        // Nothing within the traded range is as large as the far 10x pile-ups.
        let largest = (0..<map.columns).flatMap { c in (0..<map.bins).map { map.value(column: c, bin: $0) } }.max() ?? 0
        #expect(scale.reference < largest)
    }

    @Test func forceOrderDecoding() throws {
        let json = #"{"e":"forceOrder","E":1568014460893,"o":{"s":"BTCUSDT","S":"SELL","o":"LIMIT","f":"IOC","q":"0.014","p":"9910","ap":"9910","X":"FILLED","l":"0.014","z":"0.014","T":1568014460893}}"#
        let event = try #require(try JSONDecoder().decode(ForceOrderEvent.self, from: Data(json.utf8)).event)
        #expect(event.side == .long)
        #expect(abs(event.notional - 138.74) < 1e-9)
    }
}

extension LiveAPITests {
    @Test func binanceFuturesOpenInterestAndHeatmap() async throws {
        let futures = BinanceFuturesProvider()
        let end = Date()
        let start = end.addingTimeInterval(-7 * 86_400)
        async let oi = futures.openInterest(symbol: "SOLUSDT", period: .m15, from: start, to: end)
        async let bars = futures.candles(symbol: "SOLUSDT", interval: .m15, from: start, to: end)
        let (points, candles) = try await (oi, bars)
        #expect(points.count > 600)
        #expect(candles.count > 600)
        let map = try #require(LiquidationHeatmapBuilder.build(candles: candles, openInterest: points, period: 900))
        #expect(map.columns > 600)
        #expect(!map.clusters().isEmpty)
    }
}
