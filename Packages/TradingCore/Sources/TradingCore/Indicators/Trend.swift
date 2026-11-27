import Foundation

/// Colored zones of the Trend indicator.
///
/// Level +k is the band `mean + k × unit` (k = 1…4): the zone of color +k starts there.
/// Negative levels mirror them below the mean.
public enum Trend {
    public static let levels = [4, 3, 2, 1, -1, -2, -3, -4]
    public static let upperColorHexes = ["#FFCA28", "#FF9800", "#F4511E", "#E53935"]
    public static let lowerColorHexes = ["#C0CA33", "#7CB342", "#26A69A", "#00ACC1"]
    static let upperColorNames = ["Ambre", "Orange", "Rouge orangé", "Rouge"]
    static let lowerColorNames = ["Vert anis", "Vert", "Émeraude", "Cyan"]
    public static let meanColorHex = "#787B86"
    public static let downTrendColorHex = "#F23645"

    public static func colorHex(level: Int) -> String {
        let index = min(max(abs(level), 1), 4) - 1
        return level >= 0 ? upperColorHexes[index] : lowerColorHexes[index]
    }

    public static func colorName(level: Int) -> String {
        let index = min(max(abs(level), 1), 4) - 1
        return level >= 0 ? upperColorNames[index] : lowerColorNames[index]
    }

    /// "+2 · Orange", "−3 · Émeraude".
    public static func title(level: Int) -> String {
        "\(level > 0 ? "+" : "−")\(abs(level)) · \(colorName(level: level))"
    }

    /// Level of the zone a price sits in: 0 between −1 and +1, ±1…±4 beyond.
    public static func level(of price: Double, mean: Double, unit: Double) -> Int {
        guard mean.isFinite, unit.isFinite, unit > 0 else { return 0 }
        let distance = (price - mean) / unit
        let level = Int(abs(distance).rounded(.down))
        return min(level, 4) * (distance >= 0 ? 1 : -1)
    }
}

/// Parameters of the Trend bands (shared by the indicator and its alerts).
public struct TrendSettings: Codable, Hashable, Sendable {
    public var meanLength: Int
    public var deviationLength: Int
    public var multiplier: Double

    public init(meanLength: Int = 20, deviationLength: Int = 30, multiplier: Double = 1) {
        self.meanLength = meanLength
        self.deviationLength = deviationLength
        self.multiplier = multiplier
    }

    public init(_ config: IndicatorConfig) {
        self.init(meanLength: config.length, deviationLength: config.length2, multiplier: config.multiplier)
    }

    /// Bars needed before the bands exist.
    public var warmUpBars: Int { meanLength + deviationLength }

    public func bands(_ candles: [Candle]) -> (mean: [Double], unit: [Double]) {
        TA.trendBands(candles.map(\.close), meanLength: max(1, meanLength),
                      deviationLength: max(1, deviationLength), multiplier: multiplier)
    }
}
