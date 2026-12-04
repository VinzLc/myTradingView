import SwiftUI
import TradingCore

/// Top-left legends: symbol + OHLC of the hovered bar, then one row per indicator
/// (tap / click a row for visibility, settings, removal). The indicator rows fold away with
/// the button at the end of the symbol's line.
struct ChartLegendView: View {
    /// Coordinate space of the chart, in which the legend reports its frame.
    static let coordinateSpace = "chart"

    let model: ChartModel
    let layout: ChartLayout
    let theme: ChartTheme
    /// Area covered by the main (top-left) legend.
    var onFrameChange: ((CGRect) -> Void)?

    var body: some View {
        let index = model.legendIndex
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 3) {
                header(index: index)
                if !model.legendCollapsed {
                    ForEach(model.overlayIndicators) { config in
                        IndicatorLegendRow(config: config, values: model.legendValues(for: config, at: index),
                                           format: model.priceFormat.string, theme: theme)
                    }
                    if model.liquidity.isEnabled {
                        LiquidityLegendRow(model: model, theme: theme)
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.top, 6)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.coordinateSpace)).integral
            } action: { frame in
                onFrameChange?(frame)
            }
            .frame(maxWidth: max(0, layout.plotWidth - 12), alignment: .leading)

            ForEach(Array(model.visiblePaneIndicators.enumerated()), id: \.element.id) { i, config in
                if i < layout.panes.count {
                    IndicatorLegendRow(config: config, values: model.legendValues(for: config, at: index),
                                       format: { PriceFormat.format($0, decimals: 2) }, theme: theme)
                        .padding(.leading, 8)
                        .offset(y: layout.panes[i].minY + 3)
                }
            }
        }
    }

    @ViewBuilder
    private func header(index: Int?) -> some View {
        if let instrument = model.instrument {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    SymbolMenu(instrument: instrument, theme: theme)
                    Group {
                        Text("\(model.timeframe.label) · \(instrument.exchange ?? instrument.source.displayName)")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.secondaryText)
                        if model.phase == .ready {
                            Circle()
                                .fill(instrument.source.isRealtime ? theme.up : Color.orange)
                                .frame(width: 6, height: 6)
                                .help(instrument.source.isRealtime ? "Temps réel" : "Actualisé périodiquement")
                        }
                    }
                    .allowsHitTesting(false)
                    let rows = model.overlayIndicators.count + (model.liquidity.isEnabled ? 1 : 0)
                    if rows > 0 {
                        LegendFoldButton(collapsed: model.legendCollapsed, rows: rows, theme: theme) {
                            model.legendCollapsed.toggle()
                        }
                    }
                }
                .lineLimit(1)
                if let extended = model.quoteSource(instrument)?.extended {
                    ExtendedHoursLabel(extended: extended, showsPrice: true, priceFormat: model.priceFormat)
                        .allowsHitTesting(false)
                }
                if let index, let candle = model.rawCandle(at: index) {
                    ohlc(candle, previousClose: model.rawCandle(at: index - 1)?.close)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func ohlc(_ candle: Candle, previousClose: Double?) -> some View {
        let format = model.priceFormat
        let reference = previousClose ?? candle.open
        let change = candle.close - reference
        let percent = reference != 0 ? change / reference * 100 : 0
        let color = change >= 0 ? theme.up : theme.down
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                pair("O", format.string(candle.open), color)
                pair("H", format.string(candle.high), color)
                pair("B", format.string(candle.low), color)
                pair("C", format.string(candle.close), color)
                Text("\(format.signed(change)) (\(PriceFormat.percent(percent)))").foregroundStyle(color)
                if candle.volume > 0 {
                    pair("Vol", PriceFormat.compact(candle.volume), theme.text)
                }
            }
            HStack(spacing: 8) {
                pair("O", format.string(candle.open), color)
                pair("C", format.string(candle.close), color)
                Text(PriceFormat.percent(percent)).foregroundStyle(color)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .lineLimit(1)
    }

    private func pair(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(theme.secondaryText)
            Text(value).foregroundStyle(color)
        }
    }
}

/// Folds the indicator rows of the legend away, or brings them back ("▾ 2" when folded).
private struct LegendFoldButton: View {
    let collapsed: Bool
    let rows: Int
    let theme: ChartTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .bold))
                if collapsed {
                    Text("\(rows)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(theme.secondaryText)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(theme.labelBackground.opacity(0.5), in: Capsule())
            // A bigger target than it looks, for a finger.
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Afficher les indicateurs" : "Masquer les indicateurs")
    }
}

