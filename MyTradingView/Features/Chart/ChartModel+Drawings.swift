import SwiftUI
import TradingCore

/// Trend lines, horizontal levels and Fibonacci retracements, anchored in time / price.
extension ChartModel {
    enum DrawingHitPart: Equatable {
        case body
        case handle(Int)
    }

    static let drawingPalette = ["#2962FF", "#FF9800", "#F23645", "#22AB94", "#9C27B0", "#00BCD4", "#787B86"]

    /// Touch tolerance around lines and handles.
    static var hitTolerance: CGFloat {
        #if os(iOS)
        return 14
        #else
        return 7
        #endif
    }

    var selectedDrawing: Drawing? {
        guard let selectedDrawingID else { return nil }
        return drawings.first { $0.id == selectedDrawingID }
    }

    var visibleOverlays: [RenderedIndicator] {
        indicators.filter { $0.kind.isOverlay && $0.isVisible }.compactMap { config in
            results[config.id].map { RenderedIndicator(config: config, result: $0) }
        }
    }

    func geometry(layout: ChartLayout) -> ChartGeometry {
        makeGeometry(layout: layout, overlays: visibleOverlays)
    }

    func makeGeometry(layout: ChartLayout, overlays: [RenderedIndicator]) -> ChartGeometry {
        let scale: ValueScale
        if let manual = manualPriceRange {
            scale = ValueScale(rect: layout.main, minValue: manual.lowerBound, maxValue: manual.upperBound,
                               topInset: 0, bottomInset: 0)
        } else {
            let range = viewport.visibleRange(count: candles.count, plotWidth: Double(layout.plotWidth))
            scale = ChartGeometry.mainScale(candles: candles, range: range, overlays: overlays,
                                            style: style, showVolume: showVolume, layout: layout)
        }
        return ChartGeometry(layout: layout, viewport: viewport,
                             mapping: TimeIndexMapping(times: candleTimes, step: timeframe.seconds),
                             priceScale: scale)
    }

    /// Chart coordinates of a location. With the magnet on, snaps to the bar under
    /// the finger and to its nearest open / high / low / close.
    func chartPoint(at location: CGPoint, layout: ChartLayout) -> ChartPoint {
        let geo = geometry(layout: layout)
        let point = geo.chartPoint(at: location)
        guard magnetEnabled, !rawCandles.isEmpty else { return point }
        let index = Int(viewport.index(atX: Double(location.x), plotWidth: Double(layout.plotWidth)).rounded())
        guard rawCandles.indices.contains(index) else { return point }
        let candle = rawCandles[index]
        let nearest = [candle.open, candle.high, candle.low, candle.close].min { a, b in
            abs(geo.y(forPrice: a) - location.y) < abs(geo.y(forPrice: b) - location.y)
        } ?? candle.close
        let snapsPrice = abs(geo.y(forPrice: nearest) - location.y) <= 24
        return ChartPoint(time: candle.time, price: snapsPrice ? nearest : point.price)
    }

    /// The drawing under a location: handles of the selected drawing first, then lines (topmost first).
    func hitTestDrawing(at location: CGPoint, layout: ChartLayout) -> (id: UUID, part: DrawingHitPart)? {
        guard layout.main.contains(location) else { return nil }
        let geo = geometry(layout: layout)
        let tolerance = Self.hitTolerance
        if let selected = selectedDrawing, selected.kind != .horizontalLine {
            for (index, handle) in DrawingShapes.handles(selected, geometry: geo).enumerated()
            where hypot(handle.x - location.x, handle.y - location.y) <= tolerance + 6 {
                return (selected.id, .handle(index))
            }
        }
        for drawing in drawings.reversed()
        where DrawingShapes.distance(from: location, to: drawing, geometry: geo) <= tolerance {
            return (drawing.id, .body)
        }
        return nil
    }

    // MARK: Creation

    /// Arms a tool; `level` makes the horizontal line a trade level (entry, liquidation, TP).
    func selectTool(_ kind: DrawingKind, level: TradeLevel? = nil) {
        activeTool = kind
        toolLevel = kind == .horizontalLine ? level : nil
    }

    func beginDraft(at location: CGPoint, layout: ChartLayout) {
        guard let tool = activeTool else { return }
        let point = chartPoint(at: location, layout: layout)
        draft = Drawing(kind: tool, points: Array(repeating: point, count: tool.pointCount), tradeLevel: toolLevel)
        isAwaitingSecondPoint = false
    }

