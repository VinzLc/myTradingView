import Foundation

/// Open interest of a perpetual contract at a point in time.
public struct OpenInterestPoint: Hashable, Sendable {
    public var time: TimeInterval
    /// Open contracts, in base asset (BTC, SOL…).
    public var contracts: Double
    /// Same, in USD.
    public var notional: Double

    public init(time: TimeInterval, contracts: Double, notional: Double) {
        self.time = time
        self.contracts = contracts
        self.notional = notional
    }
}

/// A forced liquidation that just happened on the exchange.
public struct LiquidationEvent: Hashable, Sendable {
    public enum Side: String, Sendable {
        /// A long position was liquidated (forced sell).
        case long
        /// A short position was liquidated (forced buy).
        case short
    }

    public var time: TimeInterval
    public var price: Double
    public var quantity: Double
    public var side: Side

    public var notional: Double { price * quantity }

    public init(time: TimeInterval, price: Double, quantity: Double, side: Side) {
        self.time = time
        self.price = price
        self.quantity = quantity
        self.side = side
    }
}

/// Assumptions of the liquidation model.
public struct LiquidationModelSettings: Hashable, Sendable {
    public struct Tier: Hashable, Sendable {
        public var leverage: Double
        public var share: Double

        public init(leverage: Double, share: Double) {
            self.leverage = leverage
            self.share = share
        }
    }

    /// How new positions are spread across leverages.
    public var tiers: [Tier]
    /// Maintenance margin rate (small Binance tiers are 0.4–0.5 %).
    public var maintenanceMargin: Double

    public init(tiers: [Tier] = LiquidationModelSettings.defaultTiers, maintenanceMargin: Double = 0.005) {
        self.tiers = tiers
        self.maintenanceMargin = maintenanceMargin
    }

    public static let defaultTiers: [Tier] = [
        Tier(leverage: 5, share: 0.10),
        Tier(leverage: 10, share: 0.30),
        Tier(leverage: 25, share: 0.30),
        Tier(leverage: 50, share: 0.20),
        Tier(leverage: 100, share: 0.10),
    ]

    /// Price at which a long opened at `entry` with `leverage` gets liquidated.
    public func longLiquidationPrice(entry: Double, leverage: Double) -> Double {
        entry * (1 - 1 / leverage + maintenanceMargin)
    }

    /// Price at which a short opened at `entry` with `leverage` gets liquidated.
    public func shortLiquidationPrice(entry: Double, leverage: Double) -> Double {
        entry * (1 + 1 / leverage - maintenanceMargin)
    }
}

/// Estimated pending liquidations over time, on a price grid.
///
/// Model: every rise in open interest opens as many longs as shorts (each
/// contract has two sides), at the period's typical price, spread over leverage
/// tiers; their liquidation prices accumulate until the price sweeps them.
/// Drops in open interest close pending positions proportionally.
/// It is an estimate of where leverage sits, not the exchanges' real order book.
public struct LiquidationHeatmap: Sendable {
    /// Start time of each column (one per open-interest period).
    public let times: [TimeInterval]
    public let period: TimeInterval
    public let priceMin: Double
    public let priceMax: Double
    public let bins: Int
    /// Pending long / short liquidations (USD) after each column:
    /// `longValues[column * bins + bin]`, bin 0 = lowest price.
    public let longValues: [Float]
    public let shortValues: [Float]
    /// Liquidations (USD) swept by each column's candle: longs reached by its low,
    /// shorts reached by its high.
    public let sweptLongs: [Float]
    public let sweptShorts: [Float]
    /// Pending long / short liquidations after the last column.
    public let currentLongs: [Double]
    public let currentShorts: [Double]
    /// Lowest low and highest high of the analyzed candles.
    public let tradedRange: ClosedRange<Double>

    public var columns: Int { times.count }

    public var binSize: Double { (priceMax - priceMin) / Double(bins) }

    public func price(ofBin bin: Int) -> Double {
        priceMin + (Double(bin) + 0.5) * binSize
    }

