import SwiftUI
import TradingCore

/// What can be selected on the chart: a drawing, a price alert, or a line of a real
/// position (by its key: it can't be moved, only given an alert).
enum ChartSelection: Equatable {
    case drawing(UUID)
    case alert(UUID)
    case positionLine(String)
}

/// Price alerts on the chart: selected with a tap like a level, dragged to another price
/// (saved on release), edited or deleted from their bar.
extension ChartModel {
    var selectedAlert: PriceAlert? {
        guard let selectedAlertID else { return nil }
        return alertSource().first { $0.id == selectedAlertID }
    }

    var selection: ChartSelection? {
        get {
            selectedDrawingID.map(ChartSelection.drawing) ?? selectedAlertID.map(ChartSelection.alert)
                ?? selectedPositionLine.map(ChartSelection.positionLine)
        }
        set {
            switch newValue {
            case .drawing(let id): selectedDrawingID = id
            case .alert(let id): selectedAlertID = id
            case .positionLine(let key): selectedPositionLine = key
            case nil:
                selectedDrawingID = nil
                selectedAlertID = nil
                selectedPositionLine = nil
            }
        }
    }

    /// Lines of the real Jupiter positions on this symbol: the open ones and the last one closed.
    var positionLines: [PositionLine] {
        guard let instrument else { return [] }
        return PositionLines.make(live: livePositionSource(instrument), lastClosed: lastClosedSource(instrument),
                                  market: perpMarket, lastPrice: rawCandles.last?.close)
    }

    var selectedPositionLineValue: PositionLine? {
        guard let selectedPositionLine else { return nil }
        return positionLines.first { $0.key == selectedPositionLine }
    }

    /// Everything under a location: the drawing `hitTestDrawing` finds (a handle of the selected
    /// one first), the other drawings, the alerts, then the lines of the real positions.
    func selectables(at location: CGPoint, layout: ChartLayout) -> [ChartSelection] {
        guard layout.main.contains(location) else { return [] }
        let geo = geometry(layout: layout)
        var hits: [ChartSelection] = []
        if let hit = hitTestDrawing(at: location, layout: layout) { hits.append(.drawing(hit.id)) }
        for drawing in drawings.reversed()
        where !hits.contains(.drawing(drawing.id)) && DrawingShapes.distance(from: location, to: drawing, geometry: geo) <= Self.hitTolerance {
            hits.append(.drawing(drawing.id))
        }
        for alert in alertSource() where abs(geo.y(forPrice: alert.price) - location.y) <= Self.hitTolerance {
            hits.append(.alert(alert.id))
        }
        for line in positionLines where abs(geo.y(forPrice: line.price) - location.y) <= Self.hitTolerance {
            hits.append(.positionLine(line.key))
        }
        return hits
    }

    /// What a tap selects among `hits`: the one after the current selection, so that an alert
    /// set on a drawn level is reached with a second tap; else the first one; nothing if empty.
    func selectionAfterTap(_ hits: [ChartSelection]) -> ChartSelection? {
        guard let current = selection, let index = hits.firstIndex(of: current) else { return hits.first }
        return hits[(index + 1) % hits.count]
    }

    /// Follows the finger: the alert keeps its distance to it from where the drag began.
    func dragAlert(_ id: UUID, from original: Double, start: CGPoint, to location: CGPoint, layout: ChartLayout) {
        let scale = geometry(layout: layout).priceScale
        alertPreview = (id, original + scale.value(atY: location.y) - scale.value(atY: start.y))
    }

    func commitAlertDrag() {
        guard let preview = alertPreview else { return }
        alertPreview = nil
        onMoveAlert(preview.id, preview.price)
    }

    // MARK: Placing

    /// Id of the line drawn for the alert being placed.
    static let placementID = UUID(uuidString: "00000000-0000-0000-0000-00000000A1E7")!

    /// Arms the bell: the next touch places an alert where the finger is lifted.
    func beginAlertPlacement() {
        guard instrument != nil else { return }
        isPlacingAlert = true
    }

    func cancelAlertPlacement() {
        isPlacingAlert = false
    }

    /// The level under the finger (or pointer), on a bar's price when the magnet is on.
    func previewAlertPlacement(at location: CGPoint, layout: ChartLayout) {
        guard isPlacingAlert, layout.main.contains(location) else { return }
        alertPlacement = chartPoint(at: location, layout: layout).price
    }

    /// Creates the alert at the previewed level and selects it, ready to be moved.
    func placeAlert() {
        guard isPlacingAlert, let price = alertPlacement, price > 0 else { return }
        isPlacingAlert = false
        if let id = onPlaceAlert(price) { selectedAlertID = id }
    }

    /// The line of the alert being placed, drawn like an alert.
    var placementAlert: PriceAlert? {
        guard let price = alertPlacement, let instrument else { return nil }
        var alert = PriceAlert(instrument: instrument, price: price, referencePrice: price)
        alert.id = Self.placementID
        return alert
    }
}

