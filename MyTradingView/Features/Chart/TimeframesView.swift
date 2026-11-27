import SwiftUI
import TradingCore

/// Custom timeframes (any number of minutes, hours, days, weeks or months) and
/// the favorites shown in the chart toolbar.
struct TimeframesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var value = 83
    @State private var unit: Timeframe.Unit = .minute

    private var candidate: Timeframe { Timeframe(value, unit) }

    var body: some View {
        let chart = app.chart
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        TextField("Valeur", value: $value, format: .number)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 80)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Picker("Unité", selection: $unit) {
                            ForEach(Timeframe.Unit.allCases) { unit in
                                Text(unit.title).tag(unit)
                            }
                        }
                        .labelsHidden()
                    }
                    Button {
                        chart.setTimeframe(candidate)
                        dismiss()
                    } label: {
                        Label("Afficher en \(candidate.label)", systemImage: "chart.bar.xaxis")
                    }
                    .disabled(value < 1)
                    Button {
                        chart.addFavorite(candidate)
                    } label: {
                        Label("Ajouter \(candidate.label) à la barre", systemImage: "star")
                    }
                    .disabled(value < 1 || chart.favoriteTimeframes.contains(candidate))
                } header: {
                    Text("Unité personnalisée")
                } footer: {
                    Text(planDescription(chart))
                }

                Section {
                    ForEach(chart.favoriteTimeframes) { timeframe in
                        Button {
                            chart.setTimeframe(timeframe)
                            dismiss()
                        } label: {
                            HStack {
                                Text(timeframe.label)
                                    .font(.body.weight(.semibold).monospacedDigit())
                                    .frame(minWidth: 52, alignment: .leading)
                                Text(timeframe.longLabel)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if timeframe == chart.timeframe {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { chart.removeFavorites(at: $0) }
                    .onMove { chart.moveFavorites(from: $0, to: $1) }
                    Button("Rétablir ma barre TradingView") { chart.resetFavorites() }
                } header: {
                    Text("Barre d'outils")
                } footer: {
                    Text("Glisse pour réordonner, balaye pour retirer.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Unités de temps")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 520, idealHeight: 620)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func planDescription(_ chart: ChartModel) -> String {
        guard let plan = chart.plan(for: candidate), let instrument = chart.instrument else {
            return "Ex. 12 minutes, 184 minutes, 15 jours…"
        }
        let source = instrument.source.displayName
        if plan.isNative {
            return "\(candidate.longLabel) : unité fournie directement par \(source)."
        }
        var text = "\(candidate.longLabel) : construite à partir de bougies \(plan.base.label) de \(source) (\(plan.factor) par bougie)."
        if plan.target.isIntraday {
            text += " Les bougies repartent de l'ouverture de chaque séance."
        }
        if instrument.source == .yahoo, plan.base.isIntraday {
            text += " Historique limité par Yahoo (\(plan.base == .m1 ? "≈ 30 jours" : plan.base == .h1 ? "≈ 2 ans" : "≈ 60 jours"))."
        }
        return text
    }
}
