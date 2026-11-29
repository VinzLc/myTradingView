import CryptoKit
import Foundation

/// What a horizontal level marks in a leveraged trade: where a position was opened (still
/// open or since closed), where it gets liquidated, the take profit last taken and the one
/// aimed at.
public enum TradeLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case openLong, openShort, closedLong, closedShort, liquidation, lastTakeProfit, goalTakeProfit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openLong: "LONG ouvert"
        case .openShort: "SHORT ouvert"
        case .closedLong: "LONG fermé"
        case .closedShort: "SHORT fermé"
        case .liquidation: "Liquidation"
        case .lastTakeProfit: "Dernier TP"
        case .goalTakeProfit: "TP visé"
        }
    }

    /// Open positions green, closed ones grey, liquidation red, take profits gold.
    public var colorHex: String {
        switch self {
        case .openLong, .openShort: "#22AB94"
        case .closedLong, .closedShort: "#787B86"
        case .liquidation: "#F23645"
        case .lastTakeProfit, .goalTakeProfit: "#F0B90B"
        }
    }

    /// Entry of a position, open or closed.
    public var isEntry: Bool { side != nil }

    public var isOpen: Bool { self == .openLong || self == .openShort }

    public var side: TradeSignal.Side? {
        switch self {
        case .openLong, .closedLong: .long
        case .openShort, .closedShort: .short
        case .liquidation, .lastTakeProfit, .goalTakeProfit: nil
        }
    }

    public var isTakeProfit: Bool { self == .lastTakeProfit || self == .goalTakeProfit }

    /// Levels of the past (closed position, take profit already taken), drawn dashed.
    public var isPast: Bool { self == .closedLong || self == .closedShort || self == .lastTakeProfit }
}

/// A position's deposit (collateral, in USD) and leverage: its size is their product.
public struct PositionSize: Codable, Hashable, Sendable {
    public var collateral: Double
    public var leverage: Double

    public init(collateral: Double, leverage: Double) {
        self.collateral = collateral
        self.leverage = leverage
    }

    public var size: Double { collateral * leverage }
    public var isValid: Bool { collateral > 0 && leverage > 0 }
}

/// What closing a position at a level would give.
public struct LevelOutcome: Equatable, Sendable {
    /// Price move from the entry, positive in the position's favor (share of the entry price).
    public var move: Double
    /// Result in USD, when the position's size is known: on a Jupiter market, its opening
    /// and closing fees included (not the hourly borrow fee, which depends on time).
    public var pnl: Double?
    /// The same as a share of the deposit (what Jupiter shows as the PnL %).
    public var returnOnDeposit: Double?
}

public enum TradeLevels {
    /// The entry the other levels of a chart refer to: the last open position drawn, else
    /// the last closed one.
    public static func entry(in drawings: [Drawing]) -> Drawing? {
        drawings.last { $0.tradeLevel?.isOpen == true } ?? drawings.last { $0.tradeLevel?.isEntry == true }
    }

    /// Closing the position of `entry` at `price`. `market`: the Jupiter market whose fees
    /// apply, nil to leave fees out.
    public static func outcome(closingAt price: Double, entry: Drawing, market: PerpMarket?) -> LevelOutcome? {
        guard let side = entry.tradeLevel?.side, let entryPrice = entry.points.first?.price, entryPrice > 0 else { return nil }
        let move = (side == .long ? price - entryPrice : entryPrice - price) / entryPrice
        guard let position = entry.position, position.isValid else {
            return LevelOutcome(move: move, pnl: nil, returnOnDeposit: nil)
        }
        let result = market?.returnOnDeposit(move: move, leverage: position.leverage, hours: 0) ?? position.leverage * move
        // Liquidated before losing more than the deposit.
        let bounded = max(result, -1)
        return LevelOutcome(move: move, pnl: bounded * position.collateral, returnOnDeposit: bounded)
    }
}

extension JupiterPerpPosition {
    /// The position as a sized entry level: what the gains of take profits refer to.
    public var entryLevel: Drawing {
        var level = Drawing(kind: .horizontalLine, points: [ChartPoint(time: openedAt?.timeIntervalSince1970 ?? 0, price: entryPrice)],
                            tradeLevel: side == .long ? .openLong : .openShort, position: size)
        level.id = UUID(stableFrom: "jupiter-entry-\(id)-\(openedAt?.timeIntervalSince1970 ?? 0)")
        return level
    }

    /// The level left on the chart once the position is closed, with the same id on every
    /// device reading the wallet, so that they never add it twice.
    public var closedLevel: Drawing {
        var level = Drawing(kind: .horizontalLine, points: [ChartPoint(time: openedAt?.timeIntervalSince1970 ?? 0, price: entryPrice)],
                            tradeLevel: side == .long ? .closedLong : .closedShort, position: size)
        level.id = UUID(stableFrom: "jupiter-closed-\(id)-\(openedAt?.timeIntervalSince1970 ?? 0)")
        return level
    }

    /// Deposit and leverage, the leverage taken as size over deposit so that the size is exact.
    public var size: PositionSize? {
        collateralUsd > 0 && sizeUsd > 0 ? PositionSize(collateral: collateralUsd, leverage: sizeUsd / collateralUsd) : nil
    }

    /// Whether the position is on a chart of this symbol ("SOLUSDT" for the SOL market).
    public func isTraded(on instrument: Instrument) -> Bool {
        let symbol = instrument.symbol.uppercased()
        return instrument.assetClass == .crypto && (symbol == "\(market)USDT" || symbol == "\(market)USDC")
    }
}

extension UUID {
    /// The same UUID for the same text, on every device.
    init(stableFrom text: String) {
        let d = Array(SHA256.hash(data: Data(text.utf8)))
        self.init(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }
}
