import SwiftUI
import TradingCore

struct WatchlistView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        List(selection: $app.selection) {
            ForEach(app.watchlist.items) { instrument in
                WatchlistRow(instrument: instrument, quote: app.watchlist.quotes[instrument.id])
                    .tag(instrument.id)
                    .contextMenu {
                        Button("Ouvrir le graphique", systemImage: "chart.xyaxis.line") { app.open(instrument) }
                        Button("Retirer de la watchlist", systemImage: "star.slash", role: .destructive) {
                            app.watchlist.remove(instrument)
                        }
                    }
            }
            .onDelete { app.watchlist.remove(atOffsets: $0) }
            .onMove { app.watchlist.move(fromOffsets: $0, toOffset: $1) }
        }
        .navigationTitle("Watchlist")
        .overlay {
            if app.watchlist.items.isEmpty {
                ContentUnavailableView {
                    Label("Watchlist vide", systemImage: "star")
                } description: {
                    Text("Ajoute des actions, indices ou cryptos depuis la recherche.")
                } actions: {
                    Button("Rechercher un symbole") { app.isSearchPresented = true }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.isSearchPresented = true
                } label: {
                    Label("Ajouter un symbole", systemImage: "plus")
                }
                .help("Ajouter un symbole (⌘K)")
            }
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    app.isSettingsPresented = true
                } label: {
                    Label("Réglages", systemImage: "gearshape")
                }
            }
            #endif
        }
    }
}

struct WatchlistRow: View {
    let instrument: Instrument
    let quote: Quote?

    var body: some View {
        HStack(spacing: 8) {
            AssetIcon(instrument: instrument)
            VStack(alignment: .leading, spacing: 1) {
                Text(instrument.displaySymbol)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(instrument.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            // Fixed size: in a narrow sidebar the name truncates, never the price.
            VStack(alignment: .trailing, spacing: 3) {
                if let quote {
                    Text(PriceFormat.infer(fromPrice: quote.price, assetClass: instrument.assetClass).string(quote.price))
                        .font(.subheadline.monospacedDigit())
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(.default, value: quote.price)
                    ChangeBadge(percent: quote.changePercent)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

struct ChangeBadge: View {
    let percent: Double?

    var body: some View {
        let value = percent ?? 0
        let color: Color = value > 0 ? .marketUp : (value < 0 ? .marketDown : .gray)
        Text(percent.map(PriceFormat.percent) ?? "—")
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(minWidth: 58, alignment: .trailing)
            .background(color, in: RoundedRectangle(cornerRadius: 5))
    }
}

struct AssetIcon: View {
    let instrument: Instrument

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: Circle())
    }

    private var symbolName: String {
        switch instrument.assetClass {
        case .crypto: "bitcoinsign"
        case .stock: "building.2"
        case .etf: "square.stack.3d.up"
        case .index: "chart.line.uptrend.xyaxis"
        case .forex: "arrow.left.arrow.right"
        case .future: "shippingbox"
        case .fund: "chart.pie"
        case .other: "questionmark"
        }
    }

    private var color: Color {
        switch instrument.assetClass {
        case .crypto: Color(hex: "#F7931A")
        case .stock: Color(hex: "#2962FF")
        case .etf: Color(hex: "#7E57C2")
        case .index: Color(hex: "#00897B")
        case .forex: Color(hex: "#43A047")
        case .future: Color(hex: "#8D6E63")
        case .fund: Color(hex: "#5C6BC0")
        case .other: .gray
        }
    }
}
