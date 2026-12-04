import Foundation

/// One trade of a Jupiter perp position, as `perps-api.jup.ag/v1/trades` reports it.
public struct JupiterTrade: Hashable, Sendable {
    public enum Action: String, Hashable, Sendable {
        case increase, decrease
    }

    /// Who placed it: the trader, Jupiter's keeper for a TP / SL, or a liquidation.
    public enum OrderType: String, Hashable, Sendable {
        case market, trigger, liquidation
    }

    /// The position account (reused by Jupiter for the next position on the same market and side).
    public var positionID: String
    public var market: String
    public var side: TradeSignal.Side
    public var action: Action
    public var orderType: OrderType
    public var price: Double
    /// Size added or removed, in USD at the position's entry.
    public var sizeUsd: Double
    /// Collateral deposited (negative) or withdrawn (positive).
    public var collateralUsdDelta: Double
    /// Profit or loss of a decrease, before fees.
    public var pnl: Double
    /// Opening, closing, borrowing, price impact and liquidation fees of the trade.
    public var fee: Double
    public var time: Date

    public init(positionID: String, market: String, side: TradeSignal.Side, action: Action, orderType: OrderType,
                price: Double, sizeUsd: Double, collateralUsdDelta: Double, pnl: Double, fee: Double, time: Date) {
        self.positionID = positionID
        self.market = market
        self.side = side
        self.action = action
        self.orderType = orderType
        self.price = price
        self.sizeUsd = sizeUsd
        self.collateralUsdDelta = collateralUsdDelta
        self.pnl = pnl
        self.fee = fee
        self.time = time
    }
}

/// A position from its opening to its full close, rebuilt from its trades.
public struct ClosedPerpPosition: Hashable, Sendable, Identifiable {
    public enum Exit: Hashable, Sendable {
        /// Closed by the trader.
        case market
        case takeProfit
        case stopLoss
        case liquidation
    }

    public var id: String
    public var market: String
    public var side: TradeSignal.Side
    /// Average entry and exit prices, weighted by size.
    public var entryPrice: Double
    public var exitPrice: Double
    /// Largest size the position reached, in USD.
    public var sizeUsd: Double
    /// Collateral deposited.
    public var deposit: Double
    /// Profit or loss after every fee.
    public var netPnl: Double
    public var exit: Exit
    public var openedAt: Date
    public var closedAt: Date
    /// Leverage the position was taken at, as Jupiter counts it: size over the collateral left
    /// once the opening fees are paid (6 354.79 $ on 1 819.58 − 4.45 $: x3.5). Nil when the
    /// deposit isn't known.
    public var leverage: Double? = nil

    public var returnOnDeposit: Double { deposit > 0 ? netPnl / deposit : 0 }

    /// Whether the position is on a chart of this symbol ("SOLUSDT" for the SOL market).
    public func isTraded(on instrument: Instrument) -> Bool {
        let symbol = instrument.symbol.uppercased()
        return instrument.assetClass == .crypto && (symbol == "\(market)USDT" || symbol == "\(market)USDC")
    }
}

public enum JupiterHistory {
    /// Positions fully closed in `trades`, most recently closed first. A position whose opening
    /// is older than the trades given is left out.
    public static func closedPositions(_ trades: [JupiterTrade]) -> [ClosedPerpPosition] {
        struct Open {
            var market: String
            var side: TradeSignal.Side
            var openedAt: Date
            var size = 0.0
            var peak = 0.0
            /// Σ size and Σ size / price, for size-weighted (harmonic) average prices.
            var entrySize = 0.0
            var entryUnits = 0.0
            var exitSize = 0.0
            var exitUnits = 0.0
            var deposit = 0.0
            var pnl = 0.0
            var fees = 0.0
            /// Fees of the increases: they come off the collateral.
            var openingFees = 0.0
        }
        var open: [String: Open] = [:]
        var closed: [ClosedPerpPosition] = []
        for trade in trades.sorted(by: { $0.time < $1.time }) where trade.price > 0 {
            switch trade.action {
            case .increase:
                var position = open[trade.positionID]
                    ?? Open(market: trade.market, side: trade.side, openedAt: trade.time)
                position.size += trade.sizeUsd
                position.peak = max(position.peak, position.size)
                position.entrySize += trade.sizeUsd
                position.entryUnits += trade.sizeUsd / trade.price
                position.deposit += max(0, -trade.collateralUsdDelta)
                position.fees += trade.fee
                position.openingFees += trade.fee
                open[trade.positionID] = position
            case .decrease:
                // A decrease of a position opened before the trades given: skipped.
                guard var position = open[trade.positionID] else { continue }
                position.size -= trade.sizeUsd
                position.exitSize += trade.sizeUsd
                position.exitUnits += trade.sizeUsd / trade.price
                position.pnl += trade.pnl
                position.fees += trade.fee
                if position.size > position.peak * 0.001, trade.orderType != .liquidation {
                    open[trade.positionID] = position
                    continue
                }
                open[trade.positionID] = nil
                let net = position.pnl - position.fees
                let exit: ClosedPerpPosition.Exit = switch trade.orderType {
                case .liquidation: .liquidation
                case .trigger: trade.pnl >= 0 ? .takeProfit : .stopLoss
                case .market: .market
                }
                closed.append(ClosedPerpPosition(
                    id: "\(trade.positionID)-\(Int(position.openedAt.timeIntervalSince1970))",
                    market: position.market, side: position.side,
                    entryPrice: position.entrySize / position.entryUnits,
                    exitPrice: position.exitUnits > 0 ? position.exitSize / position.exitUnits : trade.price,
                    sizeUsd: position.peak, deposit: position.deposit, netPnl: net, exit: exit,
                    openedAt: position.openedAt, closedAt: trade.time,
                    leverage: position.deposit > position.openingFees ? position.peak / (position.deposit - position.openingFees) : nil))
            }
        }
        return closed.reversed()
    }
}

extension SolanaWalletClient {
    static func parseTrades(_ data: Data) throws -> [JupiterTrade] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["dataList"] as? [[String: Any]] else {
            throw MarketDataError.decoding("perps-api: no dataList")
        }
        func number(_ row: [String: Any], _ key: String) -> Double {
            if let text = row[key] as? String { return Double(text) ?? 0 }
            return (row[key] as? NSNumber)?.doubleValue ?? 0
        }
        return rows.compactMap { row in
            guard let id = row["positionPubkey"] as? String,
                  let side = (row["side"] as? String)?.lowercased(), side == "long" || side == "short",
                  let action = (row["action"] as? String).flatMap({ JupiterTrade.Action(rawValue: $0.lowercased()) }),
                  let time = (row["createdTime"] as? NSNumber)?.doubleValue else { return nil }
            let mint = row["mint"] as? String ?? ""
            return JupiterTrade(
                positionID: id, market: Self.perpMarkets[mint] ?? String(mint.prefix(4)), side: side == "long" ? .long : .short,
                action: action,
                orderType: (row["orderType"] as? String).flatMap { JupiterTrade.OrderType(rawValue: $0.lowercased()) } ?? .market,
                price: number(row, "price"), sizeUsd: number(row, "size"),
                collateralUsdDelta: number(row, "collateralUsdDelta"), pnl: number(row, "pnl"), fee: number(row, "fee"),
                time: Date(timeIntervalSince1970: time))
        }
    }
}
