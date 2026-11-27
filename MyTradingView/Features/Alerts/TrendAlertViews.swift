import SwiftUI
import TradingCore

/// Form of a Trend zone alert: instrument, timeframe, watched color, frequency.
struct TrendAlertEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TrendAlertDraft

    init(draft: TrendAlertDraft) {
        _draft = State(initialValue: draft)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Symbole") {
                    Text("\(draft.instrument.displaySymbol) · \(draft.instrument.name)").lineLimit(1)
                }
                Picker("Unité de temps", selection: $draft.timeframe) {
                    ForEach(timeframeChoices) { timeframe in
                        Text("\(timeframe.label) — \(timeframe.longLabel)").tag(timeframe)
                    }
                }
                if let current = currentZone {
                    LabeledContent("Zone actuelle") {
                        ZoneLabel(level: current)
                    }
                }
            }

            Section {
                ForEach(Trend.levels, id: \.self) { level in
                    Button {
                        draft.level = level
                    } label: {
                        HStack(spacing: 10) {
                            ZoneLabel(level: level)
                            Spacer()
                            if draft.level == level {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Couleur touchée")
            } footer: {
                Text(draft.level > 0
                     ? "Se déclenche quand le plus haut de la bougie \(draft.timeframe.label) atteint la bande \(Trend.title(level: draft.level))."
                     : "Se déclenche quand le plus bas de la bougie \(draft.timeframe.label) descend jusqu'à la bande \(Trend.title(level: draft.level)).")
            }

            Section {
                Picker("Fréquence", selection: $draft.frequency) {
                    ForEach(TrendAlert.Frequency.allCases) { frequency in
                        Text(frequency.title).tag(frequency)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } header: {
                Text("Déclenchement")
            } footer: {
                Text(draft.frequency == .once
                     ? "Prévient quand le prix entre dans la zone (s'il y est déjà, attend qu'il en sorte puis y revienne), puis se désactive."
                     : "Prévient à chaque bougie qui touche la zone, au plus une fois par bougie.")
            }

            Section("Note") {
                TextField("Optionnelle (ex. support 83m)", text: $draft.note, axis: .vertical)
                    .lineLimit(1...4)
            }

            Section {
                Text("Bandes Trend : moyenne \(draft.settings.meanLength) · écart \(draft.settings.deviationLength) · ×\(String(format: "%g", draft.settings.multiplier))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(draft.existingID == nil ? "Alerte de zone Trend" : "Modifier l'alerte")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    app.alerts.saveTrendAlert(draft)
                    dismiss()
                }
            }
        }
    }

    private var timeframeChoices: [Timeframe] {
        var choices = app.chart.favoriteTimeframes
        for extra in [app.chart.timeframe, draft.timeframe] where !choices.contains(extra) {
            choices.insert(extra, at: 0)
        }
        return choices
    }

    /// Zone of the last close, when the chart shows the same instrument and timeframe
    /// with the same Trend settings, or when an alert already watches it.
    private var currentZone: Int? {
        let key = AlertCenter.feedKey(draft.instrument, draft.timeframe)
        if let snapshot = app.alerts.zoneSnapshots[key] { return snapshot.level }
        let chart = app.chart
        guard chart.instrument?.id == draft.instrument.id, chart.timeframe == draft.timeframe else { return nil }
        let (mean, unit) = draft.settings.bands(chart.rawCandles)
        guard let close = chart.rawCandles.last?.close, let m = mean.last, let u = unit.last, m.isFinite else { return nil }
        return Trend.level(of: close, mean: m, unit: u)
    }
}

/// Stand-alone sheet used when a zone alert is created from the chart.
struct TrendAlertEditorSheet: View {
    let draft: TrendAlertDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TrendAlertEditorView(draft: draft)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annuler") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 560, idealHeight: 680)
        #else
        .presentationDetents([.large])
        #endif
    }
}

/// Colored swatch + "+2 · Orange" (or "Zone neutre").
struct ZoneLabel: View {
    let level: Int

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 4)
                .fill(level == 0 ? Color(hex: Trend.meanColorHex) : Color(hex: Trend.colorHex(level: level)))
                .frame(width: 22, height: 14)
            Text(level == 0 ? "Zone neutre" : Trend.title(level: level))
        }
    }
}

struct TrendAlertRow: View {
    let alert: TrendAlert
    let snapshot: ZoneSnapshot?

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(hex: Trend.colorHex(level: alert.level)))
                .frame(width: 8, height: 34)
                .opacity(alert.isActive ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(alert.instrument.displaySymbol).font(.subheadline.weight(.semibold))
                    Text(alert.timeframe.label)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Text(Trend.title(level: alert.level)).font(.subheadline)
                }
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                if !alert.note.isEmpty {
                    Text(alert.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: alert.isActive ? "bell.fill" : "bell.slash")
                .foregroundStyle(alert.isActive ? Color.orange : Color.secondary)
        }
        .padding(.vertical, 2)
    }

    private var statusText: String {
        var parts: [String] = [alert.frequency.title]
        if let snapshot, alert.isActive {
            let level = snapshot.level
            parts.append(level == 0 ? "prix en zone neutre" : "prix en zone \(Trend.title(level: level))")
        }
        if let date = alert.lastTriggeredAt {
            parts.append("déclenchée \(date.formatted(date: .abbreviated, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }
}
