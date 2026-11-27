import SwiftUI
import TradingCore

enum TimeZoneMode: String, CaseIterable, Codable, Identifiable {
    case local, exchange

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: "Heure locale"
        case .exchange: "Heure de la place"
        }
    }
}

/// State of the chart: symbol, timeframe, candles, indicators and viewport.
/// Loads the latest candles, then streams live updates and fetches older
/// history on demand when the user scrolls to the left edge.
@MainActor
@Observable
final class ChartModel {
    enum Phase: Equatable {
        case idle, loading, ready, failed(String)
    }

    struct LegendValue {
        var value: Double
        var colorHex: String
    }

    /// Synced with iCloud.
    nonisolated static let indicatorsStorageKey = "chart.indicators.v1"

    private enum Keys {
        static let instrument = "chart.instrument"
        static let timeframe = "chart.timeframe"
        static let style = "chart.style"
        static let volume = "chart.showVolume"
        static let indicators = ChartModel.indicatorsStorageKey
        static let timeZone = "chart.timeZoneMode"
        static let magnet = "chart.magnet"
    }

    static let palette = ["#2962FF", "#FF9800", "#E91E63", "#00BCD4", "#9C27B0", "#4CAF50", "#FFC107", "#795548"]

    static let defaultIndicators: [IndicatorConfig] = [
        IndicatorConfig(kind: .ema, length: 20, colorHex: "#2962FF"),
        IndicatorConfig(kind: .ema, length: 50, colorHex: "#FF9800"),
        IndicatorConfig(kind: .rsi),
    ]

    static var defaultBarSpacing: Double {
        #if os(iOS)
        return 7
        #else
        return 8
        #endif
    }

    // MARK: Configuration

    private(set) var instrument: Instrument?
    private(set) var timeframe: Timeframe
    var style: ChartStyle {
        didSet {
            guard style != oldValue else { return }
            UserDefaults.standard.set(style.rawValue, forKey: Keys.style)
            rebuild(timesChanged: false)
        }
    }
    var showVolume: Bool {
        didSet { UserDefaults.standard.set(showVolume, forKey: Keys.volume) }
    }
    var timeZoneMode: TimeZoneMode {
        didSet {
            UserDefaults.standard.set(timeZoneMode.rawValue, forKey: Keys.timeZone)
            updateDisplayTimeZone()
        }
    }
    private(set) var indicators: [IndicatorConfig] {
        didSet {
            Persistence.save(indicators, forKey: Keys.indicators)
            recomputeIndicators()
        }
    }

    // MARK: Data

    private(set) var phase: Phase = .idle
    private(set) var rawCandles: [Candle] = []
    /// Displayed candles (Heikin-Ashi transformed when that style is selected).
    private(set) var candles: [Candle] = []
    private(set) var weights: [UInt8] = []
    private(set) var results: [UUID: IndicatorResult] = [:]
    private(set) var priceFormat = PriceFormat(decimals: 2)
    private(set) var isLoadingHistory = false
    private(set) var priceAxisWidth: CGFloat = 64
    private(set) var dates = ChartDateFormatter(timeZone: .current)

    // MARK: Interaction

    var viewport = ChartViewport(barSpacing: ChartModel.defaultBarSpacing)
    var crosshair: CGPoint?
    var crosshairActivations = 0
    var viewSize: CGSize = .zero {
        didSet {
            guard viewSize.width != oldValue.width else { return }
            clampViewport()
            loadHistoryIfNeeded()
        }
    }

    // MARK: Drawings (see ChartModel+Drawings.swift)

    var drawings: [Drawing] = []
    /// Tool waiting for the user to place a drawing (nil = normal cursor).
    var activeTool: DrawingKind? {
        didSet {
            guard activeTool != oldValue else { return }
            draft = nil
            isAwaitingSecondPoint = false
            if activeTool != nil { selectedDrawingID = nil }
        }
    }
    var selectedDrawingID: UUID?
    /// Drawing being created.
    var draft: Drawing?
    /// Two-point drawing whose first point was placed by a tap / click.
    var isAwaitingSecondPoint = false
    var magnetEnabled: Bool {
        didSet { UserDefaults.standard.set(magnetEnabled, forKey: Keys.magnet) }
    }
    @ObservationIgnored private(set) var candleTimes: [TimeInterval] = []
    let drawingStore = DrawingStore()

    // MARK: Private

