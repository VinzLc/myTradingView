import Foundation

public enum IndicatorKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case trend, sma, ema, bollinger, vwap, rsi, macd, stochastic, atr

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .trend: "Trend (zones colorées)"
        case .sma: "Moyenne mobile simple"
        case .ema: "Moyenne mobile exponentielle"
        case .bollinger: "Bandes de Bollinger"
        case .vwap: "VWAP (session)"
        case .rsi: "RSI"
        case .macd: "MACD"
        case .stochastic: "Stochastique"
        case .atr: "ATR"
        }
    }

    public var shortName: String {
        switch self {
        case .trend: "Trend"
        case .sma: "SMA"
        case .ema: "EMA"
        case .bollinger: "BB"
        case .vwap: "VWAP"
        case .rsi: "RSI"
        case .macd: "MACD"
        case .stochastic: "Stoch"
        case .atr: "ATR"
        }
    }

    /// Overlays are drawn on the price pane; the others get their own pane.
    public var isOverlay: Bool {
        switch self {
        case .trend, .sma, .ema, .bollinger, .vwap: true
        case .rsi, .macd, .stochastic, .atr: false
        }
    }

    public var defaultColorHex: String {
        switch self {
        case .trend: "#2962FF"
        case .sma: "#2962FF"
        case .ema: "#FF9800"
        case .bollinger: "#2196F3"
        case .vwap: "#E91E63"
        case .rsi: "#7E57C2"
        case .macd: "#2962FF"
        case .stochastic: "#2962FF"
        case .atr: "#AB47BC"
        }
    }
}

/// User configuration of one indicator instance (persisted).
public struct IndicatorConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: IndicatorKind
    /// Main length (SMA/EMA/BB/RSI/ATR length, MACD fast, Stoch %K length, Trend mean).
    public var length: Int
    /// MACD slow, Stoch %K smoothing, Trend deviation length.
    public var length2: Int
    /// MACD signal, Stoch %D smoothing, Trend fast EMA.
    public var length3: Int
    /// Trend slow EMA.
    public var length4: Int
    /// Bollinger standard deviations, Trend band unit multiplier.
    public var multiplier: Double
    public var colorHex: String
    public var isVisible: Bool

    public init(kind: IndicatorKind, length: Int? = nil, colorHex: String? = nil) {
        self.id = UUID()
        self.kind = kind
        self.colorHex = colorHex ?? kind.defaultColorHex
        self.isVisible = true
        self.multiplier = kind == .trend ? 1 : 2
        self.length4 = 0
        switch kind {
        case .trend: self.length = 20; self.length2 = 30; self.length3 = 9; self.length4 = 14
        case .sma: self.length = 20; self.length2 = 0; self.length3 = 0
        case .ema: self.length = 50; self.length2 = 0; self.length3 = 0
        case .bollinger: self.length = 20; self.length2 = 0; self.length3 = 0
        case .vwap: self.length = 0; self.length2 = 0; self.length3 = 0
        case .rsi: self.length = 14; self.length2 = 0; self.length3 = 0
        case .macd: self.length = 12; self.length2 = 26; self.length3 = 9
        case .stochastic: self.length = 14; self.length2 = 1; self.length3 = 3
        case .atr: self.length = 14; self.length2 = 0; self.length3 = 0
        }
        if let length { self.length = length }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, length, length2, length3, length4, multiplier, colorHex, isVisible
    }

    /// Tolerates fields added in later versions (settings saved by an older build).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(IndicatorKind.self, forKey: .kind)
        var config = IndicatorConfig(kind: kind)
        config.id = try container.decode(UUID.self, forKey: .id)
        config.length = try container.decodeIfPresent(Int.self, forKey: .length) ?? config.length
        config.length2 = try container.decodeIfPresent(Int.self, forKey: .length2) ?? config.length2
        config.length3 = try container.decodeIfPresent(Int.self, forKey: .length3) ?? config.length3
        config.length4 = try container.decodeIfPresent(Int.self, forKey: .length4) ?? config.length4
        config.multiplier = try container.decodeIfPresent(Double.self, forKey: .multiplier) ?? config.multiplier
        config.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex) ?? config.colorHex
        config.isVisible = try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        self = config
    }

    /// Title used in chart legends, e.g. "EMA 50", "BB 20 2", "MACD 12 26 9", "Trend 20 30 1".
    public var legendTitle: String {
        switch kind {
        case .sma, .ema, .rsi, .atr: "\(kind.shortName) \(length)"
        case .bollinger: "BB \(length) \(String(format: "%g", multiplier))"
        case .vwap: "VWAP"
        case .macd, .stochastic: "\(kind.shortName) \(length) \(length2) \(length3)"
        case .trend: "Trend \(length) \(length2) \(String(format: "%g", multiplier))"
        }
    }
}

