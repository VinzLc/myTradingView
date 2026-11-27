import Foundation
import TradingCore

/// Trend zone alerts: one live feed per watched instrument / timeframe, bands
/// recomputed on every update, notification when the watched color is touched.
extension AlertCenter {
    static func feedKey(_ instrument: Instrument, _ timeframe: Timeframe) -> String {
        "\(instrument.id)|\(timeframe.label)"
    }

    func trendAlert(_ id: UUID) -> TrendAlert? {
        trendAlerts.first { $0.id == id }
    }

    func activeTrendAlerts(for instrumentID: Instrument.ID?, timeframe: Timeframe) -> [TrendAlert] {
        guard let instrumentID else { return [] }
        return trendAlerts.filter { $0.isActive && $0.instrument.id == instrumentID && $0.timeframe == timeframe }
    }

    // MARK: Editing

    func saveTrendAlert(_ draft: TrendAlertDraft) {
        if let id = draft.existingID, let index = trendAlerts.firstIndex(where: { $0.id == id }) {
            var alert = trendAlerts[index]
            alert.timeframe = draft.timeframe
            alert.level = draft.level
            alert.settings = draft.settings
            alert.frequency = draft.frequency
            alert.note = draft.note
            alert.isActive = true
            trendStates[id] = nil
            trendAlerts[index] = alert
        } else {
            trendAlerts.append(TrendAlert(instrument: draft.instrument, timeframe: draft.timeframe, level: draft.level,
                                          settings: draft.settings, frequency: draft.frequency, note: draft.note))
        }
        notifier.requestAuthorizationIfNeeded()
    }

    func removeTrendAlert(_ id: UUID) {
        trendAlerts.removeAll { $0.id == id }
        trendStates[id] = nil
    }

    func rearmTrendAlert(_ id: UUID) {
        guard let index = trendAlerts.firstIndex(where: { $0.id == id }) else { return }
        trendStates[id] = nil
        trendAlerts[index].isActive = true
    }

    /// Re-reads the saved alerts (after an iCloud update).
    func reloadTrendAlerts() {
        guard let saved = Persistence.load([TrendAlert].self, forKey: Self.trendStorageKey), saved != trendAlerts else { return }
        trendAlerts = saved
    }

    // MARK: Feeds

    func setFeedsActive(_ active: Bool) {
        guard active != feedsActive else { return }
        feedsActive = active
        refreshFeeds()
    }

    /// Starts the feeds needed by active alerts and stops the others.
    func refreshFeeds() {
        let needed = Dictionary(grouping: trendAlerts.filter(\.isActive)) { Self.feedKey($0.instrument, $0.timeframe) }
        for (key, feed) in feeds where !feedsActive || needed[key] == nil {
            feed.stop()
            feeds[key] = nil
        }
        guard feedsActive else { return }
        for (key, alerts) in needed where feeds[key] == nil {
            guard let first = alerts.first else { continue }
            let warmUp = alerts.map(\.settings.warmUpBars).max() ?? 50
            let feed = CandleFeed(instrument: first.instrument, timeframe: first.timeframe,
                                  provider: providers.provider(for: first.instrument.source), bars: warmUp * 3 + 60)
            feed.onUpdate = { [weak self] candles in
                self?.evaluateZones(key: key, candles: candles)
            }
            feeds[key] = feed
            feed.start()
        }
    }

    /// Checks every alert of a feed against its latest bar.
    func evaluateZones(key: String, candles: [Candle]) {
        guard let bar = candles.last else { return }
        var updated = trendAlerts
        var fired: [(alert: TrendAlert, band: Double)] = []
        var bandsBySettings: [TrendSettings: (mean: Double, unit: Double)] = [:]
        for (index, alert) in updated.enumerated()
        where alert.isActive && Self.feedKey(alert.instrument, alert.timeframe) == key {
            let bands: (mean: Double, unit: Double)
            if let cached = bandsBySettings[alert.settings] {
                bands = cached
            } else {
                let series = alert.settings.bands(candles)
                bands = (series.mean.last ?? .nan, series.unit.last ?? .nan)
                bandsBySettings[alert.settings] = bands
            }
            var state = trendStates[alert.id] ?? TrendAlertState()
            if alert.evaluate(bar: bar, mean: bands.mean, unit: bands.unit, state: &state) {
                let band = alert.band(mean: bands.mean, unit: bands.unit)
                updated[index].lastTriggeredAt = Date()
                updated[index].lastTriggeredPrice = band
                if alert.frequency == .once { updated[index].isActive = false }
                fired.append((alert, band))
            }
            trendStates[alert.id] = state
        }
        if let bands = bandsBySettings.values.first, bands.mean.isFinite {
            let snapshot = ZoneSnapshot(bar: bar, mean: bands.mean, unit: bands.unit)
            if zoneSnapshots[key] != snapshot { zoneSnapshots[key] = snapshot }
        }
        guard !fired.isEmpty else { return }
        trendAlerts = updated
        for (alert, band) in fired {
            notifier.send(alert, band: band, price: bar.close)
        }
    }
}

/// Values edited in the Trend zone alert form.
struct TrendAlertDraft: Identifiable {
    let id = UUID()
    var existingID: UUID?
    var instrument: Instrument
    var timeframe: Timeframe
    var level = 2
    var settings: TrendSettings
    var frequency: TrendAlert.Frequency = .once
    var note = ""

    init(instrument: Instrument, timeframe: Timeframe, settings: TrendSettings) {
        self.instrument = instrument
        self.timeframe = timeframe
        self.settings = settings
    }

    init(editing alert: TrendAlert) {
        existingID = alert.id
        instrument = alert.instrument
        timeframe = alert.timeframe
        level = alert.level
        settings = alert.settings
        frequency = alert.frequency
        note = alert.note
    }
}
