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
    let watchlist: WatchlistStore
    let chart: ChartModel
    let search: SymbolSearchModel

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
    var indicatorToEdit: UUID?
    var appearance: Appearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "app.appearance") }
    }

    @ObservationIgnored private var started = false

    init(providers: ProviderRegistry = ProviderRegistry()) {
        watchlist = WatchlistStore(providers: providers)
        chart = ChartModel(providers: providers)
        search = SymbolSearchModel(providers: providers)
        appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "app.appearance") ?? "") ?? .dark
        compactColumn = .detail
        selection = (chart.instrument ?? watchlist.items.first)?.id
    }

    /// Starts network activity once the UI is on screen.
    func start() {
        guard !started else { return }
        started = true
        if let instrument = chart.instrument ?? watchlist.items.first {
            chart.show(instrument)
        } else {
            compactColumn = .sidebar
        }
        watchlist.setActive(true)
    }

    func setActive(_ active: Bool) {
        chart.setActive(active)
        watchlist.setActive(active)
    }

    func open(_ instrument: Instrument) {
        chart.show(instrument)
        selection = watchlist.contains(instrument) ? instrument.id : nil
        compactColumn = .detail
    }

    func editIndicator(_ id: UUID) {
        indicatorToEdit = id
        isIndicatorsPresented = true
    }
}
