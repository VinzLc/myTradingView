import Foundation
import Testing
@testable import TradingCore

@Suite("Jupiter trade plans")
struct PlanTests {
    let pool = PerpMarket.jupiter(asset: "SOL")!
    let book = PerpMarket.jupiter(asset: "JUP")!

    // MARK: Markets

    @Test func marketsFollowJupiter() {
        #expect(pool.kind == .pool && pool.maxLeverage == 250 && pool.hasTakeProfitOrders)
        #expect(PerpMarket.jupiter(asset: "BTC")?.kind == .pool)
        #expect(book.kind == .orderBook && book.maxLeverage == 20 && !book.hasTakeProfitOrders)
        #expect(PerpMarket.jupiter(asset: "DOGE") == nil)
    }

    @Test func poolLiquidationMatchesJupitersFormula() {
        // $100 at x10: size $1,000, collateral $99.40 after the opening fee. Liquidated at
        // entry − (collateral − close fee − borrow − size/500) × entry / size.
        let expected = 100 - (99.4 - 0.6 - 0 - 2) * 100 / 1_000
        #expect(abs(pool.liquidationPrice(entry: 100, side: .long, leverage: 10) - expected) < 1e-9)
        #expect(abs(pool.liquidationPrice(entry: 100, side: .short, leverage: 10) - (200 - expected)) < 1e-9)
        // Borrow fees bring it closer: 0.01 % of the size per hour.
        #expect(abs(pool.liquidationDistance(side: .long, leverage: 10, hours: 10) - 0.0958) < 1e-9)
        // Too much leverage: liquidated at once.
        #expect(pool.liquidationDistance(side: .long, leverage: 400) == 0)
        #expect(pool.liquidationReturn(side: .long, leverage: 10) == -1)
    }

    @Test func orderBookLiquidationKeepsTheMaintenanceMargin() {
        // x20 on JUP: equity (5 % − 0.035 % fee + move) meets 3.285 % of the value.
        let long = book.liquidationDistance(side: .long, leverage: 20)
        let margin = 0.05 - 0.00035
        #expect(abs((margin - long) - 0.03285 * (1 - long)) < 1e-12)
        #expect(abs(long - 0.017371) < 1e-6)
        let short = book.liquidationDistance(side: .short, leverage: 20)
        #expect(abs((margin - short) - 0.03285 * (1 + short)) < 1e-12)
        // What is left after the fees (2.5 % of the value) comes back: about half the deposit at x20.
        #expect(abs(book.liquidationReturn(side: .long, leverage: 20) - (20 * (1 - long) * 0.025 - 1)) < 1e-12)
        #expect(book.liquidationReturn(side: .long, leverage: 20) > -0.52)
    }

    @Test func returnsIncludeTheFees() {
        // +1 % at x10 on the pool, 2 hours: 10 × (1 % − 0.12 % − 0.02 %).
        #expect(abs(pool.returnOnDeposit(move: 0.01, leverage: 10, hours: 2) - 0.086) < 1e-12)
    }

    // MARK: Replay

