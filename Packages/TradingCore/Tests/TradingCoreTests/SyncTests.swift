import Foundation
import Testing
@testable import TradingCore

@Suite("Folder sync")
struct SyncTests {
    func entry(_ modified: TimeInterval, _ text: String) -> SyncSnapshot.Entry {
        SyncSnapshot.Entry(modified: modified, data: Data(text.utf8))
    }

    func snapshot(_ device: String, _ entries: [String: SyncSnapshot.Entry], format: Int = 1) -> SyncSnapshot {
        SyncSnapshot(device: device, deviceName: device, updated: 0, entries: entries, format: format)
    }

    @Test func newerRemoteValuesWin() {
        let local = ["watchlist": entry(100, "mac"), "alerts": entry(300, "mac alerts")]
        let phone = snapshot("phone", ["watchlist": entry(200, "phone"), "alerts": entry(250, "old alerts")])
        let updates = SyncMerge.updates(local: local, others: [phone], keys: ["watchlist", "alerts"])
        #expect(updates == ["watchlist": entry(200, "phone")])
    }

    @Test func newestAmongDevicesAndUnknownKeys() {
        let a = snapshot("a", ["drawings": entry(10, "a"), "other": entry(99, "x")])
        let b = snapshot("b", ["drawings": entry(20, "b")])
        let c = snapshot("c", ["drawings": entry(15, "c")])
        let updates = SyncMerge.updates(local: [:], others: [a, b, c], keys: ["drawings"])
        #expect(updates == ["drawings": entry(20, "b")])
    }

    @Test func tiesAndNeverChangedValuesStayLocal() {
        let local = ["watchlist": entry(50, "mine")]
        let remote = snapshot("r", ["watchlist": entry(50, "theirs"), "alerts": entry(0, "untouched")])
        #expect(SyncMerge.updates(local: local, others: [remote], keys: ["watchlist", "alerts"]).isEmpty)
    }

    @Test func futureFormatsAreIgnored() {
        let remote = snapshot("r", ["watchlist": entry(500, "v2")], format: SyncSnapshot.currentFormat + 1)
        #expect(SyncMerge.updates(local: [:], others: [remote], keys: ["watchlist"]).isEmpty)
    }

    @Test func snapshotRoundTrip() throws {
        let original = snapshot("mac", ["watchlist": entry(1_764_277_000.5, #"{"a":1}"#)])
        let encoded = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(SyncSnapshot.self, from: encoded) == original)
        // Values travel as base64 strings.
        #expect(String(decoding: encoded, as: UTF8.self).contains(Data(#"{"a":1}"#.utf8).base64EncodedString()))
    }
}
