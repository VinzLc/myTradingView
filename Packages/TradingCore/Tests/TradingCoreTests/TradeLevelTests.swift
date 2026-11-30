import Foundation
import Testing
@testable import TradingCore

@Suite("Trade levels")
struct TradeLevelTests {
    func level(_ role: TradeLevel?, at price: Double, size: PositionSize? = nil) -> Drawing {
        Drawing(kind: .horizontalLine, points: [ChartPoint(time: 0, price: price)], tradeLevel: role, position: size)
    }

    @Test func colorsFollowTheRole() {
        #expect(level(.openLong, at: 1).colorHex == "#22AB94")
        #expect(level(.openShort, at: 1).colorHex == "#22AB94")
        #expect(level(.liquidation, at: 1).colorHex == "#F23645")
        #expect(level(.goalTakeProfit, at: 1).colorHex == level(.lastTakeProfit, at: 1).colorHex)
        #expect(level(nil, at: 1).colorHex == DrawingKind.horizontalLine.defaultColorHex)
    }

    @Test func goalTakeProfitGainOnJupiter() throws {
        // 100 $ at x10 on SOL from 70: a TP 3 % higher gives 10 × (3 % − 0.12 % of fees) of the deposit.
        let entry = level(.openLong, at: 70, size: PositionSize(collateral: 100, leverage: 10))
        let sol = try #require(PerpMarket.jupiter(asset: "SOL"))
        let gain = try #require(TradeLevels.outcome(closingAt: 72.1, entry: entry, market: sol))
        #expect(abs(gain.move - 0.03) < 1e-12)
        #expect(abs(gain.pnl! - 28.8) < 1e-9 && abs(gain.returnOnDeposit! - 0.288) < 1e-12)
        // A short gains when the price falls.
        let short = level(.openShort, at: 70, size: PositionSize(collateral: 100, leverage: 10))
        #expect(abs(TradeLevels.outcome(closingAt: 67.9, entry: short, market: sol)!.pnl! - 28.8) < 1e-9)
        // Without a Jupiter market (a stock), no fees.
        #expect(abs(TradeLevels.outcome(closingAt: 72.1, entry: entry, market: nil)!.pnl! - 30) < 1e-9)
    }

    @Test func withoutSizeOnlyTheMove() throws {
        let gain = try #require(TradeLevels.outcome(closingAt: 77, entry: level(.openLong, at: 70), market: nil))
        #expect(abs(gain.move - 0.1) < 1e-12 && gain.pnl == nil && gain.returnOnDeposit == nil)
        #expect(TradeLevels.outcome(closingAt: 77, entry: level(.liquidation, at: 70), market: nil) == nil)
    }

    @Test func lossStopsAtTheDeposit() {
        let entry = level(.openLong, at: 100, size: PositionSize(collateral: 50, leverage: 20))
        #expect(TradeLevels.outcome(closingAt: 80, entry: entry, market: nil)?.pnl == -50)
    }

    @Test func entryIsTheLastOpenPosition() {
        let closed = level(.closedLong, at: 60)
        let first = level(.openLong, at: 65)
        let second = level(.openShort, at: 70)
        #expect(TradeLevels.entry(in: [first, second, closed, level(.goalTakeProfit, at: 72)])?.id == second.id)
        #expect(TradeLevels.entry(in: [closed, level(nil, at: 1)])?.id == closed.id)
        #expect(TradeLevels.entry(in: [level(.liquidation, at: 50)]) == nil)
    }

    @Test func realPositionLevels() {
        let position = JupiterPerpPosition(id: "Pos1", market: "SOL", side: .long, sizeUsd: 1_000, collateralUsd: 40,
                                           leverage: 24.9, entryPrice: 71.2, markPrice: 72, liquidationPrice: 68.6,
                                           pnlUsd: 9.8, triggerOrders: 0, openedAt: Date(timeIntervalSince1970: 1_795_900_000))
        // Sized from its real size and deposit, so the gains match Jupiter's size.
        #expect(position.entryLevel.tradeLevel == .openLong && position.entryLevel.position?.size == 1_000)
        // A stable id, another one for the next position on the same account.
        var next = position
        next.openedAt = Date(timeIntervalSince1970: 1_796_000_000)
        #expect(position.entryLevel.id == position.entryLevel.id && next.entryLevel.id != position.entryLevel.id)
        let sol = Instrument(symbol: "SOLUSDT", name: "SOL", source: .binance, assetClass: .crypto)
        let btc = Instrument(symbol: "BTCUSDT", name: "BTC", source: .binance, assetClass: .crypto)
        #expect(position.isTraded(on: sol) && !position.isTraded(on: btc))
    }

    @Test func pnlAtTheCurrentPrice() {
        // Jupiter's PnL at its price (fees included), then 1 000 $ / 71.2 ≈ 14.04 SOL per dollar moved.
        let long = JupiterPerpPosition(id: "Pos1", market: "SOL", side: .long, sizeUsd: 1_000, collateralUsd: 40,
                                       leverage: 25, entryPrice: 71.2, markPrice: 72, liquidationPrice: 68.6,
                                       pnlUsd: 9.8, triggerOrders: 0)
        #expect(long.pnl(at: 72) == 9.8)
        #expect(abs(long.pnl(at: 73) - (9.8 + 1_000 / 71.2)) < 1e-9)
        #expect(long.pnl(at: 60) == -40) // liquidated well before: the deposit at most
        var short = long
        short.side = .short
        #expect(abs(short.pnl(at: 71) - (9.8 + 1_000 / 71.2)) < 1e-9)
        // Summed over the real positions, as a share of their deposits.
        let both = TradeLevels.openResult(at: 73, live: [long, short], drawings: [], market: nil)
        #expect(both.map { abs($0.pnl - (9.8 + 1_000 / 71.2 + 9.8 - 1_000 / 71.2)) < 1e-9 } == true)
        #expect(both.map { abs($0.returnOnDeposit - 19.6 / 80) < 1e-9 } == true)
        // Without a real position, the open position drawn with a size; nothing without either.
        let drawn = level(.openLong, at: 100, size: PositionSize(collateral: 100, leverage: 10))
        let mine = TradeLevels.openResult(at: 110, live: [], drawings: [drawn], market: nil)
        #expect(mine == OpenResult(pnl: 100, returnOnDeposit: 1))
        #expect(TradeLevels.openResult(at: 110, live: [], drawings: [level(.openLong, at: 100)], market: nil) == nil)
    }

    @Test func drawingsSavedBeforeTradeLevelsStillDecode() throws {
        let json = ##"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"horizontalLine","points":[{"time":0,"price":70}],"colorHex":"#FF9800","extendRight":false}]"##
        let drawings = try JSONDecoder().decode([Drawing].self, from: Data(json.utf8))
        #expect(drawings.first?.tradeLevel == nil && drawings.first?.position == nil)
        // And a level round-trips with its role and size.
        let entry = level(.openLong, at: 70, size: PositionSize(collateral: 100, leverage: 10))
        #expect(try JSONDecoder().decode(Drawing.self, from: JSONEncoder().encode(entry)) == entry)
    }
}
