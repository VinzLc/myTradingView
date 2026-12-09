import Foundation
import TradingCore

/// Keeps the recent bars of one instrument / timeframe up to date, independently
/// of the chart on screen (used to watch Trend zone alerts).
@MainActor
final class CandleFeed {
    let instrument: Instrument
    let timeframe: Timeframe
    /// Called with the merged bars after the first load and on every live update.
    var onUpdate: (([Candle]) -> Void)?

    private let provider: any MarketDataProvider
    private let plan: TimeframePlan
    private let baseCount: Int
    private var base: [Candle] = []
    private var timeZone: TimeZone = .gmt
    private var sessionStart: TimeInterval = 0
    private var task: Task<Void, Never>?

    init(instrument: Instrument, timeframe: Timeframe, provider: any MarketDataProvider, bars: Int) {
        self.instrument = instrument
        self.timeframe = timeframe
        self.provider = provider
        plan = provider.plan(for: timeframe, symbol: instrument.symbol)
        baseCount = min(bars * plan.factor, 60_000)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.run()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                let series = try await provider.candles(symbol: instrument.symbol, interval: plan.base, count: baseCount)
                base = series.candles
                timeZone = series.timeZone
                sessionStart = series.sessionStart
                break
            } catch {
                attempt += 1
                try? await Task.sleep(for: .seconds(min(60, 5 * attempt)))
            }
        }
        guard !Task.isCancelled else { return }
        emit()
        for await batch in provider.liveCandles(symbol: instrument.symbol, interval: plan.base) {
            guard !Task.isCancelled else { break }
            base.mergeTail(batch)
            if base.count > baseCount * 2 {
                base.removeFirst(base.count - baseCount)
            }
            emit()
        }
    }

    private func emit() {
        onUpdate?(plan.aggregate(base, timeZone: timeZone, sessionStart: sessionStart))
    }
}
