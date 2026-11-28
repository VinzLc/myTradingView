import Foundation

/// Tiny JSON-in-UserDefaults persistence for settings, watchlist, indicators,
/// drawings and alerts. The sync engines (`FolderSync`, `CloudSync`) watch the
/// saves to share some keys with the user's other devices.
@MainActor
enum Persistence {
    private static var saveObservers: [(String, Data) -> Void] = []

    /// Calls `observer` after every save, with the key and the encoded value.
    static func addSaveObserver(_ observer: @escaping (String, Data) -> Void) {
        saveObservers.append(observer)
    }

    static func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, forKey key: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys] // stable bytes, so unchanged data compares equal
        guard let data = try? encoder.encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
        for observer in saveObservers { observer(key, data) }
    }
}
