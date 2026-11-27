import Foundation
import Observation
import TradingCore

/// Price alerts: persisted, evaluated against live quotes, notified locally.
///
/// Alerts are checked while the app runs. On Mac the app keeps watching in the
/// background; on iPhone, iOS suspends apps in the background, so a crossing
/// that happened meanwhile fires as soon as the app comes back (the last known
/// price is compared to the new one).
@MainActor
@Observable
final class AlertCenter {
    static let storageKey = "alerts.v1"
    static let trendStorageKey = "alerts.trend.v1"

    private(set) var alerts: [PriceAlert] {
        didSet {
            Persistence.save(alerts, forKey: Self.storageKey)
            subscribeToQuotes()
        }
    }

    /// Trend zone alerts (see AlertCenter+Trend.swift).
    var trendAlerts: [TrendAlert] {
        didSet {
            Persistence.save(trendAlerts, forKey: Self.trendStorageKey)
            refreshFeeds()
        }
    }
    /// Latest bands and bar of each watched instrument / timeframe, keyed like the feeds.
    var zoneSnapshots: [String: ZoneSnapshot] = [:]

    @ObservationIgnored private let hub: QuoteHub
    @ObservationIgnored private var lastPrices: [Instrument.ID: Double] = [:]
    @ObservationIgnored let notifier = AlertNotifier()
    @ObservationIgnored let providers: ProviderRegistry
    @ObservationIgnored var feeds: [String: CandleFeed] = [:]
    @ObservationIgnored var trendStates: [UUID: TrendAlertState] = [:]
    @ObservationIgnored var feedsActive = false

    init(hub: QuoteHub, providers: ProviderRegistry) {
        self.hub = hub
        self.providers = providers
        alerts = Persistence.load([PriceAlert].self, forKey: Self.storageKey) ?? []
        trendAlerts = Persistence.load([TrendAlert].self, forKey: Self.trendStorageKey) ?? []
        hub.addListener { [weak self] quotes in
            self?.evaluate(quotes)
        }
        subscribeToQuotes()
    }

    var activeAlerts: [PriceAlert] {
        alerts.filter(\.isActive).sorted { $0.createdAt > $1.createdAt }
    }

    var triggeredAlerts: [PriceAlert] {
        alerts.filter { !$0.isActive }.sorted { ($0.triggeredAt ?? .distantPast) > ($1.triggeredAt ?? .distantPast) }
    }

    func activeAlerts(for instrumentID: Instrument.ID?) -> [PriceAlert] {
        guard let instrumentID else { return [] }
        return alerts.filter { $0.isActive && $0.instrument.id == instrumentID }
    }

    func alert(_ id: UUID) -> PriceAlert? {
        alerts.first { $0.id == id }
    }

    /// Last known price of an instrument (quotes stream).
    func currentPrice(of instrument: Instrument) -> Double? {
        hub.quotes[instrument.id]?.price ?? lastPrices[instrument.id]
    }

    // MARK: Editing

    func save(_ draft: AlertDraft) {
        let current = currentPrice(of: draft.instrument) ?? draft.price
        if let id = draft.existingID, let index = alerts.firstIndex(where: { $0.id == id }) {
            var alert = alerts[index]
            alert.price = draft.price
            alert.condition = draft.condition
            alert.note = draft.note
            alerts[index] = alert.rearmed(currentPrice: current)
        } else {
            alerts.append(PriceAlert(instrument: draft.instrument, price: draft.price, condition: draft.condition,
                                     referencePrice: current, note: draft.note))
        }
        notifier.requestAuthorizationIfNeeded()
    }

    func rearm(_ id: UUID) {
        guard let index = alerts.firstIndex(where: { $0.id == id }) else { return }
        let alert = alerts[index]
        alerts[index] = alert.rearmed(currentPrice: currentPrice(of: alert.instrument) ?? alert.referencePrice)
    }

    func remove(_ id: UUID) {
        alerts.removeAll { $0.id == id }
    }

    func clearTriggered() {
        alerts.removeAll { !$0.isActive }
    }

    /// Re-reads the saved alerts (after an iCloud update, for instance).
    func reload() {
        guard let saved = Persistence.load([PriceAlert].self, forKey: Self.storageKey), saved != alerts else { return }
        alerts = saved
    }

    // MARK: Evaluation

    private func subscribeToQuotes() {
        var seen = Set<Instrument.ID>()
        let instruments = alerts.filter(\.isActive).map(\.instrument).filter { seen.insert($0.id).inserted }
        hub.subscribe("alerts", to: instruments)
    }

    /// Fires the alerts whose level was crossed between the previous and the new price.
    func evaluate(_ quotes: [Instrument.ID: Quote]) {
        var fired: [(alert: PriceAlert, price: Double)] = []
        for (instrumentID, quote) in quotes {
            for alert in alerts where alert.isActive && alert.instrument.id == instrumentID {
                let previous = lastPrices[instrumentID] ?? alert.referencePrice
                if alert.isTriggered(from: previous, to: quote.price) {
                    fired.append((alert, quote.price))
                }
            }
            lastPrices[instrumentID] = quote.price
        }
        guard !fired.isEmpty else { return }
        let now = Date()
        var updated = alerts
        for (alert, price) in fired {
            if let index = updated.firstIndex(where: { $0.id == alert.id }) {
                updated[index] = alert.triggered(at: now, price: price)
            }
            notifier.send(alert, price: price)
        }
        alerts = updated
    }
}

/// Bands of the Trend indicator on the last bar of a watched feed.
struct ZoneSnapshot: Equatable {
    var bar: Candle
    var mean: Double
    var unit: Double

    var level: Int { Trend.level(of: bar.close, mean: mean, unit: unit) }
}

/// Values edited in the alert form.
struct AlertDraft: Identifiable {
    let id = UUID()
    var existingID: UUID?
    var instrument: Instrument
    var price: Double
    var condition: PriceAlert.Condition
    var note: String = ""

    init(instrument: Instrument, price: Double, currentPrice: Double?) {
        self.instrument = instrument
        self.price = price
        self.condition = currentPrice.map { PriceAlert.suggestedCondition(for: price, current: $0) } ?? .crossing
    }

    init(editing alert: PriceAlert) {
        existingID = alert.id
        instrument = alert.instrument
        price = alert.price
        condition = alert.condition
        note = alert.note
    }
}
