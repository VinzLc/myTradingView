import Foundation

/// "Nice" value ticks for price / indicator axes.
public enum AxisTicks {
    /// Step from the 1-2-2.5-5 × 10ⁿ series giving at most `maxTicks` ticks over `range`.
    public static func niceStep(for range: Double, maxTicks: Int) -> Double {
        guard range > 0, range.isFinite, maxTicks > 0 else { return 1 }
        let rough = range / Double(maxTicks)
        let magnitude = pow(10, (log10(rough)).rounded(.down))
        let residual = rough / magnitude
        let nice: Double
        if residual <= 1 { nice = 1 }
        else if residual <= 2 { nice = 2 }
        else if residual <= 2.5 { nice = 2.5 }
        else if residual <= 5 { nice = 5 }
        else { nice = 10 }
        return nice * magnitude
    }

    public static func ticks(min low: Double, max high: Double, maxTicks: Int) -> (values: [Double], step: Double) {
        guard high > low, low.isFinite, high.isFinite, maxTicks > 0 else { return ([], 1) }
        let step = niceStep(for: high - low, maxTicks: maxTicks)
        let first = (low / step).rounded(.up)
        var values: [Double] = []
        var k = 0.0
        while values.count < 200 {
            var value = (first + k) * step
            if value > high + step * 1e-9 { break }
            if abs(value) < step * 1e-9 { value = 0 }
            values.append(value)
            k += 1
        }
        return (values, step)
    }

    /// Decimals needed to print multiples of `step` exactly (0.25 → 2, 5 → 0).
    public static func decimals(forStep step: Double) -> Int {
        guard step.isFinite, step > 0 else { return 2 }
        var decimals = 0
        var scaled = step
        while decimals < 10, abs(scaled - scaled.rounded()) > 1e-7 * max(1, scaled) {
            decimals += 1
            scaled *= 10
        }
        return decimals
    }
}

/// Time-axis marks: each bar gets a weight describing the most significant
/// boundary it starts (year > month > day > 12h > … > minute). Labels are then
/// picked greedily by weight so that the axis stays readable at any zoom level.
public enum TimeMarks {
    public static let year: UInt8 = 70
    public static let month: UInt8 = 60
    public static let day: UInt8 = 50

    public static func weights(for times: [TimeInterval], timeZone: TimeZone) -> [UInt8] {
        let calendar = Calendar.exchange(timeZone)
        var weights = [UInt8](repeating: 0, count: times.count)
        var previous: DateComponents?
        var previousSeconds = 0
        for (i, time) in times.enumerated() {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: time))
            let seconds = (c.hour ?? 0) * 3_600 + (c.minute ?? 0) * 60
            if let p = previous {
                if c.year != p.year { weights[i] = year }
                else if c.month != p.month { weights[i] = month }
                else if c.day != p.day { weights[i] = day }
                else { weights[i] = intradayWeight(from: previousSeconds, to: seconds) }
            } else {
                weights[i] = day
            }
            previous = c
            previousSeconds = seconds
        }
        return weights
    }

    static func intradayWeight(from previous: Int, to current: Int) -> UInt8 {
        let units: [(seconds: Int, weight: UInt8)] = [
            (43_200, 33), (21_600, 32), (10_800, 31), (3_600, 30), (1_800, 22), (900, 21), (300, 20), (60, 10),
        ]
        for unit in units where previous / unit.seconds != current / unit.seconds {
            return unit.weight
        }
        return 1
    }

    /// Picks the bars that get a label, highest weights first, at least `minSpacing` points apart.
    public static func selectLabels(in range: ClosedRange<Int>, weights: [UInt8], minSpacing: Double, x: (Int) -> Double) -> [Int] {
        guard range.upperBound < weights.count else { return [] }
        let candidates = range.sorted { a, b in
            weights[a] != weights[b] ? weights[a] > weights[b] : a < b
        }
        var chosen: [(index: Int, x: Double)] = []
        for index in candidates {
            let position = x(index)
            if chosen.allSatisfy({ abs($0.x - position) >= minSpacing }) {
                chosen.append((index, position))
            }
        }
        return chosen.map(\.index).sorted()
    }
}
