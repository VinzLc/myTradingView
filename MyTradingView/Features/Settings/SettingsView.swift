import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        @Bindable var chart = app.chart
        Form {
            FolderSyncSection(sync: app.folderSync)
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
            if app.cloud.status == .active {
                // iCloud key-value sync, when the app is signed by a paid developer account.
                Section {
                    LabeledContent("Synchronisation") {
                        Label(app.cloud.status.title, systemImage: "checkmark.icloud")
                            .foregroundStyle(Color.green)
                    }
                    if let last = app.cloud.lastActivity {
                        LabeledContent("Dernier échange", value: last.formatted(date: .omitted, time: .shortened))
                    }
                    Button("Synchroniser maintenant") { app.cloud.syncNow() }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text(app.cloud.status.detail)
                }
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

/// Sync through a folder of iCloud Drive chosen on each device (free account).
private struct FolderSyncSection: View {
    let sync: FolderSync

    @State private var isPickingFolder = false

    var body: some View {
        Section {
            switch sync.status {
            case .off:
                Button("Choisir le dossier iCloud Drive…", systemImage: "folder.badge.plus") {
                    isPickingFolder = true
                }
            case .active:
                LabeledContent("État") {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                }
                LabeledContent("Dossier", value: sync.folderName ?? "—")
                if !sync.isInICloudDrive {
                    Label("Ce dossier n'est pas dans iCloud Drive : tes autres appareils ne le verront pas.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.orange)
                }
                if let last = sync.lastSync {
                    LabeledContent("Dernière vérification", value: last.formatted(date: .omitted, time: .standard))
                }
                if sync.peers.isEmpty {
                    LabeledContent("Autres appareils", value: "aucun pour l'instant")
                } else {
                    ForEach(sync.peers) { peer in
                        LabeledContent(peer.name, value: peer.updated.map(Self.relative) ?? "—")
                    }
                }
                Button("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath") { sync.syncNow() }
                Button("Changer de dossier…", systemImage: "folder") { isPickingFolder = true }
                Button("Arrêter la synchro", systemImage: "xmark.circle", role: .destructive) { sync.disconnect() }
            case .needsChoice(let peer):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ce dossier contient déjà les données de « \(peer.name) »")
                        .font(.headline)
                    if let updated = peer.updated {
                        Text("Mises à jour \(Self.relative(updated)).")
                            .foregroundStyle(.secondary)
                    }
                    Text("Watchlist, indicateurs, unités de temps, dessins et alertes : lesquels garder ?")
                        .foregroundStyle(.secondary)
                }
                Button("Utiliser les données du dossier", systemImage: "arrow.down.circle") {
                    sync.resolveChoice(useFolderData: true)
                }
                Button("Garder celles de cet appareil", systemImage: "arrow.up.circle") {
                    sync.resolveChoice(useFolderData: false)
                }
                Button("Annuler", role: .cancel) { sync.cancelChoice() }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.orange)
                Button("Choisir le dossier iCloud Drive…", systemImage: "folder.badge.plus") {
                    isPickingFolder = true
                }
                Button("Arrêter la synchro", systemImage: "xmark.circle", role: .destructive) { sync.disconnect() }
            }
        } header: {
            Text("Synchronisation Mac ↔ iPhone")
        } footer: {
            Text("Choisis le même dossier iCloud Drive sur le Mac et sur l'iPhone (par exemple iCloud Drive › MyTradingView). La watchlist, les indicateurs, les unités de temps, les dessins, les alertes et l'adresse du wallet y sont partagés, sans compte développeur payant. Synchro à l'ouverture de l'app puis toutes les 15 s.")
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            Task { await sync.connect(to: url) }
        }
    }

    private static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}
