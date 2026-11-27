import Foundation

/// "Tell me when the price touches color X of the Trend bands, on timeframe T, for instrument I."
public struct TrendAlert: Identifiable, Codable, Hashable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Fires when the price enters the zone, then turns itself off.
        case once
        /// Fires on every bar that touches the zone (at most once per bar).
        case oncePerBar

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .once: "Une seule fois"
            case .oncePerBar: "Une fois par bougie"
            }
        }
    }

    public var id: UUID
    public var instrument: Instrument
    public var timeframe: Timeframe
    /// Band reached: +1…+4 above the mean (touched by the high), −1…−4 below (touched by the low).
    public var level: Int
    public var settings: TrendSettings
    public var frequency: Frequency
    public var note: String
    public var createdAt: Date
    public var isActive: Bool
    public var lastTriggeredAt: Date?
    public var lastTriggeredPrice: Double?

    public init(instrument: Instrument, timeframe: Timeframe, level: Int, settings: TrendSettings,
                frequency: Frequency = .once, note: String = "", createdAt: Date = Date()) {
        self.id = UUID()
        self.instrument = instrument
        self.timeframe = timeframe
        self.level = min(max(level, -4), 4) == 0 ? 1 : min(max(level, -4), 4)
        self.settings = settings
        self.frequency = frequency
        self.note = note
        self.createdAt = createdAt
        self.isActive = true
    }

    /// Price of the watched band.
    public func band(mean: Double, unit: Double) -> Double {
        mean + Double(level) * unit
    }

    /// Whether a bar reaches the watched band (high above it, or low below it).
    public func touches(_ bar: Candle, mean: Double, unit: Double) -> Bool {
        guard mean.isFinite, unit.isFinite else { return false }
        let band = band(mean: mean, unit: unit)
        return level > 0 ? bar.high >= band : bar.low <= band
    }
}

/// Runtime memory of an alert's evaluation (not persisted: rebuilt at launch).
public struct TrendAlertState: Equatable, Sendable {
    public var wasTouching: Bool?
    public var lastFiredBar: TimeInterval?

    public init() {}
}

public extension TrendAlert {
    /// Evaluates the latest bar. Returns true when the alert fires.
    /// The first evaluation only records the starting situation, so an alert
    /// created while the price is already in the zone does not fire at once.
    func evaluate(bar: Candle, mean: Double, unit: Double, state: inout TrendAlertState) -> Bool {
        guard isActive, mean.isFinite, unit.isFinite else { return false }
        let touching = touches(bar, mean: mean, unit: unit)
        defer { state.wasTouching = touching }
        guard let wasTouching = state.wasTouching else {
            if touching { state.lastFiredBar = bar.time }
            return false
        }
        switch frequency {
        case .once:
            return touching && !wasTouching
        case .oncePerBar:
            guard touching, state.lastFiredBar != bar.time else { return false }
            state.lastFiredBar = bar.time
            return true
        }
    }
}
