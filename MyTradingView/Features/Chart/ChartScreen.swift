import SwiftUI
import TradingCore

/// Detail column: the chart with its toolbar. The toolbar sits on top on wide
/// layouts (Mac, iPad, unfolded iPhone Duo) and at the bottom — within thumb
/// reach — on narrow ones (iPhone, folded iPhone Duo).
struct ChartScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.isCompactLayout) private var isCompact
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.verticalBarEdge) private var verticalBarEdge
    #endif

    var body: some View {
        let chart = app.chart
        let running = app.signals.runningPlan(for: chart.instrument, timeframe: chart.timeframe)
        VStack(spacing: 0) {
            if !isCompact {
                ChartToolbar(compact: false)
                Divider()
            }
            ChartView(model: chart,
                      alerts: app.alerts.alerts(for: chart.instrument?.id),
                      zoneAlerts: app.alerts.activeTrendAlerts(for: chart.instrument?.id, timeframe: chart.timeframe),
                      signals: app.signals.signals(for: chart.instrument, timeframe: chart.timeframe),
                      plan: running.map { chartPlan($0, timeframe: chart.timeframe) },
                      planResult: running?.outcome.map(PlanText.result),
                      onShowSignals: { app.isSignalsPresented = true },
                      onShowPlan: { app.showPlan(of: $0) }) { price in
                app.placeAlert(at: price)
            }
            if isCompact {
                Divider()
                ChartToolbar(compact: true)
            }
        }
        .background(ChartTheme.forScheme(colorScheme).background)
        .navigationTitle(chart.instrument?.displaySymbol ?? "Graphique")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // Narrow screens (iPhone, folded iPhone Duo): the chart takes the whole screen.
        // The navigation bar is hidden — on the Duo's outer screen iOS would otherwise put
        // its buttons, with the clock, in a vertical bar along the right edge — and the
        // bottom toolbar and the legend's symbol take over its role. (The status bar is
        // hidden by RootView: only the root view controller can hide it.)
        .toolbar(isCompact ? .hidden : .automatic, for: .navigationBar)
        .persistentSystemOverlays(isCompact ? .hidden : .automatic)
        // With nothing left in it, the vertical bar's reserved column goes to the chart.
        .ignoresSafeArea(.container, edges: isCompact ? verticalBarEdge.edges : [])
        #endif
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .principal) {
                Button {
                    app.isSearchPresented = true
                } label: {
                    HStack(spacing: 4) {
                        Text(chart.instrument?.displaySymbol ?? "Symbole").font(.headline)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            #endif
            if let instrument = chart.instrument {
                ToolbarItem(placement: .primaryAction) {
                    let inWatchlist = app.watchlist.contains(instrument)
                    Button {
                        app.watchlist.toggle(instrument)
                    } label: {
                        Label(inWatchlist ? "Retirer de la watchlist" : "Ajouter à la watchlist",
                              systemImage: inWatchlist ? "star.fill" : "star")
                    }
                    .help(inWatchlist ? "Retirer de la watchlist" : "Ajouter à la watchlist")
                }
            }
        }
    }

    private func chartPlan(_ running: SignalCenter.RunningPlan, timeframe: Timeframe) -> ChartPlan {
        ChartPlan(isLong: running.signal.side == .long, entry: running.signal.price, target: running.targetPrice,
                  liquidation: running.liquidationPrice, start: running.signal.barTime + timeframe.seconds,
                  end: running.signal.barTime + Double(SignalCenter.followedBars + 1) * timeframe.seconds,
                  leverage: running.leverage)
    }
}

struct ChartToolbar: View {
    @Environment(AppModel.self) private var app
    let compact: Bool

