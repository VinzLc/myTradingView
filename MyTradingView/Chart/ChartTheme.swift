import SwiftUI

struct ChartTheme {
    var background: Color
    var grid: Color
    var text: Color
    var secondaryText: Color
    var border: Color
    var up: Color
    var down: Color
    var line: Color
    var crosshair: Color
    var labelBackground: Color
    var labelText: Color
    var volumeOpacity: Double

    static let dark = ChartTheme(
        background: Color(hex: "#0E1116"),
        grid: Color(hex: "#1C212B"),
        text: Color(hex: "#D1D4DC"),
        secondaryText: Color(hex: "#868B96"),
        border: Color(hex: "#2A2F3A"),
        up: Color(hex: "#22AB94"),
        down: Color(hex: "#F23645"),
        line: Color(hex: "#E6E8EE"),
        crosshair: Color(hex: "#9598A1"),
        labelBackground: Color(hex: "#3A3F4B"),
        labelText: .white,
        volumeOpacity: 0.35
    )

    static let light = ChartTheme(
        background: .white,
        grid: Color(hex: "#EEF1F6"),
        text: Color(hex: "#131722"),
        secondaryText: Color(hex: "#787B86"),
        border: Color(hex: "#E0E3EB"),
        up: Color(hex: "#089981"),
        down: Color(hex: "#F23645"),
        line: Color(hex: "#1E2230"),
        crosshair: Color(hex: "#9598A1"),
        labelBackground: Color(hex: "#131722"),
        labelText: .white,
        volumeOpacity: 0.3
    )

    /// Text drawn on top of the up / down colors (last price tag).
    var upText: Color = .white
    var downText: Color = .white

    static func forScheme(_ scheme: ColorScheme) -> ChartTheme {
        scheme == .dark ? .dark : .light
    }

    func applying(_ palette: CandlePalette, scheme: ColorScheme) -> ChartTheme {
        var theme = self
        switch palette {
        case .classic:
            break
        case .yellowCyan:
            theme.up = scheme == .dark ? Color(hex: "#FFEB8A") : Color(hex: "#D9A800")
            theme.down = scheme == .dark ? Color(hex: "#6FD3E8") : Color(hex: "#1597B8")
            theme.upText = scheme == .dark ? .black : .white
            theme.downText = scheme == .dark ? .black : .white
        }
        return theme
    }
}

/// Colors of rising / falling candles.
enum CandlePalette: String, CaseIterable, Identifiable {
    case classic, yellowCyan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "Vert / rouge"
        case .yellowCyan: "Jaune / cyan"
        }
    }
}

enum ChartStyle: String, CaseIterable, Codable, Identifiable {
    case candles, heikinAshi, bars, line, area

    var id: String { rawValue }

    var title: String {
        switch self {
        case .candles: "Bougies"
        case .heikinAshi: "Heikin Ashi"
        case .bars: "Barres OHLC"
        case .line: "Ligne"
        case .area: "Zone"
        }
    }

    var systemImage: String {
        switch self {
        case .candles: "chart.bar.fill"
        case .heikinAshi: "chart.bar.xaxis"
        case .bars: "chart.bar"
        case .line: "chart.xyaxis.line"
        case .area: "chart.line.uptrend.xyaxis"
        }
    }
}

/// Geometry of the chart panes for a given size.
struct ChartLayout: Equatable {
    var size: CGSize
    var priceAxisWidth: CGFloat
    var timeAxisHeight: CGFloat
    var main: CGRect
    var panes: [CGRect]

    init(size: CGSize, paneCount: Int, priceAxisWidth: CGFloat, timeAxisHeight: CGFloat = 24, compact: Bool = false) {
        self.size = size
        self.priceAxisWidth = priceAxisWidth
        self.timeAxisHeight = timeAxisHeight
        let plotWidth = max(0, size.width - priceAxisWidth)
        let available = max(0, size.height - timeAxisHeight)
        var paneHeight: CGFloat = 0
        if paneCount > 0 {
            paneHeight = min(max(available * (compact ? 0.17 : 0.2), 64), 180)
            paneHeight = min(paneHeight, available * 0.5 / CGFloat(paneCount))
        }
        let mainHeight = max(0, available - paneHeight * CGFloat(paneCount))
        main = CGRect(x: 0, y: 0, width: plotWidth, height: mainHeight)
        panes = (0..<paneCount).map { i in
            CGRect(x: 0, y: mainHeight + paneHeight * CGFloat(i), width: plotWidth, height: paneHeight)
        }
    }

    var plotWidth: CGFloat { main.width }
    var plotBottom: CGFloat { size.height - timeAxisHeight }
}
