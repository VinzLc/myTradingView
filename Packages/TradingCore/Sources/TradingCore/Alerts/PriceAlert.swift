import Foundation

/// A price level to watch on an instrument.
public struct PriceAlert: Identifiable, Codable, Hashable, Sendable {
    public enum Condition: String, Codable, CaseIterable, Sendable, Identifiable {
        case crossing, crossingUp, crossingDown

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .crossing: "Croise"
            case .crossingUp: "Passe au-dessus de"
            case .crossingDown: "Passe en dessous de"
            }
        }

        public var shortTitle: String {
            switch self {
            case .crossing: "Croise"
            case .crossingUp: "Au-dessus"
            case .crossingDown: "En dessous"
            }
        }
    }

    public var id: UUID
    public var instrument: Instrument
    public var price: Double
    public var condition: Condition
    public var note: String
    public var createdAt: Date
    /// Price when the alert was created or re-armed: where the price stood when
    /// the watch started, so that a crossing that happened while the app was
    /// closed still fires.
    public var referencePrice: Double
    /// When the alert was created or last re-armed (nil for alerts saved before
    /// it was recorded: `createdAt` stands in).
    public var armedAt: Date?
    public var triggeredAt: Date?
    public var triggeredPrice: Double?

    public init(instrument: Instrument, price: Double, condition: Condition, referencePrice: Double, note: String = "", createdAt: Date = Date()) {
        self.id = UUID()
        self.instrument = instrument
        self.price = price
        self.condition = condition
        self.note = note
        self.createdAt = createdAt
        self.referencePrice = referencePrice
        self.armedAt = createdAt
    }

    public var isActive: Bool { triggeredAt == nil }

    /// Since when the alert has been watching.
    public var armedSince: Date { armedAt ?? createdAt }

    /// True when moving from `previous` to `current` satisfies the condition.
    public func isTriggered(from previous: Double, to current: Double) -> Bool {
        let crossedUp = previous < price && current >= price
        let crossedDown = previous > price && current <= price
        switch condition {
        case .crossing: return crossedUp || crossedDown
        case .crossingUp: return crossedUp
        case .crossingDown: return crossedDown
        }
    }

    /// First of `bars` (in time order) during which the price crossed the level, the price
    /// having been `previous` before them: how a crossing is found after the fact, when no
    /// quote was watched (Mac asleep, iPhone app suspended or closed). Bars only tell their
    /// open, high, low and close, so a crossing counts when a price on the other side of the
    /// level certainly came before: an earlier price or the bar's open, or its high (low)
    /// followed by a close back under (over) it.
    public func firstCrossing(in bars: [Candle], from previous: Double) -> Candle? {
        var highest = previous
        var lowest = previous
        for bar in bars {
            let down = (max(highest, bar.open) > price && bar.low <= price) || (bar.high > price && bar.close <= price)
            let up = (min(lowest, bar.open) < price && bar.high >= price) || (bar.low < price && bar.close >= price)
            switch condition {
            case .crossing: if down || up { return bar }
            case .crossingUp: if up { return bar }
            case .crossingDown: if down { return bar }
            }
            highest = max(highest, bar.high)
            lowest = min(lowest, bar.low)
        }
        return nil
    }

    /// Direction that makes sense for a new alert, given where the price is now.
    public static func suggestedCondition(for target: Double, current: Double) -> Condition {
        target >= current ? .crossingUp : .crossingDown
    }

    /// Fired alert, kept in the history.
    public func triggered(at date: Date, price: Double) -> PriceAlert {
        var copy = self
        copy.triggeredAt = date
        copy.triggeredPrice = price
        return copy
    }

    /// The alert moved to another level (dragged on the chart), re-armed from the current price.
    /// "Passe au-dessus" / "en dessous" take the direction that makes sense from there, so that a
    /// level dragged to the other side of the price still fires when the price reaches it.
    public func moved(to level: Double, currentPrice: Double, at date: Date = Date()) -> PriceAlert {
        var copy = self
        copy.price = level
        if condition != .crossing {
            copy.condition = Self.suggestedCondition(for: level, current: currentPrice)
        }
        return copy.rearmed(currentPrice: currentPrice, at: date)
    }

    /// Re-armed alert (after it fired or was edited), starting from the current price.
    public func rearmed(currentPrice: Double, at date: Date = Date()) -> PriceAlert {
        var copy = self
        copy.triggeredAt = nil
        copy.triggeredPrice = nil
        copy.referencePrice = currentPrice
        copy.armedAt = date
        return copy
    }
}
