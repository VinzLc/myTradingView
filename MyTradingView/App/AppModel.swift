import SwiftUI
import TradingCore

enum Appearance: String, CaseIterable, Identifiable {
    case system, dark, light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Système"
        case .dark: "Sombre"
        case .light: "Clair"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

/// Root state shared by every window / scene.
@MainActor
@Observable
final class AppModel {
    let quotes: QuoteHub
    let watchlist: WatchlistStore
    let alerts: AlertCenter
    let chart: ChartModel
    let search: SymbolSearchModel
    let cloud = CloudSync()

    /// Watchlist row selected in the sidebar.
    var selection: Instrument.ID? {
        didSet {
            guard selection != oldValue, let selection, let instrument = watchlist.instrument(withID: selection) else { return }
            chart.show(instrument)
        }
    }
    /// Column shown when the split view is collapsed (iPhone, folded iPhone Duo).
    var compactColumn: NavigationSplitViewColumn
    var isSearchPresented = false
    var isIndicatorsPresented = false
    var isSettingsPresented = false
    var isAlertsPresented = false
    var isTimeframesPresented = false
    /// Alert being created from the chart (presented as a sheet).
    var alertDraft: AlertDraft?
    /// Trend zone alert being created from the chart (presented as a sheet).
    var trendAlertDraft: TrendAlertDraft?
    var indicatorToEdit: UUID?
    var appearance: Appearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "app.appearance") }
    }

    @ObservationIgnored private var started = false

    init(providers: ProviderRegistry = ProviderRegistry()) {
        let hub = QuoteHub(providers: providers)
        quotes = hub
        watchlist = WatchlistStore(hub: hub)
        alerts = AlertCenter(hub: hub, providers: providers)
        chart = ChartModel(providers: providers)
        search = SymbolSearchModel(providers: providers)
        appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "app.appearance") ?? "") ?? .dark
        compactColumn = .detail
        selection = (chart.instrument ?? watchlist.items.first)?.id
        alerts.notifier.onOpenInstrument = { [weak self] id, timeframe in
            self?.openInstrument(withID: id, timeframe: timeframe)
        }
        cloud.register(WatchlistStore.storageKey) { [weak self] in self?.watchlist.reload() }
        cloud.register(ChartModel.indicatorsStorageKey) { [weak self] in self?.chart.reloadIndicators() }
        cloud.register(ChartModel.timeframesStorageKey) { [weak self] in self?.chart.reloadFavorites() }
        cloud.register(DrawingStore.storageKey) { [weak self] in self?.chart.reloadDrawings() }
        cloud.register(AlertCenter.storageKey) { [weak self] in self?.alerts.reload() }
        cloud.register(AlertCenter.trendStorageKey) { [weak self] in self?.alerts.reloadTrendAlerts() }
    }

    /// Starts network activity once the UI is on screen.
    func start() {
        guard !started else { return }
        started = true
        cloud.start()
        if let instrument = chart.instrument ?? watchlist.items.first {
            chart.show(instrument)
        } else {
            compactColumn = .sidebar
        }
        quotes.setActive(true)
        alerts.setFeedsActive(true)
    }

    func setActive(_ active: Bool) {
        chart.setActive(active)
        #if os(iOS)
        // iOS suspends background apps anyway. On Mac, quotes and zone feeds keep
        // flowing so that alerts are still checked while the window is hidden or closed.
        quotes.setActive(active)
        alerts.setFeedsActive(active)
        #endif
    }

    // MARK: Alerts

    func makeAlertDraft(price: Double?) -> AlertDraft? {
        guard let instrument = chart.instrument else { return nil }
        let current = alerts.currentPrice(of: instrument) ?? chart.rawCandles.last?.close
        return AlertDraft(instrument: instrument, price: price ?? current ?? 0, currentPrice: current)
    }

    /// Opens the alert form for the displayed symbol, pre-filled with `price` (or the last price).
    func newAlert(price: Double? = nil) {
        alertDraft = makeAlertDraft(price: price)
    }

    func openInstrument(withID id: Instrument.ID, timeframe: Timeframe? = nil) {
        let known = watchlist.instrument(withID: id)
            ?? alerts.alerts.first { $0.instrument.id == id }?.instrument
            ?? alerts.trendAlerts.first { $0.instrument.id == id }?.instrument
        guard let known else { return }
        open(known)
        if let timeframe { chart.setTimeframe(timeframe) }
    }

    /// Trend zone alert form for the displayed symbol and timeframe, with the chart's Trend settings.
    func makeTrendAlertDraft(settings: TrendSettings? = nil) -> TrendAlertDraft? {
        guard let instrument = chart.instrument else { return nil }
        let chartSettings = chart.indicators.first { $0.kind == .trend }.map(TrendSettings.init)
        return TrendAlertDraft(instrument: instrument, timeframe: chart.timeframe,
                               settings: settings ?? chartSettings ?? TrendSettings())
    }

    func newTrendAlert(settings: TrendSettings? = nil) {
        trendAlertDraft = makeTrendAlertDraft(settings: settings)
    }

    func open(_ instrument: Instrument) {
        chart.show(instrument)
        selection = watchlist.contains(instrument) ? instrument.id : nil
        compactColumn = .detail
    }

    /// Back to the watchlist from the full-screen chart (narrow screens). Clears the
    /// selection like the system back button does, so that the same row opens again.
    func showWatchlist() {
        selection = nil
        compactColumn = .sidebar
    }

    func editIndicator(_ id: UUID) {
        indicatorToEdit = id
        isIndicatorsPresented = true
    }
}
