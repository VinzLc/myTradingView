import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        @Bindable var chart = app.chart
        Form {
            Section("Apparence") {
                Picker("Thème", selection: $app.appearance) {
                    ForEach(Appearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
            }
            Section {
                Picker("Fuseau horaire (intraday)", selection: $chart.timeZoneMode) {
                    ForEach(TimeZoneMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("Couleurs des bougies", selection: $chart.candlePalette) {
                    ForEach(CandlePalette.allCases) { palette in
                        Text(palette.title).tag(palette)
                    }
                }
                Toggle("Afficher le volume", isOn: $chart.showVolume)
            } header: {
                Text("Graphique")
            } footer: {
                Text("Les bougies journalières et plus utilisent toujours le calendrier de la place de cotation.")
            }
            Section {
                LabeledContent("Synchronisation") {
                    Label(app.cloud.status.title,
                          systemImage: app.cloud.status == .active ? "checkmark.icloud" : "exclamationmark.icloud")
                        .foregroundStyle(app.cloud.status == .active ? Color.green : Color.secondary)
                }
                if let last = app.cloud.lastActivity {
                    LabeledContent("Dernier échange", value: last.formatted(date: .omitted, time: .shortened))
                }
                if app.cloud.status == .active {
                    Button("Synchroniser maintenant") { app.cloud.syncNow() }
                }
            } header: {
                Text("iCloud")
            } footer: {
                Text(app.cloud.status.detail)
            }
            Section {
                LabeledContent("Crypto", value: "Binance · temps réel")
                LabeledContent("Actions, indices, forex", value: "Yahoo Finance · ~15 s")
            } header: {
                Text("Sources de données")
            } footer: {
                Text("Données publiques gratuites, à titre indicatif, pour un usage personnel.")
            }
        }
        .formStyle(.grouped)
    }
}
