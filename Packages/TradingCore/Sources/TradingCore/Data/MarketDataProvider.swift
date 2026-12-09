import Foundation

/// A source of market data. Implementations handle their own retries:
/// streams never throw, they reconnect (or keep polling) until cancelled.
public protocol MarketDataProvider: Sendable {
    var source: DataSource { get }

    /// Intervals served natively. Other timeframes are built from them (see `TimeframePlan`).
    var nativeIntervals: [Timeframe] { get }

    /// Intervals served natively for this symbol (a pair: those both its legs serve).
    func nativeIntervals(for symbol: String) -> [Timeframe]

    /// Most recent candles at a native interval — about `count` of them when the source has them.
    func candles(symbol: String, interval: Timeframe, count: Int) async throws -> CandleSeries

    /// Candles at a native interval strictly older than `date`, about `count` of them.
    /// An empty array means history is exhausted.
    func candles(symbol: String, interval: Timeframe, before date: Date, count: Int) async throws -> [Candle]

    /// Live updates at a native interval. Each element is a time-sorted batch meant to
    /// replace / extend the tail of the series (see `Array<Candle>.mergeTail`).
    func liveCandles(symbol: String, interval: Timeframe) -> AsyncStream<[Candle]>

    /// Watchlist quotes keyed by provider symbol (pushed or polled).
    func quotes(symbols: [String]) -> AsyncStream<[String: Quote]>

    func search(_ query: String) async throws -> [Instrument]
}

public extension MarketDataProvider {
    func nativeIntervals(for symbol: String) -> [Timeframe] { nativeIntervals }

    /// How this source serves a (possibly custom) timeframe, whatever the symbol.
    func plan(for timeframe: Timeframe) -> TimeframePlan {
        TimeframePlan(target: timeframe, native: nativeIntervals)
    }

    /// How this source serves a (possibly custom) timeframe of a symbol.
    func plan(for timeframe: Timeframe, symbol: String) -> TimeframePlan {
        TimeframePlan(target: timeframe, native: nativeIntervals(for: symbol))
    }
}

/// Holds one instance of each provider.
public struct ProviderRegistry: Sendable {
    public let binance: BinanceProvider
    public let yahoo: YahooFinanceProvider
    /// Pairs (BTC/SOL, TSLA/SPCX), from the two others.
    public let ratio: RatioProvider
    /// Perpetual futures data (open interest, liquidations) for crypto.
    public let futures: BinanceFuturesProvider

    public init(session: URLSession = .shared) {
        binance = BinanceProvider(session: session)
        yahoo = YahooFinanceProvider(session: session)
        ratio = RatioProvider(binance: binance, yahoo: yahoo)
        futures = BinanceFuturesProvider(session: session)
    }

    public func provider(for source: DataSource) -> any MarketDataProvider {
        switch source {
        case .binance: binance
        case .yahoo: yahoo
        case .ratio: ratio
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
    /// With `idleTimeout`, a connection that stays silent that long is dropped (a socket can
    /// die without an error, after the Mac sleeps or the network changes) so the caller reconnects.
    static func read(url: URL, session: URLSession, idleTimeout: TimeInterval? = nil, onMessage: (Data) -> Void) async throws {
        let socket = session.webSocketTask(with: url)
        socket.resume()
        let lastMessage = LastMessage()
        let watchdog = idleTimeout.map { timeout in
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    if lastMessage.age > timeout {
                        socket.cancel(with: .goingAway, reason: nil)
                        return
                    }
                }
            }
        }
        defer {
            watchdog?.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                switch try await socket.receive() {
                case .string(let text): onMessage(Data(text.utf8))
                case .data(let data): onMessage(data)
                @unknown default: break
                }
                lastMessage.touch()
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}

/// When a socket last received a message.
private final class LastMessage: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()

    func touch() {
        lock.withLock { date = Date() }
    }

    var age: TimeInterval {
        lock.withLock { Date().timeIntervalSince(date) }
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
