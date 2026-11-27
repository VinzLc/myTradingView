import Foundation

/// One OHLCV bar. `time` is the bar's open time, in seconds since 1970 (UTC).
public struct Candle: Hashable, Sendable, Codable {
    public var time: TimeInterval
    public var open: Double
    public var high: Double
    public var low: Double
    public var close: Double
    public var volume: Double

    public init(time: TimeInterval, open: Double, high: Double, low: Double, close: Double, volume: Double = 0) {
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }

    public var date: Date { Date(timeIntervalSince1970: time) }
    public var isBullish: Bool { close >= open }

    /// Folds a later snapshot of the same period into this bar (keeps open time and open price).
    public func absorbing(_ later: Candle) -> Candle {
        Candle(
            time: time,
            open: open,
            high: max(high, later.high),
            low: min(low, later.low),
            close: later.close,
            volume: max(volume, later.volume)
        )
    }
}
