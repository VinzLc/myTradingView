import SwiftUI
import TradingCore

/// What can be selected on the chart: a drawing or a price alert.
enum ChartSelection: Equatable {
    case drawing(UUID)
    case alert(UUID)
}

/// Price alerts on the chart: selected with a tap like a level, dragged to another price
/// (saved on release), edited or deleted from their bar.
extension ChartModel {
    var selectedAlert: PriceAlert? {
        guard let selectedAlertID else { return nil }
        return alertSource().first { $0.id == selectedAlertID }
    }

    var selection: ChartSelection? {
        get { selectedDrawingID.map(ChartSelection.drawing) ?? selectedAlertID.map(ChartSelection.alert) }
        set {
            switch newValue {
            case .drawing(let id): selectedDrawingID = id
            case .alert(let id): selectedAlertID = id
            case nil:
                selectedDrawingID = nil
                selectedAlertID = nil
            }
        }
    }

    /// Everything under a location: the drawing `hitTestDrawing` finds (a handle of the selected
    /// one first), the other drawings, then the alerts.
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
}
