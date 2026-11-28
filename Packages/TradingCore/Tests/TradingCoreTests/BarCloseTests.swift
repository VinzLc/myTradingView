import Foundation
import Testing
@testable import TradingCore

@Suite("Bar close countdown")
struct BarCloseTests {
    let newYork = TimeZone(identifier: "America/New_York")!

    func time(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, in zone: TimeZone = .gmt) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
            .timeIntervalSince1970
    }

    func close(_ label: String, _ start: TimeInterval, stocks: Bool = false) -> TimeInterval {
        Timeframe(label: label)!.closeTime(ofBarStartingAt: start, timeZone: stocks ? newYork : .gmt,
                                           sessionStart: stocks ? 9.5 * 3_600 : 0, sessionEnd: stocks ? 16 * 3_600 : nil)
    }

    @Test func cryptoIntraday() {
        #expect(close("83m", time(2026, 11, 27, 0, 0)) == time(2026, 11, 27, 1, 23))
        // Last 83m bar of the day (23:31) is cut at midnight, like on TradingView.
        #expect(close("83m", time(2026, 11, 27, 23, 31)) == time(2026, 11, 28))
        #expect(close("4h", time(2026, 11, 27, 8)) == time(2026, 11, 27, 12))
    }

    @Test func cryptoDaysWeeksMonths() {
        #expect(close("D", time(2026, 11, 27)) == time(2026, 11, 28))
        #expect(close("W", time(2026, 11, 23)) == time(2026, 11, 30)) // Monday → next Monday
        #expect(close("M", time(2026, 11, 1)) == time(2026, 12, 1))
        let threeDays = close("3D", time(2026, 11, 27))
        #expect(threeDays > time(2026, 11, 27) && threeDays <= time(2026, 11, 30))
        #expect(threeDays.truncatingRemainder(dividingBy: 3 * 86_400) == 0) // groups counted from 1970
    }

    @Test func stocksFollowTheSession() {
        // The last 2h bar of the session (15:30) closes with the market at 16:00.
        #expect(close("2h", time(2026, 11, 27, 15, 30, in: newYork), stocks: true) == time(2026, 11, 27, 16, 0, in: newYork))
        #expect(close("2h", time(2026, 11, 27, 9, 30, in: newYork), stocks: true) == time(2026, 11, 27, 11, 30, in: newYork))
        #expect(close("D", time(2026, 11, 27, 9, 30, in: newYork), stocks: true) == time(2026, 11, 27, 16, 0, in: newYork))
        // Weekly bars end on Friday's close; October 2026 ends on a Saturday.
        #expect(close("W", time(2026, 11, 23, 9, 30, in: newYork), stocks: true) == time(2026, 11, 27, 16, 0, in: newYork))
        #expect(close("M", time(2026, 10, 1, 9, 30, in: newYork), stocks: true) == time(2026, 10, 30, 16, 0, in: newYork))
        // March 2027 starts in winter time and ends in summer time.
        #expect(close("M", time(2027, 3, 1, 9, 30, in: newYork), stocks: true) == time(2027, 3, 31, 16, 0, in: newYork))
    }

    @Test func countdownFormats() {
        #expect(BarCountdown.format(272) == "04:32")
        #expect(BarCountdown.format(3 * 3_600 + 4 * 60 + 32) == "3:04:32")
        #expect(BarCountdown.format(2 * 86_400 + 5 * 3_600 + 14 * 60 + 59) == "2j 05:14")
        #expect(BarCountdown.format(0.4) == "00:01")
        #expect(BarCountdown.format(-5) == "00:00")
    }
}
