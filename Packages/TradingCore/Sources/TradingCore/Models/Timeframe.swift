import Foundation

public enum Timeframe: String, CaseIterable, Codable, Sendable, Identifiable {
    case m1 = "1m"
    case m5 = "5m"
    case m15 = "15m"
    case m30 = "30m"
    case h1 = "1h"
    case h4 = "4h"
    case d1 = "1D"
    case w1 = "1W"
    case mn1 = "1M"

    public var id: String { rawValue }

    /// Short label shown in pickers ("15m", "4h", "1D"…).
    public var label: String { rawValue }

    public var longLabel: String {
        switch self {
        case .m1: "1 minute"
        case .m5: "5 minutes"
        case .m15: "15 minutes"
        case .m30: "30 minutes"
        case .h1: "1 heure"
        case .h4: "4 heures"
        case .d1: "1 jour"
        case .w1: "1 semaine"
        case .mn1: "1 mois"
        }
    }

    /// Nominal bar duration in seconds (a month counts as 30 days).
    public var seconds: TimeInterval {
        switch self {
        case .m1: 60
        case .m5: 300
        case .m15: 900
        case .m30: 1_800
        case .h1: 3_600
        case .h4: 14_400
        case .d1: 86_400
        case .w1: 604_800
        case .mn1: 2_592_000
        }
    }

    public var isIntraday: Bool { seconds < 86_400 }
}
