import Foundation

/// Converts timestamps into fractional bar indices and back. Inside the loaded
/// data it interpolates between bars (gaps such as nights and weekends are
/// skipped like on the chart); outside, it extrapolates with the timeframe's
/// duration so drawings can live in the empty area on the right.
public struct TimeIndexMapping: Sendable {
    public let times: [TimeInterval]
    public let step: TimeInterval

    public init(times: [TimeInterval], step: TimeInterval) {
        self.times = times
        self.step = max(step, 1)
    }

    public func index(for time: TimeInterval) -> Double {
        guard let first = times.first, let last = times.last else { return 0 }
        if time <= first { return (time - first) / step }
        if time >= last { return Double(times.count - 1) + (time - last) / step }
        // Largest i with times[i] <= time.
        var low = 0
        var high = times.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if times[middle] <= time { low = middle } else { high = middle }
        }
        let span = times[high] - times[low]
        return Double(low) + (span > 0 ? (time - times[low]) / span : 0)
    }

    public func time(for index: Double) -> TimeInterval {
        guard let first = times.first, let last = times.last else { return 0 }
        let lastIndex = Double(times.count - 1)
        if index <= 0 { return first + index * step }
        if index >= lastIndex { return last + (index - lastIndex) * step }
        let low = Int(index.rounded(.down))
        let high = min(low + 1, times.count - 1)
        return times[low] + (index - Double(low)) * (times[high] - times[low])
    }
}
