import SwiftUI
import TradingCore

/// All alerts: active ones (edit, delete) and the history of fired ones (re-arm, clear).
struct AlertsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var path: [AlertRoute] = []

    enum AlertRoute: Hashable {
        case new
        case edit(UUID)
    }

    var body: some View {
        let center = app.alerts
        NavigationStack(path: $path) {
            List {
                Section {
                    if center.activeAlerts.isEmpty {
                        Text("Aucune alerte active.").foregroundStyle(.secondary)
                    }
                    ForEach(center.activeAlerts) { alert in
                        NavigationLink(value: AlertRoute.edit(alert.id)) {
                            AlertRow(alert: alert, currentPrice: center.currentPrice(of: alert.instrument))
                        }
                        .swipeActions {
                            Button("Supprimer", systemImage: "trash", role: .destructive) { center.remove(alert.id) }
                        }
                        .contextMenu {
                            Button("Supprimer", systemImage: "trash", role: .destructive) { center.remove(alert.id) }
                        }
                    }
                } header: {
                    Text("Actives")
                } footer: {
                    Text(Self.footer)
                }

                if !center.triggeredAlerts.isEmpty {
                    Section("Déclenchées") {
                        ForEach(center.triggeredAlerts) { alert in
                            AlertRow(alert: alert, currentPrice: nil)
                                .swipeActions {
                                    Button("Supprimer", systemImage: "trash", role: .destructive) { center.remove(alert.id) }
                                    Button("Réactiver", systemImage: "arrow.clockwise") { center.rearm(alert.id) }
                                        .tint(.accentColor)
                                }
                                .contextMenu {
                                    Button("Réactiver", systemImage: "arrow.clockwise") { center.rearm(alert.id) }
                                    Button("Supprimer", systemImage: "trash", role: .destructive) { center.remove(alert.id) }
                                }
                        }
                        Button("Effacer l'historique", role: .destructive) { center.clearTriggered() }
                    }
                }
            }
            .navigationTitle("Alertes")
            .navigationDestination(for: AlertRoute.self) { route in
                switch route {
                case .new:
                    if let draft = app.makeAlertDraft(price: nil) {
                        AlertEditorView(draft: draft)
                    }
                case .edit(let id):
                    if let alert = center.alert(id) {
                        AlertEditorView(draft: AlertDraft(editing: alert))
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        path.append(.new)
                    } label: {
                        Label("Nouvelle alerte", systemImage: "plus")
                    }
                    .disabled(app.chart.instrument == nil)
                    .help("Nouvelle alerte sur le symbole affiché (⌥A)")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 580)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private static var footer: String {
        #if os(iOS)
        return "Les alertes sont vérifiées quand l'app est ouverte ; un franchissement survenu pendant qu'elle était en arrière-plan est signalé dès son retour."
        #else
        return "Les alertes sont vérifiées tant que l'app tourne, même fenêtre fermée."
        #endif
    }
}

struct AlertRow: View {
    let alert: PriceAlert
    let currentPrice: Double?

    var body: some View {
        let format = PriceFormat.infer(fromPrice: alert.price, assetClass: alert.instrument.assetClass)
        HStack(spacing: 10) {
            Image(systemName: alert.isActive ? "bell.fill" : "bell.slash")
                .foregroundStyle(alert.isActive ? Color.orange : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(alert.instrument.displaySymbol).font(.subheadline.weight(.semibold))
                    Text("\(alert.condition.title) \(format.string(alert.price))")
                        .font(.subheadline.monospacedDigit())
                }
                if let triggeredAt = alert.triggeredAt {
                    Text("Déclenchée \(triggeredAt.formatted(date: .abbreviated, time: .shortened)) à \(format.string(alert.triggeredPrice ?? alert.price))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let currentPrice {
                    Text("Cours : \(format.string(currentPrice)) · écart \(PriceFormat.percent((alert.price - currentPrice) / currentPrice * 100))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !alert.note.isEmpty {
                    Text(alert.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct AlertEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AlertDraft

    init(draft: AlertDraft) {
        _draft = State(initialValue: draft)
    }

    var body: some View {
        let current = app.alerts.currentPrice(of: draft.instrument)
        let format = PriceFormat.infer(fromPrice: draft.price, assetClass: draft.instrument.assetClass)
        Form {
            Section {
                LabeledContent("Symbole") {
                    Text("\(draft.instrument.displaySymbol) · \(draft.instrument.name)").lineLimit(1)
                }
                LabeledContent("Cours actuel", value: current.map(format.string) ?? "—")
            }
            Section("Condition") {
                Picker("Le prix", selection: $draft.condition) {
                    ForEach(PriceAlert.Condition.allCases) { condition in
                        Text(condition.title).tag(condition)
                    }
                }
                TextField("Niveau", value: $draft.price, format: .number.precision(.fractionLength(0...8)))
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            }
            Section("Note") {
                TextField("Optionnelle (ex. cassure de résistance)", text: $draft.note, axis: .vertical)
                    .lineLimit(1...4)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(draft.existingID == nil ? "Nouvelle alerte" : "Modifier l'alerte")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    app.alerts.save(draft)
                    dismiss()
                }
                .disabled(!(draft.price > 0))
            }
        }
    }
}

/// Stand-alone sheet used when an alert is created from the chart.
struct AlertEditorSheet: View {
    let draft: AlertDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AlertEditorView(draft: draft)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annuler") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 360)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
