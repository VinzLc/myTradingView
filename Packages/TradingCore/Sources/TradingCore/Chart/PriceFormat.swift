import Foundation

/// Fixed-decimals price formatting (no grouping, "." separator — the trading convention).
public struct PriceFormat: Equatable, Sendable {
    public var decimals: Int

    public init(decimals: Int) {
        self.decimals = min(max(decimals, 0), 10)
    }

    /// Guesses a sensible precision when the provider gives none.
    public static func infer(fromPrice price: Double, assetClass: AssetClass) -> PriceFormat {
        let p = abs(price)
        guard p > 0, p.isFinite else { return PriceFormat(decimals: 2) }
        var decimals = 4 - Int(log10(p).rounded(.down))
        switch assetClass {
        case .forex: decimals += 1
        case .stock, .etf, .index, .fund: if p >= 1 { decimals = 2 }
        default: break
        }
        return PriceFormat(decimals: min(max(decimals, 2), 8))
    }

    public func string(_ value: Double) -> String {
        Self.format(value, decimals: decimals)
    }

    public static func format(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "—" }
        let threshold = 0.5 * pow(10, -Double(decimals))
        return String(format: "%.\(decimals)f", abs(value) < threshold ? 0 : value)
    }

    /// Compact volume / large number formatting: 1.23K, 4.56M, 7.89B.
    public static func compact(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let a = abs(value)
        switch a {
        case 1e12...: return String(format: "%.2fT", value / 1e12)
        case 1e9...: return String(format: "%.2fB", value / 1e9)
        case 1e6...: return String(format: "%.2fM", value / 1e6)
        case 1e3...: return String(format: "%.2fK", value / 1e3)
        default: return String(format: a < 10 ? "%.2f" : "%.0f", value)
        }
    }

    /// Three significant digits: 153M, 15.3M, 1.53M, 950K (999 950 reads 1.00M, not 1000K).
    public static func abbreviated(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let rounded = Double(String(format: "%.3g", value)) ?? value
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        let (scale, suffix) = units.first { abs(rounded) >= $0.0 } ?? (1, "")
        let scaled = rounded / scale
        let decimals = abs(scaled) >= 100 ? 0 : (abs(scaled) >= 10 ? 1 : 2)
        return String(format: "%.\(decimals)f", scaled) + suffix
    }

    /// The price with fewer decimals when it is large, for tight labels: 62633, 3012, 74.26.
    public func coarse(_ value: Double) -> String {
        let a = abs(value)
        return Self.format(value, decimals: a >= 1_000 ? 0 : (a >= 100 ? min(decimals, 2) : decimals))
    }

    /// "+1.23 %" / "−0.45 %"
    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : (value < 0 ? "−" : "")
        return sign + String(format: "%.2f %%", abs(value))
    }

    /// Signed difference: "+12.30" / "−4.10".
    public func signed(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let sign = value > 0 ? "+" : (value < 0 ? "−" : "")
        return sign + string(abs(value))
    }
}
