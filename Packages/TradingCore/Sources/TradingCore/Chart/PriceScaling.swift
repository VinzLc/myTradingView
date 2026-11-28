import Foundation

/// Manual price scale of a chart pane, TradingView-style: dragging the price axis
/// stretches or squeezes the prices, then dragging the chart moves them up and down.
/// A range is the prices at the bottom and at the top of the pane.
public enum PriceScaling {
    /// `range` stretched (factor < 1, zoom in) or squeezed (factor > 1, zoom out)
    /// around its middle. The span stays between 0.001 % and 100 × the middle price.
    public static func scale(_ range: ClosedRange<Double>, by factor: Double) -> ClosedRange<Double> {
        guard factor.isFinite, factor > 0 else { return range }
        let middle = (range.lowerBound + range.upperBound) / 2
        let reference = max(abs(middle), 1e-9)
        let half = (range.upperBound - range.lowerBound) / 2 * factor
        let clamped = min(max(half, reference * 1e-5), reference * 50)
        return (middle - clamped)...(middle + clamped)
    }

    /// `range` moved by a fraction of its span (positive = towards higher prices).
    public static func shift(_ range: ClosedRange<Double>, byFraction fraction: Double) -> ClosedRange<Double> {
        guard fraction.isFinite else { return range }
        let delta = (range.upperBound - range.lowerBound) * fraction
        return (range.lowerBound + delta)...(range.upperBound + delta)
    }
}
