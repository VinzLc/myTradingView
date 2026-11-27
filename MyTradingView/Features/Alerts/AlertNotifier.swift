import Foundation
import TradingCore
import UserNotifications

/// Local notifications for fired alerts (no server, no special capability needed).
@MainActor
final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Opens the chart of an instrument when a notification is tapped.
    var onOpenInstrument: ((Instrument.ID) -> Void)?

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
        let content = UNMutableNotificationContent()
        content.title = "\(alert.instrument.displaySymbol) · alerte de prix"
        var body = "\(alert.condition.title) \(format.string(alert.price)) — cours : \(format.string(price))"
        if !alert.note.isEmpty { body += "\n\(alert.note)" }
        content.body = body
        content.sound = .default
        content.userInfo = ["instrumentID": alert.instrument.id]
        let request = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // Show the banner even when the app is in the foreground.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let instrumentID = response.notification.request.content.userInfo["instrumentID"] as? String else { return }
        await MainActor.run {
            self.onOpenInstrument?(instrumentID)
        }
    }
}
