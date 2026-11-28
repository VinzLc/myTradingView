import Foundation
import Testing
@testable import TradingCore

@Suite("Chart math")
struct ChartMathTests {
    @Test func niceSteps() {
        #expect(AxisTicks.niceStep(for: 1_000, maxTicks: 10) == 100)
        #expect(AxisTicks.niceStep(for: 7, maxTicks: 5) == 2)
        #expect(AxisTicks.niceStep(for: 0.9, maxTicks: 4) == 0.25)
    }

    @Test func ticksAreMultiplesOfStep() {
        let ticks = AxisTicks.ticks(min: 0.5, max: 3.2, maxTicks: 5)
        #expect(ticks.values == [1, 2, 3])
        let small = AxisTicks.ticks(min: -0.3, max: 0.3, maxTicks: 6)
        #expect(small.values.contains(0))
    }

    @Test func decimalsForStep() {
        #expect(AxisTicks.decimals(forStep: 5) == 0)
        #expect(AxisTicks.decimals(forStep: 0.5) == 1)
        #expect(AxisTicks.decimals(forStep: 0.25) == 2)
        #expect(AxisTicks.decimals(forStep: 0.0001) == 4)
    }

    @Test func viewportCoordinatesAreInverse() {
        let viewport = ChartViewport(barSpacing: 10, rightEdge: 100)
        let x = viewport.x(forIndex: 42, plotWidth: 800)
        #expect(abs(viewport.index(atX: x, plotWidth: 800) - 42) < 1e-9)
        #expect(viewport.x(forIndex: 100, plotWidth: 800) == 800)
    }

    @Test func visibleRange() {
        let viewport = ChartViewport(barSpacing: 10, rightEdge: 99 + 5)
        let range = viewport.visibleRange(count: 100, plotWidth: 500)
        #expect(range == 54...99)
    }

    @Test func zoomKeepsAnchor() {
        var viewport = ChartViewport(barSpacing: 10, rightEdge: 104)
        let before = viewport.index(atX: 300, plotWidth: 800)
        viewport.zoom(by: 1.5, anchorX: 300, count: 1_000, plotWidth: 800)
        #expect(viewport.barSpacing == 15)
        #expect(abs(viewport.index(atX: 300, plotWidth: 800) - before) < 1e-9)
    }

    @Test func panIsClamped() {
        var viewport = ChartViewport(barSpacing: 10, rightEdge: 104)
        viewport.pan(by: -100_000, count: 100, plotWidth: 800)
        #expect(viewport.rightEdge == 99 + 60) // last bar at 25 % from the left
        viewport.pan(by: 100_000, count: 100, plotWidth: 800)
        #expect(viewport.rightEdge == 16) // 20 % of the screen keeps data
    }

    @Test func showingLatest() {
        var viewport = ChartViewport()
        viewport.scrollToLatest(count: 50)
        #expect(viewport.isShowingLatest(count: 50))
        viewport.rightEdge = 20
        #expect(!viewport.isShowingLatest(count: 50))
    }

    @Test func timeWeightsDetectBoundaries() {
        // 2025-12-31 22:00 UTC, 23:00, 2026-01-01 00:00, 01:00
        let start = 1_767_218_400.0
        let times = (0..<4).map { start + Double($0) * 3_600 }
        let weights = TimeMarks.weights(for: times, timeZone: .gmt)
        #expect(weights[1] == 30)
        #expect(weights[2] == TimeMarks.year)
        #expect(weights[3] == 30)
    }

    @Test func labelSelectionPrefersHeavyMarksAndKeepsSpacing() {
        let weights: [UInt8] = [10, 10, 50, 10, 10, 10, 60, 10, 10, 10]
        let picked = TimeMarks.selectLabels(in: 0...9, weights: weights, minSpacing: 25, x: { Double($0) * 10 })
        #expect(picked.contains(2))
        #expect(picked.contains(6))
        let xs = picked.map { Double($0) * 10 }
        for (a, b) in zip(xs, xs.dropFirst()) { #expect(b - a >= 25) }
    }

    @Test func priceFormats() {
        #expect(PriceFormat(decimals: 2).string(59_913.051) == "59913.05")
        #expect(PriceFormat(decimals: 2).string(-0.001) == "0.00")
        #expect(PriceFormat.infer(fromPrice: 0.38, assetClass: .crypto).decimals == 5)
        #expect(PriceFormat.infer(fromPrice: 1.0853, assetClass: .forex).decimals == 5)
        #expect(PriceFormat.infer(fromPrice: 358.54, assetClass: .stock).decimals == 2)
        #expect(PriceFormat.compact(1_234_567) == "1.23M")
        #expect(PriceFormat.percent(1.234) == "+1.23 %")
    }

    @Test func manualPriceScale() {
        let range = 90.0...110.0
        // Stretch (zoom in) and squeeze (zoom out) around the middle.
        #expect(PriceScaling.scale(range, by: 0.5) == 95.0...105.0)
        #expect(PriceScaling.scale(range, by: 2) == 80.0...120.0)
        #expect(PriceScaling.scale(range, by: .nan) == range)
        // Never collapses nor explodes.
        let tiny = PriceScaling.scale(range, by: 1e-12)
        #expect(tiny.upperBound > tiny.lowerBound)
        #expect(PriceScaling.scale(range, by: 1e12).upperBound <= 100 * 51)
        // Moving by a fraction of the span.
        #expect(PriceScaling.shift(range, byFraction: 0.1) == 92.0...112.0)
        #expect(PriceScaling.shift(range, byFraction: -0.5) == 80.0...100.0)
    }

    @Test func shortFormats() {
        #expect(PriceFormat.abbreviated(153_030_000) == "153M")
        #expect(PriceFormat.abbreviated(15_340_000) == "15.3M")
        #expect(PriceFormat.abbreviated(9_370_000) == "9.37M")
        #expect(PriceFormat.abbreviated(999_950) == "1.00M")
        #expect(PriceFormat.abbreviated(-950_000) == "-950K")
        #expect(PriceFormat.abbreviated(42) == "42.0")
        #expect(PriceFormat(decimals: 2).coarse(62_633.1) == "62633")
        #expect(PriceFormat(decimals: 4).coarse(312.456) == "312.46")
        #expect(PriceFormat(decimals: 2).coarse(74.26) == "74.26")
    }
}
