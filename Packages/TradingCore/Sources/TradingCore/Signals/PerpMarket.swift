import Foundation

/// A perpetual market on Jupiter, with what an estimate of a position needs: fees,
/// liquidation threshold and maximum leverage (docs.jup.ag, November 2026).
///
/// Leverage is the position size divided by the deposit. Fees are taken from the deposit.
/// - SOL, BTC and ETH trade against the JLP pool: 0.06 % to open and 0.06 % to close,
///   plus an hourly borrow fee on the size. The position is liquidated when the collateral
///   left after the loss, the close fee and the borrow fees falls to 1/500 of the size,
///   and all of it is then lost.
/// - JUP trades on Jupiter's order book (beta markets): 0.035 % taker fee each way and an
///   hourly funding rate, ignored here because its sign changes. The position is liquidated
///   when its equity falls to the maintenance margin plus the close and liquidation fees
///   (2.5 % + 0.035 % + 0.75 % of its value, up to $10k), and the maintenance margin is
///   given back.
public struct PerpMarket: Hashable, Sendable, Codable {
    public enum Kind: String, Codable, Sendable {
        case pool, orderBook
    }

    public var asset: String
    public var kind: Kind
    public var maxLeverage: Double
    public var openFee: Double
    public var closeFee: Double
    /// Pool: share of the size the collateral must keep (1/500). Order book: maintenance
    /// margin rate of the smallest tier.
    public var maintenance: Double
    public var liquidationFee: Double
    /// Cost per hour, as a share of the size (borrow fee on the pool).
    public var hourlyFee: Double
    /// Smallest deposit for a new position, in USD.
    public var minimumDeposit: Double
    /// Whether Jupiter can close the position by itself at a take-profit price.
    public var hasTakeProfitOrders: Bool

    public init(asset: String, kind: Kind, maxLeverage: Double, openFee: Double, closeFee: Double, maintenance: Double,
                liquidationFee: Double, hourlyFee: Double, minimumDeposit: Double, hasTakeProfitOrders: Bool) {
        self.asset = asset
        self.kind = kind
        self.maxLeverage = maxLeverage
        self.openFee = openFee
        self.closeFee = closeFee
        self.maintenance = maintenance
        self.liquidationFee = liquidationFee
        self.hourlyFee = hourlyFee
        self.minimumDeposit = minimumDeposit
        self.hasTakeProfitOrders = hasTakeProfitOrders
    }

    /// Jupiter's market for an asset ("SOL", "BTC", "JUP"…), or nil when it has none.
    public static func jupiter(asset: String) -> PerpMarket? {
        switch asset.uppercased() {
        case "SOL", "BTC", "WBTC", "ETH":
            // The borrow rate follows the pool's utilization; 0.01 %/h is on the high side.
            return PerpMarket(asset: asset.uppercased() == "WBTC" ? "BTC" : asset.uppercased(), kind: .pool,
                              maxLeverage: 250, openFee: 0.0006, closeFee: 0.0006, maintenance: 1.0 / 500,
                              liquidationFee: 0, hourlyFee: 0.0001, minimumDeposit: 10, hasTakeProfitOrders: true)
        case "JUP":
            return PerpMarket(asset: "JUP", kind: .orderBook, maxLeverage: 20, openFee: 0.00035, closeFee: 0.00035,
                              maintenance: 0.025, liquidationFee: 0.0075, hourlyFee: 0, minimumDeposit: 5,
                              hasTakeProfitOrders: false)
        default:
            return nil
        }
    }

    /// How far the price can go against the position before it is liquidated, as a share
    /// of the entry price, after `hours` open (0 when it would be liquidated at once).
    public func liquidationDistance(side: TradeSignal.Side, leverage: Double, hours: Double = 0) -> Double {
        guard leverage > 0 else { return 0 }
        // Collateral per dollar of size, once the opening fee is paid.
        let margin = 1 / leverage - openFee
        let distance: Double
        switch kind {
        case .pool:
            distance = margin - closeFee - hourlyFee * hours - maintenance
        case .orderBook:
            // Equity = margin ± move; liquidated at (maintenance + fees) × value at that price.
            let threshold = maintenance + closeFee + liquidationFee
            distance = side == .long ? 1 - (1 - margin) / (1 - threshold) : (1 + margin) / (1 + threshold) - 1
        }
        return max(0, distance)
    }

    public func liquidationPrice(entry: Double, side: TradeSignal.Side, leverage: Double, hours: Double = 0) -> Double {
        let distance = liquidationDistance(side: side, leverage: leverage, hours: hours)
        return side == .long ? entry * (1 - distance) : entry * (1 + distance)
    }

    /// Result on the deposit of closing after a price move (share of the entry price,
    /// positive in the position's favor), fees included.
    public func returnOnDeposit(move: Double, leverage: Double, hours: Double) -> Double {
        leverage * (move - openFee - closeFee - hourlyFee * hours)
    }

    /// Result on the deposit of a liquidation: all of it on the pool; the order book gives
    /// the maintenance margin back.
    public func liquidationReturn(side: TradeSignal.Side, leverage: Double) -> Double {
        switch kind {
        case .pool:
            return -1
        case .orderBook:
            let distance = liquidationDistance(side: side, leverage: leverage)
            let value = side == .long ? 1 - distance : 1 + distance
            return min(0, max(-1, leverage * value * maintenance - 1))
        }
    }
}
