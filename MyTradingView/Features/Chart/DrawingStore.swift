import Foundation
import TradingCore

/// Drawings of every instrument, keyed by instrument id and saved as one JSON blob.
@MainActor
final class DrawingStore {
    static let storageKey = "drawings.v1"

    private var byInstrument: [String: [Drawing]]

    init() {
        byInstrument = Persistence.load([String: [Drawing]].self, forKey: Self.storageKey) ?? [:]
    }

    func drawings(for instrumentID: String) -> [Drawing] {
        byInstrument[instrumentID] ?? []
    }

    func set(_ drawings: [Drawing], for instrumentID: String) {
        byInstrument[instrumentID] = drawings.isEmpty ? nil : drawings
        Persistence.save(byInstrument, forKey: Self.storageKey)
    }

    /// Re-reads the saved drawings (after an iCloud update, for instance).
    func reload() {
        byInstrument = Persistence.load([String: [Drawing]].self, forKey: Self.storageKey) ?? [:]
    }
}