    @Test func takeProfitBeforeLiquidation() throws {
        let outcome = try #require(TradeSimulator.play(favorable: [0.002, 0.012], adverse: [0.001, 0], close: [0.001, 0.011],
                                                       target: 0.01, side: .long, leverage: 10, market: pool,
                                                       horizon: 8, barHours: 0.25))
        #expect(outcome.kind == .target && outcome.bars == 2 && outcome.move == 0.01)
    }

    @Test func aBarReachingBothSidesIsALiquidation() throws {
        let outcome = try #require(TradeSimulator.play(favorable: [0.02], adverse: [0.2], close: [0], target: 0.01,
                                                       side: .long, leverage: 10, market: pool, horizon: 8, barHours: 0.25))
        #expect(outcome.kind == .liquidated && outcome.returnOnDeposit == -1)
    }

    @Test func positionExpiresAtTheHorizon() throws {
        let outcome = try #require(TradeSimulator.play(favorable: [0.001, 0.004], adverse: [0.002, 0.001], close: [0.001, 0.003],
                                                       target: 0.01, side: .long, leverage: 10, market: pool,
                                                       horizon: 2, barHours: 0.25))
        #expect(outcome.kind == .expired && outcome.move == 0.003)
        #expect(abs(outcome.returnOnDeposit - 10 * (0.003 - 0.0012 - 0.0001 * 0.5)) < 1e-12)
        // Still running with fewer bars than the horizon.
        #expect(TradeSimulator.play(favorable: [0.001], adverse: [0.001], close: [0.001], target: 0.01, side: .long,
                                    leverage: 10, market: pool, horizon: 2, barHours: 0.25) == nil)
    }

    @Test func pathFromCandlesIsInUnits() throws {
        let signal = TradeSignal(side: .short, level: 3, barTime: 0, price: 100, zone: 3, swept: 0, sweepRatio: 0,
                                 rejection: true, target: 0, targetRatio: 0, targetPrice: 97, unit: 2)
        let bars = [Candle(time: 900, open: 100, high: 101, low: 98, close: 99)]
        let path = try #require(SignalPath(signal: signal, symbol: "SOL", unit: 2, after: bars[...]))
        #expect(path.favorable == [1] && path.adverse == [0.5] && path.close == [0.5] && path.target == 1.5)
    }

    // MARK: Planner

    /// Past signals moving `favorable` / `adverse` units (same each bar) and closing at `close`.
    func history(_ count: Int, favorable: [Double], adverse: [Double], close: Double) -> [SignalPath] {
        (0..<count).map { i in
            SignalPath(symbol: "SOL", side: .long, level: 3, barTime: Double(i) * 900, entry: 100, unit: 1, target: 2.5,
                       favorable: favorable, adverse: adverse, close: Array(repeating: close, count: favorable.count))
        }
    }

    func plan(_ history: [SignalPath], market: PerpMarket? = nil, leverage: Double? = nil) -> TradePlan? {
        // Entry 100 and a unit of 1: one unit is 1 % of the price.
        TradePlanner.plan(side: .long, entry: 100, unit: 1, liquidityTarget: 102.5, market: market ?? pool,
                          history: history, horizon: 8, barSeconds: 900, leverage: leverage)
    }

    @Test func winningHistoryRecommendsItsBestPlan() throws {
        // Every past signal went +1.6 units by its second bar, never more than 0.3 against.
        let past = history(60, favorable: [0.5] + Array(repeating: 1.6, count: 7),
                           adverse: Array(repeating: 0.3, count: 8), close: 1)
        let plan = try #require(plan(past))
        #expect(plan.verdict == .edge)
        #expect(plan.safeLeverage == 100)
        #expect(plan.recommendedLeverage == 100)
        #expect(plan.chosen.leverage == 100 && plan.chosen.targetUnits == 1.5)
        #expect(plan.chosen.stats.targetRate == 1)
        #expect(abs(plan.chosen.targetPrice - 101.5) < 1e-9)
        #expect(plan.leverages.count == TradePlanner.leverageLadder.count)
        #expect(plan.liquidityTarget?.targetPrice == 102.5)
    }

    @Test func losingHistoryHasNoRecommendedLeverage() throws {
        let past = history(60, favorable: Array(repeating: 0.2, count: 8), adverse: Array(repeating: 0.6, count: 8), close: -0.5)
        let plan = try #require(plan(past))
        #expect(plan.verdict == .noEdge)
        #expect(plan.recommendedLeverage == nil)
        #expect(plan.chosen.leverage == 10)
        #expect(plan.chosen.stats.averageReturn < 0)
        // The user's leverage wins.
        #expect(self.plan(past, leverage: 25)?.chosen.leverage == 25)
    }

    @Test func safeLeverageSurvivesNineteenSignalsOutOfTwenty() throws {
        // One past signal in ten went 3 % against: x30 would have liquidated it, x25 not.
        let calm = history(54, favorable: Array(repeating: 0.2, count: 8), adverse: Array(repeating: 0.2, count: 8), close: 0)
        let wild = history(6, favorable: Array(repeating: 0.2, count: 8), adverse: Array(repeating: 3, count: 8), close: 0)
        let plan = try #require(plan(calm + wild))
        #expect(plan.safeLeverage == 25)
        let x30 = try #require(plan.leverages.first { $0.leverage == 30 })
        #expect(x30.stats.liquidationRate == 0.1)
    }

    @Test func luckyHistoryIsNotAnEdge() throws {
        // Big wins, but only among the older signals: the newer half lost.
        let older = history(30, favorable: Array(repeating: 2, count: 8), adverse: Array(repeating: 0.1, count: 8), close: 1)
        let newer = history(30, favorable: Array(repeating: 0.2, count: 8), adverse: Array(repeating: 0.6, count: 8), close: -0.4)
            .map { path -> SignalPath in
                var path = path
                path.barTime += 1_000_000
                return path
            }
        let plan = try #require(plan(older + newer))
        #expect(plan.verdict == .noEdge)
        #expect(plan.recommendedLeverage == nil)
    }

    @Test func fewSignalsAndMarketCaps() throws {
        let past = history(10, favorable: Array(repeating: 2, count: 8), adverse: Array(repeating: 0.1, count: 8), close: 1)
        #expect(plan(past)?.verdict == .tooFewSignals)
        #expect(plan(past)?.recommendedLeverage == nil)
        // JUP: no leverage above x20.
        let jup = try #require(plan(past, market: book))
        #expect(jup.leverages.map(\.leverage).max() == 20)
        #expect(jup.safeLeverage <= 20)
        // Without any history, a plan still gives prices.
        let empty = try #require(plan([]))
        #expect(empty.sampleCount == 0 && empty.chosen.liquidationPrice < 100)
    }
}
