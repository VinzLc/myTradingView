import Foundation
import Testing
@testable import TradingCore

@Suite("Jupiter trade history")
struct HistoryTests {
    func trade(_ action: JupiterTrade.Action, _ size: Double, at price: Double, day: Double, id: String = "Pos",
               deposit: Double = 0, pnl: Double = 0, fee: Double = 1, order: JupiterTrade.OrderType = .market) -> JupiterTrade {
        JupiterTrade(positionID: id, market: "SOL", side: .long, action: action, orderType: order, price: price,
                     sizeUsd: size, collateralUsdDelta: -deposit, pnl: pnl, fee: fee, time: Date(timeIntervalSince1970: day * 86_400))
    }

    @Test func openingAddingAndClosing() throws {
        // 1 000 $ at 100, 1 000 $ more at 80, closed in two halves at 90 and 110.
        let trades = [
            trade(.increase, 1_000, at: 100, day: 1, deposit: 100),
            trade(.increase, 1_000, at: 80, day: 2, deposit: 100),
            trade(.decrease, 1_000, at: 90, day: 3, pnl: 12.5),
            trade(.decrease, 1_000, at: 110, day: 4, pnl: 237.5, order: .trigger),
        ]
        let position = try #require(JupiterHistory.closedPositions(trades).first)
        // Size-weighted entry: 2 000 $ for 10 + 12.5 SOL.
        #expect(abs(position.entryPrice - 2_000 / 22.5) < 1e-9)
        #expect(abs(position.exitPrice - 2_000 / (1_000 / 90 + 1_000 / 110)) < 1e-9)
        #expect(position.sizeUsd == 2_000 && position.deposit == 200)
        // Size over the collateral left after the two opening fees: 2 000 / 198.
        #expect(abs((position.leverage ?? 0) - 2_000 / 198) < 1e-9)
        // Net of the four trades' fees; closed by a TP order in profit.
        #expect(position.netPnl == 246 && position.returnOnDeposit == 1.23 && position.exit == .takeProfit)
        #expect(position.openedAt == Date(timeIntervalSince1970: 86_400) && position.closedAt == Date(timeIntervalSince1970: 4 * 86_400))
    }

    @Test func mostRecentFirstAndOnlyClosedOnes() {
        let trades = [
            trade(.decrease, 500, at: 95, day: 0, id: "Older"),                 // opened before the trades given
            trade(.increase, 500, at: 100, day: 1, id: "A", deposit: 50),
            trade(.decrease, 500, at: 60, day: 2, id: "A", pnl: -200, order: .liquidation),
            trade(.increase, 300, at: 70, day: 3, id: "A", deposit: 30),       // the account is reused
            trade(.decrease, 300, at: 72, day: 4, id: "A", pnl: 8.6),
            trade(.increase, 400, at: 71, day: 5, id: "B", deposit: 40),       // still open
        ]
        let closed = JupiterHistory.closedPositions(trades)
        #expect(closed.map(\.entryPrice) == [70, 100])
        #expect(closed.map(\.exit) == [.market, .liquidation])
        #expect(closed[0].id != closed[1].id)
    }

    @Test func tradesAsPerpsApiReturnsThem() throws {
        let json = """
        {"count":2,"dataList":[
          {"mint":"So11111111111111111111111111111111111111112","side":"long","action":"Decrease","orderType":"Trigger",
           "collateralUsdDelta":"120.50","price":"75.40","size":"500.00","pnl":"21.30","fee":"0.90",
           "createdTime":1795000000,"positionPubkey":"PosX"},
          {"mint":"So11111111111111111111111111111111111111112","side":"long","action":"Increase","orderType":"Market",
           "collateralUsdDelta":"-100.00","price":"72.20","size":"500.00","pnl":null,"fee":"0.30",
           "createdTime":1794900000,"positionPubkey":"PosX"}]}
        """
        let trades = try SolanaWalletClient.parseTrades(Data(json.utf8))
        #expect(trades.count == 2 && trades[0].action == .decrease && trades[0].orderType == .trigger && trades[0].pnl == 21.3)
        #expect(trades[1].collateralUsdDelta == -100 && trades[1].pnl == 0 && trades[1].market == "SOL")
        let position = try #require(JupiterHistory.closedPositions(trades).first)
        #expect(abs(position.netPnl - 20.1) < 1e-9 && position.exit == .takeProfit && position.deposit == 100)
        #expect(abs((position.leverage ?? 0) - 500 / 99.7) < 1e-9)
        // Without a known deposit, no leverage.
        let unknown = JupiterHistory.closedPositions([trade(.increase, 500, at: 100, day: 1), trade(.decrease, 500, at: 101, day: 2)])
        #expect(unknown.first?.leverage == nil)
    }
}
