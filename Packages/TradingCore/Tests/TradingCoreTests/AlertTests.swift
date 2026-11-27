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

    @Test func codable() throws {
        let original = alert(.crossing).triggered(at: Date(timeIntervalSince1970: 1_000), price: 99.5)
        let decoded = try JSONDecoder().decode(PriceAlert.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }
}
