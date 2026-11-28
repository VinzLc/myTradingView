import Foundation
import Observation
import TradingCore
#if os(iOS)
import UIKit
#endif

/// Shares the user's data between the Mac and the iPhone through a folder of
/// iCloud Drive chosen once on each device: the free alternative to iCloud
/// key-value storage (`CloudSync`), which needs the paid Apple Developer Program.
///
/// Each device writes only its own file in the folder (`<device id>.json`), so
/// iCloud Drive never has to settle conflicting edits. Every device reads the
/// others' files and keeps, key by key, the most recently changed value
/// (`SyncMerge`). Changes are written a moment after they happen; the folder is
/// read when the app comes to the front and every 15 s while it is used.
@MainActor
@Observable
final class FolderSync {
    enum Status: Equatable {
        /// No folder chosen.
        case off
        case active
        /// The chosen folder already holds another device's data: keep which?
        case needsChoice(Peer)
        /// The folder can no longer be reached (moved, renamed, access lost…).
        case failed(String)
    }

    /// Another device seen in the folder.
    struct Peer: Equatable, Identifiable {
        var id: String
        var name: String
        var updated: Date?
    }

    private(set) var status: Status = .off
    private(set) var folderName: String?
    /// False when the chosen folder is not in iCloud Drive (nothing would travel).
    private(set) var isInICloudDrive = true
    private(set) var lastSync: Date?
    private(set) var peers: [Peer] = []

    let deviceID: String
    let deviceName: String

    @ObservationIgnored private var reloaders: [String: () -> Void] = [:]
    @ObservationIgnored private var folder: URL?
    /// Folder picked but waiting for the user's choice (see `Status.needsChoice`).
    @ObservationIgnored private var pendingFolder: URL?
    /// Last known bytes of each synced key, to ignore saves that change nothing.
    @ObservationIgnored private var known: [String: Data] = [:]
    /// Time of the last change of each synced key (persisted).
    @ObservationIgnored private var modified: [String: TimeInterval]
    @ObservationIgnored private var isApplyingRemoteChanges = false
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var isForeground = true
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsAnotherSync = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Folders whose security scope (granted by the folder picker) must be released.
    @ObservationIgnored private var scopedURLs: Set<URL> = []

    private enum Keys {
        static let bookmark = "sync.folder.bookmark"
        static let deviceID = "sync.folder.deviceID"
        static let modified = "sync.folder.modified"
    }

    private var fileName: String { "\(deviceID).json" }

