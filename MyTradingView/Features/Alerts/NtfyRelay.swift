import Foundation
import Observation

/// Pushes the notifications the Mac posts to the user's iPhone through ntfy (ntfy.sh): the ntfy
/// app on the iPhone, subscribed to the same secret topic, shows them at once, MyTradingView
/// closed or not. iOS lets an app watch prices only while it is open, and real push needs the
/// paid Apple Developer Program; the Mac, which watches as long as it is awake, relays instead.
///
/// The switch and the topic travel through the sync folder, so the Mac relays to the topic
/// the iPhone subscribed to. The text of the notifications goes through ntfy.sh, where only
/// whoever knows the topic can read it.
@MainActor
@Observable
final class NtfyRelay {
    static let storageKey = "notify.ntfy.v1"
    static let server = URL(string: "https://ntfy.sh")!

    struct Settings: Codable, Equatable {
        var isEnabled = false
        var topic: String
        /// Mac: no idle sleep while it relays (closing the lid still puts it to sleep).
        var keepsMacAwake = true
    }

    /// Saved (and synced) only once changed here: a device that never touched it takes the
    /// other's topic.
    private(set) var settings: Settings
    /// Last delivery to ntfy: when, and why it failed.
    private(set) var lastDelivery: Delivery?

    struct Delivery: Equatable {
        var date: Date
        var error: String?
    }

    @ObservationIgnored private let session: URLSession
    #if os(macOS)
    @ObservationIgnored private var activity: NSObjectProtocol?
    #endif

    init(session: URLSession = .shared) {
        self.session = session
        settings = Persistence.load(Settings.self, forKey: Self.storageKey) ?? Settings(topic: Self.newTopic())
        updateActivity()
    }

    var isEnabled: Bool {
        get { settings.isEnabled }
        set { update { $0.isEnabled = newValue } }
    }

    var keepsMacAwake: Bool {
        get { settings.keepsMacAwake }
        set { update { $0.keepsMacAwake = newValue } }
    }

    var topic: String { settings.topic }

    /// Web page of the topic (ntfy.sh shows its messages there, and the iPhone app subscribes to it).
    var topicURL: URL { Self.server.appendingPathComponent(settings.topic) }

    /// Another topic: whoever knew the old one no longer receives anything.
    func renewTopic() {
        update { $0.topic = Self.newTopic() }
    }

    /// Re-reads the settings after another device changed them.
    func reload() {
        guard let saved = Persistence.load(Settings.self, forKey: Self.storageKey), saved != settings else { return }
        settings = saved
        updateActivity()
    }

    private func update(_ change: (inout Settings) -> Void) {
        var copy = settings
        change(&copy)
        guard copy != settings else { return }
        settings = copy
        Persistence.save(settings, forKey: Self.storageKey)
        updateActivity()
    }

    /// "mtv-" and 20 random lowercase letters and digits: unguessable, so private.
    static func newTopic() -> String {
        let characters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        return "mtv-" + String((0..<20).map { _ in characters.randomElement(using: &generator)! })
    }

    // MARK: Sending

    /// Relays a notification of this device, on the Mac when the relay is on. The iPhone shows
    /// its own notifications itself.
    func relay(title: String, body: String, instrumentID: String, timeframe: String?) {
        #if os(macOS)
        guard settings.isEnabled else { return }
        Task { await send(title: title, body: body, click: Self.chartLink(instrumentID: instrumentID, timeframe: timeframe)) }
        #endif
    }

    func sendTest() async {
        await send(title: "MyTradingView · test",
                   body: "Les alertes déclenchées sur le Mac arriveront ici, même l'app fermée.", click: nil)
    }

    /// Publishes as JSON (titles with accents can't go in HTTP headers), priority high so that
    /// the iPhone rings. One retry after a few seconds: the Mac may be waking up.
    private func send(title: String, body: String, click: URL?) async {
        var message: [String: Any] = ["topic": settings.topic, "title": title, "message": body,
                                      "priority": 4, "tags": ["chart_with_upwards_trend"]]
        if let click { message["click"] = click.absoluteString }
        var request = URLRequest(url: Self.server, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: message)
        var failure: String?
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(5)) }
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    failure = "ntfy a répondu \(http.statusCode) : \(String(decoding: data.prefix(120), as: UTF8.self))"
                } else {
                    failure = nil
                    break
                }
            } catch {
                failure = error.localizedDescription
            }
        }
        lastDelivery = Delivery(date: Date(), error: failure)
    }

    /// Opens MyTradingView on the chart (from the ntfy notification on the iPhone).
    static func chartLink(instrumentID: String, timeframe: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "mytradingview"
        components.host = "chart"
        components.queryItems = [URLQueryItem(name: "instrument", value: instrumentID)]
            + (timeframe.map { [URLQueryItem(name: "timeframe", value: $0)] } ?? [])
        return components.url
    }

    // MARK: Keeping the Mac awake

    /// While the relay is on, the Mac app is kept out of App Nap (its quotes and alerts keep their
    /// pace window hidden) and, if asked, the Mac out of idle sleep.
    private func updateActivity() {
        #if os(macOS)
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        guard settings.isEnabled else { return }
        let options: ProcessInfo.ActivityOptions = settings.keepsMacAwake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep
        activity = ProcessInfo.processInfo.beginActivity(options: options, reason: "Surveillance des alertes relayées vers l'iPhone")
        #endif
    }
}
