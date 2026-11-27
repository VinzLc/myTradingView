import Foundation

/// A source of market data. Implementations handle their own retries:
/// streams never throw, they reconnect (or keep polling) until cancelled.
public protocol MarketDataProvider: Sendable {
    var source: DataSource { get }

    /// Most recent candles, for the initial chart load.
    func candles(symbol: String, timeframe: Timeframe) async throws -> CandleSeries

    /// Candles strictly older than `date`. An empty array means history is exhausted.
    func candles(symbol: String, timeframe: Timeframe, before date: Date) async throws -> [Candle]

    /// Live updates. Each element is a time-sorted batch meant to replace / extend
    /// the tail of the series (see `Array<Candle>.mergeTail`).
    func liveCandles(symbol: String, timeframe: Timeframe) -> AsyncStream<[Candle]>

    /// Watchlist quotes keyed by provider symbol (pushed or polled).
    func quotes(symbols: [String]) -> AsyncStream<[String: Quote]>

    func search(_ query: String) async throws -> [Instrument]
}

/// Holds one instance of each provider.
public struct ProviderRegistry: Sendable {
    public let binance: BinanceProvider
    public let yahoo: YahooFinanceProvider

    public init(session: URLSession = .shared) {
        binance = BinanceProvider(session: session)
        yahoo = YahooFinanceProvider(session: session)
    }

    public func provider(for source: DataSource) -> any MarketDataProvider {
        switch source {
        case .binance: binance
        case .yahoo: yahoo
        }
    }
}

// MARK: - HTTP

struct HTTPClient: Sendable {
    let session: URLSession
    var headers: [String: String] = [:]

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MarketDataError.http(status: http.statusCode, message: Self.errorMessage(in: data))
        }
        return data
    }

    func decode<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        let data = try await get(url)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MarketDataError.decoding(String(describing: error))
        }
    }

    /// Extracts a human readable message from Binance / Yahoo error payloads.
    static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data.prefix(160), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        if let message = object["msg"] as? String { return message }
        for key in ["chart", "finance", "spark"] {
            if let inner = object[key] as? [String: Any],
               let error = inner["error"] as? [String: Any],
               let description = error["description"] as? String {
                return description
            }
        }
        return nil
    }
}

extension URL {
    /// Builds `base?k1=v1&k2=v2` with strict percent-encoding of the values.
    static func build(_ base: String, _ query: [(String, String)] = []) -> URL {
        guard !query.isEmpty else { return URL(string: base)! }
        let encoded = query.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&")
        return URL(string: base + "?" + encoded)!
    }

    static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - WebSocket

enum WebSocketReader {
    /// Reads messages until the connection fails (throws) or the task is cancelled.
    static func read(url: URL, session: URLSession, onMessage: (Data) -> Void) async throws {
        let socket = session.webSocketTask(with: url)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                switch try await socket.receive() {
                case .string(let text): onMessage(Data(text.utf8))
                case .data(let data): onMessage(data)
                @unknown default: break
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}

extension Task where Success == Never, Failure == Never {
    /// Exponential backoff: 1, 2, 4, 8… seconds, capped at 30 s.
    static func backoff(attempt: Int) async {
        let seconds = min(30.0, pow(2.0, Double(max(0, attempt - 1))))
        try? await Task.sleep(for: .seconds(seconds))
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
