import Foundation
import Testing
@testable import TradingCore

@Suite("Trade signals")
struct SignalTests {
    /// Liquidity of a few bars, with typical amounts of 10 (sweeps) and 100 (pending).
    func liquidity(sweptLongs: [Double], sweptShorts: [Double]? = nil, above: [Double]? = nil, below: [Double]? = nil,
                   covered: Bool = true) -> BarLiquidity {
        let n = sweptLongs.count
        let above = above ?? Array(repeating: 0, count: n)
        let below = below ?? Array(repeating: 0, count: n)
        return BarLiquidity(sweptLongs: sweptLongs, sweptShorts: sweptShorts ?? Array(repeating: 0, count: n),
                            pendingAbove: above, pendingBelow: below,
                            targetAbove: above.map { $0 > 0 ? 104 : nil }, targetBelow: below.map { $0 > 0 ? 96 : nil },
                            covered: Array(repeating: covered, count: n), sweepReference: 10, pendingReference: 100)
    }

    /// Signal of the last bar, with the Trend mean at 100 and a unit of 1
    /// (zone −3 starts at 97, zone +3 at 103).
    func signal(_ candles: [Candle], _ liquidity: BarLiquidity, mean: Double = 100) -> TradeSignal? {
        SignalEngine.evaluate(at: candles.count - 1, candles: candles, mean: Array(repeating: mean, count: candles.count),
                              unit: Array(repeating: 1, count: candles.count), liquidity: liquidity)
    }

    func bar(_ i: Int, open: Double, high: Double, low: Double, close: Double) -> Candle {
        Candle(time: Double(i) * 900, open: open, high: high, low: low, close: close, volume: 1)
    }

    var calm: Candle { bar(0, open: 100, high: 100.3, low: 99.7, close: 100) }
    var dipAndRejection: Candle { bar(1, open: 99, high: 100, low: 96.5, close: 99.5) }

    @Test func everythingAlignedGivesLevel5Long() throws {
        // Zone −4 (3 points), climax sweep (2), rejection (1), target (1).
        let deepDip = bar(1, open: 99, high: 100, low: 95.5, close: 99.5)
        let signal = try #require(signal([calm, deepDip], liquidity(sweptLongs: [0, 20], above: [0, 150])))
        #expect(signal.side == .long)
        #expect(signal.level == 5)
        #expect(signal.zone == -4)
        #expect(signal.rejection)
        #expect(signal.sweepRatio == 2)
        #expect(signal.targetPrice == 104)
    }

    @Test func onlyTheDeepestColorReachesLevel5() throws {
        // The same setup with the low in zone −3 stops at level 4.
        let signal = try #require(signal([calm, dipAndRejection], liquidity(sweptLongs: [0, 20], above: [0, 150])))
        #expect(signal.zone == -3)
        #expect(signal.level == 4)
    }

    @Test func zoneAloneIsNotASignal() {
        #expect(signal([calm, dipAndRejection], liquidity(sweptLongs: [0, 0])) == nil)
    }

    @Test func weakSetupGivesLevel1() throws {
        // Zone −2 (1 point) and a target (1 point): no sweep, no rejection.
        let dip = bar(1, open: 99, high: 99.2, low: 97.8, close: 98)
        let signal = try #require(signal([calm, dip], liquidity(sweptLongs: [0, 0], above: [0, 120])))
        #expect(signal.level == 1)
        #expect(signal.zone == -2)
        #expect(!signal.rejection)
    }

    @Test func withoutRejectionTheLevelStaysLow() throws {
        // Zone −3, climax sweep and target (5 points) but the bar closes at its low.
        let dip = bar(1, open: 99.5, high: 99.6, low: 96.5, close: 96.6)
        let signal = try #require(signal([calm, dip], liquidity(sweptLongs: [0, 30], above: [0, 150])))
        #expect(signal.level == 2)
    }

    @Test func climaxOfThePreviousBarCounts() throws {
        // The cascade happened on bar 1; bar 2 rejects the zone without sweeping more.
        let cascade = bar(1, open: 99.5, high: 99.6, low: 96.8, close: 97)
        let rejection = bar(2, open: 97.6, high: 98.5, low: 96.6, close: 98.3)
        let signal = try #require(signal([calm, cascade, rejection], liquidity(sweptLongs: [0, 25, 0])))
        #expect(signal.sweepRatio == 2.5)
        // Zone 2 + climax 2 + rejection 1 = 5 points.
        #expect(signal.level == 4)
    }

