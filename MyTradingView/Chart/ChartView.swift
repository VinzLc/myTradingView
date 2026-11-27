import SwiftUI
import TradingCore

/// Interactive price chart: Canvas rendering + legends + gestures.
struct ChartView: View {
    let model: ChartModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isCompactLayout) private var isCompact
    @State private var interaction = ChartInteraction()

    var body: some View {
        GeometryReader { proxy in
            let theme = ChartTheme.forScheme(colorScheme)
            let layout = model.layout(for: proxy.size, compact: isCompact)
            let input = model.renderInput(layout: layout, theme: theme, displayScale: displayScale, compact: isCompact)

            ZStack(alignment: .topLeading) {
                Canvas(opaque: true) { context, _ in
                    ChartRenderer(input: input).draw(&context)
                }
                ChartLegendView(model: model, layout: layout, theme: theme)
                statusOverlay(layout: layout, theme: theme)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(magnifyGesture)
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.resetView() })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): model.crosshair = location
                case .ended: model.crosshair = nil
                }
            }
            #if os(macOS)
            .background(ScrollWheelMonitor { event, location in
                interaction.scrolled(event, at: location, model: model)
            })
            #endif
            .onAppear { model.viewSize = proxy.size }
            .onChange(of: proxy.size) { _, size in model.viewSize = size }
        }
        .sensoryFeedback(.selection, trigger: model.crosshairActivations)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { interaction.dragChanged($0, model: model) }
            .onEnded { interaction.dragEnded($0, model: model) }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { interaction.magnifyChanged($0, model: model) }
            .onEnded { _ in interaction.magnifyEnded() }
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
        }
    }
}