    /// Makes a horizontal line a trade level, or a plain level again, in that role's color.
    func setTradeLevel(_ level: TradeLevel?, of id: UUID) {
        updateDrawing(id) { drawing in
            drawing.tradeLevel = level
            drawing.colorHex = level?.colorHex ?? DrawingKind.horizontalLine.defaultColorHex
        }
    }

    /// Jupiter's market for the displayed crypto (its fees go into the gains of trade levels).
    var perpMarket: PerpMarket? {
        guard let instrument, instrument.assetClass == .crypto else { return nil }
        let symbol = instrument.symbol.uppercased()
        return symbol.hasSuffix("USDT") ? PerpMarket.jupiter(asset: String(symbol.dropLast(4))) : nil
    }

    func updateDraftEnd(to location: CGPoint, layout: ChartLayout) {
        guard var drawing = draft, !drawing.points.isEmpty else { return }
        drawing.points[drawing.points.count - 1] = chartPoint(at: location, layout: layout)
        draft = drawing
    }

    func commitDraft() {
        guard let drawing = draft else { return }
        activeTool = nil
        drawings.append(drawing)
        selectedDrawingID = drawing.id
        persistDrawings()
    }

    func cancelDrawing() {
        activeTool = nil
        draft = nil
        isAwaitingSecondPoint = false
    }

    // MARK: Editing

    /// Moves a whole drawing: `original` are its points when the drag began.
    func translateDrawing(_ id: UUID, original: [ChartPoint], from start: CGPoint, to location: CGPoint, layout: ChartLayout) {
        let geo = geometry(layout: layout)
        let bars = Double(location.x - start.x) / viewport.barSpacing
        let delta = geo.priceScale.value(atY: location.y) - geo.priceScale.value(atY: start.y)
        updateDrawing(id, persist: false) { drawing in
            drawing.points = original
            drawing = drawing.translated(byBars: bars, price: delta, mapping: geo.mapping)
        }
    }

    func moveHandle(_ id: UUID, index: Int, to location: CGPoint, layout: ChartLayout) {
        let point = chartPoint(at: location, layout: layout)
        updateDrawing(id, persist: false) { drawing in
            guard drawing.points.indices.contains(index) else { return }
            drawing.points[index] = point
        }
    }

    func updateDrawing(_ id: UUID, persist: Bool = true, _ change: (inout Drawing) -> Void) {
        guard let index = drawings.firstIndex(where: { $0.id == id }) else { return }
        var drawing = drawings[index]
        change(&drawing)
        guard drawing != drawings[index] else { return }
        drawings[index] = drawing
        if persist { persistDrawings() }
    }

    /// Adds a drawing to a symbol's chart, displayed or not, unless it is already there.
    func addDrawing(_ drawing: Drawing, to instrumentID: Instrument.ID) {
        if instrument?.id == instrumentID {
            guard !drawings.contains(where: { $0.id == drawing.id }) else { return }
            drawings.append(drawing)
            persistDrawings()
        } else {
            var list = drawingStore.drawings(for: instrumentID)
            guard !list.contains(where: { $0.id == drawing.id }) else { return }
            list.append(drawing)
            drawingStore.set(list, for: instrumentID)
        }
    }

    func removeDrawing(_ id: UUID) {
        drawings.removeAll { $0.id == id }
        if selectedDrawingID == id { selectedDrawingID = nil }
        persistDrawings()
    }

    func removeAllDrawings() {
        drawings.removeAll()
        selectedDrawingID = nil
        persistDrawings()
    }

    func persistDrawings() {
        guard let instrument else { return }
        drawingStore.set(drawings, for: instrument.id)
    }

    /// Re-reads the drawings of the current symbol (after an iCloud update).
    func reloadDrawings() {
        drawingStore.reload()
        guard let instrument else { return }
        drawings = drawingStore.drawings(for: instrument.id)
        if let selectedDrawingID, !drawings.contains(where: { $0.id == selectedDrawingID }) {
            self.selectedDrawingID = nil
        }
    }
}

extension DrawingKind {
    var systemImage: String {
        switch self {
        case .trendLine: "line.diagonal"
        case .horizontalLine: "minus"
        case .fibonacci: "line.3.horizontal"
        }
    }

    var hint: String {
        switch self {
        case .trendLine, .fibonacci:
            #if os(iOS)
            return "Glisse d'un point à l'autre, ou touche deux points"
            #else
            return "Clique deux points, ou glisse de l'un à l'autre"
            #endif
        case .horizontalLine:
            #if os(iOS)
            return "Touche le niveau voulu"
            #else
            return "Clique sur le niveau voulu"
            #endif
        }
    }
}
