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
        /// Shown instead of the value (e.g. "Zone +2 · Orange").
        var text: String?
    }

    /// Synced with iCloud.
    nonisolated static let indicatorsStorageKey = "chart.indicators.v1"
    nonisolated static let timeframesStorageKey = "chart.timeframes.v1"

    private enum Keys {
        static let instrument = "chart.instrument"
        static let timeframe = "chart.timeframe"
        static let style = "chart.style"
        static let volume = "chart.showVolume"
        static let countdown = "chart.countdown"
        static let indicators = ChartModel.indicatorsStorageKey
        static let timeframes = ChartModel.timeframesStorageKey
        static let timeZone = "chart.timeZoneMode"
        static let magnet = "chart.magnet"
        static let legendCollapsed = "chart.legendCollapsed"
        static let candlePalette = "chart.candlePalette"
        static let trendIntroduced = "chart.trendIntroduced"
    }

    static let palette = ["#2962FF", "#FF9800", "#E91E63", "#00BCD4", "#9C27B0", "#4CAF50", "#FFC107", "#795548"]

    static let defaultIndicators: [IndicatorConfig] = [
        IndicatorConfig(kind: .trend),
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
    /// Time left before the last bar closes, under the last price.
    var showCountdown: Bool {
        didSet { UserDefaults.standard.set(showCountdown, forKey: Keys.countdown) }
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
    /// Timeframes shown in the toolbar (custom ones included), in the user's order.
    private(set) var favoriteTimeframes: [Timeframe] {
        didSet { Persistence.save(favoriteTimeframes, forKey: Keys.timeframes) }
    }
    var candlePalette: CandlePalette {
        didSet { UserDefaults.standard.set(candlePalette.rawValue, forKey: Keys.candlePalette) }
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
    /// Prices at the bottom and top of the main pane, set by hand (dragging the price
    /// axis); nil = auto-scale on the visible bars.
    var manualPriceRange: ClosedRange<Double>?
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
            if activeTool != .horizontalLine { toolLevel = nil }
            if activeTool != nil, isPlacingAlert { isPlacingAlert = false }
            guard activeTool != oldValue else { return }
            draft = nil
            isAwaitingSecondPoint = false
            if activeTool != nil { selection = nil }
        }
    }
    /// Trade level the horizontal line tool places (nil: a plain level).
    var toolLevel: TradeLevel?
    /// The wallet's open Jupiter positions on a symbol, drawn on its chart (read in `body`,
    /// so the chart follows each reading of the wallet).
    @ObservationIgnored var livePositionSource: (Instrument) -> [JupiterPerpPosition] = { _ in [] }
    /// The last Jupiter position closed on a symbol (from the wallet's trades).
    @ObservationIgnored var lastClosedSource: (Instrument) -> ClosedPerpPosition? = { _ in nil }
    /// Live quote of a symbol (its pre- / post-market price goes into the legend).
    @ObservationIgnored var quoteSource: (Instrument) -> Quote? = { _ in nil }
    /// Called when another symbol is shown (its quote is then followed).
    @ObservationIgnored var onShowInstrument: (Instrument) -> Void = { _ in }
    /// One thing at a time is selected: a drawing, a price alert or a line of a real position.
    var selectedDrawingID: UUID? {
        didSet {
            guard selectedDrawingID != nil else { return }
            selectedAlertID = nil
            selectedPositionLine = nil
        }
    }
    var selectedAlertID: UUID? {
        didSet {
            guard selectedAlertID != nil else { return }
            selectedDrawingID = nil
            selectedPositionLine = nil
        }
    }
    /// Key of the selected `PositionLine`.
    var selectedPositionLine: String? {
        didSet {
            guard selectedPositionLine != nil else { return }
            selectedDrawingID = nil
            selectedAlertID = nil
        }
    }
    /// Level of the alert being dragged, before it is saved on release.
    var alertPreview: (id: UUID, price: Double)?
    /// The bell is armed: the next touch on the chart places an alert (see ChartModel+Alerts).
    var isPlacingAlert = false {
        didSet {
            guard isPlacingAlert != oldValue else { return }
            alertPlacement = nil
            if isPlacingAlert {
                activeTool = nil
                selection = nil
            }
        }
    }
    /// Level of the alert being placed, while the finger is down (or under the pointer on Mac).
    var alertPlacement: Double?
    /// Price alerts of the displayed symbol, active or fired (see ChartModel+Alerts.swift).
    @ObservationIgnored var alertSource: () -> [PriceAlert] = { [] }
    @ObservationIgnored var onMoveAlert: (UUID, Double) -> Void = { _, _ in }
    @ObservationIgnored var onEditAlert: (UUID) -> Void = { _ in }
    @ObservationIgnored var onRemoveAlert: (UUID) -> Void = { _ in }
    @ObservationIgnored var onRearmAlert: (UUID) -> Void = { _ in }
    /// Creates an alert of the displayed symbol at a price; returns it to select it.
    @ObservationIgnored var onPlaceAlert: (Double) -> UUID? = { _ in nil }
    /// Drawing being created.
    var draft: Drawing?
    /// Two-point drawing whose first point was placed by a tap / click.
    var isAwaitingSecondPoint = false
    var magnetEnabled: Bool {
        didSet { UserDefaults.standard.set(magnetEnabled, forKey: Keys.magnet) }
    }
    /// Indicator rows of the top-left legend folded away, to free the chart.
    var legendCollapsed: Bool {
        didSet { UserDefaults.standard.set(legendCollapsed, forKey: Keys.legendCollapsed) }
    }
    @ObservationIgnored private(set) var candleTimes: [TimeInterval] = []
    let drawingStore = DrawingStore()
    /// Estimated liquidation heatmap + live liquidations (Binance crypto).
    let liquidity: LiquidityStore

    // MARK: Private

    @ObservationIgnored private let providers: ProviderRegistry
    /// Native bars fetched from the source; `rawCandles` are built from them.
    @ObservationIgnored private var baseCandles: [Candle] = []
    @ObservationIgnored private var plan = TimeframePlan(target: .h1, native: [.h1])
    @ObservationIgnored private var sessionStart: TimeInterval = 0
    @ObservationIgnored private var sessionEnd: TimeInterval?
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
        liquidity = LiquidityStore(futures: providers.futures)
        let defaults = UserDefaults.standard
        instrument = Persistence.load(Instrument.self, forKey: Keys.instrument)
        timeframe = Timeframe(label: defaults.string(forKey: Keys.timeframe) ?? "") ?? .h1
        style = ChartStyle(rawValue: defaults.string(forKey: Keys.style) ?? "") ?? .candles
        showVolume = defaults.object(forKey: Keys.volume) as? Bool ?? true
        showCountdown = defaults.object(forKey: Keys.countdown) as? Bool ?? true
        timeZoneMode = TimeZoneMode(rawValue: defaults.string(forKey: Keys.timeZone) ?? "") ?? .local
        favoriteTimeframes = Persistence.load([Timeframe].self, forKey: Keys.timeframes) ?? Timeframe.defaultFavorites
        candlePalette = CandlePalette(rawValue: defaults.string(forKey: Keys.candlePalette) ?? "") ?? .classic
        magnetEnabled = defaults.object(forKey: Keys.magnet) as? Bool ?? true
        legendCollapsed = defaults.bool(forKey: Keys.legendCollapsed)
        if var saved = Persistence.load([IndicatorConfig].self, forKey: Keys.indicators) {
            // Introduce the Trend indicator once on charts customized before it existed.
            if !defaults.bool(forKey: Keys.trendIntroduced), !saved.contains(where: { $0.kind == .trend }) {
                saved.insert(IndicatorConfig(kind: .trend), at: 0)
                Persistence.save(saved, forKey: Keys.indicators)
            }
            indicators = saved
        } else {
            indicators = Self.defaultIndicators
        }
        defaults.set(true, forKey: Keys.trendIntroduced)
        if let instrument {
            drawings = drawingStore.drawings(for: instrument.id)
        }
    }

    // MARK: Timeframe favorites

    func addFavorite(_ timeframe: Timeframe) {
        guard !favoriteTimeframes.contains(timeframe) else { return }
        favoriteTimeframes.append(timeframe)
    }

    func removeFavorites(at offsets: IndexSet) {
        favoriteTimeframes.remove(atOffsets: offsets)
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        favoriteTimeframes.move(fromOffsets: source, toOffset: destination)
    }

    func resetFavorites() {
        favoriteTimeframes = Timeframe.defaultFavorites
    }

    /// Re-reads the saved favorites (after an iCloud update).
    func reloadFavorites() {
        guard let saved = Persistence.load([Timeframe].self, forKey: Keys.timeframes), saved != favoriteTimeframes else { return }
        favoriteTimeframes = saved
    }

    // MARK: Derived state

    /// A pair (BTC/SOL, TSLA/SPCX): its bars only tell the ratio at their open and close.
    var isRatio: Bool { instrument?.source == .ratio }

    /// The style drawn: a pair is always a line, whatever the style chosen for the others.
    var displayedStyle: ChartStyle { isRatio ? .line : style }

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
        if config.kind == .trend {
            guard result.lines.count > 1, index < result.lines[0].values.count, let candle = rawCandle(at: index) else { return [] }
            let mean = result.lines[0].values[index]
            let unit = result.lines[1].values[index] - mean
            let level = Trend.level(of: candle.close, mean: mean, unit: unit)
            let zone = LegendValue(value: .nan,
                                   colorHex: level == 0 ? Trend.meanColorHex : Trend.colorHex(level: level),
                                   text: level == 0 ? "Zone neutre" : "Zone \(Trend.title(level: level))")
            return [LegendValue(value: mean, colorHex: Trend.meanColorHex), zone]
        }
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
                     alerts: [PriceAlert] = [], zoneAlerts: [TrendAlert] = [], legendFrame: CGRect = .zero,
                     signals: [TradeSignal] = [], plan: ChartPlan? = nil) -> ChartRenderInput {
        let zoneLevels: [ZoneAlertLevel] = zoneAlerts.compactMap { alert in
            let (mean, unit) = alert.settings.bands(rawCandles)
            guard let m = mean.last, let u = unit.last, m.isFinite, u.isFinite else { return nil }
            return ZoneAlertLevel(price: alert.band(mean: m, unit: u), colorHex: Trend.colorHex(level: alert.level))
        }
        let rendered: (IndicatorConfig) -> RenderedIndicator? = { config in
            self.results[config.id].map { RenderedIndicator(config: config, result: $0) }
        }
        let last = rawCandles.last
        let overlays = indicators.filter { $0.kind.isOverlay && $0.isVisible }.compactMap(rendered)
        let livePositions = instrument.map(livePositionSource) ?? []
        return ChartRenderInput(
            candles: candles,
            weights: weights,
            style: displayedStyle,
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
            perpMarket: perpMarket,
            livePositions: livePositions,
            positionLines: positionLines,
            openResult: last.flatMap {
                TradeLevels.openResult(at: $0.close, live: livePositions, drawings: drawings, market: perpMarket)
            },
            selectedPositionLine: selectedPositionLine,
            draft: draft,
            selectedDrawingID: selectedDrawingID,
            // The alert being dragged is drawn at its new level, the one being placed where it will be.
            alerts: alerts.map { alert in
                guard let preview = alertPreview, preview.id == alert.id else { return alert }
                var moved = alert
                moved.price = preview.price
                moved.triggeredAt = nil
                return moved
            } + (placementAlert.map { [$0] } ?? []),
            selectedAlertID: alertPlacement != nil ? Self.placementID : selectedAlertID,
            zoneAlertLevels: zoneLevels,
            liquidity: liquidityLayer,
            legendFrame: legendFrame,
            signals: signals,
            plan: plan
        )
    }

    private var liquidityLayer: LiquidityLayer? {
        guard liquidity.isEnabled, let heatmap = liquidity.heatmap, let image = liquidity.image else { return nil }
        return LiquidityLayer(heatmap: heatmap, image: image, events: liquidity.events,
                              clusters: liquidity.clusters, showProfile: liquidity.showProfile)
    }

    /// Biggest pending liquidation cluster above and below the price, with the
    /// Trend zone it falls in (when the Trend indicator is on the chart).
    struct LiquidityLegend {
        struct Side {
            var cluster: LiquidationCluster
            var level: Int?
        }
        var above: Side?
        var below: Side?
    }

    var liquidityLegend: LiquidityLegend? {
        guard liquidity.isEnabled, liquidity.status == .ready, let price = rawCandles.last?.close else { return nil }
        var bands: (mean: Double, unit: Double)?
        if let trend = indicators.first(where: { $0.kind == .trend && $0.isVisible }), let result = results[trend.id],
           result.lines.count > 1, let mean = result.lines[0].values.last, let upper = result.lines[1].values.last,
           mean.isFinite, upper.isFinite {
            bands = (mean, upper - mean)
        }
        func side(_ cluster: LiquidationCluster?) -> LiquidityLegend.Side? {
            guard let cluster else { return nil }
            let level = bands.map { Trend.level(of: cluster.price, mean: $0.mean, unit: $0.unit) }
            return LiquidityLegend.Side(cluster: cluster, level: level)
        }
        let ranked = liquidity.clusters
        return LiquidityLegend(above: side(ranked.first { $0.price > price }),
                               below: side(ranked.first { $0.price < price }))
    }

    // MARK: Symbol & timeframe

    func show(_ instrument: Instrument) {
        if instrument == self.instrument, phase != .idle, !isFailed { return }
        if instrument != self.instrument {
            cancelDrawing()
            isPlacingAlert = false
            selection = nil
            alertPreview = nil
            drawings = drawingStore.drawings(for: instrument.id)
        }
        self.instrument = instrument
        onShowInstrument(instrument)
        Persistence.save(instrument, forKey: Keys.instrument)
        liquidity.show(instrument)
        load()
    }

    func setTimeframe(_ timeframe: Timeframe) {
        guard timeframe != self.timeframe else { return }
        self.timeframe = timeframe
        UserDefaults.standard.set(timeframe.label, forKey: Keys.timeframe)
        load()
    }

    func reload() { load() }

    /// How the displayed symbol's source builds a timeframe (native or merged from smaller bars).
    func plan(for timeframe: Timeframe) -> TimeframePlan? {
        instrument.map { providers.provider(for: $0.source).plan(for: timeframe, symbol: $0.symbol) }
    }

    /// Bars wanted on the first load, and per history page.
    private static let initialBars = 600
    private static let historyBars = 400
    /// Upper bound of base bars fetched at once (e.g. 1-minute bars for a 184m chart).
    private static let maxBaseBarsPerLoad = 60_000
    private static let maxBaseBars = 200_000

    private func rebuildFromBase() -> [Candle] {
        plan.aggregate(baseCandles, timeZone: exchangeTimeZone, sessionStart: sessionStart)
    }

    func load() {
        cancelTasks()
        generation += 1
        let generation = self.generation
        baseCandles = []
        rawCandles = []
        candles = []
        candleTimes = []
        weights = []
        results = [:]
        crosshair = nil
        // Another symbol or timeframe: a hand-set price range would not fit it.
        manualPriceRange = nil
        historyExhausted = false
        historyRetryAfter = .distantPast
        isLoadingHistory = false
        guard let instrument else {
            phase = .idle
            return
        }
        phase = .loading
        let provider = providers.provider(for: instrument.source)
        let plan = provider.plan(for: timeframe, symbol: instrument.symbol)
        self.plan = plan
        let count = min(Self.initialBars * plan.factor, Self.maxBaseBarsPerLoad)
        loadTask = Task {
            do {
                let series = try await provider.candles(symbol: instrument.symbol, interval: plan.base, count: count)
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
        sessionStart = series.sessionStart
        sessionEnd = series.sessionEnd
        baseCandles = series.candles
        rawCandles = rebuildFromBase()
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
        manualPriceRange = nil
        scrollToLatest()
    }

    // MARK: Bar countdown

    /// Time left before the last bar closes ("04:32"), or nil when it has already closed
    /// (market closed, or the next bar not received yet).
    func barCountdown(at date: Date) -> String? {
        guard showCountdown, phase == .ready, let last = rawCandles.last else { return nil }
        let close = timeframe.closeTime(ofBarStartingAt: last.time, timeZone: exchangeTimeZone,
                                        sessionStart: sessionStart, sessionEnd: sessionEnd)
        let remaining = close - date.timeIntervalSince1970
        guard remaining > 0, remaining < timeframe.seconds * 1.5 + 86_400 else { return nil }
        return BarCountdown.format(remaining)
    }

    // MARK: Price scale

    var isAutoScale: Bool { manualPriceRange == nil }

    /// Prices at the bottom and top of the main pane, as displayed now.
    func displayedPriceRange(layout: ChartLayout) -> ClosedRange<Double> {
        let scale = geometry(layout: layout).priceScale
        let low = scale.value(atY: layout.main.maxY)
        let high = scale.value(atY: layout.main.minY)
        return min(low, high)...max(low, high)
    }

    /// Stretches (factor < 1) or squeezes (factor > 1) the prices of `start`; the
    /// price scale becomes manual.
    func scalePrice(from start: ClosedRange<Double>, by factor: Double) {
        manualPriceRange = PriceScaling.scale(start, by: factor)
    }

    /// Moves a manual price scale along with a vertical drag of `dy` points.
    func shiftPrice(by dy: CGFloat, layout: ChartLayout) {
        guard let range = manualPriceRange, layout.main.height > 0, dy != 0 else { return }
        manualPriceRange = PriceScaling.shift(range, byFraction: Double(dy / layout.main.height))
    }

    func resetPriceScale() {
        manualPriceRange = nil
    }

    /// Auto-scale on → the prices stay where they are, set by hand; off → back to auto.
    func toggleAutoScale(layout: ChartLayout) {
        manualPriceRange = isAutoScale ? displayedPriceRange(layout: layout) : nil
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
        candles = displayedStyle == .heikinAshi ? CandleProcessing.heikinAshi(rawCandles) : rawCandles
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
        let stream = providers.provider(for: instrument.source).liveCandles(symbol: instrument.symbol, interval: plan.base)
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
        baseCandles.mergeTail(batch)
        rawCandles = rebuildFromBase()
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
              baseCandles.count < Self.maxBaseBars, let instrument, let first = baseCandles.first,
              let range = viewport.visibleRange(count: candles.count, plotWidth: Double(plotWidth)),
              range.lowerBound < 60 else { return }
        isLoadingHistory = true
        let generation = self.generation
        let provider = providers.provider(for: instrument.source)
        let plan = self.plan
        let count = min(Self.historyBars * plan.factor, Self.maxBaseBarsPerLoad)
        historyTask = Task {
            do {
                let older = try await provider.candles(symbol: instrument.symbol, interval: plan.base, before: first.date, count: count)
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
        baseCandles.insert(contentsOf: fresh, at: 0)
        let oldCount = rawCandles.count
        rawCandles = rebuildFromBase()
        viewport.rightEdge += Double(rawCandles.count - oldCount)
        rebuild(timesChanged: true)
        clampViewport()
        loadHistoryIfNeeded()
    }

    // MARK: Lifecycle

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        liquidity.setActive(active)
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
