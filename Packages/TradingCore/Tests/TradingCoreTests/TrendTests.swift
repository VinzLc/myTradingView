import Foundation
import Testing
@testable import TradingCore

@Suite("Trend indicator & zone alerts")
struct TrendTests {
    let sol = Instrument(symbol: "SOLUSDT", name: "Solana", source: .binance, assetClass: .crypto)

    @Test func bandsAreMeanPlusMultiplesOfUnit() {
        let closes = (0..<120).map { 100 + sin(Double($0) / 6) * 10 }
        let (mean, unit) = TA.trendBands(closes, meanLength: 20, deviationLength: 30, multiplier: 1)
        #expect(mean[18].isNaN && mean[19].isFinite)
        #expect(unit[47].isNaN && unit[48].isFinite) // EMA 30 of distances that start at bar 19
        let i = 100
        let expectedMean = closes[(i - 19)...i].reduce(0, +) / 20
        #expect(abs(mean[i] - expectedMean) < 1e-9)
        #expect(unit[i] > 0)
    }

    @Test func zoneLevels() {
        #expect(Trend.level(of: 100, mean: 100, unit: 2) == 0)
        #expect(Trend.level(of: 103, mean: 100, unit: 2) == 1)
        #expect(Trend.level(of: 107.9, mean: 100, unit: 2) == 3)
        #expect(Trend.level(of: 150, mean: 100, unit: 2) == 4)
        #expect(Trend.level(of: 95, mean: 100, unit: 2) == -2)
        #expect(Trend.title(level: 2) == "+2 · Orange")
        #expect(Trend.title(level: -3) == "−3 · Émeraude")
    }

    @Test func indicatorShape() {
        let candles = (0..<200).map { i -> Candle in
            let c = 100 + sin(Double(i) / 9) * 8
            return Candle(time: Double(i) * 60, open: c, high: c + 1, low: c - 1, close: c, volume: 1)
        }
        let result = IndicatorEngine.compute(IndicatorConfig(kind: .trend), candles: candles, timeZone: .gmt)
        #expect(result.lines.count == 15)
        #expect(result.fills.count == 7)
        #expect(result.fills.last?.negativeColorHex == Trend.downTrendColorHex)
        // Ribbon halves cover every bar once the EMAs exist, overlapping only at trend flips.
        for i in 20..<200 {
            #expect(result.lines[11].values[i].isFinite || result.lines[13].values[i].isFinite)
        }
        #expect(IndicatorConfig(kind: .trend).legendTitle == "Trend 20 30 1")
    }

    @Test func oldIndicatorSettingsStillDecode() throws {
        let saved = ##"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"ema","length":50,"length2":0,"length3":0,"multiplier":2,"colorHex":"#FF9800","isVisible":true}]"##
        let configs = try JSONDecoder().decode([IndicatorConfig].self, from: Data(saved.utf8))
        #expect(configs[0].kind == .ema)
        #expect(configs[0].length == 50)
        #expect(configs[0].length4 == 0)
    }

    func bar(_ time: TimeInterval, high: Double, low: Double) -> Candle {
        Candle(time: time, open: (high + low) / 2, high: high, low: low, close: (high + low) / 2)
    }

    @Test func onceFiresWhenEnteringTheZone() {
        let alert = TrendAlert(instrument: sol, timeframe: Timeframe(83, .minute), level: 2, settings: TrendSettings())
        var state = TrendAlertState()
        // Band +2 = 100 + 2 × 5 = 110.
        #expect(!alert.evaluate(bar: bar(0, high: 105, low: 100), mean: 100, unit: 5, state: &state)) // baseline
        #expect(!alert.evaluate(bar: bar(0, high: 108, low: 100), mean: 100, unit: 5, state: &state))
        #expect(alert.evaluate(bar: bar(0, high: 111, low: 100), mean: 100, unit: 5, state: &state))
        #expect(!alert.evaluate(bar: bar(60, high: 112, low: 100), mean: 100, unit: 5, state: &state))
    }

    @Test func onceWaitsWhenCreatedInsideTheZone() {
        let alert = TrendAlert(instrument: sol, timeframe: .h1, level: -1, settings: TrendSettings())
        var state = TrendAlertState()
        // Band −1 = 95: the low already reaches it when the alert starts.
        #expect(!alert.evaluate(bar: bar(0, high: 100, low: 94), mean: 100, unit: 5, state: &state))
        #expect(!alert.evaluate(bar: bar(60, high: 100, low: 94), mean: 100, unit: 5, state: &state))
        #expect(!alert.evaluate(bar: bar(120, high: 100, low: 97), mean: 100, unit: 5, state: &state)) // leaves
        #expect(alert.evaluate(bar: bar(180, high: 100, low: 95), mean: 100, unit: 5, state: &state)) // comes back
    }

    @Test func oncePerBarRepeatsOnNewBarsOnly() {
        let alert = TrendAlert(instrument: sol, timeframe: Timeframe(12, .minute), level: 3, settings: TrendSettings(), frequency: .oncePerBar)
        var state = TrendAlertState()
        #expect(!alert.evaluate(bar: bar(0, high: 120, low: 100), mean: 100, unit: 5, state: &state)) // already touching: muted
        #expect(!alert.evaluate(bar: bar(0, high: 121, low: 100), mean: 100, unit: 5, state: &state))
        #expect(alert.evaluate(bar: bar(720, high: 116, low: 100), mean: 100, unit: 5, state: &state))
        #expect(!alert.evaluate(bar: bar(720, high: 118, low: 100), mean: 100, unit: 5, state: &state))
        #expect(alert.evaluate(bar: bar(1_440, high: 115, low: 100), mean: 100, unit: 5, state: &state))
    }

    @Test func inactiveOrUndefinedDoesNotFire() {
        var alert = TrendAlert(instrument: sol, timeframe: .h1, level: 1, settings: TrendSettings())
        var state = TrendAlertState()
        #expect(!alert.evaluate(bar: bar(0, high: 200, low: 0), mean: .nan, unit: 5, state: &state))
        alert.isActive = false
        state = TrendAlertState(); state.wasTouching = false
        #expect(!alert.evaluate(bar: bar(0, high: 200, low: 0), mean: 100, unit: 5, state: &state))
    }

    @Test func alertsAreCodable() throws {
        let alert = TrendAlert(instrument: sol, timeframe: Timeframe(184, .minute), level: -4, settings: TrendSettings(meanLength: 30), frequency: .oncePerBar, note: "Support")
        let decoded = try JSONDecoder().decode(TrendAlert.self, from: JSONEncoder().encode(alert))
        #expect(decoded == alert)
        #expect(decoded.timeframe.label == "184m")
    }
}
