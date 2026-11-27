import Foundation
import Testing
@testable import TradingCore

@Suite("Timeframes")
struct TimeframeTests {
    @Test func parsesLabels() {
        #expect(Timeframe(label: "12m") == Timeframe(12, .minute))
        #expect(Timeframe(label: "83") == Timeframe(83, .minute))
        #expect(Timeframe(label: "120m") == .h2)
        #expect(Timeframe(label: "184m")?.label == "184m")
        #expect(Timeframe(label: "D") == .d1)
        #expect(Timeframe(label: "1D") == .d1)
        #expect(Timeframe(label: "54D") == Timeframe(54, .day))
        #expect(Timeframe(label: "W") == .w1)
        #expect(Timeframe(label: "M") == .mn1)
        #expect(Timeframe(label: "1m") == .m1)
        #expect(Timeframe(label: "x") == nil)
        #expect(Timeframe(label: "0m") == nil)
    }

    @Test func labelsAndOrder() {
        #expect(Timeframe.defaultFavorites.map(\.label) == [
            "12m", "15m", "18m", "30m", "48m", "83m", "116m", "125m", "184m",
            "1h", "2h", "4h", "6h", "8h", "D", "3D", "15D", "54D", "W", "M",
        ])
        #expect(Timeframe(83, .minute) < .h2)
        #expect(Timeframe(83, .minute).longLabel == "83 minutes")
    }

    @Test func codableAsLabelAndReadsOldValues() throws {
        let encoded = try JSONEncoder().encode([Timeframe(184, .minute), .d3])
        #expect(String(decoding: encoded, as: UTF8.self) == "[\"184m\",\"3D\"]")
        let old = try JSONDecoder().decode([Timeframe].self, from: Data("[\"1h\",\"1D\",\"1W\",\"1M\"]".utf8))
        #expect(old == [.h1, .d1, .w1, .mn1])
    }

    @Test(arguments: [
        ("12m", "3m"), ("18m", "3m"), ("48m", "3m"), ("83m", "1m"), ("116m", "1m"), ("125m", "5m"),
        ("184m", "1m"), ("2h", "2h"), ("6h", "6h"), ("15D", "3D"), ("54D", "3D"), ("2W", "W"), ("3M", "M"),
    ])
    func binancePlans(target: String, base: String) {
        let plan = BinanceProvider().plan(for: Timeframe(label: target)!)
        #expect(plan.base.label == base)
    }

    @Test(arguments: [
        ("12m", "2m"), ("18m", "2m"), ("48m", "2m"), ("83m", "1m"), ("116m", "2m"), ("125m", "5m"),
        ("184m", "2m"), ("4h", "1h"), ("6h", "1h"), ("15D", "D"), ("3D", "D"),
    ])
    func yahooPlans(target: String, base: String) {
        let plan = YahooFinanceProvider().plan(for: Timeframe(label: target)!)
        #expect(plan.base.label == base)
    }

    @Test func eightyThreeMinutesOnA24HourMarket() {
        // Two days of 1-minute bars from midnight UTC.
        let midnight = 1_795_737_600.0 // a 00:00 UTC
        let minutes = (0..<(2 * 1_440)).map { i -> Candle in
            let price = Double(i)
            return Candle(time: midnight + Double(i) * 60, open: price, high: price + 1, low: price - 1, close: price + 0.5, volume: 1)
        }
        let plan = TimeframePlan(target: Timeframe(83, .minute), native: [.m1])
        let bars = plan.aggregate(minutes, timeZone: .gmt)
        // 1440 = 17 × 83 + 29: 18 bars a day, the last one 29 minutes long, then a new day restarts at 00:00.
        #expect(bars.count == 36)
        #expect(bars[0].time == midnight)
        #expect(bars[1].time == midnight + 83 * 60)
        #expect(bars[0].volume == 83)
        #expect(bars[17].time == midnight + 17 * 83 * 60)
        #expect(bars[17].volume == 29)
        #expect(bars[18].time == midnight + 86_400)
        #expect(bars[0].open == 0 && bars[0].close == 82.5 && bars[0].high == 83 && bars[0].low == -1)
    }

    @Test func customIntradayIsAnchoredOnTheOpeningBell() {
        let ny = TimeZone(identifier: "America/New_York")!
        let open = 1_795_789_800.0 // 9:30 New York
        let bars2m = (0..<195).map { i in
            Candle(time: open + Double(i) * 120, open: 1, high: 1, low: 1, close: 1, volume: 1) // 9:30 → 16:00
        }
        let plan = TimeframePlan(target: Timeframe(116, .minute), native: [.m1, .m2])
        let bars = plan.aggregate(bars2m, timeZone: ny, sessionStart: 9.5 * 3_600)
        #expect(bars.map(\.time) == [open, open + 116 * 60, open + 232 * 60, open + 348 * 60])
        #expect(bars.last?.volume == 21) // 15:18 → 16:00
    }

    @Test func multiDayBarsAreAnchoredOn1970() {
        let firstDay = 20_000
        let days = (0..<30).map { i in
            Candle(time: Double(firstDay + i) * 86_400, open: 1, high: Double(i), low: 0, close: Double(i), volume: 1)
        }
        let plan = TimeframePlan(target: Timeframe(15, .day), native: [.d1])
        let bars = plan.aggregate(days, timeZone: .gmt)
        // Day 20000 sits in the bucket [19995, 20010): 10 days, then 15, then 5.
        #expect(bars.map(\.volume) == [10, 15, 5])
        #expect(bars[1].time == Double(20_010) * 86_400)
        // Prepending older days does not move later bars.
        let older = (0..<10).map { i in Candle(time: Double(firstDay - 10 + i) * 86_400, open: 1, high: 1, low: 0, close: 1, volume: 1) }
        let more = plan.aggregate(older + days, timeZone: .gmt)
        #expect(Array(more.suffix(2)) == Array(bars.suffix(2)))
    }

    @Test func weeksAndMonths() {
        let monday = 1_795_392_000.0
        let weeks = (0..<6).map { Candle(time: monday + Double($0) * 604_800, open: 1, high: 1, low: 1, close: 1, volume: 1) }
        let twoWeeks = TimeframePlan(target: Timeframe(2, .week), native: [.w1]).aggregate(weeks, timeZone: .gmt)
        #expect(twoWeeks.count == 3 || twoWeeks.count == 4)
        #expect(twoWeeks.map(\.volume).reduce(0, +) == 6)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let months = (0..<12).map { m -> Candle in
            let date = calendar.date(from: DateComponents(year: 2025, month: m + 1, day: 1))!
            return Candle(time: date.timeIntervalSince1970, open: 1, high: 1, low: 1, close: 1, volume: 1)
        }
        let quarters = TimeframePlan(target: Timeframe(3, .month), native: [.mn1]).aggregate(months, timeZone: .gmt)
        #expect(quarters.map(\.volume) == [3, 3, 3, 3])
    }

    @Test func floorDivision() {
        #expect(TimeframePlan.floorDivide(-1, 15) == -1)
        #expect(TimeframePlan.floorDivide(14, 15) == 0)
        #expect(TimeframePlan.floorDivide(-15, 15) == -1)
    }
}
