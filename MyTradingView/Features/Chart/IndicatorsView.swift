import SwiftUI
import TradingCore

/// Sheet listing the active indicators (edit, hide, reorder, delete) and the catalog.
struct IndicatorsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID] = []

    var body: some View {
        let chart = app.chart
        NavigationStack(path: $path) {
            List {
                Section("Sur le graphique") {
                    if chart.indicators.isEmpty {
                        Text("Aucun indicateur.").foregroundStyle(.secondary)
                    }
                    ForEach(chart.indicators) { config in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color(hex: config.colorHex))
                                .frame(width: 10, height: 10)
                            NavigationLink(value: config.id) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(config.legendTitle).font(.body.weight(.medium))
                                    Text(config.kind.title).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            Button {
                                chart.toggleVisibility(config.id)
                            } label: {
                                Image(systemName: config.isVisible ? "eye" : "eye.slash")
                                    .foregroundStyle(config.isVisible ? Color.primary : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(config.isVisible ? "Masquer" : "Afficher")
                        }
                    }
                    .onDelete { chart.removeIndicators(at: $0) }
                    .onMove { chart.moveIndicators(from: $0, to: $1) }
                }

                Section("Ajouter") {
                    ForEach(IndicatorKind.allCases) { kind in
                        Button {
                            chart.addIndicator(kind)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                    Text(kind.isOverlay ? "Sur le prix" : "Panneau séparé")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: kind.isOverlay ? "chart.line.uptrend.xyaxis" : "waveform.path.ecg")
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Indicateurs")
            .navigationDestination(for: UUID.self) { id in
                IndicatorEditor(id: id)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        .onAppear {
            if let id = app.indicatorToEdit {
                path = [id]
                app.indicatorToEdit = nil
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 540, idealHeight: 620)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct IndicatorEditor: View {
    let id: UUID

    @Environment(AppModel.self) private var app
    @Environment(\.self) private var environment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let config = app.chart.indicator(id) {
            Form {
                Section {
                    Toggle("Visible", isOn: binding(\.isVisible, fallback: config))
                    ColorPicker("Couleur", selection: colorBinding(fallback: config), supportsOpacity: false)
                }
                parameters(config)
                Section {
                    Button("Supprimer l'indicateur", role: .destructive) {
                        app.chart.removeIndicator(id)
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(config.kind.title)
        } else {
            ContentUnavailableView("Indicateur supprimé", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func parameters(_ config: IndicatorConfig) -> some View {
        switch config.kind {
        case .trend:
            Section {
                IntegerField("Moyenne (période)", value: binding(\.length, fallback: config), range: 2...500)
                IntegerField("Écart lissé (EMA)", value: binding(\.length2, fallback: config), range: 1...500)
                Stepper(value: binding(\.multiplier, fallback: config), in: 0.1...5, step: 0.05) {
                    LabeledContent("Largeur des bandes", value: "×\(String(format: "%g", config.multiplier))")
                }
            } header: {
                Text("Zones colorées")
            } footer: {
                Text("Bande k = moyenne ± k × écart (k = 1 à 4). Chaque couleur est une zone d'extension : jaune → rouge au-dessus, vert → cyan en dessous.")
            }
            Section {
                IntegerField("EMA rapide", value: binding(\.length3, fallback: config), range: 1...200)
                IntegerField("EMA lente", value: binding(\.length4, fallback: config), range: 1...400)
            } header: {
                Text("Ruban de tendance")
            } footer: {
                Text("Bleu quand l'EMA rapide est au-dessus de la lente, rouge sinon.")
            }
            Section {
                Button {
                    app.newTrendAlert(settings: TrendSettings(config))
                } label: {
                    Label("Créer une alerte sur une zone…", systemImage: "bell.badge")
                }
            }
        case .sma, .ema, .rsi, .atr:
            Section("Paramètres") {
                IntegerField("Période", value: binding(\.length, fallback: config), range: 1...500)
            }
        case .bollinger:
            Section("Paramètres") {
                IntegerField("Période", value: binding(\.length, fallback: config), range: 1...500)
                Stepper(value: binding(\.multiplier, fallback: config), in: 0.5...5, step: 0.5) {
                    LabeledContent("Écart-type", value: String(format: "%g", config.multiplier))
                }
            }
        case .macd:
            Section("Paramètres") {
                IntegerField("Rapide", value: binding(\.length, fallback: config), range: 1...200)
                IntegerField("Lente", value: binding(\.length2, fallback: config), range: 1...400)
                IntegerField("Signal", value: binding(\.length3, fallback: config), range: 1...200)
            }
        case .stochastic:
            Section("Paramètres") {
                IntegerField("%K période", value: binding(\.length, fallback: config), range: 1...200)
                IntegerField("%K lissage", value: binding(\.length2, fallback: config), range: 1...50)
                IntegerField("%D lissage", value: binding(\.length3, fallback: config), range: 1...50)
            }
        case .vwap:
            Section("Paramètres") {
                Text("Remis à zéro à chaque séance (fuseau horaire de la place).")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<IndicatorConfig, T>, fallback: IndicatorConfig) -> Binding<T> {
        Binding(
            get: { app.chart.indicator(id)?[keyPath: keyPath] ?? fallback[keyPath: keyPath] },
            set: { newValue in app.chart.updateIndicator(id) { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func colorBinding(fallback: IndicatorConfig) -> Binding<Color> {
        Binding(
            get: { Color(hex: app.chart.indicator(id)?.colorHex ?? fallback.colorHex) },
            set: { color in
                let hex = color.hexString(in: environment)
                app.chart.updateIndicator(id) { $0.colorHex = hex }
            }
        )
    }
}

/// Stepper + numeric text field, clamped to a range.
struct IntegerField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    init(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) {
        self.title = title
        self._value = value
        self.range = range
    }

    var body: some View {
        let clamped = Binding<Int>(
            get: { value },
            set: { value = min(max($0, range.lowerBound), range.upperBound) }
        )
        Stepper(value: clamped, in: range) {
            HStack {
                Text(title)
                Spacer()
                TextField(title, value: clamped, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
            }
        }
    }
}