/// Computed output of an indicator, aligned with the candles.
public struct IndicatorResult: Sendable {
    public struct Line: Sendable {
        public var name: String
        public var values: [Double]
        public var colorHex: String
        public var width: Double

        public init(name: String, values: [Double], colorHex: String, width: Double = 1.5) {
            self.name = name
            self.values = values
            self.colorHex = colorHex
            self.width = width
        }
    }

    /// Area filled between two lines (indices into `lines`).
    public struct Fill: Sendable {
        public var upper: Int
        public var lower: Int
        public var colorHex: String
        public var opacity: Double
        /// Color used where the "upper" line is below the "lower" one (trend ribbons).
        public var negativeColorHex: String?

        public init(upper: Int, lower: Int, colorHex: String, opacity: Double, negativeColorHex: String? = nil) {
            self.upper = upper
            self.lower = lower
            self.colorHex = colorHex
            self.opacity = opacity
            self.negativeColorHex = negativeColorHex
        }
    }

    public var lines: [Line]
    public var histogram: [Double]?
    public var fills: [Fill]
    /// Horizontal reference levels (RSI 30/70, MACD 0…).
    public var levels: [Double]
    /// Shaded band between two levels (RSI 30–70).
    public var levelBand: ClosedRange<Double>?
    /// Fixed vertical scale (RSI, Stochastic). `nil` means auto-scale.
    public var fixedRange: ClosedRange<Double>?
    /// Lines whose values are ignored by the price auto-scale (outer Trend bands).
    public var excludedFromAutoScale: Set<Int>

    public init(lines: [Line], histogram: [Double]? = nil, fills: [Fill] = [], levels: [Double] = [],
                levelBand: ClosedRange<Double>? = nil, fixedRange: ClosedRange<Double>? = nil,
                excludedFromAutoScale: Set<Int> = []) {
        self.lines = lines
        self.histogram = histogram
        self.fills = fills
        self.levels = levels
        self.levelBand = levelBand
        self.fixedRange = fixedRange
        self.excludedFromAutoScale = excludedFromAutoScale
    }
}

public enum IndicatorEngine {
    static let signalColor = "#FF6D00"

    public static func compute(_ config: IndicatorConfig, candles: [Candle], timeZone: TimeZone) -> IndicatorResult {
        let closes = candles.map(\.close)
        let length = max(1, config.length)
        switch config.kind {
        case .trend:
            return trend(config, closes: closes)
        case .sma:
            return IndicatorResult(lines: [.init(name: "SMA", values: TA.sma(closes, length), colorHex: config.colorHex)])
        case .ema:
            return IndicatorResult(lines: [.init(name: "EMA", values: TA.ema(closes, length), colorHex: config.colorHex)])
        case .bollinger:
            let bands = TA.bollinger(closes, length, config.multiplier)
            return IndicatorResult(
                lines: [
                    .init(name: "Base", values: bands.basis, colorHex: signalColor, width: 1),
                    .init(name: "Sup.", values: bands.upper, colorHex: config.colorHex, width: 1),
                    .init(name: "Inf.", values: bands.lower, colorHex: config.colorHex, width: 1),
                ],
                fills: [.init(upper: 1, lower: 2, colorHex: config.colorHex, opacity: 0.07)]
            )
        case .vwap:
            return IndicatorResult(lines: [.init(name: "VWAP", values: TA.vwap(candles, timeZone: timeZone), colorHex: config.colorHex)])
        case .rsi:
            return IndicatorResult(
                lines: [.init(name: "RSI", values: TA.rsi(closes, length), colorHex: config.colorHex)],
                levels: [30, 70],
                levelBand: 30...70,
                fixedRange: 0...100
            )
        case .macd:
            let macd = TA.macd(closes, fast: length, slow: max(1, config.length2), signal: max(1, config.length3))
            return IndicatorResult(
                lines: [
                    .init(name: "MACD", values: macd.macd, colorHex: config.colorHex),
                    .init(name: "Signal", values: macd.signal, colorHex: signalColor),
                ],
                histogram: macd.histogram,
                levels: [0]
            )
        case .stochastic:
            let stoch = TA.stochastic(candles, length: length, smoothK: max(1, config.length2), smoothD: max(1, config.length3))
            return IndicatorResult(
                lines: [
                    .init(name: "%K", values: stoch.k, colorHex: config.colorHex),
                    .init(name: "%D", values: stoch.d, colorHex: signalColor),
                ],
                levels: [20, 80],
                levelBand: 20...80,
                fixedRange: 0...100
            )
        case .atr:
            return IndicatorResult(lines: [.init(name: "ATR", values: TA.atr(candles, length), colorHex: config.colorHex)])
        }
    }