    public func bin(of price: Double) -> Int? {
        guard price >= priceMin, price < priceMax, binSize > 0 else { return nil }
        return min(bins - 1, Int((price - priceMin) / binSize))
    }

    /// Pending liquidations of both sides.
    public func value(column: Int, bin: Int) -> Float {
        longValues[column * bins + bin] + shortValues[column * bins + bin]
    }

    /// Display scale: two percentiles (by default the 40th as `base` and the 99.5th as
    /// `reference`) of the non-empty cells within the traded range. Levels far from the
    /// price pile up over the whole window and would wash out the structure near it; and
    /// since most cells hold something, only what stands above the base is worth showing.
    public func intensityScale(base basePercentile: Double = 0.4,
                               reference referencePercentile: Double = 0.995) -> (base: Float, reference: Float)? {
        let lower = bin(of: tradedRange.lowerBound) ?? 0
        let upper = bin(of: tradedRange.upperBound) ?? bins - 1
        var sample = self.sample(bins: lower...max(lower, upper))
        if sample.isEmpty { sample = self.sample(bins: 0...(bins - 1)) }
        guard !sample.isEmpty else { return nil }
        sample.sort()
        func percentile(_ p: Double) -> Float { sample[min(sample.count - 1, Int(Double(sample.count) * p))] }
        let reference = percentile(referencePercentile)
        guard reference > 0 else { return nil }
        return (min(percentile(basePercentile), reference * 0.9), reference)
    }

    /// Non-empty cells of a band of bins, subsampled to about 60 000 values.
    private func sample(bins band: ClosedRange<Int>) -> [Float] {
        let cells = columns * band.count
        guard cells > 0 else { return [] }
        let step = max(1, cells / 60_000)
        var sample: [Float] = []
        sample.reserveCapacity(min(cells, 60_000) + 1)
        var index = 0
        for column in 0..<columns {
            for bin in band {
                defer { index += 1 }
                guard index % step == 0 else { continue }
                let value = value(column: column, bin: bin)
                if value > 0 { sample.append(value) }
            }
        }
        return sample
    }

    /// Largest pending clusters (local maxima of the current profile), biggest first.
    public func clusters(minimumShare: Double = 0.02) -> [LiquidationCluster] {
        let total = currentLongs.reduce(0, +) + currentShorts.reduce(0, +)
        guard total > 0, binSize > 0 else { return [] }
        // Neighboring bins within ±0.3 % of the price make one cluster, so that it is not reported several times.
        let radius = max(2, Int((0.003 * (priceMin + priceMax) / 2 / binSize).rounded()))
        var result: [LiquidationCluster] = []
        for (side, profile) in [(LiquidationEvent.Side.long, currentLongs), (.short, currentShorts)] {
            for bin in profile.indices where profile[bin] > 0 {
                let lower = max(0, bin - radius)
                let upper = min(profile.count - 1, bin + radius)
                let window = profile[lower...upper]
                guard profile[bin] == window.max() else { continue }
                // Keep the first maximum of a plateau only.
                if let earlier = profile[lower..<bin].firstIndex(of: profile[bin]), earlier < bin { continue }
                let amount = window.reduce(0, +)
                guard amount >= total * minimumShare else { continue }
                result.append(LiquidationCluster(price: price(ofBin: bin), notional: amount, side: side))
            }
        }
        return result.sorted { $0.notional > $1.notional }
    }
}

public struct LiquidationCluster: Hashable, Sendable {
    public var price: Double
    public var notional: Double
    public var side: LiquidationEvent.Side
}

