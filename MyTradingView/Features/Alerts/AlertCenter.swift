import Foundation
import Observation
import TradingCore

/// Price alerts: persisted, evaluated against live quotes, notified locally.
///
/// Alerts are checked against each quote while the app runs. Nothing runs while
/// the Mac sleeps or iOS suspends the app, so when quotes come back after such a
/// silence, the bars of the unwatched stretch are read and a level crossed meanwhile
/// fires then, with the time it was crossed, even if the price has come back since.
/// On iPhone a background refresh does the same now and then (when iOS allows it).
@MainActor
@Observable
final class AlertCenter {
    static let storageKey = "alerts.v1"
    static let trendStorageKey = "alerts.trend.v1"
    /// Last price seen of each instrument and when: local to the device, not synced.
    static let lastSeenKey = "alerts.lastSeen"
    /// Quotes arrive every second (Binance) or 20 s (Yahoo): a longer silence means nobody watched.
    static let unwatchedGap: TimeInterval = 180
    /// How far back a missed crossing is looked for.
    static let maxCatchUp: TimeInterval = 7 * 86_400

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
    @ObservationIgnored private var lastSeen: [Instrument.ID: Seen]
    @ObservationIgnored private var lastSeenSaved: TimeInterval = 0
    @ObservationIgnored private var catchingUp: Set<Instrument.ID> = []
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
        lastSeen = UserDefaults.standard.data(forKey: Self.lastSeenKey)
            .flatMap { try? JSONDecoder().decode([Instrument.ID: Seen].self, from: $0) } ?? [:]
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

    /// Alerts of a symbol for its chart: the active ones and those that fired, which stay drawn
    /// (greyed) until deleted, ready to be re-armed or moved.
    func alerts(for instrumentID: Instrument.ID?) -> [PriceAlert] {
        guard let instrumentID else { return [] }
        return alerts.filter { $0.instrument.id == instrumentID }
    }

    func alert(_ id: UUID) -> PriceAlert? {
        alerts.first { $0.id == id }
    }

    /// Last known price of an instrument (quotes stream).
    func currentPrice(of instrument: Instrument) -> Double? {
        hub.quotes[instrument.id]?.price ?? lastSeen[instrument.id]?.price
    }

    // MARK: Editing

    func save(_ draft: AlertDraft) {
        let current = currentPrice(of: draft.instrument) ?? draft.price
        if let id = draft.existingID, let index = alerts.firstIndex(where: { $0.id == id }) {
            var alert = alerts[index]
            alert.price = draft.price
            alert.note = draft.note
            alerts[index] = alert.rearmed(currentPrice: current)
        } else {
            alerts.append(PriceAlert(instrument: draft.instrument, price: draft.price, referencePrice: current, note: draft.note))
        }
        notifier.requestAuthorizationIfNeeded()
    }

    /// A new alert at `price` (placed on the chart): it fires when the price touches it.
    @discardableResult
    func add(_ instrument: Instrument, price: Double) -> UUID {
        let alert = PriceAlert(instrument: instrument, price: price,
                               referencePrice: currentPrice(of: instrument) ?? price)
        alerts.append(alert)
        notifier.requestAuthorizationIfNeeded()
        return alert.id
    }

    func rearm(_ id: UUID) {
        guard let index = alerts.firstIndex(where: { $0.id == id }) else { return }
        let alert = alerts[index]
        alerts[index] = alert.rearmed(currentPrice: currentPrice(of: alert.instrument) ?? alert.referencePrice)
    }

    /// Moves an alert to another level (dragged on the chart), re-armed from the current price.
    func move(_ id: UUID, to price: Double) {
        guard let index = alerts.firstIndex(where: { $0.id == id }) else { return }
        let alert = alerts[index]
        alerts[index] = alert.moved(to: price, currentPrice: currentPrice(of: alert.instrument) ?? alert.referencePrice)
    }

    func remove(_ id: UUID) {
        alerts.removeAll { $0.id == id }
    }

    func clearTriggered() {
        alerts.removeAll { !$0.isActive }
    }

    /// Re-reads the saved alerts (after an iCloud update, for instance). An alert another device
    /// fired in the last few minutes is notified here too, unless the iPhone gets it through ntfy:
    /// that device saw the price first, and its notification may not reach this one.
    func reload() {
        guard let saved = Persistence.load([PriceAlert].self, forKey: Self.storageKey), saved != alerts else { return }
        let wereActive = Set(alerts.filter(\.isActive).map(\.id))
        alerts = saved
        #if os(iOS)
        if notifier.relay?.isEnabled == true { return }
        #endif
        let recent = Date().addingTimeInterval(-15 * 60)
        for alert in saved where wereActive.contains(alert.id) {
            guard let triggeredAt = alert.triggeredAt, triggeredAt > recent else { continue }
            notifier.send(alert, price: alert.triggeredPrice ?? alert.price, crossedAt: triggeredAt, relayed: false)
        }
    }

    // MARK: Evaluation

    private func subscribeToQuotes() {
        var seen = Set<Instrument.ID>()
        let instruments = alerts.filter(\.isActive).map(\.instrument).filter { seen.insert($0.id).inserted }
        hub.subscribe("alerts", to: instruments)
    }

