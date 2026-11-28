import Foundation
import Testing
@testable import TradingCore

@Suite("Trend portfolio")
struct AllocationTests {
    func day(_ i: Int, _ close: Double, open: Double? = nil, high: Double? = nil, low: Double? = nil) -> Candle {
        let o = open ?? close
        return Candle(time: Double(i) * 86_400, open: o, high: high ?? max(o, close) * 1.01,
                      low: low ?? min(o, close) * 0.99, close: close)
    }

    @Test func heikinAshiAsTradingViewServesIt() {
        let bars = [day(0, 10, open: 8, high: 12, low: 7), day(1, 11, open: 10, high: 13, low: 9)]
        let ha = TrendBands.heikinAshi(bars)
        #expect(ha[0].close == (8 + 12 + 7 + 10) / 4.0)
        #expect(ha[0].open == (8 + 10) / 2.0)
        #expect(ha[1].open == (ha[0].open + ha[0].close) / 2)
        #expect(ha[1].close == (10 + 13 + 9 + 11) / 4.0)
        #expect(ha[1].high == 13 && ha[1].low == 9)
    }

    @Test func risingMarketIsInTheTrend() {
        let up = (0..<200).map { day($0, 100 * pow(1.01, Double($0)), open: 100 * pow(1.01, Double($0) - 1)) }
        let trend = TrendBands(up)
        #expect(trend.closeLine[28].isNaN && trend.closeLine[29].isFinite)   // seeded by the SMA of 30
        #expect(trend.isUp[199])
        #expect(trend.isLong(at: 199, candles: up))
        #expect(trend.upperOuter[199] > trend.upperInner[199] && trend.lowerInner[199] > trend.lowerOuter[199])
        let down = (0..<200).map { day($0, 100 * pow(0.99, Double($0)), open: 100 * pow(0.99, Double($0) - 1)) }
        #expect(!TrendBands(down).isLong(at: 199, candles: down))
    }

    @Test func crossingIsTheChartCloseThroughTheLine() {
        let flat = (0..<60).map { day($0, 100) }
        let jump = flat + [day(60, 110, open: 100)]
        let trend = TrendBands(jump)
        #expect(trend.crossUp[60] && !trend.crossDown[60])
    }

    @Test func volatilityIsYearlyFromDailyLogReturns() {
        // Alternating ±1 % days: a daily deviation of about 1 %, about 19 % a year.
        let closes = (0..<40).map { 100 * ($0 % 2 == 0 ? 1.0 : 1.01) }
        let vol = TrendAllocation.volatility(closes, window: 30)
        #expect(vol[29].isNaN && vol[30].isFinite)
        #expect(abs(vol[39] - 0.00995 * 1.0168 * 365.0.squareRoot()) < 0.01)
    }

    @Test func weightsFollowTrendAndVolatility() throws {
        let calm = (0..<200).map { day($0, 100 * pow(1.002, Double($0)), open: 100 * pow(1.002, Double($0) - 1)) }
        let last = try #require(TrendAllocation.positions(calm).last ?? nil)
        // A calm uptrend: volatility under the target, the whole sleeve.
        #expect(last.inTrend && last.weight == 1)
        let wild = (0..<200).map { i in day(i, 100 * pow(1.002, Double(i)) * (i % 2 == 0 ? 1.04 : 0.98)) }
        let positions = TrendAllocation.positions(wild)
        let held = positions.compactMap { $0 }.filter(\.inTrend)
        #expect(!held.isEmpty)
        #expect(held.allSatisfy { $0.weight < 1 && abs($0.weight - 0.30 / $0.volatility) < 1e-9 })
        #expect(TrendAllocation.positions(Array(wild.prefix(60))).allSatisfy { $0 == nil })   // warm-up
    }

    @Test func backtestHoldsTomorrowWhatTodayDecides() {
        // One asset, up 1 % a day: invested from the first decided day, the portfolio follows it
        // a day behind, less the fee of entering.
        let up = (0..<200).map { day($0, 100 * pow(1.01, Double($0)), open: 100 * pow(1.01, Double($0) - 1)) }
        let bt = TrendAllocation.backtest([up], settings: AllocationSettings(volatilityTarget: 10), fee: 0.001)
        #expect(bt.times.first == up[90].time)
        #expect(abs(bt.equity[0] - (1 - 0.001)) < 1e-12)
        #expect(abs(bt.equity[1] / bt.equity[0] - 1.01) < 1e-9)
        #expect(abs(bt.benchmark.last! - pow(1.01, Double(bt.times.count - 1))) < 1e-6)
        let p = TrendAllocation.performance(bt.equity, times: bt.times, from: 0, to: bt.equity.count - 1)!
        #expect(p.maxDrawdown == 0 && p.totalReturn > 0)
        // Flat in a downtrend: the portfolio does not move.
        let down = (0..<200).map { day($0, 100 * pow(0.99, Double($0)), open: 100 * pow(0.99, Double($0) - 1)) }
        let flat = TrendAllocation.backtest([down])
        #expect(flat.equity.allSatisfy { $0 == 1 } && flat.exposure == 0)
    }
}