/// The symbol at the top of the legend: tap / click to change it (search), long press
/// or hold for the watchlist. It stands in for the navigation bar when that is hidden
/// (full-screen chart on narrow screens).
private struct SymbolMenu: View {
    let instrument: Instrument
    let theme: ChartTheme

    @Environment(AppModel.self) private var app

    var body: some View {
        let inWatchlist = app.watchlist.contains(instrument)
        Menu {
            Button("Changer de symbole", systemImage: "magnifyingglass") {
                app.isSearchPresented = true
            }
            Button(inWatchlist ? "Retirer de la watchlist" : "Ajouter à la watchlist",
                   systemImage: inWatchlist ? "star.slash" : "star") {
                app.watchlist.toggle(instrument)
            }
        } label: {
            HStack(spacing: 3) {
                Text(instrument.displaySymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.text)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(theme.secondaryText)
            }
            .contentShape(Rectangle())
        } primaryAction: {
            app.isSearchPresented = true
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Changer de symbole (⌘K)")
    }
}

/// Biggest liquidation clusters above / below the price, with the Trend zone they sit in.
/// Drops details as the chart narrows (zone name, then amounts) rather than truncating.
struct LiquidityLegendRow: View {
    let model: ChartModel
    let theme: ChartTheme

    private enum Detail { case full, compact, minimal }

    var body: some View {
        Group {
            switch model.liquidity.status {
            case .off:
                EmptyView()
            case .loading:
                row { Text("Liquidations : calcul…").foregroundStyle(theme.secondaryText) }
            case .unavailable(let message):
                row { Text(message).foregroundStyle(theme.secondaryText) }
            case .ready:
                if let legend = model.liquidityLegend {
                    ViewThatFits(in: .horizontal) {
                        row { sides(legend, .full) }
                        row { sides(legend, .compact) }
                        row { sides(legend, .minimal) }
                    }
                }
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .allowsHitTesting(false)
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "flame.fill").foregroundStyle(Color.orange)
            content()
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(theme.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func sides(_ legend: ChartModel.LiquidityLegend, _ detail: Detail) -> some View {
        if let above = legend.above { part("↑", above, detail) }
        if let below = legend.below { part("↓", below, detail) }
    }

    private func part(_ arrow: String, _ side: ChartModel.LiquidityLegend.Side, _ detail: Detail) -> some View {
        HStack(spacing: 4) {
            Text("\(arrow) \(model.priceFormat.coarse(side.cluster.price))").foregroundStyle(theme.text)
            if detail != .minimal {
                Text("\(PriceFormat.abbreviated(side.cluster.notional))$")
                    .foregroundStyle(side.cluster.side == .long ? LiquidityLayer.longColor : LiquidityLayer.shortColor)
            }
            if let level = side.level {
                zone(level, detail)
            }
        }
    }

    /// The Trend zone: a swatch of its color, its level, and its name when there is room.
    private func zone(_ level: Int, _ detail: Detail) -> some View {
        let color = Color(hex: level == 0 ? Trend.meanColorHex : Trend.colorHex(level: level))
        let text: String
        switch (level, detail) {
        case (0, .full): text = "zone neutre"
        case (0, _): text = "neutre"
        case (_, .full): text = Trend.title(level: level)
        default: text = "\(level > 0 ? "+" : "−")\(abs(level))"
        }
        return HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(color)
        }
    }
}

struct IndicatorLegendRow: View {
    let config: IndicatorConfig
    let values: [ChartModel.LegendValue]
    let format: (Double) -> String
    let theme: ChartTheme

    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            Button(config.isVisible ? "Masquer" : "Afficher", systemImage: config.isVisible ? "eye.slash" : "eye") {
                app.chart.toggleVisibility(config.id)
            }
            Button("Paramètres…", systemImage: "slider.horizontal.3") {
                app.editIndicator(config.id)
            }
            if config.kind == .trend {
                Button("Alerte sur une zone…", systemImage: "bell.badge") {
                    app.newTrendAlert(settings: TrendSettings(config))
                }
            }
            Divider()
            Button("Supprimer", systemImage: "trash", role: .destructive) {
                app.chart.removeIndicator(config.id)
            }
        } label: {
            HStack(spacing: 6) {
                Text(config.legendTitle)
                    .foregroundStyle(config.isVisible ? theme.text : theme.secondaryText)
                if config.isVisible {
                    ForEach(Array(values.enumerated()), id: \.offset) { _, item in
                        Text(item.text ?? (item.value.isFinite ? format(item.value) : "—"))
                            .foregroundStyle(Color(hex: item.colorHex))
                    }
                } else {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(theme.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
