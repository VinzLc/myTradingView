import Foundation
import Testing
@testable import TradingCore

@Suite("Price alerts")
struct AlertTests {
    let btc = Instrument(symbol: "BTCUSDT", name: "Bitcoin", source: .binance, assetClass: .crypto)

    func alert(_ condition: PriceAlert.Condition, at price: Double = 100) -> PriceAlert {
        PriceAlert(instrument: btc, price: price, condition: condition, referencePrice: 90)
    }

    @Test func crossingUp() {
        let up = alert(.crossingUp)
        #expect(up.isTriggered(from: 99, to: 100))
        #expect(up.isTriggered(from: 95, to: 105))
        #expect(!up.isTriggered(from: 100, to: 101)) // already at the level: no crossing
        #expect(!up.isTriggered(from: 105, to: 95))
        #expect(!up.isTriggered(from: 90, to: 99))
    }

    @Test func crossingDown() {
        let down = alert(.crossingDown)
        #expect(down.isTriggered(from: 101, to: 100))
        #expect(down.isTriggered(from: 105, to: 95))
        #expect(!down.isTriggered(from: 95, to: 105))
    }

    @Test func crossingEitherWay() {
        let any = alert(.crossing)
        #expect(any.isTriggered(from: 95, to: 105))
        #expect(any.isTriggered(from: 105, to: 95))
        #expect(!any.isTriggered(from: 95, to: 99))
    }

    @Test func suggestedCondition() {
        #expect(PriceAlert.suggestedCondition(for: 110, current: 100) == .crossingUp)
        #expect(PriceAlert.suggestedCondition(for: 90, current: 100) == .crossingDown)
    }

    @Test func triggerAndRearm() {
        let fired = alert(.crossingUp).triggered(at: Date(timeIntervalSince1970: 10), price: 101)
        #expect(!fired.isActive)
        #expect(fired.triggeredPrice == 101)
        let rearmed = fired.rearmed(currentPrice: 102)
        #expect(rearmed.isActive)
        #expect(rearmed.referencePrice == 102)
        #expect(rearmed.id == fired.id)
    }

    @Test func crossingFoundInBarsAfterTheFact() {
        // SOL on 2026-11-29: 70.3 when the Mac fell asleep, under 70 at 08:22 UTC, back over it
        // when it woke up. The two prices alone show nothing; the minute bars do.
        func bar(_ minute: Double, _ o: Double, _ h: Double, _ l: Double, _ c: Double) -> Candle {
            Candle(time: minute * 60, open: o, high: h, low: l, close: c)
        }
        let night = [bar(0, 70.30, 70.45, 70.20, 70.35), bar(1, 70.35, 70.40, 69.95, 70.05),
                     bar(2, 70.05, 70.10, 69.12, 69.40), bar(3, 69.40, 71.70, 69.30, 71.64)]
        let level = PriceAlert(instrument: btc, price: 70, condition: .crossing, referencePrice: 71.98)
        #expect(!level.isTriggered(from: 70.30, to: 71.64))
        #expect(level.firstCrossing(in: night, from: 70.30)?.time == 60)
        var down = level
        down.condition = .crossingDown
        #expect(down.firstCrossing(in: night, from: 70.30)?.time == 60)
        var up = level
        up.condition = .crossingUp
        #expect(up.firstCrossing(in: night, from: 70.30)?.time == 60) // dipped then closed back over 70
        var deeper = down
        deeper.price = 68.9983211
        #expect(deeper.firstCrossing(in: night, from: 70.30) == nil) // the low was 69.12
    }

    @Test func crossingInBarsNeedsAPriceOnTheOtherSideFirst() {
        let up = alert(.crossingUp)
        // Already at the level, then above: like isTriggered(from: 100, to: 101), no crossing.
        #expect(up.firstCrossing(in: [Candle(time: 0, open: 100, high: 101, low: 100, close: 101)], from: 100) == nil)
        // A gap from under the level to over it between the last price and the first bar counts.
        #expect(up.firstCrossing(in: [Candle(time: 0, open: 102, high: 103, low: 101, close: 102)], from: 98) != nil)
        // Under, then a bar that goes over and comes back: the high came before the close.
        #expect(alert(.crossingDown).firstCrossing(in: [Candle(time: 0, open: 99, high: 101, low: 98, close: 99)], from: 99) != nil)
        #expect(up.firstCrossing(in: [], from: 90) == nil)
    }

    @Test func armedSince() throws {
        let created = Date(timeIntervalSince1970: 1_000)
        let alert = PriceAlert(instrument: btc, price: 100, condition: .crossingUp, referencePrice: 90, createdAt: created)
        #expect(alert.armedSince == created)
        let rearmed = alert.triggered(at: Date(timeIntervalSince1970: 2_000), price: 100)
            .rearmed(currentPrice: 101, at: Date(timeIntervalSince1970: 3_000))
        #expect(rearmed.armedSince == Date(timeIntervalSince1970: 3_000))
        // Alerts saved before `armedAt` existed decode with createdAt standing in.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(alert)) as! [String: Any]
        json["armedAt"] = nil
        let old = try JSONDecoder().decode(PriceAlert.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.armedAt == nil && old.armedSince == created)
    }

    @Test func movedOnTheChart() {
        // An alert above the price dragged under it: it now waits for the price to come down.
        let up = alert(.crossingUp, at: 110)
        let moved = up.moved(to: 95, currentPrice: 100, at: Date(timeIntervalSince1970: 5))
        #expect(moved.price == 95 && moved.condition == .crossingDown && moved.referencePrice == 100)
        #expect(moved.armedSince == Date(timeIntervalSince1970: 5) && moved.id == up.id && moved.isActive)
        // "Croise" stays as it is.
        #expect(alert(.crossing, at: 110).moved(to: 95, currentPrice: 100).condition == .crossing)
    }

    @Test func codable() throws {
        let original = alert(.crossing).triggered(at: Date(timeIntervalSince1970: 1_000), price: 99.5)
        let decoded = try JSONDecoder().decode(PriceAlert.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }
}
