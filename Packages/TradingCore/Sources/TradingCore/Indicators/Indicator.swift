import Foundation

public enum IndicatorKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case sma, ema, bollinger, vwap, rsi, macd, stochastic, atr

    public var id: String { rawValue }

    public var title: String {
        switch self {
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
        case .sma, .ema, .bollinger, .vwap: true
        case .rsi, .macd, .stochastic, .atr: false
        }
    }

    public var defaultColorHex: String {
        switch self {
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
    /// Main length (SMA/EMA/BB/RSI/ATR length, MACD fast, Stoch %K length).
    public var length: Int
    /// MACD slow length, Stoch %K smoothing.
    public var length2: Int
    /// MACD signal length, Stoch %D smoothing.
    public var length3: Int
    /// Bollinger standard-deviation multiplier.
    public var multiplier: Double
    public var colorHex: String
    public var isVisible: Bool

    public init(kind: IndicatorKind, length: Int? = nil, colorHex: String? = nil) {
        self.id = UUID()
        self.kind = kind
        self.colorHex = colorHex ?? kind.defaultColorHex
        self.isVisible = true
        self.multiplier = 2
        switch kind {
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

    /// Title used in chart legends, e.g. "EMA 50", "BB 20 2", "MACD 12 26 9".
    public var legendTitle: String {
        switch kind {
        case .sma, .ema, .rsi, .atr: "\(kind.shortName) \(length)"
        case .bollinger: "BB \(length) \(String(format: "%g", multiplier))"
        case .vwap: "VWAP"
        case .macd, .stochastic: "\(kind.shortName) \(length) \(length2) \(length3)"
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
    }

    public var lines: [Line]
    public var histogram: [Double]?
    public var fill: Fill?
    /// Horizontal reference levels (RSI 30/70, MACD 0…).
    public var levels: [Double]
    /// Shaded band between two levels (RSI 30–70).
    public var levelBand: ClosedRange<Double>?
    /// Fixed vertical scale (RSI, Stochastic). `nil` means auto-scale.
    public var fixedRange: ClosedRange<Double>?

    public init(lines: [Line], histogram: [Double]? = nil, fill: Fill? = nil, levels: [Double] = [],
                levelBand: ClosedRange<Double>? = nil, fixedRange: ClosedRange<Double>? = nil) {
        self.lines = lines
        self.histogram = histogram
        self.fill = fill
        self.levels = levels
        self.levelBand = levelBand
        self.fixedRange = fixedRange
    }
}

public enum IndicatorEngine {
    static let signalColor = "#FF6D00"

    public static func compute(_ config: IndicatorConfig, candles: [Candle], timeZone: TimeZone) -> IndicatorResult {
        let closes = candles.map(\.close)
        let length = max(1, config.length)
        switch config.kind {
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
                fill: .init(upper: 1, lower: 2, colorHex: config.colorHex, opacity: 0.07)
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
}
