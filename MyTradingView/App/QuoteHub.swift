import Foundation
import Observation
import TradingCore

/// Single source of live quotes. Each feature subscribes with its own list of
/// instruments (watchlist, alerts…); the hub streams the union once per provider
/// (Binance pushes over WebSocket, Yahoo is polled) and notifies listeners.
@MainActor
@Observable
final class QuoteHub {
    private(set) var quotes: [Instrument.ID: Quote] = [:]

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private var subscriptions: [String: [Instrument]] = [:]
    @ObservationIgnored private var listeners: [([Instrument.ID: Quote]) -> Void] = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var streamedIDs: Set<Instrument.ID> = []
    @ObservationIgnored private var isActive = false

    init(providers: ProviderRegistry) {
        self.providers = providers
    }

    /// Replaces the instruments followed by `owner`.
    func subscribe(_ owner: String, to instruments: [Instrument]) {
        subscriptions[owner] = instruments
        refresh()
    }

    /// Called on the main actor with each batch of fresh quotes.
    func addListener(_ listener: @escaping ([Instrument.ID: Quote]) -> Void) {
        listeners.append(listener)
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        refresh(force: true)
    }

    /// Reopens the streams (after the Mac wakes up, its sockets are usually dead).
    func reconnect() {
        guard isActive else { return }
        refresh(force: true)
    }

    private var instruments: [Instrument] {
        var seen = Set<Instrument.ID>()
        return subscriptions.values.joined().filter { seen.insert($0.id).inserted }
    }

    private func refresh(force: Bool = false) {
        let instruments = self.instruments
        let ids = Set(instruments.map(\.id))
        guard force || ids != streamedIDs else { return }
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        streamedIDs = isActive ? ids : []
        guard isActive else { return }
        for source in DataSource.allCases {
            let symbols = instruments.filter { $0.source == source }.map(\.symbol)
            guard !symbols.isEmpty else { continue }
            let stream = providers.provider(for: source).quotes(symbols: symbols)
            tasks.append(Task {
                for await batch in stream {
                    var changes: [Instrument.ID: Quote] = [:]
                    for (symbol, quote) in batch {
                        changes["\(source.rawValue):\(symbol)"] = quote
                    }
                    self.quotes.merge(changes) { _, new in new }
                    for listener in self.listeners { listener(changes) }
                }
            })
        }
    }
}