    init() {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: Keys.deviceID) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Keys.deviceID)
        }
        #if os(macOS)
        deviceName = "Mac"
        #else
        deviceName = UIDevice.current.model
        #endif
        modified = defaults.dictionary(forKey: Keys.modified) as? [String: TimeInterval] ?? [:]
    }

    /// Declares a synced key and how to reload it when another device changed it.
    func register(_ key: String, reload: @escaping () -> Void) {
        reloaders[key] = reload
    }

    /// Watches local changes and reconnects to the folder chosen earlier.
    func start() {
        guard !started else { return }
        started = true
        for key in reloaders.keys {
            known[key] = UserDefaults.standard.data(forKey: key)
        }
        Persistence.addSaveObserver { [weak self] key, data in
            self?.localChange(key, data)
        }
        guard let bookmark = UserDefaults.standard.data(forKey: Keys.bookmark) else { return }
        do {
            let (url, isStale) = try Self.resolve(bookmark)
            beginAccess(url)
            if isStale, let fresh = try? Self.bookmark(for: url) {
                UserDefaults.standard.set(fresh, forKey: Keys.bookmark)
            }
            activate(url)
        } catch {
            status = .failed("Dossier de synchro introuvable : choisis-le à nouveau.")
        }
    }

    /// The picker's grant can return false for a folder that needs no scope: access is
    /// then checked by reading the folder.
    private func beginAccess(_ url: URL) {
        if url.startAccessingSecurityScopedResource() { scopedURLs.insert(url) }
    }

    private func endAccess(_ url: URL?) {
        guard let url, scopedURLs.remove(url) != nil else { return }
        url.stopAccessingSecurityScopedResource()
    }

    // MARK: Folder choice

    /// Uses `url` (picked by the user) as the sync folder.
    func connect(to url: URL) async {
        disconnect()
        beginAccess(url)
        let scan = await Self.scan(url, ownFile: fileName)
        guard scan.isReadable else {
            endAccess(url)
            status = .failed("Impossible de lire ce dossier : choisis-en un autre.")
            return
        }
        if scan.otherDeviceFiles > 0 {
            // Another device already syncs there: let the user say whose data to keep.
            pendingFolder = url
            let newest = scan.snapshots.max { $0.updated < $1.updated }
            status = .needsChoice(Peer(id: newest?.device ?? "",
                                       name: newest?.deviceName ?? "un autre appareil",
                                       updated: newest.map { Date(timeIntervalSince1970: $0.updated) }))
        } else {
            // First device in the folder: its data is the reference.
            stampLocalData()
            activate(url, isNew: true)
        }
    }

    /// Answer to `Status.needsChoice`.
    func resolveChoice(useFolderData: Bool) {
        guard case .needsChoice = status, let url = pendingFolder else { return }
        pendingFolder = nil
        if useFolderData {
            // Every value of the folder is then more recent than the local ones.
            modified = [:]
            saveModified()
        } else {
            stampLocalData()
        }
        activate(url, isNew: true)
    }

    func cancelChoice() {
        endAccess(pendingFolder)
        pendingFolder = nil
        status = .off
    }

    /// Stops syncing (the folder and its files stay as they are).
    func disconnect() {
        pollTask?.cancel()
        writeTask?.cancel()
        pollTask = nil
        writeTask = nil
        endAccess(folder)
        endAccess(pendingFolder)
        folder = nil
        pendingFolder = nil
        UserDefaults.standard.removeObject(forKey: Keys.bookmark)
        status = .off
        folderName = nil
        peers = []
        lastSync = nil
    }

    private func activate(_ url: URL, isNew: Bool = false) {
        folder = url
        folderName = FileManager.default.displayName(atPath: url.path)
        isInICloudDrive = (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) ?? false
        if isNew, let bookmark = try? Self.bookmark(for: url) {
            UserDefaults.standard.set(bookmark, forKey: Keys.bookmark)
        }
        status = .active
        if isNew { isDirty = true }
        syncNow()
        startPolling()
    }

    /// Dates the data present on this device now, so that it wins over older copies.
    private func stampLocalData() {
        let now = Date().timeIntervalSince1970
        for key in reloaders.keys where UserDefaults.standard.data(forKey: key) != nil {
            modified[key] = now
        }
        saveModified()
    }

    // MARK: Local changes

    private func localChange(_ key: String, _ data: Data) {
        guard reloaders[key] != nil, known[key] != data else { return }
        known[key] = data
        guard !isApplyingRemoteChanges else { return }
        modified[key] = Date().timeIntervalSince1970
        saveModified()
        isDirty = true
        scheduleWrite()
    }

    private func saveModified() {
        UserDefaults.standard.set(modified, forKey: Keys.modified)
    }

    // MARK: Syncing

    /// iOS: syncs when the app comes to the front, and writes pending changes before
    /// it leaves. The Mac keeps syncing in the background.
    func setActive(_ active: Bool) {
        #if os(iOS)
        isForeground = active
        #endif
        if active {
            syncNow()
        } else {
            flush()
        }
    }

    /// Reads the other devices' files, takes their newer values, then writes this
    /// device's file if something changed.
    func syncNow() {
        guard status == .active, let folder else { return }
        guard !isSyncing else {
            needsAnotherSync = true
            return
        }
        isSyncing = true
        let ownFile = fileName
        Task {
            let scan = await Self.scan(folder, ownFile: ownFile)
            if self.status == .active, self.folder == folder {
                if scan.isReadable {
                    self.merge(scan.snapshots)
                    self.peers = scan.snapshots
                        .map { Peer(id: $0.device, name: $0.deviceName, updated: Date(timeIntervalSince1970: $0.updated)) }
                        .sorted { $0.name < $1.name }
                    self.lastSync = Date()
                    if !scan.ownFileExists { self.isDirty = true }
                    await self.writeIfNeeded()
                } else {
                    self.status = .failed("Dossier de synchro inaccessible : choisis-le à nouveau.")
                }
            }
            self.isSyncing = false
            if self.needsAnotherSync {
                self.needsAnotherSync = false
                self.syncNow()
            }
        }
    }

    private func merge(_ snapshots: [SyncSnapshot]) {
        var local: [String: SyncSnapshot.Entry] = [:]
        for key in reloaders.keys {
            let data = UserDefaults.standard.data(forKey: key) ?? Data()
            local[key] = SyncSnapshot.Entry(modified: modified[key] ?? 0, data: data)
        }
        let updates = SyncMerge.updates(local: local, others: snapshots, keys: Set(reloaders.keys))
        guard !updates.isEmpty else { return }
        isApplyingRemoteChanges = true
        defer { isApplyingRemoteChanges = false }
        for (key, entry) in updates {
            modified[key] = entry.modified
            guard entry.data != local[key]?.data else { continue }
            UserDefaults.standard.set(entry.data, forKey: key)
            known[key] = entry.data
            reloaders[key]?()
        }
        saveModified()
        // This device's file should carry the new values and times too.
        isDirty = true
    }

    private func scheduleWrite() {
        guard status == .active else { return }
        writeTask?.cancel()
        writeTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self.writeIfNeeded()
        }
    }

    private func flush() {
        guard status == .active, isDirty else { return }
        writeTask?.cancel()
        #if os(iOS)
        // Finish writing even if iOS suspends the app right after.
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FolderSync")
        Task {
            await self.writeIfNeeded()
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }
        #else
        Task { await self.writeIfNeeded() }
        #endif
    }

    private func writeIfNeeded() async {
        guard status == .active, isDirty, let folder else { return }
        isDirty = false
        var entries: [String: SyncSnapshot.Entry] = [:]
        for key in reloaders.keys {
            guard let data = UserDefaults.standard.data(forKey: key) else { continue }
            entries[key] = SyncSnapshot.Entry(modified: modified[key] ?? 0, data: data)
        }
        let snapshot = SyncSnapshot(device: deviceID, deviceName: deviceName,
                                    updated: Date().timeIntervalSince1970, entries: entries)
        do {
            try await Self.write(snapshot, to: folder.appendingPathComponent(fileName))
        } catch {
            isDirty = true
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if self.isForeground { self.syncNow() }
            }
        }
    }

    // MARK: Files (off the main thread)

    private struct Scan: Sendable {
        var isReadable = true
        var snapshots: [SyncSnapshot] = []
        /// Other devices' files, downloaded or not.
        var otherDeviceFiles = 0
        var ownFileExists = false
    }

    private nonisolated static func scan(_ folder: URL, ownFile: String) async -> Scan {
        await Task.detached(priority: .utility) {
            var scan = Scan()
            let manager = FileManager.default
            let keys: [URLResourceKey] = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            guard let urls = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else {
                scan.isReadable = false
                return scan
            }
            for url in urls {
                let name = url.lastPathComponent
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    // iOS stand-in for a file not downloaded yet: ".<name>.icloud".
                    let original = String(name.dropFirst().dropLast(".icloud".count))
                    guard original.hasSuffix(".json"), original != ownFile else { continue }
                    scan.otherDeviceFiles += 1
                    try? manager.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(original))
                    continue
                }
                guard name.hasSuffix(".json") else { continue }
                guard name != ownFile else {
                    scan.ownFileExists = true
                    continue
                }
                scan.otherDeviceFiles += 1
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isUbiquitousItem == true {
                    let state = values?.ubiquitousItemDownloadingStatus
                    if state != .current {
                        // Fetch the latest version for the next pass.
                        try? manager.startDownloadingUbiquitousItem(at: url)
                    }
                    if state == .notDownloaded { continue }
                }
                if let snapshot = read(url) {
                    scan.snapshots.append(snapshot)
                }
            }
            return scan
        }.value
    }

    private nonisolated static func read(_ url: URL) -> SyncSnapshot? {
        var snapshot: SyncSnapshot?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { url in
            guard let data = try? Data(contentsOf: url) else { return }
            snapshot = try? JSONDecoder().decode(SyncSnapshot.self, from: data)
        }
        return snapshot
    }

    private nonisolated static func write(_ snapshot: SyncSnapshot, to url: URL) async throws {
        try await Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [.forReplacing], error: &coordinationError) { url in
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if let error = coordinationError ?? writeError { throw error }
        }.value
    }

    // MARK: Bookmarks

    /// A bookmark keeps the access granted by the folder picker across launches
    /// (security-scoped on the Mac's sandbox; implicit on iOS).
    private static func bookmark(for url: URL) throws -> Data {
        #if os(macOS)
        if let scoped = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            return scoped
        }
        #endif
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolve(_ bookmark: Data) throws -> (URL, isStale: Bool) {
        var isStale = false
        #if os(macOS)
        if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil,
                              bookmarkDataIsStale: &isStale) {
            return (url, isStale)
        }
        #endif
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }
}