    @ObservationIgnored private let providers: ProviderRegistry
    @ObservationIgnored private var exchangeTimeZone: TimeZone = .gmt
    @ObservationIgnored private var historyExhausted = false
    @ObservationIgnored private var historyRetryAfter = Date.distantPast
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var inactiveSince: Date?

    init(providers: ProviderRegistry) {
        self.providers = providers
        let defaults = UserDefaults.standard
        instrument = Persistence.load(Instrument.self, forKey: Keys.instrument)
        timeframe = Timeframe(rawValue: defaults.string(forKey: Keys.timeframe) ?? "") ?? .h1
        style = ChartStyle(rawValue: defaults.string(forKey: Keys.style) ?? "") ?? .candles
        showVolume = defaults.object(forKey: Keys.volume) as? Bool ?? true
        timeZoneMode = TimeZoneMode(rawValue: defaults.string(forKey: Keys.timeZone) ?? "") ?? .local
        indicators = Persistence.load([IndicatorConfig].self, forKey: Keys.indicators) ?? Self.defaultIndicators
        magnetEnabled = defaults.object(forKey: Keys.magnet) as? Bool ?? true
        if let instrument {
            drawings = drawingStore.drawings(for: instrument.id)
        }
    }

    // MARK: Derived state

    var plotWidth: CGFloat { max(0, viewSize.width - priceAxisWidth) }
    var overlayIndicators: [IndicatorConfig] { indicators.filter { $0.kind.isOverlay } }
    var visiblePaneIndicators: [IndicatorConfig] { indicators.filter { !$0.kind.isOverlay && $0.isVisible } }
    var isShowingLatest: Bool { viewport.isShowingLatest(count: candles.count) }

    /// Bar under the crosshair, if any.
    var crosshairIndex: Int? {
        guard let crosshair, !candles.isEmpty, plotWidth > 0, crosshair.x <= plotWidth else { return nil }
        let index = Int(viewport.index(atX: Double(crosshair.x), plotWidth: Double(plotWidth)).rounded())
        return min(max(index, 0), candles.count - 1)
    }

    /// Bar described by the legends: the hovered one, otherwise the latest.
    var legendIndex: Int? {
        crosshairIndex ?? (candles.isEmpty ? nil : candles.count - 1)
    }

    func rawCandle(at index: Int) -> Candle? {
        rawCandles.indices.contains(index) ? rawCandles[index] : nil
    }

    func legendValues(for config: IndicatorConfig, at index: Int?) -> [LegendValue] {
        guard let index, let result = results[config.id] else { return [] }
        var values: [LegendValue] = []
        for line in result.lines where index < line.values.count {
            values.append(LegendValue(value: line.values[index], colorHex: line.colorHex))
        }
        if let histogram = result.histogram, index < histogram.count {
            let value = histogram[index]
            values.append(LegendValue(value: value, colorHex: value >= 0 ? "#22AB94" : "#F23645"))
        }
        return values
    }

    func layout(for size: CGSize, compact: Bool) -> ChartLayout {
        ChartLayout(size: size, paneCount: visiblePaneIndicators.count, priceAxisWidth: priceAxisWidth, compact: compact)
    }

    func renderInput(layout: ChartLayout, theme: ChartTheme, displayScale: CGFloat, compact: Bool,
                     alerts: [PriceAlert] = []) -> ChartRenderInput {
        let rendered: (IndicatorConfig) -> RenderedIndicator? = { config in
            self.results[config.id].map { RenderedIndicator(config: config, result: $0) }
        }
        let last = rawCandles.last
        let overlays = indicators.filter { $0.kind.isOverlay && $0.isVisible }.compactMap(rendered)
        return ChartRenderInput(
            candles: candles,
            weights: weights,
            style: style,
            viewport: viewport,
            layout: layout,
            overlays: overlays,
            panes: visiblePaneIndicators.compactMap(rendered),
            showVolume: showVolume,
            priceFormat: priceFormat,
            lastPrice: last?.close,
            lastIsUp: last?.isBullish ?? true,
            timeframe: timeframe,
            dates: dates,
            crosshair: crosshair,
            theme: theme,
            displayScale: displayScale,
            compact: compact,
            geometry: makeGeometry(layout: layout, overlays: overlays),
            drawings: drawings,
            draft: draft,
            selectedDrawingID: selectedDrawingID,
            alerts: alerts
        )
    }

    // MARK: Symbol & timeframe

