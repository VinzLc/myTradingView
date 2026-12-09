import SwiftUI
import TradingCore
#if os(iOS)
import BackgroundTasks
#else
import AppKit
#endif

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
    /// iCloud key-value sync: needs the paid Apple Developer Program.
    let cloud = CloudSync()
    /// Sync through an iCloud Drive folder: works with a free account.
    let folderSync = FolderSync()
    /// Sniper signals on BTC, SOL and JUP.
    let signals: SignalCenter
    /// The trend portfolio on BTC, ETH and SOL.
    let allocation: AllocationCenter
    /// The user's Solana wallet, read only.
    let wallet: WalletStore
    /// The Mac's notifications pushed to the iPhone through ntfy.
    let relay = NtfyRelay()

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
    var isSignalsPresented = false
    /// Plan of a signal opened from the chart.
    var presentedPlan: PlanRequest?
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
        signals = SignalCenter(providers: providers, notifier: alerts.notifier)
        allocation = AllocationCenter(providers: providers, notifier: alerts.notifier)
        wallet = WalletStore(notifier: alerts.notifier)
        appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "app.appearance") ?? "") ?? .dark
        compactColumn = .detail
        selection = (chart.instrument ?? watchlist.items.first)?.id
        alerts.notifier.relay = relay
        alerts.notifier.onOpenInstrument = { [weak self] id, timeframe in
            self?.openInstrument(withID: id, timeframe: timeframe)
        }
        allocation.walletValue = { [weak self] in self?.wallet.portfolioValue }
        // Real Jupiter positions on their chart, and the last one closed.
        chart.livePositionSource = { [weak self] instrument in self?.wallet.positions(on: instrument) ?? [] }
        chart.lastClosedSource = { [weak self] instrument in self?.wallet.lastClosed(on: instrument) }
        // The displayed stock's (or pair's) quote, for its pre- / post-market price in the legend.
        chart.quoteSource = { [weak self] instrument in self?.quotes.quotes[instrument.id] }
        chart.onShowInstrument = { [weak self] instrument in
            self?.quotes.subscribe("chart", to: instrument.usesYahoo ? [instrument] : [])
        }
        // Price alerts selected and dragged on the chart.
        chart.alertSource = { [weak self] in
            guard let self else { return [] }
            return alerts.alerts(for: chart.instrument?.id)
        }
        chart.onMoveAlert = { [weak self] id, price in self?.alerts.move(id, to: price) }
        chart.onRemoveAlert = { [weak self] id in self?.alerts.remove(id) }
        chart.onRearmAlert = { [weak self] id in self?.alerts.rearm(id) }
        chart.onPlaceAlert = { [weak self] price in
            guard let self, let instrument = chart.instrument else { return nil }
            return alerts.add(instrument, price: price)
        }
        chart.onEditAlert = { [weak self] id in
            guard let self, let alert = alerts.alert(id) else { return }
            alertDraft = AlertDraft(editing: alert)
        }
        signals.trendSettings = { [weak self] in
            self?.chart.indicators.first { $0.kind == .trend }.map(TrendSettings.init) ?? TrendSettings()
        }
        // Data shared between the user's devices, and how to reload it after a change elsewhere.
        let synced: [(String, () -> Void)] = [
            (WatchlistStore.storageKey, { [weak self] in self?.watchlist.reload() }),
            (ChartModel.indicatorsStorageKey, { [weak self] in self?.chart.reloadIndicators() }),
            (ChartModel.timeframesStorageKey, { [weak self] in self?.chart.reloadFavorites() }),
            (DrawingStore.storageKey, { [weak self] in self?.chart.reloadDrawings() }),
            (AlertCenter.storageKey, { [weak self] in self?.alerts.reload() }),
            (AlertCenter.trendStorageKey, { [weak self] in self?.alerts.reloadTrendAlerts() }),
            (WalletStore.storageKey, { [weak self] in self?.wallet.reload() }),
            (NtfyRelay.storageKey, { [weak self] in self?.relay.reload() }),
        ]
        for (key, reload) in synced {
            cloud.register(key, reload: reload)
            folderSync.register(key, reload: reload)
        }
    }

    /// Starts network activity once the UI is on screen.
    func start() {
        guard !started else { return }
        started = true
        cloud.start()
        folderSync.start()
        if let instrument = chart.instrument ?? watchlist.items.first {
            chart.show(instrument)
        } else {
            compactColumn = .sidebar
        }
        quotes.setActive(true)
        alerts.setFeedsActive(true)
        signals.start()
        allocation.start()
        wallet.start()
        #if os(macOS)
        // Sockets rarely survive a sleep: reopen the quote streams on wake-up; the alerts then
        // read the bars of the night for any level crossed meanwhile.
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quotes.reconnect() }
        }
        #endif
    }

    func setActive(_ active: Bool) {
        chart.setActive(active)
        folderSync.setActive(active)
        signals.setActive(active)
        allocation.setActive(active)
        wallet.setActive(active)
        if !active { alerts.saveLastSeen(force: true) }
        #if os(iOS)
        if !active { scheduleBackgroundRefresh() }
        // iOS suspends background apps anyway. On Mac, quotes and zone feeds keep
        // flowing so that alerts are still checked while the window is hidden or closed.
        quotes.setActive(active)
        alerts.setFeedsActive(active)
        #endif
    }

    #if os(iOS)
    static let backgroundRefreshID = "com.vinz.MyTradingView.refresh"

    /// Asks iOS to wake the app in a while to check the alerts and the perps. iOS decides when,
    /// if at all: more often for an app used every day, rarely in low power mode.
    func scheduleBackgroundRefresh() {
        guard alerts.alerts.contains(where: \.isActive) || wallet.isValid else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Background wake-up: levels crossed since the app was last seen, a perp near liquidation.
    func refreshInBackground() async {
        scheduleBackgroundRefresh()
        async let alertsChecked: Void = alerts.catchUpAll()
        async let walletChecked: Void = wallet.refresh()
        _ = await (alertsChecked, walletChecked)
    }
    #endif

    // MARK: Alerts

    func makeAlertDraft(price: Double?) -> AlertDraft? {
        guard let instrument = chart.instrument else { return nil }
        let current = alerts.currentPrice(of: instrument) ?? chart.rawCandles.last?.close
        return AlertDraft(instrument: instrument, price: price ?? current ?? 0)
    }

    /// An alert on the displayed symbol at `price` (a level's, a Fibonacci ratio's, a Jupiter
    /// line's), created at once and selected on the chart: no form to fill.
    func placeAlert(at price: Double) {
        guard let instrument = chart.instrument, price > 0 else { return }
        chart.selectedAlertID = alerts.add(instrument, price: price)
    }

    /// Shows the Jupiter plan of a signal of the displayed chart.
    func showPlan(of signal: TradeSignal) {
        guard let instrument = chart.instrument else { return }
        presentedPlan = PlanRequest(instrumentID: instrument.id, timeframe: chart.timeframe, signal: signal)
    }

    func openInstrument(withID id: Instrument.ID, timeframe: Timeframe? = nil) {
        let known = watchlist.instrument(withID: id)
            ?? SignalCenter.instruments.first { $0.id == id }
            ?? AllocationCenter.instruments.first { $0.id == id }
            ?? alerts.alerts.first { $0.instrument.id == id }?.instrument
            ?? alerts.trendAlerts.first { $0.instrument.id == id }?.instrument
        guard let known else { return }
        open(known)
        if let timeframe { chart.setTimeframe(timeframe) }
    }

    /// A link of the app (`mytradingview://chart?instrument=…&timeframe=…`, from an ntfy
    /// notification): opens that chart.
    func open(_ url: URL) {
        guard url.scheme == "mytradingview", url.host == "chart",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "instrument" })?.value else { return }
        openInstrument(withID: id, timeframe: items.first { $0.name == "timeframe" }?.value.flatMap(Timeframe.init(label:)))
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

/// A signal whose plan is presented.
struct PlanRequest: Identifiable, Hashable {
    var instrumentID: Instrument.ID
    var timeframe: Timeframe
    var signal: TradeSignal

    var id: String { "\(instrumentID)|\(timeframe.label)|\(signal.side.rawValue)|\(Int(signal.barTime))" }
}
