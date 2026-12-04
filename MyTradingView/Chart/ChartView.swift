import SwiftUI
import TradingCore

/// Interactive price chart: Canvas rendering + legends + gestures + drawing controls.
struct ChartView: View {
    let model: ChartModel
    /// Alerts of the displayed symbol (active and fired), drawn as dashed levels.
    var alerts: [PriceAlert] = []
    /// Active Trend zone alerts of the displayed symbol and timeframe.
    var zoneAlerts: [TrendAlert] = []
    /// Sniper signals of the displayed symbol on this timeframe (markers and banner).
    var signals: [TradeSignal] = []
    /// Plan of the last signal while it runs, and how it ended if it did ("TP touché · +8 %").
    var plan: ChartPlan?
    var planResult: String?
    var onShowSignals: (() -> Void)?
    var onShowPlan: ((TradeSignal) -> Void)?
    var onCreateAlert: ((Double) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isCompactLayout) private var isCompact
    @State private var interaction = ChartInteraction()
    /// Area of the top-left legend, which chart labels avoid.
    @State private var legendFrame: CGRect = .zero

    var body: some View {
        GeometryReader { proxy in
            let theme = ChartTheme.forScheme(colorScheme).applying(model.candlePalette, scheme: colorScheme)
            let layout = model.layout(for: proxy.size, compact: isCompact)
            let input = model.renderInput(layout: layout, theme: theme, displayScale: displayScale,
                                          compact: isCompact, alerts: alerts, zoneAlerts: zoneAlerts,
                                          legendFrame: legendFrame, signals: signals, plan: plan)

            ZStack(alignment: .topLeading) {
                if model.showCountdown {
                    // Redrawn every second for the countdown under the last price.
                    TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { timeline in
                        let countdown = model.barCountdown(at: timeline.date)
                        Canvas(opaque: true) { context, _ in
                            var frame = input
                            frame.barCountdown = countdown
                            ChartRenderer(input: frame).draw(&context)
                        }
                    }
                } else {
                    Canvas(opaque: true) { context, _ in
                        ChartRenderer(input: input).draw(&context)
                    }
                }
                ChartLegendView(model: model, layout: layout, theme: theme) { legendFrame = $0 }
                statusOverlay(layout: layout, theme: theme)
                drawingOverlay(layout: layout)
                signalBanner(layout: layout)
            }
            .coordinateSpace(.named(ChartLegendView.coordinateSpace))
            .contentShape(Rectangle())
            .gesture(dragGesture(layout: layout))
            .simultaneousGesture(magnifyGesture)
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                // Two quick small drags (adjusting an axis) also make a double tap: not a reset.
                guard model.activeTool == nil, !model.isPlacingAlert, !interaction.movedRecently else { return }
                // On the price axis: back to auto-scale. Elsewhere: back to the default view.
                if ChartInteraction.isOnPriceAxis(value.location, layout: layout) {
                    model.resetPriceScale()
                } else {
                    model.resetView()
                }
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    model.crosshair = location
                    if model.isAwaitingSecondPoint {
                        model.updateDraftEnd(to: location, layout: layout)
                    }
                    if model.isPlacingAlert {
                        model.previewAlertPlacement(at: location, layout: layout)
                    }
                    #if os(macOS)
                    interaction.updateCursor(at: location, layout: layout)
                    #endif
                case .ended:
                    model.crosshair = nil
                    #if os(macOS)
                    interaction.updateCursor(at: nil, layout: layout)
                    #endif
                }
            }
            #if os(macOS)
            .background(ScrollWheelMonitor { event, location in
                interaction.scrolled(event, at: location, model: model, layout: layout)
            })
            #endif
            .onAppear { model.viewSize = proxy.size }
            .onChange(of: proxy.size) { _, size in model.viewSize = size }
        }
        .sensoryFeedback(.selection, trigger: model.crosshairActivations)
        .sensoryFeedback(.impact(weight: .light), trigger: model.drawings.count)
    }

    private func dragGesture(layout: ChartLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { interaction.dragChanged($0, model: model, layout: layout) }
            .onEnded { interaction.dragEnded($0, model: model) }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { interaction.magnifyChanged($0, model: model) }
            .onEnded { _ in interaction.magnifyEnded() }
    }

    /// "▲ LONG potentiel niveau 3" with its plan while it runs (or when one of the last two
    /// closed bars gave a signal): opens the plan.
    @ViewBuilder
    private func signalBanner(layout: ChartLayout) -> some View {
        let bars = model.candles
        if model.activeTool == nil, !model.isPlacingAlert, model.selection == nil, bars.count > 3, let signal = signals.last,
           plan != nil || signal.barTime >= bars[bars.count - 3].time {
            Button {
                if let onShowPlan, plan != nil { onShowPlan(signal) } else { onShowSignals?() }
            } label: {
                VStack(spacing: 3) {
                    SignalBadge(signal: signal)
                        .scaleEffect(1.15)
                    if let plan {
                        Text(planResult ?? "TP \(model.priceFormat.string(plan.target)) · \(PlanText.leverage(plan.leverage)) · voir le plan")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.6), in: Capsule())
                    }
                }
                .padding(6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(plan == nil ? "Voir les signaux" : "Voir le plan Jupiter")
            .position(x: layout.plotWidth / 2, y: layout.main.maxY - (plan == nil ? 22 : 32))
        }
    }

    @ViewBuilder
    private func drawingOverlay(layout: ChartLayout) -> some View {
        // Centered on the whole chart (the bar is ~320 pt wide, as wide as an iPhone's plot area),
        // above the "back to latest" button that sits in the bottom-right corner.
        let anchor = CGPoint(x: layout.size.width / 2, y: max(layout.main.maxY - 80, 60))
        if let tool = model.activeTool {
            DrawingHintBanner(model: model, tool: tool)
                .frame(maxWidth: max(0, layout.size.width - 24))
                .fixedSize(horizontal: false, vertical: true)
                .position(anchor)
        } else if model.isPlacingAlert {
            AlertPlacementBanner(model: model)
                .frame(maxWidth: max(0, layout.size.width - 24))
                .fixedSize(horizontal: false, vertical: true)
                .position(anchor)
        } else if let drawing = model.selectedDrawing {
            DrawingSelectionBar(model: model, drawing: drawing, onCreateAlert: onCreateAlert)
                .fixedSize()
                .position(anchor)
        } else if let alert = model.selectedAlert {
            AlertSelectionBar(model: model, alert: alert)
                .fixedSize()
                .position(anchor)
        } else if let line = model.selectedPositionLineValue {
            PositionLineBar(line: line, priceFormat: model.priceFormat, onCreateAlert: onCreateAlert)
                .fixedSize()
                .position(anchor)
        }
    }

    @ViewBuilder
    private func statusOverlay(layout: ChartLayout, theme: ChartTheme) -> some View {
        switch model.phase {
        case .idle:
            ContentUnavailableView(
                "Aucun symbole",
                systemImage: "chart.xyaxis.line",
                description: Text("Choisis un symbole dans la watchlist ou utilise la recherche.")
            )
            .frame(width: layout.size.width, height: layout.size.height)
        case .loading:
            ProgressView()
                .frame(width: layout.size.width, height: layout.size.height)
        case .failed(let message):
            ContentUnavailableView {
                Label("Chargement impossible", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Réessayer") { model.reload() }
            }
            .frame(width: layout.size.width, height: layout.size.height)
        case .ready:
            if model.isLoadingHistory {
                ProgressView()
                    .controlSize(.small)
                    .position(x: 22, y: layout.main.midY)
            }
            if !model.isShowingLatest {
                Button {
                    model.scrollToLatest()
                } label: {
                    Image(systemName: "chevron.right.2")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(theme.text)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .floatingBackground(in: Circle())
                .help("Revenir aux dernières bougies")
                .position(x: layout.plotWidth - 28, y: layout.main.maxY - 26)
            }
            // Auto-scale switch, in the corner below the price axis (TradingView's "A"): filled
            // while the prices scale themselves, outlined once set by hand.
            let isAuto = model.isAutoScale
            Button {
                model.toggleAutoScale(layout: layout)
            } label: {
                Text("AUTO")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isAuto ? Color.white : theme.secondaryText)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(isAuto ? Color.accentColor : Color.clear, in: Capsule())
                    .overlay {
                        if !isAuto { Capsule().stroke(theme.secondaryText.opacity(0.6), lineWidth: 1) }
                    }
                    .frame(width: layout.priceAxisWidth, height: max(layout.timeAxisHeight, 24))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isAuto ? "Échelle des prix automatique : toucher pour la figer"
                         : "Échelle des prix réglée à la main : toucher pour revenir en automatique (ou double-clic sur l'axe des prix)")
            .position(x: layout.plotWidth + layout.priceAxisWidth / 2,
                      y: layout.plotBottom + layout.timeAxisHeight / 2)
        }
    }
}