    func show(_ instrument: Instrument) {
        if instrument == self.instrument, phase != .idle, !isFailed { return }
        if instrument != self.instrument {
            cancelDrawing()
            selectedDrawingID = nil
            drawings = drawingStore.drawings(for: instrument.id)
        }
        self.instrument = instrument
        Persistence.save(instrument, forKey: Keys.instrument)
        load()
    }

    func setTimeframe(_ timeframe: Timeframe) {
        guard timeframe != self.timeframe else { return }
        self.timeframe = timeframe
        UserDefaults.standard.set(timeframe.rawValue, forKey: Keys.timeframe)
        load()
    }

    func reload() { load() }

    func load() {
        cancelTasks()
        generation += 1
        let generation = self.generation
        rawCandles = []
        candles = []
        candleTimes = []
        weights = []
        results = [:]
        crosshair = nil
        historyExhausted = false
        historyRetryAfter = .distantPast
        isLoadingHistory = false
        guard let instrument else {
            phase = .idle
            return
        }
        phase = .loading
        let provider = providers.provider(for: instrument.source)
        let timeframe = self.timeframe
        loadTask = Task {
            do {
                let series = try await provider.candles(symbol: instrument.symbol, timeframe: timeframe)
                guard generation == self.generation else { return }
                self.apply(series, instrument: instrument)
                self.phase = .ready
                self.startLive()
                self.loadHistoryIfNeeded()
            } catch {
                guard generation == self.generation, !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func apply(_ series: CandleSeries, instrument: Instrument) {
        exchangeTimeZone = series.timeZone
        priceFormat = series.pricePrecision.map { PriceFormat(decimals: $0) }
            ?? .infer(fromPrice: series.candles.last?.close ?? 1, assetClass: instrument.assetClass)
        rawCandles = series.candles
        updateDisplayTimeZone(rebuildWeights: false)
        rebuild(timesChanged: true)
        viewport.scrollToLatest(count: candles.count)
        clampViewport()
    }

    // MARK: Viewport

    func pan(by dx: CGFloat) {
        guard !candles.isEmpty, plotWidth > 0 else { return }
        viewport.pan(by: Double(dx), count: candles.count, plotWidth: Double(plotWidth))
        loadHistoryIfNeeded()
    }

    func zoom(by factor: CGFloat, anchorX: CGFloat) {
        guard !candles.isEmpty, plotWidth > 0 else { return }
        let anchor = min(max(anchorX, 0), plotWidth)
        viewport.zoom(by: Double(factor), anchorX: Double(anchor), count: candles.count, plotWidth: Double(plotWidth))
        loadHistoryIfNeeded()
    }

    func scrollToLatest() {
        viewport.scrollToLatest(count: candles.count)
        clampViewport()
    }

    func resetView() {
        viewport.barSpacing = Self.defaultBarSpacing
        scrollToLatest()
    }

    private func clampViewport() {
        viewport.clamp(count: candles.count, plotWidth: Double(plotWidth))
    }

    // MARK: Indicators

    func indicator(_ id: UUID) -> IndicatorConfig? {
        indicators.first { $0.id == id }
    }

    func addIndicator(_ kind: IndicatorKind) {
        var config = IndicatorConfig(kind: kind)
        let used = Set(indicators.map(\.colorHex))
        if used.contains(config.colorHex), let free = Self.palette.first(where: { !used.contains($0) }) {
            config.colorHex = free
        }
        indicators.append(config)
    }

    func removeIndicator(_ id: UUID) {
        indicators.removeAll { $0.id == id }
    }

    func removeIndicators(at offsets: IndexSet) {
        indicators.remove(atOffsets: offsets)
    }

    func moveIndicators(from source: IndexSet, to destination: Int) {
        indicators.move(fromOffsets: source, toOffset: destination)
    }

    /// Re-reads the saved indicators (after an iCloud update).
    func reloadIndicators() {
        guard let saved = Persistence.load([IndicatorConfig].self, forKey: Keys.indicators), saved != indicators else { return }
        indicators = saved
    }

    func toggleVisibility(_ id: UUID) {
        updateIndicator(id) { $0.isVisible.toggle() }
    }

    func updateIndicator(_ id: UUID, _ change: (inout IndicatorConfig) -> Void) {
        guard let index = indicators.firstIndex(where: { $0.id == id }) else { return }
        var config = indicators[index]
        change(&config)
        if config != indicators[index] { indicators[index] = config }
    }

    // MARK: Derived data

    private func rebuild(timesChanged: Bool) {
        candles = style == .heikinAshi ? CandleProcessing.heikinAshi(rawCandles) : rawCandles
        if timesChanged || candleTimes.count != candles.count {
            candleTimes = candles.map(\.time)
        }
        if timesChanged || weights.count != candles.count {
            weights = TimeMarks.weights(for: candleTimes, timeZone: dates.timeZone)
        }
        recomputeIndicators()
        updatePriceAxisWidth()
    }

    private func recomputeIndicators() {
        var output: [UUID: IndicatorResult] = [:]
        for config in indicators where config.isVisible {
            output[config.id] = IndicatorEngine.compute(config, candles: rawCandles, timeZone: exchangeTimeZone)
        }
        results = output
    }

    private func updatePriceAxisWidth() {
        var maxValue = 0.0
        for candle in rawCandles { maxValue = max(maxValue, abs(candle.high)) }
        let characters = max(priceFormat.string(maxValue).count, 6)
        let width = CGFloat(characters) * 7 + 20
        if abs(width - priceAxisWidth) > 0.5 { priceAxisWidth = width }
    }

    /// Intraday bars use local time by default; daily and above always use the
    /// exchange's calendar so that dates match the trading session.
    private func updateDisplayTimeZone(rebuildWeights: Bool = true) {
        let zone = (timeZoneMode == .exchange || !timeframe.isIntraday) ? exchangeTimeZone : TimeZone.current
        guard zone.identifier != dates.timeZone.identifier else { return }
        dates = ChartDateFormatter(timeZone: zone)
        if rebuildWeights {
            weights = TimeMarks.weights(for: candleTimes, timeZone: zone)
        }
    }

    // MARK: Live updates

    private func startLive() {
        liveTask?.cancel()
        guard let instrument, isActive, phase == .ready else { return }
        let generation = self.generation
        let stream = providers.provider(for: instrument.source).liveCandles(symbol: instrument.symbol, timeframe: timeframe)
        liveTask = Task {
            for await batch in stream {
                guard generation == self.generation else { break }
                self.mergeLive(batch)
            }
        }
    }

    private func mergeLive(_ batch: [Candle]) {
        guard !batch.isEmpty else { return }
        let oldCount = rawCandles.count
        let oldLastTime = rawCandles.last?.time
        let wasShowingLatest = viewport.isShowingLatest(count: oldCount)
        rawCandles.mergeTail(batch)
        let added = rawCandles.count - oldCount
        rebuild(timesChanged: added != 0 || rawCandles.last?.time != oldLastTime)
        if wasShowingLatest, added > 0 {
            viewport.rightEdge += Double(added)
        }
        clampViewport()
    }

    // MARK: History

    func loadHistoryIfNeeded() {
        guard phase == .ready, !isLoadingHistory, !historyExhausted, Date() >= historyRetryAfter,
              rawCandles.count < 60_000, let instrument, let first = rawCandles.first,
              let range = viewport.visibleRange(count: candles.count, plotWidth: Double(plotWidth)),
              range.lowerBound < 60 else { return }
        isLoadingHistory = true
        let generation = self.generation
        let provider = providers.provider(for: instrument.source)
        let timeframe = self.timeframe
        historyTask = Task {
            do {
                let older = try await provider.candles(symbol: instrument.symbol, timeframe: timeframe, before: first.date)
                guard generation == self.generation else { return }
                self.isLoadingHistory = false
                self.prepend(older, before: first.time)
            } catch {
                guard generation == self.generation else { return }
                self.isLoadingHistory = false
                self.historyRetryAfter = Date().addingTimeInterval(15)
            }
        }
    }

    private func prepend(_ older: [Candle], before time: TimeInterval) {
        let fresh = older.filter { $0.time < time }
        guard !fresh.isEmpty else {
            historyExhausted = true
            return
        }
        rawCandles.insert(contentsOf: fresh, at: 0)
        viewport.rightEdge += Double(fresh.count)
        rebuild(timesChanged: true)
        clampViewport()
        loadHistoryIfNeeded()
    }

    // MARK: Lifecycle

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            let longAbsence = inactiveSince.map { Date().timeIntervalSince($0) > 20 * 60 } ?? false
            inactiveSince = nil
            if longAbsence || phase != .ready {
                if instrument != nil { load() }
            } else {
                startLive()
            }
        } else {
            inactiveSince = Date()
            liveTask?.cancel()
            liveTask = nil
        }
    }

    private func cancelTasks() {
        loadTask?.cancel()
        liveTask?.cancel()
        historyTask?.cancel()
        loadTask = nil
        liveTask = nil
        historyTask = nil
    }
}
