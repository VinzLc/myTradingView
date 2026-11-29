import SwiftUI
import TradingCore

/// Everything needed to draw one frame. Built in the view's `body` so that
/// SwiftUI tracks the observable state the drawing depends on.
struct ChartRenderInput {
    var candles: [Candle]
    var weights: [UInt8]
    var style: ChartStyle
    var viewport: ChartViewport
    var layout: ChartLayout
    var overlays: [RenderedIndicator]
    var panes: [RenderedIndicator]
    var showVolume: Bool
    var priceFormat: PriceFormat
    /// Real last price and direction (differs from `candles.last` in Heikin-Ashi mode).
    var lastPrice: Double?
    var lastIsUp: Bool
    var timeframe: Timeframe
    var dates: ChartDateFormatter
    var crosshair: CGPoint?
    var theme: ChartTheme
    var displayScale: CGFloat
    var compact: Bool
    /// Main pane coordinate system (price scale + time mapping).
    var geometry: ChartGeometry
    var drawings: [Drawing]
    /// Jupiter's market for the displayed symbol: its fees go into the gains shown on trade levels.
    var perpMarket: PerpMarket?
    /// The wallet's open Jupiter positions on the displayed symbol.
    var livePositions: [JupiterPerpPosition] = []
    /// The last one closed on it, from the wallet's trades.
    var lastClosedPosition: ClosedPerpPosition?
    /// Drawing being created.
    var draft: Drawing?
    var selectedDrawingID: UUID?
    /// Active price alerts of the displayed symbol.
    var alerts: [PriceAlert]
    var selectedAlertID: UUID?
    /// Current price of the bands watched by Trend zone alerts (displayed symbol and timeframe).
    var zoneAlertLevels: [ZoneAlertLevel]
    /// Estimated liquidation heatmap and live liquidations.
    var liquidity: LiquidityLayer?
    /// Area covered by the top-left legend, kept clear of labels.
    var legendFrame: CGRect = .zero
    /// Time left before the last bar closes, shown under the last price.
    var barCountdown: String?
    /// Sniper signals to mark under / above their bars.
    var signals: [TradeSignal] = []
    /// Plan of the last signal, drawn while it runs.
    var plan: ChartPlan?
}

/// A signal's Jupiter plan on the chart, like a position tool: from the entry, a green zone
/// up to the TP and a red one down to the liquidation, over the plan's bars.
struct ChartPlan: Equatable {
    var isLong: Bool
    var entry: Double
    var target: Double
    var liquidation: Double
    /// Start of the first bar of the plan (the entry is the signal bar's close) and end of its last.
    var start: TimeInterval
    var end: TimeInterval
    var leverage: Double

    static let targetColor = Color(hex: "#22AB94")
    static let liquidationColor = Color(hex: "#F23645")
}

struct LiquidityLayer {
    var heatmap: LiquidationHeatmap
    var image: CGImage
    var events: [LiquidationEvent]
    var clusters: [LiquidationCluster]
    var showProfile: Bool

    static let longColor = Color(hex: "#F23645")
    static let shortColor = Color(hex: "#22AB94")
}

struct ZoneAlertLevel {
    var price: Double
    var colorHex: String
}

struct RenderedIndicator {
    var config: IndicatorConfig
    var result: IndicatorResult
}

/// Vertical mapping between values and y coordinates inside one pane.
struct ValueScale {
    var rect: CGRect
    var minValue: Double
    var maxValue: Double
    var topInset: CGFloat
    var bottomInset: CGFloat

    func y(_ value: Double) -> CGFloat {
        let top = rect.minY + topInset
        let bottom = rect.maxY - bottomInset
        guard maxValue > minValue else { return (top + bottom) / 2 }
        return bottom - CGFloat((value - minValue) / (maxValue - minValue)) * (bottom - top)
    }

    func value(atY y: CGFloat) -> Double {
        let top = rect.minY + topInset
        let bottom = rect.maxY - bottomInset
        guard bottom > top else { return minValue }
        return minValue + Double((bottom - y) / (bottom - top)) * (maxValue - minValue)
    }
}

/// Pixel-aligned geometry for bodies and wicks so candles stay crisp at any zoom.
struct BarGeometry {
    let scale: CGFloat
    let bodyPixels: Int
    let wickPixels: Int

    init(spacing: Double, scale: CGFloat) {
        self.scale = scale
        let wick = spacing >= 4 ? max(1, Int(scale.rounded(.down))) : 1
        var body = Int((CGFloat(spacing) * scale * 0.72).rounded(.down))
        if body < wick { body = wick }
        if (body - wick) % 2 != 0 { body -= 1 } // same parity → the wick is centered
        bodyPixels = body
        wickPixels = wick
    }

    var bodyWidth: CGFloat { CGFloat(bodyPixels) / scale }

    func body(centerX: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
        let left = (centerX * scale - CGFloat(bodyPixels) / 2).rounded()
        let y0 = (min(top, bottom) * scale).rounded()
        let y1 = max((max(top, bottom) * scale).rounded(), y0 + 1)
        return CGRect(x: left / scale, y: y0 / scale, width: CGFloat(bodyPixels) / scale, height: (y1 - y0) / scale)
    }

    func wick(centerX: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
        let bodyLeft = (centerX * scale - CGFloat(bodyPixels) / 2).rounded()
        let left = bodyLeft + CGFloat((bodyPixels - wickPixels) / 2)
        let y0 = (top * scale).rounded()
        let y1 = max((bottom * scale).rounded(), y0 + 1)
        return CGRect(x: left / scale, y: y0 / scale, width: CGFloat(wickPixels) / scale, height: (y1 - y0) / scale)
    }
}

struct ChartRenderer {
    let input: ChartRenderInput

    private var theme: ChartTheme { input.theme }
    private var layout: ChartLayout { input.layout }
    private var candles: [Candle] { input.candles }
    private var scale: CGFloat { max(input.displayScale, 1) }
    private var hairline: CGFloat { 1 / scale }
    private var lastColor: Color { input.lastIsUp ? theme.up : theme.down }

    private struct TickSet {
        var values: [Double]
        var decimals: Int
    }