    @Test func ridingTheBandCostsAPoint() throws {
        // Eight closes already in zone −2 before the signal bar: a strong down trend.
        let riding = (0..<8).map { bar($0, open: 97.6, high: 97.9, low: 97.4, close: 97.5) }
        let dip = bar(8, open: 97.5, high: 98.4, low: 96.5, close: 98.2)
        let signal = try #require(signal(riding + [dip], liquidity(sweptLongs: Array(repeating: 0, count: 8) + [20])))
        // Zone 2 + climax 2 + rejection 1 − riding 1 = 4 points.
        #expect(signal.level == 3)
    }

    @Test func shortMirrorsLong() throws {
        let spike = bar(1, open: 101, high: 103.6, low: 100.5, close: 100.8)
        let signal = try #require(signal([calm, spike], liquidity(sweptLongs: [0, 0], sweptShorts: [0, 6], below: [0, 100])))
        #expect(signal.side == .short)
        #expect(signal.zone == 3)
        #expect(signal.rejection)
        // Zone 2 + sweep 1 (not a climax) + rejection 1 + target 1 = 5 points.
        #expect(signal.level == 4)
    }

    @Test func runsOnlySignalRisingLevels() {
        // Three dips in a row: levels 2, 2 then 4 → the second one is dropped.
        let bars = [calm,
                    bar(1, open: 98.5, high: 98.6, low: 97.6, close: 97.7),
                    bar(2, open: 97.7, high: 97.9, low: 97.5, close: 97.6),
                    bar(3, open: 97.6, high: 99, low: 96.4, close: 98.8)]
        let liquidity = liquidity(sweptLongs: [0, 6, 6, 30], above: [0, 0, 0, 120])
        let signals = SignalEngine.evaluateAll(bars, mean: Array(repeating: 100, count: 4), unit: Array(repeating: 1, count: 4),
                                               liquidity: liquidity)
        #expect(signals.map(\.barTime) == [900, 2_700])
        #expect(signals.map(\.level) == [1, 4])
    }

    @Test func noSignalWithoutCoverageOrBands() {
        #expect(signal([calm, dipAndRejection], liquidity(sweptLongs: [0, 20], covered: false)) == nil)
        #expect(signal([calm, dipAndRejection], liquidity(sweptLongs: [0, 20]), mean: .nan) == nil)
    }

    @Test func heatmapColumnsMapToBars() throws {
        // 15-minute base bars around 100; the third one dives to 89 and sweeps the 10x–100x longs.
        var base = (0..<4).map { Candle(time: Double($0) * 900, open: 100, high: 100.1, low: 99.9, close: 100, volume: 1) }
        base[2] = Candle(time: 1_800, open: 100, high: 100.1, low: 89, close: 99, volume: 1)
        let interest = [1_000.0, 2_000, 2_000, 2_000].enumerated().map { i, value in
            OpenInterestPoint(time: Double(i + 1) * 900, contracts: value / 100, notional: value)
        }
        let map = try #require(LiquidationHeatmapBuilder.build(candles: base, openInterest: interest, period: 900))
        // 30-minute signal bars: [0, 1 800) and [1 800, 3 600).
        let bars = [Candle(time: 0, open: 100, high: 100.1, low: 99.9, close: 100, volume: 1),
                    Candle(time: 1_800, open: 100, high: 100.1, low: 89, close: 99, volume: 1)]
        let liquidity = map.barLiquidity(candles: bars, barSeconds: 1_800, unit: [3, 3], reach: 4)
        #expect(liquidity.covered == [true, true])
        #expect(liquidity.sweptLongs[0] == 0)
        #expect(abs(liquidity.sweptLongs[1] - 900) < 0.5)
        // After the dive, the shorts (all above 99) wait within 12 points; the 5x longs (80.5) are out of reach.
        #expect(abs(liquidity.pendingAbove[1] - 900) < 30)
        #expect(liquidity.pendingBelow[1] < 1)
        #expect(liquidity.sweepReference == 900)
    }
}
