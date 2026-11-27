import SwiftUI
import TradingCore

/// Coordinate system of the price pane, shared by the renderer and the gestures
/// (placing drawings, hit-testing them, converting touches into time / price).
struct ChartGeometry {
    let layout: ChartLayout
    let viewport: ChartViewport
    let mapping: TimeIndexMapping
    let priceScale: ValueScale

    func x(forTime time: TimeInterval) -> CGFloat {
        CGFloat(viewport.x(forIndex: mapping.index(for: time), plotWidth: Double(layout.plotWidth)))
    }

    func y(forPrice price: Double) -> CGFloat {
        priceScale.y(price)
    }

    func point(_ chartPoint: ChartPoint) -> CGPoint {
        CGPoint(x: x(forTime: chartPoint.time), y: y(forPrice: chartPoint.price))
    }

    func chartPoint(at location: CGPoint) -> ChartPoint {
        let index = viewport.index(atX: Double(location.x), plotWidth: Double(layout.plotWidth))
        return ChartPoint(time: mapping.time(for: index), price: priceScale.value(atY: location.y))
    }

    /// Auto-scaled price axis of the main pane: fits the visible bars and overlays.
    static func mainScale(candles: [Candle], range: ClosedRange<Int>?, overlays: [RenderedIndicator],
                          style: ChartStyle, showVolume: Bool, layout: ChartLayout) -> ValueScale {
        var low = Double.infinity
        var high = -Double.infinity
        if let range {
            let closesOnly = style == .line || style == .area
            for i in range {
                let c = candles[i]
                low = min(low, closesOnly ? c.close : c.low)
                high = max(high, closesOnly ? c.close : c.high)
            }
            for overlay in overlays {
                for (index, line) in overlay.result.lines.enumerated()
                where !overlay.result.excludedFromAutoScale.contains(index) {
                    for i in range where i < line.values.count {
                        let v = line.values[i]
                        if v.isFinite {
                            low = min(low, v)
                            high = max(high, v)
                        }
                    }
                }
            }
        }
        (low, high) = ChartRenderer.padded(low, high)
        let rect = layout.main
        return ValueScale(
            rect: rect,
            minValue: low,
            maxValue: high,
            topInset: max(30, rect.height * 0.1),
            bottomInset: rect.height * (showVolume ? 0.2 : 0.06)
        )
    }
}

/// Screen-space shapes of drawings, used both to draw and to hit-test them.
enum DrawingShapes {
    /// Trend line segment, extended to the right edge when requested.
    static func trendSegment(_ drawing: Drawing, geometry: ChartGeometry) -> (CGPoint, CGPoint)? {
        guard drawing.points.count == 2 else { return nil }
        let a = geometry.point(drawing.points[0])
        let b = geometry.point(drawing.points[1])
        guard drawing.extendRight else { return (a, b) }
        let (left, right) = a.x <= b.x ? (a, b) : (b, a)
        guard right.x - left.x > 0.5 else { return (a, b) }
        let slope = (right.y - left.y) / (right.x - left.x)
        let edge = max(geometry.layout.plotWidth, right.x)
        return (left, CGPoint(x: edge, y: right.y + slope * (edge - right.x)))
    }

    /// Horizontal span of the Fibonacci levels.
    static func fibonacciSpan(_ drawing: Drawing, geometry: ChartGeometry) -> ClosedRange<CGFloat>? {
        guard drawing.points.count == 2 else { return nil }
        let xa = geometry.x(forTime: drawing.points[0].time)
        let xb = geometry.x(forTime: drawing.points[1].time)
        let right = drawing.extendRight ? max(geometry.layout.plotWidth, max(xa, xb)) : max(xa, xb)
        return min(xa, xb)...right
    }

    /// Distance in points between a location and the drawing's lines.
    static func distance(from p: CGPoint, to drawing: Drawing, geometry: ChartGeometry) -> CGFloat {
        switch drawing.kind {
        case .horizontalLine:
            guard let anchor = drawing.points.first else { return .infinity }
            return abs(geometry.y(forPrice: anchor.price) - p.y)
        case .trendLine:
            guard let (a, b) = trendSegment(drawing, geometry: geometry) else { return .infinity }
            return segmentDistance(p, a, b)
        case .fibonacci:
            guard let span = fibonacciSpan(drawing, geometry: geometry), p.x >= span.lowerBound - 4, p.x <= span.upperBound + 4 else {
                return .infinity
            }
            let first = drawing.points[0].price
            let second = drawing.points[1].price
            return Fibonacci.levels
                .map { abs(geometry.y(forPrice: Fibonacci.price(at: $0, from: first, to: second)) - p.y) }
                .min() ?? .infinity
        }
    }

    static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Where the grab handles of a drawing are.
    static func handles(_ drawing: Drawing, geometry: ChartGeometry) -> [CGPoint] {
        switch drawing.kind {
        case .horizontalLine:
            guard let anchor = drawing.points.first else { return [] }
            return [CGPoint(x: geometry.layout.plotWidth / 2, y: geometry.y(forPrice: anchor.price))]
        case .trendLine, .fibonacci:
            return drawing.points.map(geometry.point)
        }
    }
}
