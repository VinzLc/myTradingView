import Foundation

/// How to obtain bars of a (possibly custom) timeframe from a data source:
/// fetch its largest native interval that divides the target, then merge bars.
///
/// - Intraday targets are anchored on each day's session start (00:00 for 24/7
///   markets, the opening bell for stocks), so the last bar of a session can be
///   shorter — like TradingView's custom intervals.
/// - Daily / weekly / monthly multiples group calendar periods counted from 1970,
///   so bars stay identical when older history is prepended.
public struct TimeframePlan: Equatable, Sendable {
    public let target: Timeframe
    public let base: Timeframe

    public init(target: Timeframe, native: [Timeframe]) {
        self.target = target
        if native.contains(target) {
            base = target
            return
        }
        let divisors = native.filter { candidate in
            switch (target.unit, candidate.unit) {
            case (.minute, .minute), (.minute, .hour), (.hour, .minute), (.hour, .hour):
                guard let t = target.minutes, let c = candidate.minutes else { return false }
                return c < t && t % c == 0
            case (.day, .day), (.week, .week), (.month, .month):
                return candidate.value < target.value && target.value % candidate.value == 0
            default:
                return false
            }
        }
        base = divisors.max() ?? native.min() ?? .m1
    }

    public var isNative: Bool { target == base }

    /// Number of base bars in a target bar.
    public var factor: Int {
        max(1, Int((target.seconds / base.seconds).rounded()))
    }

    /// Merges base bars into target bars.
    /// - Parameter sessionStart: seconds after local midnight at which sessions open.
    public func aggregate(_ candles: [Candle], timeZone: TimeZone, sessionStart: TimeInterval = 0) -> [Candle] {
        guard !isNative, !candles.isEmpty else { return candles }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var offsets = UTCOffsetCache(timeZone: timeZone)
        var result: [Candle] = []
        result.reserveCapacity(candles.count / factor + 2)
        var currentKey = Int.min
        for candle in candles {
            let (key, start) = bucket(of: candle.time, offsets: &offsets, calendar: calendar, sessionStart: sessionStart)
            if key == currentKey, !result.isEmpty {
                let i = result.count - 1
                result[i].high = max(result[i].high, candle.high)
                result[i].low = min(result[i].low, candle.low)
                result[i].close = candle.close
                result[i].volume += candle.volume
            } else {
                currentKey = key
                var bar = candle
                if let start { bar.time = start }
                result.append(bar)
            }
        }
        return result
    }

    /// Bucket key of a timestamp, and the bar's start time when it is computed
    /// (intraday) rather than taken from the first base bar (days and longer).
    private func bucket(of time: TimeInterval, offsets: inout UTCOffsetCache, calendar: Calendar,
                        sessionStart: TimeInterval) -> (key: Int, start: TimeInterval?) {
        let offset = offsets.offset(at: time)
        let local = time + offset
        let day = Int((local / 86_400).rounded(.down))
        switch target.unit {
        case .minute, .hour:
            let span = target.seconds
            let sinceSession = local - Double(day) * 86_400 - sessionStart
            let slot = Int((sinceSession / span).rounded(.down))
            let start = Double(day) * 86_400 + sessionStart + Double(slot) * span - offset
            return (day * 10_000 + slot + 1_000, start)
        case .day:
            return (Self.floorDivide(day, target.value), nil)
        case .week:
            // 1970-01-01 was a Thursday: shifting by 3 days makes weeks start on Monday.
            return (Self.floorDivide(Self.floorDivide(day + 3, 7), target.value), nil)
        case .month:
            let components = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: time))
            let month = (components.year ?? 1970) * 12 + (components.month ?? 1) - 1
            return (Self.floorDivide(month, target.value), nil)
        }
    }

    static func floorDivide(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }
}

/// UTC offset of a time zone, recomputed only across DST transitions
/// (bars are processed in chronological order).
struct UTCOffsetCache {
    let timeZone: TimeZone
    private var validFrom = Double.infinity
    private var validUntil = -Double.infinity
    private var cached: TimeInterval = 0

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    mutating func offset(at time: TimeInterval) -> TimeInterval {
        if time >= validFrom, time < validUntil { return cached }
        let date = Date(timeIntervalSince1970: time)
        cached = TimeInterval(timeZone.secondsFromGMT(for: date))
        validFrom = time
        validUntil = timeZone.nextDaylightSavingTimeTransition(after: date)?.timeIntervalSince1970 ?? .infinity
        return cached
    }
}
