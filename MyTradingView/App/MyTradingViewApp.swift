import SwiftUI
import TradingCore

@main
struct MyTradingViewApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(app.appearance.colorScheme)
                // mytradingview://chart?instrument=binance:SOLUSDT&timeframe=15m (ntfy notifications).
                .onOpenURL { app.open($0) }
        }
        .commands { ChartCommands(app: app) }
        #if os(iOS)
        .backgroundTask(.appRefresh(AppModel.backgroundRefreshID)) { [app] in
            await app.refreshInBackground()
        }
        #endif
        #if os(macOS)
        .defaultSize(width: 1320, height: 820)
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(app)
                .frame(width: 480)
                .preferredColorScheme(app.appearance.colorScheme)
        }
        #endif
    }
}

/// Menu bar on Mac, keyboard shortcuts on iPad / iPhone Duo with a keyboard.
struct ChartCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandMenu("Graphique") {
            Button("Rechercher un symbole…") { app.isSearchPresented = true }
                .keyboardShortcut("k")
            Button("Indicateurs…") { app.isIndicatorsPresented = true }
                .keyboardShortcut("i")
            Button("Placer une alerte") { app.chart.beginAlertPlacement() }
                .keyboardShortcut("a", modifiers: .option)
                .disabled(app.chart.instrument == nil)
            Button("Alertes…") { app.isAlertsPresented = true }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(app.chart.favoriteTimeframes.prefix(9).enumerated()), id: \.element) { index, timeframe in
                Button(timeframe.longLabel) { app.chart.setTimeframe(timeframe) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Button("Unités de temps…") { app.isTimeframesPresented = true }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("Ligne de tendance") { app.chart.selectTool(.trendLine) }
                .keyboardShortcut("t", modifiers: .option)
            Button("Niveau horizontal") { app.chart.selectTool(.horizontalLine) }
                .keyboardShortcut("h", modifiers: .option)
            Button("Retracement de Fibonacci") { app.chart.selectTool(.fibonacci) }
                .keyboardShortcut("f", modifiers: .option)
            Menu("Niveau de position") {
                TradeLevelButtons { app.chart.selectTool(.horizontalLine, level: $0) }
            }
            Button("Supprimer la sélection") {
                switch app.chart.selection {
                case .drawing(let id): app.chart.removeDrawing(id)
                case .alert(let id):
                    app.alerts.remove(id)
                    app.chart.selectedAlertID = nil
                case .positionLine, nil: break
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(app.chart.selectedDrawingID == nil && app.chart.selectedAlertID == nil)
            Divider()
            Button("Revenir aux dernières bougies") { app.chart.resetView() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Recharger") { app.chart.reload() }
                .keyboardShortcut("r")
        }
    }
}