public enum LiquidationHeatmapBuilder {
    /// Builds the heatmap from candles and open interest sampled on the same period.
    /// - Parameter bins: vertical resolution of the price grid.
    public static func build(candles: [Candle], openInterest: [OpenInterestPoint], period: TimeInterval,
                             settings: LiquidationModelSettings = LiquidationModelSettings(), bins: Int = 800) -> LiquidationHeatmap? {
        guard candles.count > 1, openInterest.count > 1, bins > 10 else { return nil }
        let candleByTime = Dictionary(candles.map { ($0.time, $0) }, uniquingKeysWith: { _, last in last })
        let lowest = candles.map(\.low).min() ?? 0
        let highest = candles.map(\.high).max() ?? 0
        guard lowest > 0, highest > lowest else { return nil }
        let widest = settings.tiers.map(\.leverage).min() ?? 5
        let reach = min(0.5, 1 / widest + 0.02)
        let priceMin = lowest * (1 - reach)
        let priceMax = highest * (1 + reach)
        let binSize = (priceMax - priceMin) / Double(bins)

        var longs = [Double](repeating: 0, count: bins)
        var shorts = [Double](repeating: 0, count: bins)
        var longValues: [Float] = []
        var shortValues: [Float] = []
        longValues.reserveCapacity(openInterest.count * bins)
        shortValues.reserveCapacity(openInterest.count * bins)
        var sweptLongs: [Float] = []
        var sweptShorts: [Float] = []
        var times: [TimeInterval] = []
        times.reserveCapacity(openInterest.count)
        // Spreads each level over neighboring bins (the leverage model is approximate).
        let kernel: [Double] = [0.1, 0.2, 0.4, 0.2, 0.1]

        func add(_ amount: Double, at price: Double, to profile: inout [Double]) {
            guard price > priceMin, price < priceMax else { return }
            let center = Int((price - priceMin) / binSize)
            for (offset, weight) in kernel.enumerated() {
                let bin = center + offset - 2
                if bin >= 0, bin < bins { profile[bin] += amount * weight }
            }
        }

        for i in 1..<openInterest.count {
            let point = openInterest[i]
            // The change from the previous reading happened during the candle that ends at `point.time`.
            guard let candle = candleByTime[point.time - period] ?? candleByTime[point.time] else { continue }
            // 1. The candle sweeps the levels it reached: long levels (below their entry)
            // down to its low, short levels (above their entry) up to its high.
            var sweptLong = 0.0
            var sweptShort = 0.0
            let lowBin = min(bins, max(0, Int(((candle.low - priceMin) / binSize).rounded(.down))))
            for bin in lowBin..<bins {
                sweptLong += longs[bin]
                longs[bin] = 0
            }
            let highBin = min(bins - 1, Int(((candle.high - priceMin) / binSize).rounded(.down)))
            if highBin >= 0 {
                for bin in 0...highBin {
                    sweptShort += shorts[bin]
                    shorts[bin] = 0
                }
            }

            // 2. Open interest change: new positions, or closures.
            let previous = openInterest[i - 1]
            let change = point.notional - previous.notional
            if change > 0 {
                let entry = (candle.high + candle.low + candle.close) / 3
                for tier in settings.tiers {
                    add(change * tier.share, at: settings.longLiquidationPrice(entry: entry, leverage: tier.leverage), to: &longs)
                    add(change * tier.share, at: settings.shortLiquidationPrice(entry: entry, leverage: tier.leverage), to: &shorts)
                }
            } else if change < 0, previous.notional > 0 {
                let kept = max(0, 1 + change / previous.notional)
                for bin in 0..<bins {
                    longs[bin] *= kept
                    shorts[bin] *= kept
                }
            }

            times.append(point.time - period)
            sweptLongs.append(Float(sweptLong))
            sweptShorts.append(Float(sweptShort))
            for bin in 0..<bins {
                longValues.append(Float(longs[bin]))
                shortValues.append(Float(shorts[bin]))
            }
        }
        guard !times.isEmpty else { return nil }
        return LiquidationHeatmap(times: times, period: period, priceMin: priceMin, priceMax: priceMax, bins: bins,
                                  longValues: longValues, shortValues: shortValues,
                                  sweptLongs: sweptLongs, sweptShorts: sweptShorts,
                                  currentLongs: longs, currentShorts: shorts, tradedRange: lowest...highest)
    }
}
