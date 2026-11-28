import CoreGraphics
import Foundation
import ImageIO
import Observation
import TradingCore

/// Official logos of instruments, for the lists:
/// - cryptos: the logo Binance shows for the base asset (BTC, SOL, JUP…), from its
///   public list of assets, refreshed weekly;
/// - stocks, ETFs and funds: the logo published for the ticker by Financial Modeling Prep.
/// Each logo is downloaded once and kept in the caches folder. Instruments without one
/// (indices, forex, unknown tickers) keep the generic icon; misses are retried after a day.
@MainActor
@Observable
final class LogoStore {
    static let shared = LogoStore()

    private(set) var images: [Instrument.ID: CGImage] = [:]

    @ObservationIgnored private var inFlight: Set<Instrument.ID> = []
    @ObservationIgnored private var cryptoLogosTask: Task<[String: URL], Never>?
    @ObservationIgnored private var missing: [String: TimeInterval]
    @ObservationIgnored private let directory: URL

    private static let missingKey = "logos.missing"
    private static let retryAfter: TimeInterval = 86_400

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        directory = caches.appendingPathComponent("Logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        missing = UserDefaults.standard.dictionary(forKey: Self.missingKey) as? [String: TimeInterval] ?? [:]
    }

    func image(for instrument: Instrument) -> CGImage? {
        images[instrument.id]
    }

    /// Makes the logo available (from the disk cache, or downloaded), if there is one.
    func load(_ instrument: Instrument) async {
        let id = instrument.id
        guard images[id] == nil, !inFlight.contains(id) else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        let file = directory.appendingPathComponent(Self.fileName(for: id))
        if let data = try? Data(contentsOf: file), let image = Self.decode(data) {
            images[id] = image
            return
        }
        if let since = missing[id], Date().timeIntervalSince1970 - since < Self.retryAfter { return }
        guard let url = await logoURL(for: instrument) else {
            markMissing(id)
            return
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return } // offline: next time
        guard (response as? HTTPURLResponse)?.statusCode == 200, let image = Self.decode(data) else {
            markMissing(id)
            return
        }
        try? data.write(to: file, options: .atomic)
        images[id] = image
    }

    private func markMissing(_ id: Instrument.ID) {
        missing[id] = Date().timeIntervalSince1970
        UserDefaults.standard.set(missing, forKey: Self.missingKey)
    }

    // MARK: Sources

    private func logoURL(for instrument: Instrument) async -> URL? {
        switch instrument.assetClass {
        case .crypto:
            guard let base = Self.baseAsset(of: instrument) else { return nil }
            return await cryptoLogos()[base]
        case .stock, .etf, .fund:
            guard instrument.source == .yahoo,
                  let ticker = instrument.symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            return URL(string: "https://financialmodelingprep.com/image-stock/\(ticker).png")
        default:
            return nil
        }
    }

    /// "SOLUSDT" → "SOL" (Binance), "BTC-USD" → "BTC" (Yahoo).
    static func baseAsset(of instrument: Instrument) -> String? {
        let symbol = instrument.symbol.uppercased()
        if instrument.source == .yahoo {
            return symbol.split(separator: "-").first.map(String.init)
        }
        let quotes = [instrument.currency?.uppercased()].compactMap { $0 }
            + ["USDT", "USDC", "FDUSD", "TUSD", "BUSD", "BTC", "ETH", "BNB", "EUR", "TRY"]
        for quote in quotes where symbol.hasSuffix(quote) && symbol.count > quote.count {
            return String(symbol.dropLast(quote.count))
        }
        return nil
    }

    /// Binance's logos by asset code, shared by all the cryptos being loaded.
    private func cryptoLogos() async -> [String: URL] {
        if let task = cryptoLogosTask { return await task.value }
        let cacheFile = directory.appendingPathComponent("binance-assets.json")
        let task = Task { await Self.fetchCryptoLogos(cacheFile: cacheFile) }
        cryptoLogosTask = task
        return await task.value
    }

    private nonisolated static func fetchCryptoLogos(cacheFile: URL) async -> [String: URL] {
        func cached(maxAge: TimeInterval) -> [String: URL]? {
            guard let date = (try? FileManager.default.attributesOfItem(atPath: cacheFile.path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(date) < maxAge,
                  let data = try? Data(contentsOf: cacheFile),
                  let map = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
            return map.compactMapValues(URL.init(string:))
        }
        if let fresh = cached(maxAge: 7 * 86_400) { return fresh }
        var request = URLRequest(url: URL(string: "https://www.binance.com/bapi/asset/v2/public/asset/asset/get-all-asset")!)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let list = try? JSONDecoder().decode(AssetList.self, from: data) else {
            return cached(maxAge: .infinity) ?? [:] // an old list beats none
        }
        var map: [String: String] = [:]
        for asset in list.data ?? [] {
            if let logo = asset.logoUrl, !logo.isEmpty { map[asset.assetCode.uppercased()] = logo }
        }
        if !map.isEmpty, let encoded = try? JSONEncoder().encode(map) {
            try? encoded.write(to: cacheFile, options: .atomic)
        }
        return map.compactMapValues(URL.init(string:))
    }

    private struct AssetList: Decodable {
        struct Asset: Decodable {
            let assetCode: String
            let logoUrl: String?
        }
        let data: [Asset]?
    }

    // MARK: Files

    private static func fileName(for id: Instrument.ID) -> String {
        id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? String($0) : "_" }.joined() + ".img"
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
