import Foundation

public extension Timeframe {
    /// When the bar that started at `start` closes, with the bar boundaries of
    /// `TimeframePlan.aggregate`: the start of the next period, or the session close
    /// when it comes first. The last intraday bar of a session can be shorter, and
    /// stocks' daily and longer bars end with the last session they contain.
    /// - Parameters:
    ///   - sessionStart: session opening, in seconds after local midnight.
    ///   - sessionEnd: session close, in seconds after local midnight; nil for 24-hour markets.
    func closeTime(ofBarStartingAt start: TimeInterval, timeZone: TimeZone,
                   sessionStart: TimeInterval = 0, sessionEnd: TimeInterval? = nil) -> TimeInterval {
        let offset = TimeInterval(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: start)))
        let day = Int(((start + offset) / 86_400).rounded(.down))
        let hasSessions = sessionEnd != nil

        /// Session close of a local day, as a timestamp.
        func sessionClose(onDay day: Int) -> TimeInterval {
            var end = sessionEnd ?? sessionStart + 86_400
            if end <= sessionStart { end += 86_400 } // overnight session
            return Self.timestamp(ofLocalSeconds: Double(day) * 86_400 + end, timeZone: timeZone, near: start)
        }

        /// Stocks: a period ending on a weekend actually closes with Friday's session.
        func lastTradingDay(_ day: Int) -> Int {
            guard hasSessions else { return day }
            var day = day
            while Self.weekday(ofDay: day) >= 5 { day -= 1 }
            return day
        }

        switch unit {
        case .minute, .hour:
            // Bars are anchored on the session of the local day they start in.
            let sessionDay = start + offset - Double(day) * 86_400 < sessionStart ? day - 1 : day
            return min(start + seconds, sessionClose(onDay: sessionDay))
        case .day:
            let nextGroup = (TimeframePlan.floorDivide(day, value) + 1) * value
            return sessionClose(onDay: lastTradingDay(nextGroup - 1))
        case .week:
            // Weeks start on Monday (1970-01-01 was a Thursday, hence the 3-day shift).
            let week = TimeframePlan.floorDivide(day + 3, 7)
            let nextMonday = (TimeframePlan.floorDivide(week, value) + 1) * value * 7 - 3
            return sessionClose(onDay: lastTradingDay(nextMonday - 1))
        case .month:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let components = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: start))
            let month = (components.year ?? 1970) * 12 + (components.month ?? 1) - 1
            let next = (TimeframePlan.floorDivide(month, value) + 1) * value
            let firstOfNext = calendar.date(from: DateComponents(year: TimeframePlan.floorDivide(next, 12),
                                                                 month: next - TimeframePlan.floorDivide(next, 12) * 12 + 1,
                                                                 day: 1))?.timeIntervalSince1970 ?? start + seconds
            let nextOffset = TimeInterval(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: firstOfNext)))
            let nextDay = Int(((firstOfNext + nextOffset) / 86_400).rounded(.down))
            return sessionClose(onDay: lastTradingDay(nextDay - 1))
        }
    }

    /// Timestamp of a local time (seconds since 1970 in `timeZone`'s wall clock),
    /// using the UTC offset in force at that moment.
    private static func timestamp(ofLocalSeconds local: TimeInterval, timeZone: TimeZone, near reference: TimeInterval) -> TimeInterval {
        let guess = local - TimeInterval(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: reference)))
        return local - TimeInterval(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: guess)))
    }

    /// 0 = Monday … 5 = Saturday, 6 = Sunday, for a count of days since 1970-01-01 (a Thursday).
    private static func weekday(ofDay day: Int) -> Int {
        let w = (day + 3) % 7
        return w < 0 ? w + 7 : w
    }
}

public enum BarCountdown {
    /// Time left before a bar closes: "04:32", "3:04:32", "2j 05:14".
    public static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let days = total / 86_400
        let hours = total % 86_400 / 3_600
        let minutes = total % 3_600 / 60
        let secs = total % 60
        if days > 0 { return String(format: "%dj %02d:%02d", days, hours, minutes) }
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