    func draw(_ context: inout GraphicsContext) {
        context.fill(Path(CGRect(origin: .zero, size: layout.size)), with: .color(theme.background))
        guard layout.plotWidth > 0, layout.main.height > 0,
              let range = input.viewport.visibleRange(count: candles.count, plotWidth: Double(layout.plotWidth)) else {
            drawFrame(&context)
            return
        }
        let panes = Array(zip(input.panes, layout.panes))
        let mainScale = input.geometry.priceScale
        let paneScales = panes.map { paneScale($0.0, rect: $0.1, range: range) }
        let mainTicks = ticks(low: mainScale.value(atY: layout.main.maxY), high: mainScale.value(atY: layout.main.minY),
                              height: layout.main.height, minDecimals: input.priceFormat.decimals)
        let paneTicks = panes.indices.map { paneTickSet(panes[$0].0, scale: paneScales[$0]) }
        let timeLabels = TimeMarks.selectLabels(in: range, weights: input.weights, minSpacing: input.compact ? 70 : 86) {
            Double(x($0))
        }

        drawGrid(&context, mainScale: mainScale, mainTicks: mainTicks, timeLabels: timeLabels)

        var main = context
        main.clip(to: Path(layout.main))
        if let liquidity = input.liquidity {
            drawHeatmap(&main, liquidity)
            if liquidity.showProfile { drawLiquidationProfile(&main, liquidity) }
        }
        if input.showVolume { drawVolume(&main, range: range) }
        drawOverlayFills(&main, range: range, scale: mainScale)
        drawPlanZones(&main)
        drawSeries(&main, range: range, scale: mainScale)
        drawOverlayLines(&main, range: range, scale: mainScale)
        drawPlanLines(&main)
        drawSignals(&main)
        if let liquidity = input.liquidity {
            drawLiquidationEvents(&main, liquidity)
            drawClusterLabels(&main, liquidity)
        }
        drawLastPriceLine(&main, scale: mainScale)
        drawAlertLines(&main)
        drawLivePositions(&main)
        drawDrawings(&main)
        drawLevelLabels(&main)

        for i in panes.indices {
            var pane = context
            pane.clip(to: Path(panes[i].1))
            drawPane(&pane, indicator: panes[i].0, scale: paneScales[i], range: range)
        }

        drawFrame(&context)
        drawPriceAxis(&context, mainScale: mainScale, mainTicks: mainTicks, panes: panes, paneScales: paneScales, paneTicks: paneTicks)
        drawTimeAxis(&context, labels: timeLabels)
        drawCrosshair(&context, mainScale: mainScale, paneScales: paneScales)
    }

    // MARK: Coordinates

    private func x(_ index: Int) -> CGFloat {
        CGFloat(input.viewport.x(forIndex: Double(index), plotWidth: Double(layout.plotWidth)))
    }

    /// Hairline coordinate snapped to the center of a device pixel.
    private func crisp(_ value: CGFloat) -> CGFloat {
        ((value * scale).rounded(.down) + 0.5) / scale
    }

    private func extended(_ range: ClosedRange<Int>) -> ClosedRange<Int> {
        max(0, range.lowerBound - 1)...min(candles.count - 1, range.upperBound + 1)
    }

    // MARK: Scales

    private func paneScale(_ indicator: RenderedIndicator, rect: CGRect, range: ClosedRange<Int>) -> ValueScale {
        let result = indicator.result
        if let fixed = result.fixedRange {
            return ValueScale(rect: rect, minValue: fixed.lowerBound, maxValue: fixed.upperBound, topInset: 20, bottomInset: 6)
        }
        var low = Double.infinity
        var high = -Double.infinity
        func include(_ values: [Double]) {
            for i in range where i < values.count {
                let v = values[i]
                if v.isFinite {
                    low = min(low, v)
                    high = max(high, v)
                }
            }
        }
        for line in result.lines { include(line.values) }
        if let histogram = result.histogram {
            include(histogram)
            low = min(low, 0)
            high = max(high, 0)
        }
        (low, high) = Self.padded(low, high)
        return ValueScale(rect: rect, minValue: low, maxValue: high, topInset: 20, bottomInset: 6)
    }

    static func padded(_ low: Double, _ high: Double) -> (Double, Double) {
        guard low.isFinite, high.isFinite else { return (0, 1) }
        if high - low <= max(abs(high), 1e-12) * 1e-9 {
            let pad = max(abs(high) * 0.01, 1e-8)
            return (low - pad, high + pad)
        }
        return (low, high)
    }

    private func ticks(low: Double, high: Double, height: CGFloat, minDecimals: Int) -> TickSet {
        let result = AxisTicks.ticks(min: low, max: high, maxTicks: max(2, Int(height / 46)))
        return TickSet(values: result.values, decimals: max(minDecimals, AxisTicks.decimals(forStep: result.step)))
    }

    private func paneTickSet(_ indicator: RenderedIndicator, scale s: ValueScale) -> TickSet {
        if indicator.result.fixedRange != nil, !indicator.result.levels.isEmpty {
            return TickSet(values: indicator.result.levels, decimals: 0)
        }
        let low = s.value(atY: s.rect.maxY - s.bottomInset)
        let high = s.value(atY: s.rect.minY + s.topInset)
        let result = AxisTicks.ticks(min: low, max: high, maxTicks: max(2, Int(s.rect.height / 40)))
        return TickSet(values: result.values, decimals: AxisTicks.decimals(forStep: result.step))
    }

    // MARK: Grid & frame

    private func drawGrid(_ context: inout GraphicsContext, mainScale: ValueScale, mainTicks: TickSet, timeLabels: [Int]) {
        var path = Path()
        for index in timeLabels {
            let px = crisp(x(index))
            path.move(to: CGPoint(x: px, y: 0))
            path.addLine(to: CGPoint(x: px, y: layout.plotBottom))
        }
        for value in mainTicks.values {
            let py = crisp(mainScale.y(value))
            guard py > layout.main.minY, py < layout.main.maxY else { continue }
            path.move(to: CGPoint(x: 0, y: py))
            path.addLine(to: CGPoint(x: layout.plotWidth, y: py))
        }
        context.stroke(path, with: .color(theme.grid), lineWidth: max(hairline, 0.5))
    }

