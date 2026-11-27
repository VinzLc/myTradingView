import Foundation

/// Any bar duration: native ones (1m, 1h, D…) and custom ones (12m, 83m, 184m, 15D, 54D…).
/// Stored and exchanged as its label ("83m", "2h", "D", "3D", "W", "M").
public struct Timeframe: Hashable, Sendable, Identifiable, Comparable {
    public enum Unit: String, Codable, Sendable, CaseIterable, Identifiable {
        case minute, hour, day, week, month

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .minute: "Minutes"
            case .hour: "Heures"
            case .day: "Jours"
            case .week: "Semaines"
            case .month: "Mois"
            }
        }

        var seconds: TimeInterval {
            switch self {
            case .minute: 60
            case .hour: 3_600
            case .day: 86_400
            case .week: 604_800
            case .month: 2_592_000
            }
        }
    }

    public let value: Int
    public let unit: Unit

    public init(_ value: Int, _ unit: Unit) {
        let value = max(1, value)
        // 120m is shown and handled as 2h.
        if unit == .minute, value % 60 == 0 {
            self.value = value / 60
            self.unit = .hour
        } else {
            self.value = value
            self.unit = unit
        }
    }

    /// Parses "12m", "83" (minutes), "2h", "D", "1D", "54D", "W", "M", "3M".
    public init?(label: String) {
        let text = label.trimmingCharacters(in: .whitespaces)
        guard let last = text.last else { return nil }
        if last.isNumber {
            guard let minutes = Int(text), minutes > 0 else { return nil }
            self.init(minutes, .minute)
            return
        }
        let number = text.dropLast()
        guard let value = number.isEmpty ? 1 : Int(number), value > 0 else { return nil }
        switch last {
        case "m": self.init(value, .minute)
        case "h", "H": self.init(value, .hour)
        case "d", "D": self.init(value, .day)
        case "w", "W": self.init(value, .week)
        case "M": self.init(value, .month)
        default: return nil
        }
    }

    // MARK: Presets (also the native intervals of the data sources)

    public static let m1 = Timeframe(1, .minute)
    public static let m2 = Timeframe(2, .minute)
    public static let m3 = Timeframe(3, .minute)
    public static let m5 = Timeframe(5, .minute)
    public static let m15 = Timeframe(15, .minute)
    public static let m30 = Timeframe(30, .minute)
    public static let h1 = Timeframe(1, .hour)
    public static let h2 = Timeframe(2, .hour)
    public static let h4 = Timeframe(4, .hour)
    public static let h6 = Timeframe(6, .hour)
    public static let h8 = Timeframe(8, .hour)
    public static let h12 = Timeframe(12, .hour)
    public static let d1 = Timeframe(1, .day)
    public static let d3 = Timeframe(3, .day)
    public static let w1 = Timeframe(1, .week)
    public static let mn1 = Timeframe(1, .month)

    /// Default favorites (the user's TradingView bar).
    public static let defaultFavorites: [Timeframe] = [
        "12m", "15m", "18m", "30m", "48m", "83m", "116m", "125m", "184m",
        "1h", "2h", "4h", "6h", "8h", "D", "3D", "15D", "54D", "W", "M",
    ].compactMap(Timeframe.init(label:))

    // MARK: Properties

    public var id: String { label }

    public var label: String {
        switch unit {
        case .minute: "\(value)m"
        case .hour: "\(value)h"
        case .day: value == 1 ? "D" : "\(value)D"
        case .week: value == 1 ? "W" : "\(value)W"
        case .month: value == 1 ? "M" : "\(value)M"
        }
    }

    public var longLabel: String {
        let plural = value > 1
        switch unit {
        case .minute: return "\(value) minute\(plural ? "s" : "")"
        case .hour: return "\(value) heure\(plural ? "s" : "")"
        case .day: return "\(value) jour\(plural ? "s" : "")"
        case .week: return "\(value) semaine\(plural ? "s" : "")"
        case .month: return "\(value) mois"
        }
    }

    /// Nominal bar duration in seconds (a month counts as 30 days).
    public var seconds: TimeInterval { Double(value) * unit.seconds }

    public var isIntraday: Bool { unit == .minute || unit == .hour }

    /// Length in minutes for intraday timeframes.
    public var minutes: Int? {
        switch unit {
        case .minute: value
        case .hour: value * 60
        default: nil
        }
    }

    public static func < (lhs: Timeframe, rhs: Timeframe) -> Bool {
        lhs.seconds < rhs.seconds
    }
}

extension Timeframe: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let label = try container.decode(String.self)
        guard let timeframe = Timeframe(label: label) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown timeframe \(label)")
        }
        self = timeframe
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(label)
    }
}
