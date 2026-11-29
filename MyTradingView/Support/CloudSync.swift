import Foundation
import Observation

/// Shares the user's data between the Mac and the iPhone through iCloud
/// key-value storage (watchlist, indicators, drawings, alerts).
///
/// - Local saves are pushed to iCloud as they happen.
/// - Changes coming from the other device are copied locally, then the
///   matching model reloads (without being pushed back).
/// - The first device to enable sync uploads the data iCloud doesn't have yet,
///   after a short delay that lets an existing iCloud copy arrive first.
@MainActor
@Observable
final class CloudSync {
    enum Status: Equatable {
        case off, active, noAccount, unavailable

        var title: String {
            switch self {
            case .off: "Démarrage…"
            case .active: "Active"
            case .noAccount: "Aucun compte iCloud"
            case .unavailable: "Indisponible"
            }
        }

        var detail: String {
            switch self {
            case .off: ""
            case .active: "Watchlist, indicateurs, dessins, alertes et wallet sont partagés entre tes appareils."
            case .noAccount: "Connecte-toi à iCloud dans les Réglages du système pour partager tes données."
            case .unavailable: "Nécessite le programme Apple Developer payant : Signing & Capabilities → + Capability → iCloud → Key-value storage (voir README)."
            }
        }
    }

    private(set) var status: Status = .off
    private(set) var lastActivity: Date?

    @ObservationIgnored private let store = NSUbiquitousKeyValueStore.default
    @ObservationIgnored private var reloaders: [String: () -> Void] = [:]
    @ObservationIgnored private var isApplyingRemoteChanges = false
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var seedTask: Task<Void, Never>?

    /// Declares a synced key and how to reload it when another device changes it.
    func register(_ key: String, reload: @escaping () -> Void) {
        reloaders[key] = reload
    }

    func start() {
        guard status == .off else { return }
        Persistence.addSaveObserver { [weak self] key, data in
            self?.push(data, forKey: key)
        }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            status = .noAccount
            return
        }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] notification in
            let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            MainActor.assumeIsolated {
                self?.adopt(keys: keys)
            }
        }
        // Returns false when the app is not signed with the iCloud entitlement.
        guard store.synchronize() else {
            status = .unavailable
            return
        }
        status = .active
        adopt(keys: nil)
        seedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.seedMissingKeys()
        }
    }

    func syncNow() {
        guard status == .active else { return }
        store.synchronize()
        adopt(keys: nil)
    }

    private func push(_ data: Data, forKey key: String) {
        guard status == .active, !isApplyingRemoteChanges, reloaders[key] != nil else { return }
        store.set(data, forKey: key)
        lastActivity = Date()
    }

    /// Copies iCloud values into the local store and reloads what changed.
    private func adopt(keys: [String]?) {
        let candidates = keys?.filter { reloaders[$0] != nil } ?? Array(reloaders.keys)
        isApplyingRemoteChanges = true
        defer { isApplyingRemoteChanges = false }
        for key in candidates {
            guard let data = store.data(forKey: key), data != UserDefaults.standard.data(forKey: key) else { continue }
            UserDefaults.standard.set(data, forKey: key)
            reloaders[key]?()
            lastActivity = Date()
        }
    }

    /// Uploads local data that iCloud doesn't have yet. Only data the user
    /// created is saved locally (defaults are not), so a fresh install never
    /// overwrites the other device's data with its defaults.
    private func seedMissingKeys() {
        guard status == .active else { return }
        for key in reloaders.keys where store.data(forKey: key) == nil {
            if let data = UserDefaults.standard.data(forKey: key) {
                store.set(data, forKey: key)
                lastActivity = Date()
            }
        }
    }
}