    private func drawFrame(_ context: inout GraphicsContext) {
        var path = Path()
        let axisX = crisp(layout.plotWidth)
        path.move(to: CGPoint(x: axisX, y: 0))
        path.addLine(to: CGPoint(x: axisX, y: layout.plotBottom))
        let bottom = crisp(layout.plotBottom)
        path.move(to: CGPoint(x: 0, y: bottom))
        path.addLine(to: CGPoint(x: layout.size.width, y: bottom))
        for pane in layout.panes {
            let y = crisp(pane.minY)
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: layout.size.width, y: y))
        }
        context.stroke(path, with: .color(theme.border), lineWidth: hairline)
    }

    // MARK: Price series

    private func drawVolume(_ context: inout GraphicsContext, range: ClosedRange<Int>) {
        var maxVolume = 0.0
        for i in range { maxVolume = max(maxVolume, candles[i].volume) }
        guard maxVolume > 0 else { return }
        let rect = layout.main
        let height = rect.height * 0.16
        let bars = BarGeometry(spacing: input.viewport.barSpacing, scale: scale)
        var up = Path()
        var down = Path()
        for i in range {
            let c = candles[i]
            guard c.volume > 0 else { continue }
            let h = max(hairline, CGFloat(c.volume / maxVolume) * height)
            let r = bars.body(centerX: x(i), top: rect.maxY - h, bottom: rect.maxY)
            if c.isBullish { up.addRect(r) } else { down.addRect(r) }
        }
        context.fill(up, with: .color(theme.up.opacity(theme.volumeOpacity)))
        context.fill(down, with: .color(theme.down.opacity(theme.volumeOpacity)))
    }

    private func drawSeries(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale) {
        switch input.style {
        case .candles, .heikinAshi: drawCandles(&context, range: range, scale: s)
        case .bars: drawOHLCBars(&context, range: range, scale: s)
        case .line: drawLine(&context, range: range, scale: s, area: false)
        case .area: drawLine(&context, range: range, scale: s, area: true)
        }
    }

    private func drawCandles(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale) {
        let bars = BarGeometry(spacing: input.viewport.barSpacing, scale: scale)
        var upBodies = Path(), downBodies = Path(), upWicks = Path(), downWicks = Path()
        for i in range {
            let c = candles[i]
            let cx = x(i)
            let wick = bars.wick(centerX: cx, top: s.y(c.high), bottom: s.y(c.low))
            let body = bars.body(centerX: cx, top: s.y(c.open), bottom: s.y(c.close))
            if c.isBullish {
                upWicks.addRect(wick)
                upBodies.addRect(body)
            } else {
                downWicks.addRect(wick)
                downBodies.addRect(body)
            }
        }
        context.fill(upWicks, with: .color(theme.up))
        context.fill(downWicks, with: .color(theme.down))
        context.fill(upBodies, with: .color(theme.up))
        context.fill(downBodies, with: .color(theme.down))
    }

    private func drawOHLCBars(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale) {
        let bars = BarGeometry(spacing: input.viewport.barSpacing, scale: scale)
        let tick = max(bars.bodyWidth / 2, hairline)
        var up = Path()
        var down = Path()
        for i in range {
            let c = candles[i]
            let wick = bars.wick(centerX: x(i), top: s.y(c.high), bottom: s.y(c.low))
            let t = wick.width
            let openY = (s.y(c.open) * scale).rounded() / scale
            let closeY = (s.y(c.close) * scale).rounded() / scale
            let left = CGRect(x: wick.minX - tick, y: openY - t / 2, width: tick, height: t)
            let right = CGRect(x: wick.maxX, y: closeY - t / 2, width: tick, height: t)
            if c.isBullish {
                up.addRect(wick); up.addRect(left); up.addRect(right)
            } else {
                down.addRect(wick); down.addRect(left); down.addRect(right)
            }
        }
        context.fill(up, with: .color(theme.up))
        context.fill(down, with: .color(theme.down))
    }

    private func drawLine(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale, area: Bool) {
        let span = extended(range)
        var path = Path()
        for i in span {
            let point = CGPoint(x: x(i), y: s.y(candles[i].close))
            if i == span.lowerBound { path.move(to: point) } else { path.addLine(to: point) }
        }
        if area {
            var fill = path
            fill.addLine(to: CGPoint(x: x(span.upperBound), y: layout.main.maxY))
            fill.addLine(to: CGPoint(x: x(span.lowerBound), y: layout.main.maxY))
            fill.closeSubpath()
            let gradient = Gradient(colors: [theme.line.opacity(0.16), theme.line.opacity(0.0)])
            context.fill(fill, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: layout.main.minY),
                                                     endPoint: CGPoint(x: 0, y: layout.main.maxY)))
        }
        context.stroke(path, with: .color(theme.line), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private func drawLastPriceLine(_ context: inout GraphicsContext, scale s: ValueScale) {
        guard let price = input.lastPrice else { return }
        let y = crisp(s.y(price))
        guard y >= layout.main.minY, y <= layout.main.maxY else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: layout.plotWidth, y: y))
        context.stroke(path, with: .color(lastColor.opacity(0.85)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
    }

    // MARK: Indicators

    private func drawOverlayFills(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale) {
        for overlay in input.overlays {
            let lines = overlay.result.lines
            for fill in overlay.result.fills where fill.upper < lines.count && fill.lower < lines.count {
                drawFill(&context, fill: fill, upper: lines[fill.upper].values, lower: lines[fill.lower].values, range: range, scale: s)
            }
        }
    }

    /// Fills between two lines. With a negative color, the area is split into runs
    /// where the upper line is above (normal color) or below (negative color) the lower one.
    private func drawFill(_ context: inout GraphicsContext, fill: IndicatorResult.Fill, upper: [Double], lower: [Double],
                          range: ClosedRange<Int>, scale s: ValueScale) {
        var polygons: [(path: Path, positive: Bool)] = []
        var top: [CGPoint] = []
        var bottom: [CGPoint] = []
        var runIsPositive = true
        func close() {
            guard top.count > 1 else { return }
            var path = Path()
            path.addLines(top)
            for point in bottom.reversed() { path.addLine(to: point) }
            path.closeSubpath()
            polygons.append((path, runIsPositive))
        }
        for i in extended(range) where i < upper.count && i < lower.count {
            let u = upper[i]
            let l = lower[i]
            guard u.isFinite, l.isFinite else {
                close()
                top.removeAll()
                bottom.removeAll()
                continue
            }
            let a = CGPoint(x: x(i), y: s.y(u))
            let b = CGPoint(x: x(i), y: s.y(l))
            let positive = fill.negativeColorHex == nil || u >= l
            if !top.isEmpty, positive != runIsPositive {
                // The trend flips: close the run on this bar and start the next one from it.
                top.append(a)
                bottom.append(b)
                close()
                top = [a]
                bottom = [b]
            } else {
                top.append(a)
                bottom.append(b)
            }
            runIsPositive = positive
        }
        close()
        let positiveColor = Color(hex: fill.colorHex).opacity(fill.opacity)
        let negativeColor = Color(hex: fill.negativeColorHex ?? fill.colorHex).opacity(fill.opacity)
        for polygon in polygons {
            context.fill(polygon.path, with: .color(polygon.positive ? positiveColor : negativeColor))
        }
    }

    private func drawOverlayLines(_ context: inout GraphicsContext, range: ClosedRange<Int>, scale s: ValueScale) {
        for overlay in input.overlays {
            for line in overlay.result.lines where line.width > 0 {
                stroke(&context, values: line.values, range: range, scale: s, color: Color(hex: line.colorHex), width: line.width)
            }
        }
    }

    private func stroke(_ context: inout GraphicsContext, values: [Double], range: ClosedRange<Int>, scale s: ValueScale, color: Color, width: Double) {
        var path = Path()
        var penDown = false
        for i in extended(range) where i < values.count {
            let v = values[i]
            guard v.isFinite else {
                penDown = false
                continue
            }
            let point = CGPoint(x: x(i), y: s.y(v))
            if penDown { path.addLine(to: point) } else { path.move(to: point) }
            penDown = true
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func drawPane(_ context: inout GraphicsContext, indicator: RenderedIndicator, scale s: ValueScale, range: ClosedRange<Int>) {
        let result = indicator.result
        let color = Color(hex: indicator.config.colorHex)
        if let band = result.levelBand {
            let top = s.y(band.upperBound)
            let bottom = s.y(band.lowerBound)
            context.fill(Path(CGRect(x: 0, y: top, width: layout.plotWidth, height: bottom - top)), with: .color(color.opacity(0.07)))
        }
        if !result.levels.isEmpty {
            var path = Path()
            for level in result.levels {
                let y = crisp(s.y(level))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: layout.plotWidth, y: y))
            }
            context.stroke(path, with: .color(theme.secondaryText.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        if let histogram = result.histogram {
            drawHistogram(&context, values: histogram, range: range, scale: s)
        }
        for line in result.lines where line.width > 0 {
            stroke(&context, values: line.values, range: range, scale: s, color: Color(hex: line.colorHex), width: line.width)
        }
    }

    private func drawHistogram(_ context: inout GraphicsContext, values: [Double], range: ClosedRange<Int>, scale s: ValueScale) {
        let bars = BarGeometry(spacing: input.viewport.barSpacing, scale: scale)
        let zero = s.y(0)
        // 0: positive & growing, 1: positive & fading, 2: negative & growing, 3: negative & fading
        var paths = [Path](repeating: Path(), count: 4)
        for i in range where i < values.count {
            let v = values[i]
            guard v.isFinite else { continue }
            let previous = i > 0 ? values[i - 1] : .nan
            let rising = !previous.isFinite || v >= previous
            let bucket = v >= 0 ? (rising ? 0 : 1) : (rising ? 3 : 2)
            paths[bucket].addRect(bars.body(centerX: x(i), top: s.y(v), bottom: zero))
        }
        context.fill(paths[0], with: .color(theme.up))
        context.fill(paths[1], with: .color(theme.up.opacity(0.45)))
        context.fill(paths[2], with: .color(theme.down))
        context.fill(paths[3], with: .color(theme.down.opacity(0.45)))
    }

    // MARK: Liquidations

    /// Heatmap image stretched over its time span and price range.
    private func drawHeatmap(_ context: inout GraphicsContext, _ layer: LiquidityLayer) {
        let map = layer.heatmap
        guard let first = map.times.first, let last = map.times.last else { return }
        let geo = input.geometry
        let x0 = geo.x(forTime: first)
        let x1 = geo.x(forTime: last + map.period)
        let top = geo.y(forPrice: map.priceMax)
        let bottom = geo.y(forPrice: map.priceMin)
        guard x1 > x0, bottom > top, x1 > 0, x0 < layout.plotWidth else { return }
        var heat = context
        heat.opacity = 0.9
        heat.draw(Image(decorative: layer.image, scale: 1).interpolation(.medium),
                  in: CGRect(x: x0, y: top, width: x1 - x0, height: bottom - top))
    }

    /// Pending liquidations right now, as horizontal bars along the right edge.
    private func drawLiquidationProfile(_ context: inout GraphicsContext, _ layer: LiquidityLayer) {
        let map = layer.heatmap
        let geo = input.geometry
        let maxValue = max(map.currentLongs.max() ?? 0, map.currentShorts.max() ?? 0)
        guard maxValue > 0 else { return }
        let maxWidth = min(90, layout.plotWidth * 0.22)
        let right = layout.plotWidth
        var longs = Path()
        var shorts = Path()
        for bin in 0..<map.bins {
            let long = map.currentLongs[bin]
            let short = map.currentShorts[bin]
            guard long > 0 || short > 0 else { continue }
            let yTop = geo.y(forPrice: map.priceMin + Double(bin + 1) * map.binSize)
            let yBottom = geo.y(forPrice: map.priceMin + Double(bin) * map.binSize)
            guard yBottom >= layout.main.minY, yTop <= layout.main.maxY else { continue }
            let height = max(yBottom - yTop, hairline)
            if long > 0 {
                let width = CGFloat(long / maxValue) * maxWidth
                longs.addRect(CGRect(x: right - width, y: yTop, width: width, height: height))
            }
            if short > 0 {
                let width = CGFloat(short / maxValue) * maxWidth
                shorts.addRect(CGRect(x: right - width, y: yTop, width: width, height: height))
            }
        }
        context.fill(longs, with: .color(LiquidityLayer.longColor.opacity(0.5)))
        context.fill(shorts, with: .color(LiquidityLayer.shortColor.opacity(0.5)))
    }

    /// Liquidations received live, sized by amount.
    private func drawLiquidationEvents(_ context: inout GraphicsContext, _ layer: LiquidityLayer) {
        guard let largest = layer.events.map(\.notional).max(), largest > 0 else { return }
        let geo = input.geometry
        var longs = Path()
        var shorts = Path()
        for event in layer.events {
            let x = geo.x(forTime: event.time)
            let y = geo.y(forPrice: event.price)
            guard x >= 0, x <= layout.plotWidth, y >= layout.main.minY, y <= layout.main.maxY else { continue }
            let radius = 2.5 + 10 * CGFloat((event.notional / largest).squareRoot())
            let circle = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            if event.side == .long { longs.addEllipse(in: circle) } else { shorts.addEllipse(in: circle) }
        }
        context.fill(longs, with: .color(LiquidityLayer.longColor.opacity(0.55)))
        context.stroke(longs, with: .color(LiquidityLayer.longColor), lineWidth: 1)
        context.fill(shorts, with: .color(LiquidityLayer.shortColor.opacity(0.55)))
        context.stroke(shorts, with: .color(LiquidityLayer.shortColor), lineWidth: 1)
    }

    /// The two biggest pending clusters on screen above and below the price
    /// (clusters are sorted biggest first), clear of the legend and of each other.
    private func drawClusterLabels(_ context: inout GraphicsContext, _ layer: LiquidityLayer) {
        guard let price = input.lastPrice else { return }
        let onScreen = layer.clusters.filter {
            let y = input.geometry.y(forPrice: $0.price)
            return y > layout.main.minY + 10 && y < layout.main.maxY - 10
        }
        var drawn: [CGRect] = []
        for side in [onScreen.filter { $0.price > price }, onScreen.filter { $0.price < price }] {
            var count = 0
            for cluster in side where count < 2 {
                let y = input.geometry.y(forPrice: cluster.price)
                let label = context.resolve(Text("\(input.priceFormat.coarse(cluster.price)) · \(PriceFormat.abbreviated(cluster.notional))$")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.white))
                let size = label.measure(in: CGSize(width: 300, height: 40))
                let rect = CGRect(x: layout.plotWidth - size.width - 14, y: y - size.height / 2 - 2,
                                  width: size.width + 10, height: size.height + 4)
                guard !rect.intersects(input.legendFrame),
                      !drawn.contains(where: { $0.insetBy(dx: 0, dy: -1).intersects(rect) }) else { continue }
                drawn.append(rect)
                count += 1
                let color = cluster.side == .long ? LiquidityLayer.longColor : LiquidityLayer.shortColor
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color.opacity(0.85)))
                context.draw(label, at: CGPoint(x: rect.midX, y: y), anchor: .center)
            }
        }
    }

    // MARK: Signals

    /// ▲ under the low of a LONG signal's bar, ▼ above the high of a SHORT one, with the level.
    private func drawSignals(_ context: inout GraphicsContext) {
        guard !input.signals.isEmpty, !candles.isEmpty else { return }
        let geo = input.geometry
        let size: CGFloat = 5
        for signal in input.signals {
            guard let index = barIndex(at: signal.barTime) else { continue }
            let x = geo.x(forTime: signal.barTime)
            guard x > -10, x < layout.plotWidth + 10 else { continue }
            let isLong = signal.side == .long
            let color = Color(hex: isLong ? "#22AB94" : "#F23645")
            let direction: CGFloat = isLong ? 1 : -1
            let tip = isLong ? geo.y(forPrice: candles[index].low) + 6 : geo.y(forPrice: candles[index].high) - 6
            var triangle = Path()
            triangle.move(to: CGPoint(x: x, y: tip))
            triangle.addLine(to: CGPoint(x: x - size, y: tip + direction * size * 1.6))
            triangle.addLine(to: CGPoint(x: x + size, y: tip + direction * size * 1.6))
            triangle.closeSubpath()
            context.fill(triangle, with: .color(color))
            let label = context.resolve(Text("\(signal.level)").font(.system(size: 9, weight: .bold)).foregroundStyle(color))
            context.draw(label, at: CGPoint(x: x, y: tip + direction * (size * 1.6 + 2)), anchor: isLong ? .top : .bottom)
        }
    }

    // MARK: Plan

    /// Horizontal span of the plan: from the signal bar's close to its last bar's close.
    private func planSpan(_ plan: ChartPlan) -> ClosedRange<CGFloat>? {
        let geo = input.geometry
        let half = (geo.x(forTime: plan.start) - geo.x(forTime: plan.start - input.timeframe.seconds)) / 2
        let left = geo.x(forTime: plan.start) - half
        let right = geo.x(forTime: plan.end) - half
        guard right > 0, left < layout.plotWidth, right > left else { return nil }
        return max(0, left)...min(layout.plotWidth, right)
    }

    private func drawPlanZones(_ context: inout GraphicsContext) {
        guard let plan = input.plan, let span = planSpan(plan) else { return }
        let geo = input.geometry
        let entry = geo.y(forPrice: plan.entry)
        for (price, color) in [(plan.target, ChartPlan.targetColor), (plan.liquidation, ChartPlan.liquidationColor)] {
            let y = geo.y(forPrice: price)
            let rect = CGRect(x: span.lowerBound, y: min(entry, y), width: span.upperBound - span.lowerBound, height: abs(y - entry))
            context.fill(Path(rect), with: .color(color.opacity(0.13)))
        }
    }

    private func drawPlanLines(_ context: inout GraphicsContext) {
        guard let plan = input.plan, let span = planSpan(plan) else { return }
        let geo = input.geometry
        func line(_ price: Double, _ color: Color, dash: [CGFloat]) {
            let y = crisp(geo.y(forPrice: price))
            var path = Path()
            path.move(to: CGPoint(x: span.lowerBound, y: y))
            path.addLine(to: CGPoint(x: span.upperBound, y: y))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dash))
        }
        line(plan.entry, theme.secondaryText, dash: [])
        line(plan.target, ChartPlan.targetColor, dash: [5, 3])
        line(plan.liquidation, ChartPlan.liquidationColor, dash: [5, 3])
        // Labels inside the zones, kept on screen: the liquidation is often far below.
        let sign: Double = plan.isLong ? 1 : -1
        let targetMove = sign * (plan.target - plan.entry) / plan.entry * 100
        let liquidationMove = sign * (plan.liquidation - plan.entry) / plan.entry * 100
        let labels: [(String, Double, Color)] = [
            ("TP \(PriceFormat.percent(targetMove))", plan.target, ChartPlan.targetColor),
            ("Liq. \(PlanText.leverage(plan.leverage)) \(PriceFormat.percent(liquidationMove))", plan.liquidation, ChartPlan.liquidationColor),
        ]
        let entryY = geo.y(forPrice: plan.entry)
        for (text, price, color) in labels {
            let y = geo.y(forPrice: price)
            let towardEntry: CGFloat = y < entryY ? 1 : -1
            let resolved = context.resolve(Text(text).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(color))
            let size = resolved.measure(in: CGSize(width: 300, height: 40))
            let labelY = min(max(y + towardEntry * (size.height / 2 + 3), layout.main.minY + size.height / 2 + 2),
                             layout.main.maxY - size.height / 2 - 2)
            let point = CGPoint(x: span.lowerBound + 4, y: labelY)
            guard !CGRect(x: point.x, y: labelY - size.height / 2, width: size.width, height: size.height).intersects(input.legendFrame) else { continue }
            context.draw(resolved, at: point, anchor: .leading)
        }
    }

    private func barIndex(at time: TimeInterval) -> Int? {
        var low = 0
        var high = candles.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let value = candles[middle].time
            if value == time { return middle }
            if value < time { low = middle + 1 } else { high = middle - 1 }
        }
        return nil
    }

    // MARK: Alerts

    static let alertColor = Color(hex: "#FFB300")

    private func drawAlertLines(_ context: inout GraphicsContext) {
        let levels = input.alerts.map { ($0.price, Self.alertColor, $0.id == input.selectedAlertID) }
            + input.zoneAlertLevels.map { ($0.price, Color(hex: $0.colorHex), false) }
        for (price, color, selected) in levels {
            let y = crisp(input.geometry.y(forPrice: price))
            guard y >= layout.main.minY, y <= layout.main.maxY else { continue }
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: layout.plotWidth, y: y))
            context.stroke(path, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: [6, 4]))
            // A selected alert gets a handle, like a selected drawing: it can be dragged.
            if selected {
                drawHandle(at: CGPoint(x: layout.plotWidth / 2, y: y), color: color, in: &context)
            }
        }
    }

    /// Tag with a bell on the price axis (amber for price alerts, zone color for Trend alerts).
    private func alertTag(_ context: inout GraphicsContext, price: Double, y: CGFloat, color: Color = ChartRenderer.alertColor) {
        let text = context.resolve(Text(input.priceFormat.string(price))
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.black))
        var bell = context.resolve(Image(systemName: "bell.fill"))
        bell.shading = .color(.black)
        let size = text.measure(in: CGSize(width: 300, height: 40))
        let rect = CGRect(x: layout.plotWidth + 1, y: y - size.height / 2 - 2,
                          width: max(layout.priceAxisWidth - 2, size.width + 24), height: size.height + 4)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color))
        context.draw(bell, in: CGRect(x: rect.minX + 4, y: y - 5, width: 10, height: 10))
        context.draw(text, at: CGPoint(x: rect.minX + 17, y: y), anchor: .leading)
    }

    // MARK: Drawings

    private func drawDrawings(_ context: inout GraphicsContext) {
        for drawing in input.drawings {
            draw(drawing, in: &context, selected: drawing.id == input.selectedDrawingID)
        }
        if let draft = input.draft {
            draw(draft, in: &context, selected: true)
        }
    }

    private func draw(_ drawing: Drawing, in context: inout GraphicsContext, selected: Bool) {
        let geo = input.geometry
        let color = Color(hex: drawing.colorHex)
        let width: CGFloat = selected ? 2 : 1.5
        switch drawing.kind {
        case .horizontalLine:
            guard let anchor = drawing.points.first else { return }
            let y = crisp(geo.y(forPrice: anchor.price))
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: layout.plotWidth, y: y))
            let dash: [CGFloat] = drawing.tradeLevel?.isPast == true ? [6, 4] : []
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
        case .trendLine:
            guard let (a, b) = DrawingShapes.trendSegment(drawing, geometry: geo) else { return }
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        case .fibonacci:
            drawFibonacci(drawing, in: &context, color: color)
        }
        if selected {
            for point in DrawingShapes.handles(drawing, geometry: geo) {
                drawHandle(at: point, color: color, in: &context)
            }
        }
    }

    /// "▲ LONG ouvert · 100 $ x10 = 1 000 $ · PnL +12.40 $ (+12 %)", "TP visé · +3.00 % → +28.80 $ (+29 %)",
    /// "Liquidation · à 8.2 % du cours". Gains come from the last open position drawn, with the
    /// current price for its PnL, and follow the lines as they are dragged.
    private func tradeLabel(_ drawing: Drawing, level: TradeLevel, price: Double) -> String {
        switch level {
        case .openLong, .openShort:
            var text = (level == .openLong ? "▲ " : "▼ ") + level.title
            guard let position = drawing.position, position.isValid else { return text }
            text += " · \(money(position.collateral)) \(PlanText.leverage(position.leverage)) = \(money(position.size))"
            if let last = input.lastPrice,
               let now = TradeLevels.outcome(closingAt: last, entry: drawing, market: input.perpMarket),
               let pnl = now.pnl, let result = now.returnOnDeposit {
                text += " · PnL \(signedMoney(pnl)) (\(PlanText.share(result)))"
            }
            return text
        case .goalTakeProfit:
            // A real position, when there is one, is the one aimed at.
            guard let entry = TradeLevels.entry(in: input.drawings + input.livePositions.map(\.entryLevel)),
                  let outcome = TradeLevels.outcome(closingAt: price, entry: entry, market: input.perpMarket) else { return level.title }
            var text = "\(level.title) · \(PlanText.move(outcome.move))"
            if let pnl = outcome.pnl, let result = outcome.returnOnDeposit {
                text += " → \(signedMoney(pnl)) (\(PlanText.share(result)))"
            }
            return text
        case .liquidation:
            return level.title + distanceToPrice(price)
        case .closedLong, .closedShort, .lastTakeProfit:
            return level.title
        }
    }

    /// " · à 4.8 % du cours", or nothing without a price.
    private func distanceToPrice(_ price: Double) -> String {
        guard let last = input.lastPrice, last > 0 else { return "" }
        return " · à \(String(format: "%.1f %%", abs(price - last) / last * 100)) du cours"
    }

    // MARK: Jupiter positions

    /// One line of a real position: price, color, dashed, label.
    private struct LiveLine {
        var price: Double
        var color: Color
        var dashed: Bool
        var label: String
        /// Gold axis tag, with dark text.
        var onGold = false
    }

    /// The wallet's real positions, like trade levels but read from Jupiter: entry with its PnL
    /// (Jupiter's, fees included), liquidation, and the take profits and stop losses standing on it.
    private func liveLines(_ position: JupiterPerpPosition) -> [LiveLine] {
        let green = Color(hex: TradeLevel.openLong.colorHex)
        let red = Color(hex: TradeLevel.liquidation.colorHex)
        let gold = Color(hex: TradeLevel.goalTakeProfit.colorHex)
        // Short enough for an iPhone: leverage and size (the deposit follows), Jupiter's PnL.
        var entry = (position.side == .long ? "▲ LONG" : "▼ SHORT") + " Jupiter"
        if let size = position.size {
            entry += " \(PlanText.leverage(size.leverage.rounded())) · \(money(size.size))"
            entry += " · PnL \(signedMoney(position.pnlUsd)) (\(PlanText.share(position.pnlUsd / size.collateral)))"
        }
        var lines = [LiveLine(price: position.entryPrice, color: green, dashed: false, label: entry)]
        if position.liquidationPrice > 0 {
            lines.append(LiveLine(price: position.liquidationPrice, color: red, dashed: false,
                                  label: "Liquidation Jupiter" + distanceToPrice(position.liquidationPrice)))
        }
        for trigger in position.triggers {
            let isTakeProfit = trigger.kind == .takeProfit
            var label = (isTakeProfit ? "TP Jupiter" : "SL Jupiter")
                + (trigger.share < 0.995 ? " \(Int((trigger.share * 100).rounded())) %" : "")
            if let outcome = TradeLevels.outcome(closingAt: trigger.price, entry: position.entryLevel, market: input.perpMarket) {
                label += " · \(PlanText.move(outcome.move))"
                if let pnl = outcome.pnl, let result = outcome.returnOnDeposit {
                    // A partial order closes only its share of the position.
                    label += " → \(signedMoney(pnl * trigger.share)) (\(PlanText.share(result * trigger.share)))"
                }
            }
            lines.append(LiveLine(price: trigger.price, color: isTakeProfit ? gold : red, dashed: !isTakeProfit,
                                  label: label, onGold: isTakeProfit))
        }
        return lines
    }

    /// The last position closed: its entry in grey, and its exit: gold when it took a profit,
    /// red when liquidated or stopped, grey for a loss taken by hand.
    private func closedLines(_ position: ClosedPerpPosition) -> [LiveLine] {
        let grey = Color(hex: TradeLevel.closedLong.colorHex)
        let red = Color(hex: TradeLevel.liquidation.colorHex)
        let gold = Color(hex: TradeLevel.lastTakeProfit.colorHex)
        let dates = "\(position.openedAt.formatted(.dateTime.day().month(.abbreviated))) → \(position.closedAt.formatted(.dateTime.day().month(.abbreviated)))"
        let entry = LiveLine(price: position.entryPrice, color: grey, dashed: true,
                             label: "\(position.side == .long ? "LONG" : "SHORT") fermé · \(money(position.sizeUsd)) · \(dates)")
        let result = "\(signedMoney(position.netPnl)) (\(PlanText.share(position.returnOnDeposit)))"
        let exit: LiveLine = switch position.exit {
        case .liquidation:
            LiveLine(price: position.exitPrice, color: red, dashed: true, label: "Liquidé · \(result)")
        case .stopLoss:
            LiveLine(price: position.exitPrice, color: red, dashed: true, label: "SL touché · \(result)")
        case .market, .takeProfit:
            position.netPnl >= 0
                ? LiveLine(price: position.exitPrice, color: gold, dashed: true, label: "Dernier TP · \(result)", onGold: true)
                : LiveLine(price: position.exitPrice, color: grey, dashed: true, label: "Sortie · \(result)")
        }
        return [entry, exit]
    }

    /// Lines of the real positions: the open ones, then the last one closed.
    private var positionLines: [LiveLine] {
        input.livePositions.flatMap(liveLines) + (input.lastClosedPosition.map(closedLines) ?? [])
    }

    private func drawLivePositions(_ context: inout GraphicsContext) {
        let geo = input.geometry
        for line in positionLines {
            let y = crisp(geo.y(forPrice: line.price))
            guard y >= layout.main.minY, y <= layout.main.maxY else { continue }
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: layout.plotWidth, y: y))
            context.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: 1.5, dash: line.dashed ? [6, 4] : []))
        }
    }

    /// Labels of the real positions' lines and of the trade levels drawn, placed together so that
    /// levels close to one another (a stop at the entry) keep readable labels.
    private func drawLevelLabels(_ context: inout GraphicsContext) {
        let geo = input.geometry
        var labels: [(text: String, y: CGFloat, color: Color)] = []
        for line in positionLines {
            labels.append((line.label, crisp(geo.y(forPrice: line.price)), line.color))
        }
        for drawing in input.drawings + [input.draft].compactMap({ $0 }) {
            guard drawing.kind == .horizontalLine, let level = drawing.tradeLevel, let anchor = drawing.points.first else { continue }
            labels.append((tradeLabel(drawing, level: level, price: anchor.price), crisp(geo.y(forPrice: anchor.price)),
                           Color(hex: drawing.colorHex)))
        }
        var placed: [CGRect] = []
        for label in labels where label.y >= layout.main.minY && label.y <= layout.main.maxY {
            placed.append(drawTradeLabel(label.text, y: label.y, color: label.color, avoiding: placed, in: &context))
        }
    }

    /// Label on a level: above it on the left if that spot is free, else the spot (right, below,
    /// one row further) that hides the least of the legend and of the labels already placed.
    private func drawTradeLabel(_ string: String, y: CGFloat, color: Color, avoiding placed: [CGRect],
                                in context: inout GraphicsContext) -> CGRect {
        let resolved = context.resolve(Text(string).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(color))
        let size = resolved.measure(in: CGSize(width: layout.plotWidth, height: 40))
        let width = size.width + 8
        let height = size.height + 2
        let left: CGFloat = 6
        let right = max(6, layout.plotWidth - width - 6)
        let tops = [y - height - 2, y + 2, y - 2 * height - 4, y + height + 4]
            .filter { $0 > layout.main.minY && $0 + height < layout.main.maxY }
        let candidates = (tops.isEmpty ? [y + 2] : tops).flatMap { top in
            [CGRect(x: left, y: top, width: width, height: height), CGRect(x: right, y: top, width: width, height: height)]
        }
        func hidden(_ rect: CGRect) -> CGFloat {
            ([input.legendFrame] + placed).reduce(0) { total, other in
                let overlap = rect.intersection(other)
                return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
        }
        let rect = candidates.min { hidden($0) < hidden($1) } ?? candidates[0]
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(theme.background.opacity(0.75)))
        context.draw(resolved, at: CGPoint(x: rect.minX + 4, y: rect.midY), anchor: .leading)
        return rect
    }

    private func money(_ value: Double) -> String { PlanText.dollars(value) }

    private func signedMoney(_ value: Double) -> String {
        (value > 0 ? "+" : value < 0 ? "−" : "") + PlanText.dollars(abs(value))
    }

    private func drawFibonacci(_ drawing: Drawing, in context: inout GraphicsContext, color: Color) {
        let geo = input.geometry
        guard let span = DrawingShapes.fibonacciSpan(drawing, geometry: geo) else { return }
        let first = drawing.points[0].price
        let second = drawing.points[1].price
        var previousY: CGFloat?
        for (i, level) in Fibonacci.levels.enumerated() {
            let price = Fibonacci.price(at: level, from: first, to: second)
            let y = geo.y(forPrice: price)
            let levelColor = Color(hex: Fibonacci.levelColorHexes[i])
            if let previousY {
                let band = CGRect(x: span.lowerBound, y: min(previousY, y),
                                  width: span.upperBound - span.lowerBound, height: abs(y - previousY))
                context.fill(Path(band), with: .color(levelColor.opacity(0.08)))
            }
            var line = Path()
            line.move(to: CGPoint(x: span.lowerBound, y: crisp(y)))
            line.addLine(to: CGPoint(x: span.upperBound, y: crisp(y)))
            context.stroke(line, with: .color(levelColor), lineWidth: 1)
            context.draw(
                Text("\(String(format: "%g", level)) (\(input.priceFormat.string(price)))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(levelColor),
                at: CGPoint(x: span.lowerBound + 4, y: y - 2),
                anchor: .bottomLeading
            )
            previousY = y
        }
        var diagonal = Path()
        diagonal.move(to: geo.point(drawing.points[0]))
        diagonal.addLine(to: geo.point(drawing.points[1]))
        context.stroke(diagonal, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }

    private func drawHandle(at point: CGPoint, color: Color, in context: inout GraphicsContext) {
        #if os(iOS)
        let radius: CGFloat = 6
        #else
        let radius: CGFloat = 4.5
        #endif
        let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .color(theme.background))
        context.stroke(circle, with: .color(color), lineWidth: 1.5)
    }

    // MARK: Axes

    private func drawPriceAxis(_ context: inout GraphicsContext, mainScale: ValueScale, mainTicks: TickSet,
                               panes: [(RenderedIndicator, CGRect)], paneScales: [ValueScale], paneTicks: [TickSet]) {
        let labelX = layout.plotWidth + 7
        let lastY = input.lastPrice.map { mainScale.y($0) }
        for value in mainTicks.values {
            let y = mainScale.y(value)
            guard y > layout.main.minY + 7, y < layout.main.maxY - 7 else { continue }
            // Keep clear of the last price tag (taller with the bar countdown).
            if let lastY, y > lastY - 13, y < lastY + (input.barCountdown == nil ? 13 : 26) { continue }
            text(&context, PriceFormat.format(value, decimals: mainTicks.decimals), at: CGPoint(x: labelX, y: y),
                 anchor: .leading, color: theme.secondaryText)
        }

        // Current value of each overlay (first line), like most charting tools.
        for overlay in input.overlays {
            guard let line = overlay.result.lines.first, let value = line.values.last, value.isFinite else { continue }
            let y = mainScale.y(value)
            guard y > layout.main.minY, y < layout.main.maxY else { continue }
            tag(&context, input.priceFormat.string(value), y: y, background: Color(hex: line.colorHex), foreground: .white)
        }

        // Horizontal levels drawn by the user.
        for drawing in input.drawings + [input.draft].compactMap({ $0 }) where drawing.kind == .horizontalLine {
            guard let anchor = drawing.points.first else { continue }
            let y = mainScale.y(anchor.price)
            guard y > layout.main.minY, y < layout.main.maxY else { continue }
            // Gold is too light for white text.
            let onGold = drawing.tradeLevel?.isTakeProfit == true && drawing.colorHex == drawing.tradeLevel?.colorHex
            tag(&context, input.priceFormat.string(anchor.price), y: y, background: Color(hex: drawing.colorHex),
                foreground: onGold ? .black : .white)
        }

        for line in positionLines {
            let y = mainScale.y(line.price)
            guard y > layout.main.minY, y < layout.main.maxY else { continue }
            tag(&context, input.priceFormat.string(line.price), y: y, background: line.color,
                foreground: line.onGold ? .black : .white)
        }

        if let plan = input.plan {
            for (price, color) in [(plan.target, ChartPlan.targetColor), (plan.liquidation, ChartPlan.liquidationColor)] {
                let y = mainScale.y(price)
                guard y > layout.main.minY, y < layout.main.maxY else { continue }
                tag(&context, input.priceFormat.string(price), y: y, background: color, foreground: .white)
            }
        }

        for alert in input.alerts {
            let y = mainScale.y(alert.price)
            guard y > layout.main.minY, y < layout.main.maxY else { continue }
            alertTag(&context, price: alert.price, y: y)
        }
        for level in input.zoneAlertLevels {
            let y = mainScale.y(level.price)
            guard y > layout.main.minY, y < layout.main.maxY else { continue }
            alertTag(&context, price: level.price, y: y, color: Color(hex: level.colorHex))
        }

        for i in panes.indices {
            let s = paneScales[i]
            let rect = panes[i].1
            for value in paneTicks[i].values {
                let y = s.y(value)
                guard y > rect.minY + 9, y < rect.maxY - 6 else { continue }
                text(&context, PriceFormat.format(value, decimals: paneTicks[i].decimals), at: CGPoint(x: labelX, y: y),
                     anchor: .leading, color: theme.secondaryText)
            }
            if let line = panes[i].0.result.lines.first, let value = line.values.last, value.isFinite {
                let y = min(max(s.y(value), rect.minY + 8), rect.maxY - 8)
                tag(&context, PriceFormat.format(value, decimals: 2), y: y, background: Color(hex: line.colorHex), foreground: .white)
            }
        }

        if let price = input.lastPrice, let lastY, lastY >= layout.main.minY, lastY <= layout.main.maxY {
            tag(&context, input.priceFormat.string(price), y: lastY, background: lastColor,
                foreground: input.lastIsUp ? theme.upText : theme.downText, subtitle: input.barCountdown)
        }
    }

    private func drawTimeAxis(_ context: inout GraphicsContext, labels: [Int]) {
        let y = layout.plotBottom + layout.timeAxisHeight / 2
        for index in labels {
            let px = x(index)
            guard px > 18, px < layout.plotWidth - 18 else { continue }
            let weight = input.weights[index]
            let major = weight >= TimeMarks.month
            text(&context, input.dates.axisLabel(candles[index].time, weight: weight), at: CGPoint(x: px, y: y),
                 anchor: .center, color: major ? theme.text : theme.secondaryText, weight: major ? .semibold : .regular)
        }
    }

    // MARK: Crosshair

    private func drawCrosshair(_ context: inout GraphicsContext, mainScale: ValueScale, paneScales: [ValueScale]) {
        guard let point = input.crosshair, !candles.isEmpty,
              point.x >= 0, point.x <= layout.plotWidth, point.y >= 0, point.y <= layout.plotBottom else { return }
        let rawIndex = input.viewport.index(atX: Double(point.x), plotWidth: Double(layout.plotWidth)).rounded()
        let index = Int(min(max(rawIndex, 0), Double(candles.count + 10_000)))
        let cx = crisp(x(index))
        let cy = crisp(point.y)

        var path = Path()
        path.move(to: CGPoint(x: cx, y: 0))
        path.addLine(to: CGPoint(x: cx, y: layout.plotBottom))
        path.move(to: CGPoint(x: 0, y: cy))
        path.addLine(to: CGPoint(x: layout.plotWidth, y: cy))
        context.stroke(path, with: .color(theme.crosshair), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        // Value under the cursor, on the price axis of the pane being hovered.
        var label: String?
        if layout.main.contains(point) {
            label = input.priceFormat.string(mainScale.value(atY: point.y))
        } else {
            for (i, rect) in layout.panes.enumerated() where i < paneScales.count && rect.contains(point) {
                label = PriceFormat.format(paneScales[i].value(atY: point.y), decimals: 2)
            }
        }
        if let label {
            tag(&context, label, y: point.y, background: theme.labelBackground, foreground: theme.labelText)
        }

        // Date of the bar under the cursor (extrapolated in the empty area on the right).
        let last = candles.count - 1
        let time = index <= last ? candles[index].time : candles[last].time + Double(index - last) * input.timeframe.seconds
        let resolved = context.resolve(Text(input.dates.crosshairLabel(time, timeframe: input.timeframe))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(theme.labelText))
        let size = resolved.measure(in: CGSize(width: 400, height: 40))
        let width = size.width + 14
        let left = min(max(cx - width / 2, 0), layout.size.width - width)
        let rect = CGRect(x: left, y: layout.plotBottom + 2, width: width, height: layout.timeAxisHeight - 4)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(theme.labelBackground))
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    // MARK: Text helpers

    private func text(_ context: inout GraphicsContext, _ string: String, at point: CGPoint, anchor: UnitPoint,
                      color: Color, weight: Font.Weight = .regular) {
        context.draw(
            Text(string).font(.system(size: 11, weight: weight).monospacedDigit()).foregroundStyle(color),
            at: point,
            anchor: anchor
        )
    }

    /// Colored label pinned on the price axis.
    /// Value tag on the price axis, centered on `y`; an optional second line (the bar
    /// countdown) extends it downwards so that the value stays level with its line.
    private func tag(_ context: inout GraphicsContext, _ string: String, y: CGFloat, background: Color, foreground: Color,
                     subtitle: String? = nil) {
        let resolved = context.resolve(Text(string).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(foreground))
        let size = resolved.measure(in: CGSize(width: 300, height: 40))
        let second = subtitle.map {
            context.resolve(Text($0).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(foreground.opacity(0.8)))
        }
        let secondSize = second?.measure(in: CGSize(width: 300, height: 40)) ?? .zero
        let rect = CGRect(x: layout.plotWidth + 1, y: y - size.height / 2 - 2,
                          width: max(layout.priceAxisWidth - 2, size.width + 12, secondSize.width + 12),
                          height: size.height + 4 + (second == nil ? 0 : secondSize.height + 1))
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(background))
        context.draw(resolved, at: CGPoint(x: rect.minX + 6, y: y), anchor: .leading)
        if let second {
            context.draw(second, at: CGPoint(x: rect.minX + 6, y: y + size.height / 2 + 1), anchor: .topLeading)
        }
    }
}
