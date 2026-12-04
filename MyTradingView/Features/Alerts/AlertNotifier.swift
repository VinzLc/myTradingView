import Foundation
import TradingCore
import UserNotifications

/// Local notifications for fired alerts (no server, no special capability needed).
@MainActor
final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Opens the chart of an instrument (on a timeframe, for zone alerts) when a notification is tapped.
    var onOpenInstrument: ((Instrument.ID, Timeframe?) -> Void)?
    /// Sends what the Mac notifies on to the iPhone (ntfy), when switched on.
    var relay: NtfyRelay?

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

    /// `crossedAt`: when the level was crossed, for a crossing found after the fact (Mac asleep,
    /// app suspended); `price` is then the price now. `relayed`: false for an alert another
    /// device fired (it relayed it itself).
    func send(_ alert: PriceAlert, price: Double, crossedAt: Date? = nil, relayed: Bool = true) {
        let format = PriceFormat.infer(fromPrice: alert.price, assetClass: alert.instrument.assetClass)
        var body = crossedAt.map {
            "Prix touché : \(format.string(alert.price)) \(Self.when($0)) — cours actuel : \(format.string(price))"
        } ?? "Prix touché : \(format.string(alert.price)) — cours : \(format.string(price))"
        if !alert.note.isEmpty { body += "\n\(alert.note)" }
        post(title: "\(alert.instrument.displaySymbol) · alerte de prix", body: body,
             instrumentID: alert.instrument.id, timeframe: nil, identifier: alert.id.uuidString, relayed: relayed)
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

    /// "à 03:22", "hier à 23:10", "le 27 nov. à 14:05"
    static func when(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "à \(time)" }
        if calendar.isDateInYesterday(date) { return "hier à \(time)" }
        return "le \(date.formatted(.dateTime.day().month(.abbreviated))) à \(time)"
    }

    /// Posts a notification that opens the chart of `instrumentID` when tapped, and relays it to
    /// the iPhone through ntfy from the Mac (see NtfyRelay).
    func post(title: String, body: String, instrumentID: String, timeframe: Timeframe?, identifier: String,
              relayed: Bool = true) {
        if relayed { relay?.relay(title: title, body: body, instrumentID: instrumentID, timeframe: timeframe?.label) }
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
