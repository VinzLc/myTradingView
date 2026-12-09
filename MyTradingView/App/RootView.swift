import SwiftUI

/// Adaptive layout:
/// - Mac, iPad, unfolded iPhone Duo (regular width): watchlist sidebar + chart side by side.
/// - iPhone, folded iPhone Duo (compact width): a stack — chart first, watchlist behind "back",
///   each over the whole screen.
/// Folding / unfolding switches between the two without losing state.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var isCompact: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(preferredCompactColumn: $app.compactColumn) {
            WatchlistView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            ChartScreen()
        }
        .environment(\.isCompactLayout, isCompact)
        #if os(iOS)
        // Narrow screens: the chart and the watchlist each take the whole screen (see ChartScreen
        // and WatchlistView).
        .statusBarHidden(isCompact)
        #endif
        .sheet(isPresented: $app.isSearchPresented) {
            SymbolSearchView()
                .environment(app)
        }
        .sheet(isPresented: $app.isIndicatorsPresented) {
            IndicatorsView()
                .environment(app)
        }
        .sheet(isPresented: $app.isAlertsPresented) {
            AlertsView()
                .environment(app)
        }
        .sheet(isPresented: $app.isSignalsPresented) {
            SignalsView()
                .environment(app)
        }
        .sheet(item: $app.presentedPlan) { request in
            NavigationStack {
                PlanView(instrumentID: request.instrumentID, timeframe: request.timeframe, signal: request.signal)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { app.presentedPlan = nil }
                        }
                    }
            }
            .environment(app)
            #if os(macOS)
            .frame(minWidth: 480, minHeight: 600)
            #endif
        }
        .sheet(item: $app.alertDraft) { draft in
            AlertEditorSheet(draft: draft)
                .environment(app)
        }
        .sheet(item: $app.trendAlertDraft) { draft in
            TrendAlertEditorSheet(draft: draft)
                .environment(app)
        }
        .sheet(isPresented: $app.isTimeframesPresented) {
            TimeframesView()
                .environment(app)
        }
        #if os(iOS)
        .sheet(isPresented: $app.isSettingsPresented) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("Réglages")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { app.isSettingsPresented = false }
                        }
                    }
            }
            .environment(app)
            .presentationDetents([.medium, .large])
        }
        #endif
        .task { app.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: app.setActive(true)
            case .background: app.setActive(false)
            default: break
            }
        }
    }
}
