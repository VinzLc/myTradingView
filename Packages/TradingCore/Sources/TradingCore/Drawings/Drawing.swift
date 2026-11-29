import Foundation

/// A point anchored in time and price, so that drawings stay in place when
/// history is loaded, the zoom changes or the timeframe switches.
public struct ChartPoint: Codable, Hashable, Sendable {
    public var time: TimeInterval
    public var price: Double

    public init(time: TimeInterval, price: Double) {
        self.time = time
        self.price = price
    }
}

public enum DrawingKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case trendLine, horizontalLine, fibonacci

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .trendLine: "Ligne de tendance"
        case .horizontalLine: "Niveau horizontal"
        case .fibonacci: "Retracement de Fibonacci"
        }
    }

    /// Number of anchor points.
    public var pointCount: Int {
        switch self {
        case .horizontalLine: 1
        case .trendLine, .fibonacci: 2
        }
    }

    public var defaultColorHex: String {
        switch self {
        case .trendLine: "#2962FF"
        case .horizontalLine: "#FF9800"
        case .fibonacci: "#787B86"
        }
    }
}

public struct Drawing: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: DrawingKind
    public var points: [ChartPoint]
    public var colorHex: String
    /// Trend line: extends past the rightmost point. Fibonacci: levels extend to the right edge.
    public var extendRight: Bool
    /// What a horizontal level marks in a trade (entry, liquidation, take profit); nil for a
    /// plain level. Optional, so that a version of the app without it still reads the drawings
    /// (as plain levels in their color) instead of losing them all.
    public var tradeLevel: TradeLevel?
    /// Deposit and leverage of the position, on an entry level.
    public var position: PositionSize?

    public init(kind: DrawingKind, points: [ChartPoint], colorHex: String? = nil, extendRight: Bool = false,
                tradeLevel: TradeLevel? = nil, position: PositionSize? = nil) {
        self.id = UUID()
        self.kind = kind
        self.points = points
        self.colorHex = colorHex ?? tradeLevel?.colorHex ?? kind.defaultColorHex
        self.extendRight = extendRight
        self.tradeLevel = tradeLevel
        self.position = position
    }

    /// Same shape moved by a number of bars and a price offset.
    public func translated(byBars bars: Double, price delta: Double, mapping: TimeIndexMapping) -> Drawing {
        var copy = self
        copy.points = points.map { point in
            ChartPoint(time: mapping.time(for: mapping.index(for: point.time) + bars), price: point.price + delta)
        }
        return copy
    }
}

/// Fibonacci retracement: level 1 sits on the first point, level 0 on the second
/// (drawn from a swing low to a swing high, levels read as pullbacks from the high).
public enum Fibonacci {
    public static let levels: [Double] = [0, 0.236, 0.382, 0.5, 0.618, 0.786, 1]
    public static let levelColorHexes = ["#787B86", "#F23645", "#FF9800", "#4CAF50", "#089981", "#00BCD4", "#787B86"]

    public static func price(at level: Double, from first: Double, to second: Double) -> Double {
        second + (first - second) * level
    }
}