    /// Lines: 0 mean, 1…4 upper bands, 5…8 lower bands, 9 fast EMA, 10 slow EMA (not drawn,
    /// used by the ribbon fill), 11–12 ribbon in uptrend, 13–14 ribbon in downtrend.
    static func trend(_ config: IndicatorConfig, closes: [Double]) -> IndicatorResult {
        let (mean, unit) = TA.trendBands(closes, meanLength: max(1, config.length),
                                         deviationLength: max(1, config.length2), multiplier: config.multiplier)
        func band(_ k: Double) -> [Double] {
            var values = mean
            for i in values.indices { values[i] = mean[i] + k * unit[i] }
            return values
        }
        var lines: [IndicatorResult.Line] = [.init(name: "Moyenne", values: mean, colorHex: Trend.meanColorHex, width: 1)]
        for k in 1...4 {
            lines.append(.init(name: "+\(k)", values: band(Double(k)), colorHex: Trend.upperColorHexes[k - 1], width: k == 4 ? 1.5 : 1))
        }
        for k in 1...4 {
            lines.append(.init(name: "−\(k)", values: band(-Double(k)), colorHex: Trend.lowerColorHexes[k - 1], width: k == 4 ? 1.5 : 1))
        }
        let fast = TA.ema(closes, max(1, config.length3))
        let slow = TA.ema(closes, max(1, config.length4))
        lines.append(.init(name: "EMA \(config.length3)", values: fast, colorHex: config.colorHex, width: 0))
        lines.append(.init(name: "EMA \(config.length4)", values: slow, colorHex: config.colorHex, width: 0))
        let (fastUp, fastDown) = splitByTrend(fast, fast: fast, slow: slow)
        let (slowUp, slowDown) = splitByTrend(slow, fast: fast, slow: slow)
        lines.append(.init(name: "", values: fastUp, colorHex: config.colorHex, width: 2.5))
        lines.append(.init(name: "", values: slowUp, colorHex: config.colorHex, width: 2.5))
        lines.append(.init(name: "", values: fastDown, colorHex: Trend.downTrendColorHex, width: 2.5))
        lines.append(.init(name: "", values: slowDown, colorHex: Trend.downTrendColorHex, width: 2.5))

        var fills: [IndicatorResult.Fill] = []
        for k in 1...3 {
            fills.append(.init(upper: k + 1, lower: k, colorHex: Trend.upperColorHexes[k - 1], opacity: 0.11))
            fills.append(.init(upper: 4 + k, lower: 4 + k + 1, colorHex: Trend.lowerColorHexes[k - 1], opacity: 0.11))
        }
        fills.append(.init(upper: 9, lower: 10, colorHex: config.colorHex, opacity: 0.55, negativeColorHex: Trend.downTrendColorHex))
        // The price scale follows the candles: bands may extend beyond the screen.
        return IndicatorResult(lines: lines, fills: fills, excludedFromAutoScale: Set(1...8))
    }

    /// Splits a series into its uptrend part (fast ≥ slow) and downtrend part, each with
    /// NaN elsewhere. Points where the trend flips belong to both so the line has no gap.
    static func splitByTrend(_ values: [Double], fast: [Double], slow: [Double]) -> (up: [Double], down: [Double]) {
        var up = [Double](repeating: .nan, count: values.count)
        var down = up
        func isUp(_ i: Int) -> Bool? {
            guard i >= 0, i < values.count, fast[i].isFinite, slow[i].isFinite else { return nil }
            return fast[i] >= slow[i]
        }
        for i in values.indices {
            guard let state = isUp(i) else { continue }
            let flipsNext = isUp(i + 1).map { $0 != state } ?? false
            if state || flipsNext { up[i] = values[i] }
            if !state || flipsNext { down[i] = values[i] }
        }
        return (up, down)
    }
}
