import Foundation
import Testing
@testable import TradingCore

private func close(_ a: Double, _ b: Double, tolerance: Double = 1e-9) -> Bool {
    abs(a - b) <= tolerance
}

private func candles(_ closes: [Double]) -> [Candle] {
    closes.enumerated().map { i, c in
        Candle(time: Double(i) * 60, open: c, high: c + 1, low: c - 1, close: c, volume: 10)
    }
}

@Suite("Indicators")
struct IndicatorTests {
    @Test func smaComputesRollingMean() {
        let out = TA.sma([1, 2, 3, 4, 5], 3)
        #expect(out[0].isNaN && out[1].isNaN)
        #expect(Array(out[2...]) == [2, 3, 4])
    }

    @Test func emaIsSeededWithSMA() {
        let out = TA.ema([1, 2, 3, 4, 5], 3) // alpha = 0.5
        #expect(out[1].isNaN)
        #expect(close(out[2], 2))
        #expect(close(out[3], 3))
        #expect(close(out[4], 4))
    }

    @Test func emaSkipsLeadingNaN() {
        let out = TA.ema([.nan, .nan, 2, 4, 6], 2) // seed = 3, alpha = 2/3
        #expect(out[2].isNaN)
        #expect(close(out[3], 3))
        #expect(close(out[4], 2.0 / 3.0 * 6 + 1.0 / 3.0 * 3))
    }

    @Test func rsiBounds() {
        let up = TA.rsi((1...40).map(Double.init), 14)
        #expect(up[13].isNaN)
        #expect(close(up[14], 100))
        let down = TA.rsi((1...40).reversed().map(Double.init), 14)
        #expect(close(down[39], 0))
    }

    @Test func rsiMatchesHandComputedValue() {
        // Changes: +1, -1, +2 with length 2 → seed up=(1+0)/2=0.5, down=(0+1)/2=0.5 → RSI 50,
        // then up = (0.5*1 + 2)/2 = 1.25, down = (0.5*1 + 0)/2 = 0.25 → RSI = 100 - 100/(1+5).
        let out = TA.rsi([10, 11, 10, 12], 2)
        #expect(close(out[2], 50))
        #expect(close(out[3], 100 - 100 / 6))
    }

    @Test func bollingerOnConstantSeriesCollapses() {
        let bands = TA.bollinger([Double](repeating: 5, count: 30), 20, 2)
        #expect(close(bands.upper[25], 5))
        #expect(close(bands.lower[25], 5))
        #expect(bands.basis[18].isNaN)
    }

    @Test func bollingerUsesPopulationStdev() {
        let bands = TA.bollinger([1, 2, 3, 4], 4, 1)
        // mean 2.5, population variance 1.25
        #expect(close(bands.upper[3], 2.5 + 1.25.squareRoot()))
    }

    @Test func macdHistogramIsDifference() {
        let closes = (0..<100).map { 100 + sin(Double($0) / 5) * 10 }
        let macd = TA.macd(closes, fast: 12, slow: 26, signal: 9)
        #expect(macd.macd[24].isNaN)
        #expect(macd.macd[25].isFinite)
        #expect(macd.signal[32].isNaN)
        #expect(macd.signal[33].isFinite)
        #expect(close(macd.histogram[60], macd.macd[60] - macd.signal[60]))
    }

    @Test func stochasticAtHighIs100() {
        var series = candles((1...20).map(Double.init))
        series[19].high = series[19].close
        let stoch = TA.stochastic(series, length: 14, smoothK: 1, smoothD: 3)
        #expect(close(stoch.k[19], 100))
        #expect(stoch.d[19].isFinite)
    }

    @Test func atrOfConstantRange() {
        let atr = TA.atr(candles([Double](repeating: 10, count: 30)), 14)
        #expect(close(atr[29], 2))
    }

    @Test func vwapResetsEachDay() {
        let day = 86_400.0
        let series = [
            Candle(time: 0, open: 10, high: 10, low: 10, close: 10, volume: 1),
            Candle(time: 3_600, open: 20, high: 20, low: 20, close: 20, volume: 3),
            Candle(time: day, open: 50, high: 50, low: 50, close: 50, volume: 2),
        ]
        let vwap = TA.vwap(series, timeZone: .gmt)
        #expect(close(vwap[1], (10 * 1 + 20 * 3) / 4))
        #expect(close(vwap[2], 50))
    }

