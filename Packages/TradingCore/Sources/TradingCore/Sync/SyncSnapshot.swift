import Foundation

/// What one device shares in the sync folder: its synced values, each with the
/// time of its last change (made on whichever device). Each device writes only
/// its own snapshot file, so the file-syncing service never sees conflicting edits.
public struct SyncSnapshot: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        /// Seconds since 1970 of the last change; 0 = never changed since sync began.
        public var modified: TimeInterval
        /// Encoded value, as stored locally.
        public var data: Data

        public init(modified: TimeInterval, data: Data) {
            self.modified = modified
            self.data = data
        }
    }

    public static let currentFormat = 1

    public var format: Int
    public var device: String
    public var deviceName: String
    /// When the device last wrote this snapshot.
    public var updated: TimeInterval
    public var entries: [String: Entry]

    public init(device: String, deviceName: String, updated: TimeInterval, entries: [String: Entry],
                format: Int = SyncSnapshot.currentFormat) {
        self.format = format
        self.device = device
        self.deviceName = deviceName
        self.updated = updated
        self.entries = entries
    }
}

public enum SyncMerge {
    /// Entries to take from other devices: for each synced key, the most recently
    /// changed one among `others`, when it is more recent than the local entry.
    /// Equal times keep the local value. Snapshots of a newer format are ignored.
    public static func updates(local: [String: SyncSnapshot.Entry], others: [SyncSnapshot],
                               keys: Set<String>) -> [String: SyncSnapshot.Entry] {
        var newest: [String: SyncSnapshot.Entry] = [:]
        for snapshot in others where snapshot.format <= SyncSnapshot.currentFormat {
            for (key, entry) in snapshot.entries where keys.contains(key) {
                if let current = newest[key], current.modified >= entry.modified { continue }
                newest[key] = entry
            }
        }
        return newest.filter { key, entry in entry.modified > (local[key]?.modified ?? 0) }
    }
}
