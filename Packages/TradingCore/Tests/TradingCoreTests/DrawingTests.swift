import Foundation
import Testing
@testable import TradingCore

@Suite("Drawings")
struct DrawingTests {
    // Hourly bars with an overnight gap between 03:00 and 09:00.
    let mapping = TimeIndexMapping(times: [0, 3_600, 7_200, 10_800, 32_400, 36_000], step: 3_600)

    @Test func indexOfExactBarTimes() {
        #expect(mapping.index(for: 7_200) == 2)
        #expect(mapping.index(for: 32_400) == 4)
    }

    @Test func interpolatesInsideGaps() {
        // Halfway through the overnight gap (03:00 → 09:00) is halfway between bars 3 and 4.
        #expect(abs(mapping.index(for: 21_600) - 3.5) < 1e-9)
        #expect(abs(mapping.time(for: 3.5) - 21_600) < 1e-9)
    }

    @Test func extrapolatesOutsideData() {
        #expect(mapping.index(for: 36_000 + 7_200) == 7)
        #expect(mapping.time(for: 7) == 43_200)
        #expect(mapping.index(for: -3_600) == -1)
        #expect(mapping.time(for: -2) == -7_200)
    }

    @Test func roundTrip() {
        for index in stride(from: -3.0, through: 9.0, by: 0.25) {
            #expect(abs(mapping.index(for: mapping.time(for: index)) - index) < 1e-9)
        }
    }

    @Test func emptyMappingIsSafe() {
        let empty = TimeIndexMapping(times: [], step: 60)
        #expect(empty.index(for: 1_000) == 0)
        #expect(empty.time(for: 3) == 0)
    }

    @Test func translationMovesInBarsAndPrice() {
        let line = Drawing(kind: .trendLine, points: [ChartPoint(time: 0, price: 100), ChartPoint(time: 7_200, price: 110)])
        let moved = line.translated(byBars: 2, price: -5, mapping: mapping)
        #expect(moved.points[0] == ChartPoint(time: 7_200, price: 95))
        #expect(moved.points[1] == ChartPoint(time: 32_400, price: 105)) // bar 4, after the gap
        #expect(moved.id == line.id)
    }

    @Test func fibonacciLevels() {
        // Drawn from a low (100) to a high (200): 0 → 200, 1 → 100, 0.618 → 138.2
        #expect(Fibonacci.price(at: 0, from: 100, to: 200) == 200)
        #expect(Fibonacci.price(at: 1, from: 100, to: 200) == 100)
        #expect(abs(Fibonacci.price(at: 0.618, from: 100, to: 200) - 138.2) < 1e-9)
        #expect(Fibonacci.levels.count == Fibonacci.levelColorHexes.count)
    }

    @Test func drawingsAreCodable() throws {
        let drawing = Drawing(kind: .fibonacci, points: [ChartPoint(time: 1, price: 2), ChartPoint(time: 3, price: 4)], extendRight: true)
        let decoded = try JSONDecoder().decode(Drawing.self, from: JSONEncoder().encode(drawing))
        #expect(decoded == drawing)
    }
}