    @Test func engineProducesExpectedShapes() {
        let series = candles((0..<200).map { 100 + Double($0 % 17) })
        for kind in IndicatorKind.allCases {
            let result = IndicatorEngine.compute(IndicatorConfig(kind: kind), candles: series, timeZone: .gmt)
            #expect(!result.lines.isEmpty)
            for line in result.lines { #expect(line.values.count == series.count) }
        }
        let rsi = IndicatorEngine.compute(IndicatorConfig(kind: .rsi), candles: series, timeZone: .gmt)
        #expect(rsi.fixedRange == 0...100)
        #expect(IndicatorConfig(kind: .macd).legendTitle == "MACD 12 26 9")
        #expect(IndicatorConfig(kind: .bollinger).legendTitle == "BB 20 2")
    }
}

@Suite("Candle processing")
struct CandleProcessingTests {
    @Test func mergeTailReplacesAndAppends() {
        var series = candles([1, 2, 3, 4])
        let update = [
            Candle(time: 180, open: 4, high: 9, low: 3, close: 8, volume: 1),
            Candle(time: 240, open: 8, high: 8, low: 7, close: 7, volume: 1),
        ]
        series.mergeTail(update)
        #expect(series.count == 5)
        #expect(series[3].close == 8)
        #expect(series[4].time == 240)
    }

    @Test func mergeTailAppendsNewerBatch() {
        var series = candles([1, 2])
        series.mergeTail([Candle(time: 600, open: 1, high: 1, low: 1, close: 1)])
        #expect(series.count == 3)
    }

    @Test func normalizeFoldsLiveSnapshotIntoLastBar() {
        let raw = [
            Candle(time: 0, open: 1, high: 2, low: 0.5, close: 1.5, volume: 10),
            Candle(time: 300, open: 1.5, high: 1.8, low: 1.4, close: 1.7, volume: 5),
            Candle(time: 431, open: 1.7, high: 2.5, low: 1.7, close: 2.4, volume: 7), // live row
        ]
        let out = CandleProcessing.normalize(raw, timeframe: .m5, timeZone: .gmt)
        #expect(out.count == 2)
        #expect(out[1].close == 2.4)
        #expect(out[1].high == 2.5)
        #expect(out[1].time == 300)
    }

    @Test func normalizeWeeklyUsesCalendarWeeks() {
        let monday = 1_795_392_000.0 // a Monday 00:00 UTC
        let raw = [
            Candle(time: monday - 7 * 86_400, open: 1, high: 1, low: 1, close: 1),
            Candle(time: monday, open: 2, high: 2, low: 2, close: 2),
            Candle(time: monday + 4 * 86_400 + 3_600, open: 3, high: 3, low: 3, close: 3), // Friday snapshot
        ]
        let out = CandleProcessing.normalize(raw, timeframe: .w1, timeZone: .gmt)
        #expect(out.count == 2)
        #expect(out[1].close == 3)
    }

    @Test func aggregateBuildsFourHourBarsFromSessionStart() {
        let ny = TimeZone(identifier: "America/New_York")!
        // 2026-11-23 9:30 New York = 14:30 UTC
        let open = 1_795_789_800.0 - 2 * 86_400
        let hourly: [Candle] = (0..<7).map { (i: Int) -> Candle in
            let v = Double(i)
            let time: Double = open + v * 3_600
            return Candle(time: time, open: v, high: v + 1, low: v - 1, close: v + 0.5, volume: 1)
        }
        let plan = TimeframePlan(target: .h4, native: [.h1])
        let out = plan.aggregate(hourly, timeZone: ny, sessionStart: 9.5 * 3_600)
        #expect(out.count == 2)
        #expect(out[0].time == open)
        #expect(out[0].volume == 4)
        #expect(out[0].close == 3.5)
        #expect(out[1].time == open + 4 * 3_600)
        #expect(out[1].high == 7)
    }

    @Test func heikinAshiFirstBar() {
        let ha = CandleProcessing.heikinAshi([Candle(time: 0, open: 10, high: 14, low: 8, close: 12)])
        #expect(ha[0].close == 11)
        #expect(ha[0].open == 11)
        #expect(ha[0].high == 14)
    }
}
