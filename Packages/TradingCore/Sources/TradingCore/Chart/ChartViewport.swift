import Foundation

/// Horizontal state of a chart: zoom (bar spacing) and scroll (right edge position).
/// Bar `i` is centered at x(i); bars are spaced by `barSpacing` points.
public struct ChartViewport: Equatable, Sendable {
    /// Distance between two bar centers, in points.
    public var barSpacing: Double
    /// Fractional bar index located at the right edge of the plot area.
    public var rightEdge: Double

    public static let minBarSpacing = 0.5
    public static let maxBarSpacing = 80.0
    /// Empty bars kept to the right of the last bar when showing the latest data.
    public static let rightPadding = 5.0

    public init(barSpacing: Double = 8, rightEdge: Double = 0) {
        self.barSpacing = barSpacing
        self.rightEdge = rightEdge
    }

    @inlinable
    public func x(forIndex index: Double, plotWidth: Double) -> Double {
        plotWidth - (rightEdge - index) * barSpacing
    }

    @inlinable
    public func index(atX x: Double, plotWidth: Double) -> Double {
        rightEdge - (plotWidth - x) / barSpacing
    }

    /// Indices of the bars (at least partially) visible in the plot area.
    public func visibleRange(count: Int, plotWidth: Double) -> ClosedRange<Int>? {
        guard count > 0, plotWidth > 0, barSpacing > 0, rightEdge.isFinite else { return nil }
        let firstIndex = (index(atX: 0, plotWidth: plotWidth) - 0.5).rounded(.up)
        let lastIndex = (rightEdge + 0.5).rounded(.down)
        let first = Int(max(0, min(Double(count - 1), firstIndex)))
        let last = Int(max(-1, min(Double(count - 1), lastIndex)))
        return first <= last ? first...last : nil
    }

    /// True when the last bar is on screen (used to auto-scroll on new bars).
    public func isShowingLatest(count: Int) -> Bool {
        count == 0 || rightEdge + 0.5 >= Double(count - 1)
    }

    public mutating func scrollToLatest(count: Int) {
        rightEdge = Double(max(count - 1, 0)) + Self.rightPadding
    }

    /// Moves the content by `dx` points (positive = drag to the right = older bars).
    public mutating func pan(by dx: Double, count: Int, plotWidth: Double) {
        guard dx.isFinite else { return }
        rightEdge -= dx / barSpacing
        clamp(count: count, plotWidth: plotWidth)
    }

    /// Zooms by `factor` (>1 = zoom in) keeping the bar under `anchorX` in place.
    public mutating func zoom(by factor: Double, anchorX: Double, count: Int, plotWidth: Double) {
        guard factor.isFinite, factor > 0, plotWidth > 0 else { return }
        let anchor = index(atX: anchorX, plotWidth: plotWidth)
        barSpacing = min(max(barSpacing * factor, Self.minBarSpacing), Self.maxBarSpacing)
        rightEdge = anchor + (plotWidth - anchorX) / barSpacing
        clamp(count: count, plotWidth: plotWidth)
    }

    /// Keeps some data on screen whatever the scroll position.
    public mutating func clamp(count: Int, plotWidth: Double) {
        guard count > 0, plotWidth > 0 else { return }
        let visibleBars = plotWidth / barSpacing
        let last = Double(count - 1)
        let maxEdge = last + max(Self.rightPadding, visibleBars * 0.75)
        let minEdge = min(last, visibleBars * 0.2)
        rightEdge = min(max(rightEdge, minEdge), maxEdge)
    }
}
