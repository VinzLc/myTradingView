import Foundation

/// Public USDⓈ-M perpetual futures data from Binance (no API key): open interest
/// history (last 30 days), futures candles and the live stream of forced liquidations.
public struct BinanceFuturesProvider: Sendable {
    private let session: URLSession
    private let http: HTTPClient
    private static let rest = "https://fapi.binance.com"
    private static let stream = "wss://fstream.binance.com/ws/"

    /// Binance keeps open interest history for 30 days.
    public static let maxHistory: TimeInterval = 29.5 * 86_400

    public init(session: URLSession = .shared) {
        self.session = session
        self.http = HTTPClient(session: session)
    }

    /// Open interest sampled every `period` (5m, 15m, 30m, 1h, 2h, 4h, 6h, 12h or 1D).
    public func openInterest(symbol: String, period: Timeframe, from start: Date, to end: Date) async throws -> [OpenInterestPoint] {
        let step = Int64(period.seconds * 1000)
        let endMs = Int64(end.timeIntervalSince1970 * 1000)
        var cursor = max(Int64(start.timeIntervalSince1970 * 1000), Int64((Date().timeIntervalSince1970 - Self.maxHistory) * 1000))
        var points: [OpenInterestPoint] = []
        while cursor < endMs {
            let pageEnd = min(endMs, cursor + step * 499)
            let url = URL.build(Self.rest + "/futures/data/openInterestHist", [
                ("symbol", symbol.uppercased()), ("period", BinanceProvider.interval(period)), ("limit", "500"),
                ("startTime", String(cursor)), ("endTime", String(pageEnd)),
            ])
            let rows = try await http.decode([OpenInterestRow].self, from: url)
            points.append(contentsOf: rows.compactMap(\.point))
            cursor = pageEnd + 1
        }
        var unique: [OpenInterestPoint] = []
        for point in points.sorted(by: { $0.time < $1.time }) where unique.last?.time != point.time {
            unique.append(point)
        }
        return unique
    }

    /// Futures candles between two dates.
    public func candles(symbol: String, interval: Timeframe, from start: Date, to end: Date) async throws -> [Candle] {
        let step = Int64(interval.seconds * 1000)
        let endMs = Int64(end.timeIntervalSince1970 * 1000)
        var cursor = Int64(start.timeIntervalSince1970 * 1000)
        var candles: [Candle] = []
        while cursor < endMs {
            let pageEnd = min(endMs, cursor + step * 1499)
            let url = URL.build(Self.rest + "/fapi/v1/klines", [
                ("symbol", symbol.uppercased()), ("interval", BinanceProvider.interval(interval)), ("limit", "1500"),
                ("startTime", String(cursor)), ("endTime", String(pageEnd)),
            ])
            let rows = try await http.decode([BinanceKline].self, from: url)
            candles.append(contentsOf: rows.map(\.candle))
            cursor = pageEnd + 1
        }
        return candles
    }

    /// Forced liquidations as they happen (Binance sends at most one per symbol and second).
    public func liquidations(symbol: String) -> AsyncStream<LiquidationEvent> {
        let url = URL(string: Self.stream + "\(symbol.lowercased())@forceOrder")!
        let session = self.session
        return AsyncStream { continuation in
            let task = Task {
                var attempt = 0
                while !Task.isCancelled {
                    do {
                        try await WebSocketReader.read(url: url, session: session) { data in
                            guard let event = try? JSONDecoder().decode(ForceOrderEvent.self, from: data).event else { return }
                            attempt = 0
                            continuation.yield(event)
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }
                    attempt += 1
                    await Task.backoff(attempt: attempt)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Wire formats

struct OpenInterestRow: Decodable {
    let sumOpenInterest: String
    let sumOpenInterestValue: String
    let timestamp: Double

    var point: OpenInterestPoint? {
        guard let contracts = Double(sumOpenInterest), let notional = Double(sumOpenInterestValue) else { return nil }
        return OpenInterestPoint(time: timestamp / 1000, contracts: contracts, notional: notional)
    }
}

struct ForceOrderEvent: Decodable {
    struct Order: Decodable {
        /// SELL = a long was liquidated, BUY = a short was liquidated.
        let S: String
        let ap: String
        let z: String
        let T: Double
    }
    let o: Order

    var event: LiquidationEvent? {
        guard let price = Double(o.ap), let quantity = Double(o.z), price > 0, quantity > 0 else { return nil }
        return LiquidationEvent(time: o.T / 1000, price: price, quantity: quantity, side: o.S == "SELL" ? .long : .short)
    }
}
