import Foundation

public extension Array where Element == Candle {
    /// Merges a time-sorted batch of fresh candles into the tail of the series:
    /// existing candles at or after the batch's first time are replaced, newer ones appended.
    mutating func mergeTail(_ batch: [Candle]) {
        guard let first = batch.first else { return }
        var cut = endIndex
        while cut > startIndex, self[cut - 1].time >= first.time {
            cut -= 1
        }
        replaceSubrange(cut..<endIndex, with: batch)
    }
}

public enum CandleProcessing {
    /// Drops invalid / out-of-order rows and folds "live snapshot" rows (Yahoo appends one
    /// with the current timestamp) into the bar they belong to.
    public static func normalize(_ candles: [Candle], timeframe: Timeframe, timeZone: TimeZone) -> [Candle] {
        let calendar = Calendar.exchange(timeZone)
        var result: [Candle] = []
        result.reserveCapacity(candles.count)
        for candle in candles {
            guard candle.open.isFinite, candle.high.isFinite, candle.low.isFinite, candle.close.isFinite else {
                continue
            }
            if let last = result.last {
                if candle.time == last.time {
                    result[result.count - 1] = candle
                    continue
                }
                if candle.time < last.time { continue }
                if samePeriod(last.time, candle.time, timeframe: timeframe, calendar: calendar) {
                    result[result.count - 1] = last.absorbing(candle)
                    continue
                }
            }
            result.append(candle)
        }
        return result
    }

    static func samePeriod(_ a: TimeInterval, _ b: TimeInterval, timeframe: Timeframe, calendar: Calendar) -> Bool {
        let da = Date(timeIntervalSince1970: a)
        let db = Date(timeIntervalSince1970: b)
        switch timeframe {
        case .d1: return calendar.isDate(da, inSameDayAs: db)
        case .w1: return calendar.isDate(da, equalTo: db, toGranularity: .weekOfYear)
        case .mn1: return calendar.isDate(da, equalTo: db, toGranularity: .month)
        default: return b < a + timeframe.seconds
        }
    }

    /// Builds N-hour bars from 1-hour bars. Buckets are aligned on each day's first bar,
    /// so a 9:30–16:00 session gives 9:30 and 13:30 bars (like most charting tools).
    public static func aggregate(_ candles: [Candle], hours: Int, timeZone: TimeZone) -> [Candle] {
        guard hours > 1 else { return candles }
        let calendar = Calendar.exchange(timeZone)
        let span = Double(hours) * 3_600
        var result: [Candle] = []
        result.reserveCapacity(candles.count / hours + 1)
        var currentDay: Date?
        var sessionStart: TimeInterval = 0
        var currentBucket = -1
        for candle in candles {
            let day = calendar.startOfDay(for: candle.date)
            if day != currentDay {
                currentDay = day
                sessionStart = candle.time
                currentBucket = -1
            }
            let bucket = Int((candle.time - sessionStart) / span)
            if bucket == currentBucket, !result.isEmpty {
                let i = result.count - 1
                result[i].high = max(result[i].high, candle.high)
                result[i].low = min(result[i].low, candle.low)
                result[i].close = candle.close
                result[i].volume += candle.volume
            } else {
                currentBucket = bucket
                var bar = candle
                bar.time = sessionStart + Double(bucket) * span
                result.append(bar)
            }
        }
        return result
    }

    /// Heikin-Ashi transform.
    public static func heikinAshi(_ candles: [Candle]) -> [Candle] {
        var result: [Candle] = []
        result.reserveCapacity(candles.count)
        var previousOpen = 0.0
        var previousClose = 0.0
        for (i, c) in candles.enumerated() {
            let close = (c.open + c.high + c.low + c.close) / 4
            let open = i == 0 ? (c.open + c.close) / 2 : (previousOpen + previousClose) / 2
            result.append(Candle(
                time: c.time,
                open: open,
                high: max(c.high, open, close),
                low: min(c.low, open, close),
                close: close,
                volume: c.volume
            ))
            previousOpen = open
            previousClose = close
        }
        return result
    }
}

extension Calendar {
    /// Gregorian calendar in the given time zone, weeks starting on Monday.
    static func exchange(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        return calendar
    }
}