    var body: some View {
        @Bindable var chart = app.chart
        @Bindable var liquidity = app.chart.liquidity
        HStack(spacing: 6) {
            #if os(iOS)
            // Full-screen chart on narrow screens: the way back to the watchlist.
            if compact {
                Button {
                    app.showWatchlist()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Watchlist")
                separator
            }
            #endif
            // On iOS the symbol (navigation bar title, or the legend in full screen) opens the search.
            #if os(macOS)
            Button {
                app.isSearchPresented = true
            } label: {
                Label(chart.instrument?.displaySymbol ?? "Symbole", systemImage: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Rechercher un symbole (⌘K)")
            separator
            #endif

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(toolbarTimeframes(chart)) { timeframe in
                            Button(timeframe.label) { chart.setTimeframe(timeframe) }
                                .buttonStyle(ChipButtonStyle(isSelected: timeframe == chart.timeframe, compact: compact))
                                .help(timeframe.longLabel)
                                .id(timeframe)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear { proxy.scrollTo(chart.timeframe, anchor: .center) }
                .onChange(of: chart.timeframe) { _, timeframe in
                    withAnimation { proxy.scrollTo(timeframe, anchor: .center) }
                }
            }

            Button {
                app.isTimeframesPresented = true
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Unités de temps personnalisées (12m, 184m, 15D…)")

            separator

            Menu {
                if chart.isRatio {
                    Text("Une paire s'affiche en ligne")
                }
                Picker("Type de graphique", selection: $chart.style) {
                    ForEach(ChartStyle.allCases) { style in
                        Label(style.title, systemImage: style.systemImage).tag(style)
                    }
                }
                .pickerStyle(.inline)
                .disabled(chart.isRatio)
                Divider()
                Toggle("Volume", isOn: $chart.showVolume)
                Toggle("Compte à rebours de la bougie", isOn: $chart.showCountdown)
                Divider()
                Toggle("Heatmap de liquidations", isOn: $liquidity.isEnabled)
                if liquidity.isEnabled {
                    Toggle("Profil des liquidations", isOn: $liquidity.showProfile)
                    Picker("Période d'analyse", selection: $liquidity.window) {
                        ForEach(LiquidityStore.Window.allCases) { window in
                            Text(window.title).tag(window)
                        }
                    }
                }
            } label: {
                Image(systemName: chart.displayedStyle.systemImage)
                    .font(.system(size: 14))
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Type de graphique")

            Menu {
                ForEach(DrawingKind.allCases) { kind in
                    Button {
                        chart.selectTool(kind)
                    } label: {
                        Label(kind.title, systemImage: kind.systemImage)
                    }
                }
                Menu {
                    TradeLevelButtons { chart.selectTool(.horizontalLine, level: $0) }
                } label: {
                    Label("Niveau de position", systemImage: "chart.line.text.clipboard")
                }
                Divider()
                Toggle("Aimant (s'accroche aux OHLC)", isOn: $chart.magnetEnabled)
                if !chart.drawings.isEmpty {
                    Divider()
                    Button("Supprimer tous les dessins", systemImage: "trash", role: .destructive) {
                        chart.removeAllDrawings()
                    }
                }
            } label: {
                Image(systemName: chart.toolLevel?.systemImage ?? chart.activeTool?.systemImage ?? "pencil.and.outline")
                    .font(.system(size: 14))
                    .foregroundStyle(chart.activeTool == nil ? Color.primary : Color.accentColor)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Outils de dessin")

            Button {
                app.isSignalsPresented = true
            } label: {
                let hasSignal = !app.signals.signals(for: chart.instrument, timeframe: chart.timeframe).isEmpty
                Image(systemName: "scope")
                    .font(.system(size: 14))
                    .foregroundStyle(hasSignal ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Signaux BTC · SOL · JUP")

            // A touch arms the bell (the next touch on the chart places an alert); held, its menu
            // offers the list of alerts.
            Menu {
                Button("Placer une alerte", systemImage: "bell.badge.plus") { chart.beginAlertPlacement() }
                Button("Toutes les alertes…", systemImage: "list.bullet") { app.isAlertsPresented = true }
            } label: {
                let hasAlerts = !app.alerts.activeAlerts(for: chart.instrument?.id).isEmpty
                Image(systemName: chart.isPlacingAlert ? "bell.fill" : hasAlerts ? "bell.badge" : "bell")
                    .font(.system(size: 14))
                    .foregroundStyle(chart.isPlacingAlert ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            } primaryAction: {
                if chart.isPlacingAlert { chart.cancelAlertPlacement() } else { chart.beginAlertPlacement() }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(chart.instrument == nil)
            .help("Placer une alerte sur le graphique (⌥A) ; maintenir pour la liste des alertes")

            Button {
                app.isIndicatorsPresented = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "function")
                    #if os(macOS)
                    Text("Indicateurs")
                    #endif
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 6)
                .frame(minWidth: 32, minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Indicateurs (⌘I)")
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 48 : 40)
        .background(.bar)
    }

    private var separator: some View {
        Divider().frame(height: 20)
    }

    /// Favorites, plus the displayed timeframe when it is a one-off custom one.
    private func toolbarTimeframes(_ chart: ChartModel) -> [Timeframe] {
        chart.favoriteTimeframes.contains(chart.timeframe)
            ? chart.favoriteTimeframes
            : [chart.timeframe] + chart.favoriteTimeframes
    }
}

struct ChipButtonStyle: ButtonStyle {
    var isSelected: Bool
    var compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: isSelected ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 8)
            .frame(minWidth: compact ? 38 : 34, minHeight: compact ? 34 : 28)
            .background(
                Capsule().fill(isSelected ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
            )
            .contentShape(Capsule())
    }
}
