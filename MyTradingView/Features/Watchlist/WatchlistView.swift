import SwiftUI
import TradingCore

/// The watchlist: the sidebar on wide layouts; on narrow ones (iPhone, folded iPhone Duo) a
/// full-screen list, its buttons in a bar at the bottom like the chart's, within thumb reach.
struct WatchlistView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.isCompactLayout) private var isCompact
    #if os(iOS)
    @Environment(\.verticalBarEdge) private var verticalBarEdge
    #endif
    @State private var renamingSection: WatchlistSection?
    @State private var sectionTitle = ""

    var body: some View {
        @Bindable var app = app
        let watchlist = app.watchlist
        let rows = watchlist.displayedEntries
        let isSorted = watchlist.sortOrder != .manual
        List(selection: $app.selection) {
            ForEach(rows) { entry in
                switch entry {
                case .section(let section):
                    WatchlistSectionRow(section: section, isCollapsed: watchlist.collapsedSections.contains(section.id)) {
                        withAnimation(.snappy) { watchlist.toggleCollapsed(section.id) }
                    }
                    .contextMenu {
                        Button("Renommer…", systemImage: "pencil") { beginRenaming(section) }
                        Button("Supprimer la section", systemImage: "trash", role: .destructive) {
                            watchlist.removeSection(section.id)
                        }
                    }
                case .instrument(let instrument):
                    WatchlistRow(instrument: instrument, quote: watchlist.quotes[instrument.id])
                        .tag(instrument.id)
                        .contextMenu {
                            Button("Ouvrir le graphique", systemImage: "chart.xyaxis.line") { app.open(instrument) }
                            Button("Retirer de la watchlist", systemImage: "star.slash", role: .destructive) {
                                watchlist.remove(instrument)
                            }
                        }
                }
            }
            .onDelete { offsets in watchlist.remove(ids: Set(offsets.map { rows[$0].id })) }
            // Moving by hand only in manual order: a sorted list follows the quotes.
            .onMove(perform: isSorted ? nil : { watchlist.move(fromVisibleOffsets: $0, toVisibleOffset: $1) })
        }
        .navigationTitle("Watchlist")
        .alert("Nom de la section", isPresented: Binding(
            get: { renamingSection != nil },
            set: { if !$0 { renamingSection = nil } }
        )) {
            TextField("Nom", text: $sectionTitle)
            Button("Annuler", role: .cancel) { renamingSection = nil }
            Button("OK") {
                if let section = renamingSection { watchlist.renameSection(section.id, to: sectionTitle) }
                renamingSection = nil
            }
        }
        .overlay {
            if watchlist.entries.isEmpty {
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
            ToolbarItem(placement: .primaryAction) { sortMenu }
            ToolbarItem(placement: .primaryAction) { addMenu }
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
        #if os(iOS)
        // Narrow screens: the list takes the whole screen, as the chart does. No navigation bar
        // (on the folded Duo iOS would put it, with the clock, in a column along the right edge:
        // a fifth of the width), its buttons at the bottom instead; that column goes to the list.
        .modifier(FullScreenList(isOn: isCompact, edges: verticalBarEdge.edges) {
            WatchlistBottomBar(sortMenu: sortMenu, addMenu: addMenu)
        })
        #endif
    }

    private var sortMenu: some View {
        @Bindable var watchlist = app.watchlist
        return Menu {
            Picker("Trier", selection: $watchlist.sortOrder) {
                ForEach(WatchlistSort.allCases) { order in
                    Label(order.title, systemImage: order.systemImage).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Trier", systemImage: watchlist.sortOrder != .manual ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down")
        }
        .help("Trier chaque section par variation du jour ou pré / post-market")
    }

    private var addMenu: some View {
        Menu {
            Button("Ajouter un symbole ou une paire", systemImage: "magnifyingglass") { app.isSearchPresented = true }
            Button("Nouvelle section", systemImage: "rectangle.stack.badge.plus") {
                beginRenaming(app.watchlist.addSection())
            }
        } label: {
            Label("Ajouter", systemImage: "plus")
        }
        .help("Ajouter un symbole, une paire ou une section")
    }

    private func beginRenaming(_ section: WatchlistSection) {
        sectionTitle = section.title
        renamingSection = section
    }
}

#if os(iOS)
/// The watchlist over the whole screen (narrow layouts): plain rows from edge to edge, no
/// navigation bar, the system's vertical bar column reclaimed, and a bar at the bottom.
private struct FullScreenList<Bar: View>: ViewModifier {
    let isOn: Bool
    let edges: Edge.Set
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if isOn {
            content
                .listStyle(.plain)
                .safeAreaInset(edge: .bottom, spacing: 0) { bar() }
                .toolbar(.hidden, for: .navigationBar)
                .persistentSystemOverlays(.hidden)
                .ignoresSafeArea(.container, edges: edges)
        } else {
            content
        }
    }
}

/// Buttons of the full-screen watchlist: settings, sorting, adding, and back to the chart.
private struct WatchlistBottomBar<Sort: View, Add: View>: View {
    @Environment(AppModel.self) private var app
    let sortMenu: Sort
    let addMenu: Add

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                Button {
                    app.isSettingsPresented = true
                } label: {
                    icon("gearshape")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Réglages")
                Text("Watchlist")
                    .font(.headline)
                    .padding(.leading, 4)
                Spacer(minLength: 8)
                sortMenu
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 38, height: 34)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                addMenu
                    .labelStyle(.iconOnly)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 38, height: 34)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                if let instrument = app.chart.instrument {
                    Divider().frame(height: 20)
                    // Back to the chart on display, without choosing a row.
                    Button {
                        app.compactColumn = .detail
                    } label: {
                        HStack(spacing: 4) {
                            Text(instrument.displaySymbol)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Revenir au graphique \(instrument.displaySymbol)")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
        }
        .background(.bar)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
    }
}
#endif

/// Collapsible section header, styled like TradingView's.
struct WatchlistSectionRow: View {
    let section: WatchlistSection
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    .frame(width: 14)
                Text(section.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.8)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                    if let extended = quote.extended {
                        ExtendedHoursLabel(extended: extended)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

/// The second change, as on TradingView: "Pré +0.39 %" before the open, "Post −1.20 %" after
/// the close (US stocks and ETFs).
struct ExtendedHoursLabel: View {
    let extended: ExtendedHoursQuote
    var showsPrice = false
    var priceFormat: PriceFormat?

    var body: some View {
        let value = extended.changePercent
        HStack(spacing: 3) {
            Image(systemName: extended.session == .preMarket ? "sunrise.fill" : "moon.fill")
                .font(.system(size: 8))
                .foregroundStyle(.secondary)
            Text(extended.session.shortTitle)
                .foregroundStyle(.secondary)
            if showsPrice, let priceFormat {
                Text(priceFormat.string(extended.price))
            }
            Text(PriceFormat.percent(value))
                .foregroundStyle(value > 0 ? Color.marketUp : value < 0 ? Color.marketDown : .gray)
        }
        .font(.caption2.weight(.semibold).monospacedDigit())
        .lineLimit(1)
        .help(extended.session == .preMarket
              ? "Pré-market : dernier prix avant l'ouverture, comparé à la dernière clôture"
              : "Post-market : dernier prix après la clôture, comparé à la clôture du jour")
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

/// The instrument's official logo (see `LogoStore`), or an icon of its asset class; a pair's
/// two logos, the first over the second.
struct AssetIcon: View {
    let instrument: Instrument
    var size: CGFloat = 28

    var body: some View {
        if let legs = instrument.ratioLegs {
            ZStack(alignment: .topLeading) {
                AssetIcon(instrument: legs.quote, size: size * 0.68)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                AssetIcon(instrument: legs.base, size: size * 0.68)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            }
            .frame(width: size, height: size)
        } else {
            single
        }
    }

    private var single: some View {
        Group {
            if let logo = LogoStore.shared.image(for: instrument) {
                // On a white disc: many logos are drawn on transparency, dark on dark otherwise.
                Image(decorative: logo, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .background(Color.white)
                    .clipShape(Circle())
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(color.gradient, in: Circle())
            }
        }
        .task(id: instrument.id) {
            await LogoStore.shared.load(instrument)
        }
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
        case .ratio: "divide"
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
        case .ratio: Color(hex: "#AB47BC")
        case .other: .gray
        }
    }
}
