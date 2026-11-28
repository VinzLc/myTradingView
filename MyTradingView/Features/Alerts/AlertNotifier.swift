import Foundation
import TradingCore
import UserNotifications

/// Local notifications for fired alerts (no server, no special capability needed).
@MainActor
final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Opens the chart of an instrument (on a timeframe, for zone alerts) when a notification is tapped.
    var onOpenInstrument: ((Instrument.ID, Timeframe?) -> Void)?

    private var hasRequestedAuthorization = false

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func send(_ alert: PriceAlert, price: Double) {
        let format = PriceFormat.infer(fromPrice: alert.price, assetClass: alert.instrument.assetClass)
        var body = "\(alert.condition.title) \(format.string(alert.price)) — cours : \(format.string(price))"
        if !alert.note.isEmpty { body += "\n\(alert.note)" }
        post(title: "\(alert.instrument.displaySymbol) · alerte de prix", body: body,
             instrumentID: alert.instrument.id, timeframe: nil, identifier: alert.id.uuidString)
    }

    func send(_ alert: TrendAlert, band: Double, price: Double) {
        let format = PriceFormat.infer(fromPrice: price, assetClass: alert.instrument.assetClass)
        var body = "Le prix touche la zone \(Trend.title(level: alert.level)) (\(format.string(band))) — cours : \(format.string(price))"
        if !alert.note.isEmpty { body += "\n\(alert.note)" }
        post(title: "\(alert.instrument.displaySymbol) · \(alert.timeframe.label) · zone Trend", body: body,
             instrumentID: alert.instrument.id, timeframe: alert.timeframe,
             identifier: "\(alert.id.uuidString)-\(Int(Date().timeIntervalSince1970))")
    }

    /// "SOLUSDT · LONG potentiel niveau 3" — "15m · 71.42 — zone −3 · Émeraude touchée · …"
    func send(_ signal: TradeSignal, instrument: Instrument, timeframe: Timeframe, detail: String) {
        let format = PriceFormat.infer(fromPrice: signal.price, assetClass: instrument.assetClass)
        post(title: "\(instrument.displaySymbol) · \(SignalText.title(signal))",
             body: "\(timeframe.label) · \(format.string(signal.price)) — \(detail)",
             instrumentID: instrument.id, timeframe: timeframe,
             identifier: "signal-\(instrument.id)-\(signal.side.rawValue)-\(Int(signal.barTime))")
    }

    /// Posts a notification that opens the chart of `instrumentID` when tapped.
    func post(title: String, body: String, instrumentID: String, timeframe: Timeframe?, identifier: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var info: [String: String] = ["instrumentID": instrumentID]
        if let timeframe { info["timeframe"] = timeframe.label }
        content.userInfo = info
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    // Show the banner even when the app is in the foreground.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let instrumentID = info["instrumentID"] as? String else { return }
        let timeframe = (info["timeframe"] as? String).flatMap(Timeframe.init(label:))
        await MainActor.run {
            self.onOpenInstrument?(instrumentID, timeframe)
        }
    }
}
