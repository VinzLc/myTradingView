import SwiftUI
import TradingCore

/// Sniper signals on BTC, SOL and JUP: settings, current state, journal and rules.
struct SignalsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var signals = app.signals
        NavigationStack {
            Form {
                Section {
                    Toggle("Surveiller BTC, SOL et JUP", isOn: $signals.isEnabled)
                    Picker("Unité de temps", selection: $signals.timeframe) {
                        ForEach(timeframeChoices) { timeframe in
                            Text(timeframe.label).tag(timeframe)
                        }
                    }
                    Picker("Me notifier", selection: $signals.notifyFromLevel) {
                        ForEach(1...5, id: \.self) { level in
                            Text(level == 1 ? "Tous les niveaux" : "À partir du niveau \(level)").tag(level)
                        }
                        Text("Jamais").tag(SignalCenter.neverNotify)
                    }
                } header: {
                    Text("Réglages")
                } footer: {
                    Text("Sur Mac, la surveillance continue en arrière-plan ; sur iPhone, elle a lieu l'app ouverte. Les repères ▲ ▼ apparaissent sur le graphique dans cette unité de temps.")
                }

                if signals.isEnabled {
                    Section("Maintenant") {
                        ForEach(SignalCenter.instruments) { instrument in
                            StatusRow(instrument: instrument, state: signals.states[instrument.id],
                                      timeframe: signals.timeframe) {
                                open(instrument.id, timeframe: signals.timeframe)
                            }
                        }
                    }
                }

                if signals.isEnabled, !signals.levelStats.isEmpty {
                    Section {
                        ForEach(signals.levelStats.keys.sorted(by: >), id: \.self) { level in
                            if let stats = signals.levelStats[level] {
                                LevelStatsRow(level: level, stats: stats)
                            }
                        }
                    } header: {
                        Text("Bilan sur \(windowDescription)")
                    } footer: {
                        Text("Signaux que le moteur aurait donnés sur BTC, SOL et JUP en \(signals.timeframe.label), et mouvement moyen en ta faveur / contre toi sur les \(SignalCenter.followedBars) bougies suivantes. Un bon réglage fait monter le premier et baisser le second avec le niveau.")
                    }
                }

                Section {
                    if signals.journal.isEmpty {
                        Text("Aucun signal pour l'instant.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(signals.journal) { record in
                            JournalRow(record: record) { open(record.instrumentID, timeframe: record.timeframe) }
                        }
                        Button("Effacer le journal", role: .destructive) { signals.clearJournal() }
                    }
                } header: {
                    Text("Journal")
                } footer: {
                    Text("Après chaque signal : plus grand mouvement en ta faveur / contre toi, sur les \(SignalCenter.followedBars) bougies suivantes. De quoi juger les niveaux avant de s'y fier.")
                }

                Section {
                    Text(Self.rules)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Comment c'est calculé")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Signaux")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    /// Intraday favorites up to 4 hours, plus the current choice.
    private var timeframeChoices: [Timeframe] {
        var choices = app.chart.favoriteTimeframes.filter { $0.isIntraday && $0.seconds <= 4 * 3_600 && $0.seconds >= 300 }
        if !choices.contains(app.signals.timeframe) { choices.append(app.signals.timeframe) }
        return choices.sorted()
    }

    private var windowDescription: String {
        let days = Int((SignalCenter.liquidityWindow(for: app.signals.timeframe).duration / 86_400).rounded())
        return "les \(days) derniers jours"
    }

    private func open(_ id: Instrument.ID, timeframe: Timeframe) {
        app.openInstrument(withID: id, timeframe: timeframe)
        dismiss()
    }

    static let rules = """
    LONG : la mèche basse atteint une zone Trend profonde, des liquidations de longs y sont balayées, \
    et la bougie rejette la zone. SHORT : l'inverse, en haut.

    Points — zone −2 / +2 : 1 · zone ±3 : 2 · zone ±4 : 3. Liquidations balayées par la bougie \
    ou la précédente : 1, ou 2 si c'est une cascade (plus gros balayage des 16 dernières bougies). \
    Mèche de rejet : 1. Cible (liquidations du camp opposé à portée) : 1. Prix qui longe déjà la bande \
    depuis plusieurs bougies (forte tendance) : −1.

    Niveau = points − 1, de 1 à 5. La couleur commande : ±2 plafonne au niveau 3, ±3 au niveau 4, \
    seul ±4 atteint 5. Sans mèche de rejet : niveau 2 au plus. La bougie est jugée une fois close.

    Les liquidations sont une estimation (open interest Binance), le Trend utilise les réglages \
    de l'indicateur du graphique. Ce sont des repères à vérifier, pas des ordres.
    """
}

private struct StatusRow: View {
    let instrument: Instrument
    let state: SignalCenter.SymbolState?
    let timeframe: Timeframe
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                AssetIcon(instrument: instrument)
                VStack(alignment: .leading, spacing: 2) {
                    Text(instrument.displaySymbol).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let zone = state?.zone {
                    ZoneBadge(level: zone)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var detail: String {
        guard let state else { return "Démarrage…" }
        if let problem = state.problem { return problem }
        guard state.isReady else { return "Analyse des liquidations…" }
        guard let last = state.signals.last else { return "Aucun signal sur la période analysée" }
        let date = Date(timeIntervalSince1970: last.barTime + timeframe.seconds)
        return "Dernier : \(SignalText.title(last)) · \(date.formatted(.relative(presentation: .named)))"
    }
}

private struct JournalRow: View {
    let record: SignalRecord
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SignalBadge(signal: record.signal)
                    Spacer()
                    Text(Date(timeIntervalSince1970: record.signal.barTime + record.timeframe.seconds),
                         format: .dateTime.day().month().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("\(record.symbol) · \(record.timeframe.label) · \(format.string(record.signal.price))")
                    .font(.subheadline.weight(.medium))
                Text(SignalText.reasons(record.signal, format: format).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                outcome
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var format: PriceFormat {
        PriceFormat.infer(fromPrice: record.signal.price, assetClass: .crypto)
    }

    @ViewBuilder
    private var outcome: some View {
        if let best = record.bestMove, let worst = record.worstMove {
            HStack(spacing: 8) {
                Text(PriceFormat.percent(best)).foregroundStyle(Color(hex: "#22AB94"))
                Text(PriceFormat.percent(worst)).foregroundStyle(Color(hex: "#F23645"))
                Text(record.barsFollowed < SignalCenter.followedBars
                     ? "suivi : \(record.barsFollowed)/\(SignalCenter.followedBars) bougies"
                     : "sur \(SignalCenter.followedBars) bougies")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
        } else {
            Text("Suivi en attente de la prochaine bougie")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct LevelStatsRow: View {
    let level: Int
    let stats: SignalCenter.LevelStats

    var body: some View {
        HStack {
            Text("Niveau \(level)").font(.subheadline.weight(.semibold))
            Text("\(stats.count) signal\(stats.count > 1 ? "s" : "")").foregroundStyle(.secondary)
            Spacer()
            Text(PriceFormat.percent(stats.averageFavorable)).foregroundStyle(Color(hex: "#22AB94"))
            Text(PriceFormat.percent(stats.averageAdverse)).foregroundStyle(Color(hex: "#F23645"))
        }
        .font(.subheadline.monospacedDigit())
    }
}

/// "▲ LONG · niveau 3", in the side's color.
struct SignalBadge: View {
    let signal: TradeSignal

    var body: some View {
        let isLong = signal.side == .long
        Text("\(isLong ? "▲" : "▼") \(SignalText.title(signal))")
            .font(.caption.weight(.bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(hex: isLong ? "#22AB94" : "#F23645"), in: Capsule())
    }
}

/// Trend zone of a price, in its color.
private struct ZoneBadge: View {
    let level: Int

    var body: some View {
        let color = Color(hex: level == 0 ? Trend.meanColorHex : Trend.colorHex(level: level))
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(level == 0 ? "zone neutre" : Trend.title(level: level))
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
    }
}