    /// Fires the alerts whose level was crossed between the previous and the new price, or,
    /// after a silence, during the stretch nobody watched.
    func evaluate(_ quotes: [Instrument.ID: Quote]) {
        let now = Date().timeIntervalSince1970
        var fired: [Firing] = []
        for (instrumentID, quote) in quotes {
            let seen = lastSeen[instrumentID]
            lastSeen[instrumentID] = Seen(price: quote.price, time: now)
            let watching = alerts.filter { $0.isActive && $0.instrument.id == instrumentID }
            guard !watching.isEmpty else { continue }
            if let seen, now - seen.time <= Self.unwatchedGap {
                for alert in watching where alert.isTriggered(from: seen.price, to: quote.price) {
                    fired.append(Firing(alert: alert, price: quote.price, crossedAt: nil))
                }
            } else {
                Task { await catchUp(instrumentID, since: seen, until: now) }
            }
        }
        saveLastSeen()
        fire(fired)
    }

    /// Checks every watched instrument since it was last seen (iPhone background refresh).
    func catchUpAll() async {
        let now = Date().timeIntervalSince1970
        let ids = Set(alerts.filter(\.isActive).map(\.instrument.id))
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                let seen = lastSeen[id]
                group.addTask { await self.catchUp(id, since: seen, until: now) }
            }
        }
        saveLastSeen(force: true)
    }

    /// Fires the alerts of an instrument whose level was crossed between `seen` (nil: never
    /// seen on this device) and `end`, from the bars of that stretch.
    private func catchUp(_ instrumentID: Instrument.ID, since seen: Seen?, until end: TimeInterval) async {
        guard !catchingUp.contains(instrumentID),
              let instrument = alerts.first(where: { $0.isActive && $0.instrument.id == instrumentID })?.instrument
        else { return }
        catchingUp.insert(instrumentID)
        defer { catchingUp.remove(instrumentID) }

        // Each alert from when it was last watched, or armed if later, at the price it had then.
        func start(of alert: PriceAlert) -> TimeInterval {
            max(alert.armedSince.timeIntervalSince1970, seen?.time ?? 0, end - Self.maxCatchUp)
        }
        func previous(of alert: PriceAlert) -> Double {
            guard let seen, seen.time >= alert.armedSince.timeIntervalSince1970 else { return alert.referencePrice }
            return seen.price
        }
        let watching = alerts.filter { $0.isActive && $0.instrument.id == instrumentID }
        guard let earliest = watching.map(start).min(), end - earliest > 60,
              let bars = await bars(of: instrument, from: earliest, to: end), let last = bars.last
        else { return }

        if (lastSeen[instrumentID]?.time ?? 0) < end {
            lastSeen[instrumentID] = Seen(price: last.close, time: end)
        }
        var fired: [Firing] = []
        // Alerts may have changed while the bars loaded.
        for alert in alerts where alert.isActive && alert.instrument.id == instrumentID {
            let from = start(of: alert)
            let stretch = bars.filter { $0.time >= from && $0.time < end }
            if let bar = alert.firstCrossing(in: stretch, from: previous(of: alert)) {
                fired.append(Firing(alert: alert, price: last.close, crossedAt: Date(timeIntervalSince1970: bar.time)))
            }
        }
        fire(fired)
    }

    /// Bars from `start` to `end`: minutes for up to two days, five minutes beyond.
    private func bars(of instrument: Instrument, from start: TimeInterval, to end: TimeInterval) async -> [Candle]? {
        let interval: Timeframe = end - start <= 2 * 86_400 ? .m1 : .m5
        let count = Int(((end - start) / interval.seconds).rounded(.up)) + 2
        let provider = providers.provider(for: instrument.source)
        // Right after a wake-up the network may still be coming back.
        for delay in [0, 5, 20] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return nil }
            if let series = try? await provider.candles(symbol: instrument.symbol, interval: interval, count: count) {
                return series.candles
            }
        }
        return nil
    }

    private struct Firing {
        var alert: PriceAlert
        var price: Double
        /// When the level was crossed, for a crossing found in the bars after the fact.
        var crossedAt: Date?
    }

    private func fire(_ fired: [Firing]) {
        guard !fired.isEmpty else { return }
        var updated = alerts
        for firing in fired {
            guard let index = updated.firstIndex(where: { $0.id == firing.alert.id }), updated[index].isActive else { continue }
            let alert = updated[index]
            updated[index] = firing.crossedAt.map { alert.triggered(at: $0, price: alert.price) }
                ?? alert.triggered(at: Date(), price: firing.price)
            notifier.send(alert, price: firing.price, crossedAt: firing.crossedAt)
        }
        alerts = updated
    }

    /// Saves the last prices seen, at most once a minute unless forced (going to the background).
    func saveLastSeen(force: Bool = false) {
        let now = Date().timeIntervalSince1970
        guard force || now - lastSeenSaved >= 60, let data = try? JSONEncoder().encode(lastSeen) else { return }
        lastSeenSaved = now
        UserDefaults.standard.set(data, forKey: Self.lastSeenKey)
    }
}

/// A price and when it was seen.
struct Seen: Codable, Equatable {
    var price: Double
    var time: TimeInterval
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
    var note: String = ""

    init(instrument: Instrument, price: Double) {
        self.instrument = instrument
        self.price = price
    }

    init(editing alert: PriceAlert) {
        existingID = alert.id
        instrument = alert.instrument
        price = alert.price
        note = alert.note
    }
}
