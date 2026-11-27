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
    /// Price when the alert was created or re-armed: the "previous" price used
    /// the first time a quote is seen after a launch, so that a crossing that
    /// happened while the app was closed still fires.
    public var referencePrice: Double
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
    }

    public var isActive: Bool { triggeredAt == nil }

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

    /// Re-armed alert (after it fired or was edited), starting from the current price.
    public func rearmed(currentPrice: Double) -> PriceAlert {
        var copy = self
        copy.triggeredAt = nil
        copy.triggeredPrice = nil
        copy.referencePrice = currentPrice
        return copy
    }
}
