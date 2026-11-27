import Foundation

/// Tiny JSON-in-UserDefaults persistence for settings, watchlist, indicators,
/// drawings and alerts. `CloudSync` mirrors some keys to iCloud via `onSave`.
@MainActor
enum Persistence {
    /// Called after every save, with the key and the encoded value.
    static var onSave: ((String, Data) -> Void)?

    static func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, forKey key: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys] // stable bytes, so unchanged data compares equal
        guard let data = try? encoder.encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
        onSave?(key, data)
    }
}
