import SwiftUI
import TradingCore
#if os(macOS)
import AppKit
#endif

/// Gesture state machine shared by macOS and iOS.
///
/// - Drag: pans the time axis (with inertia on touch screens), and the prices too
///   once the price scale is manual.
/// - Drag on the price axis: stretches (up) or squeezes (down) the prices, which turns
///   the auto-scale off. Drag on the time axis: stretches (right) or squeezes (left) the bars.
/// - Pinch / trackpad magnify: zooms around the fingers.
/// - iPhone / iPad: long-press shows the crosshair, which then follows the finger;
///   it stays visible after lifting and the next touch dismisses it.
/// - Mac: the crosshair follows the pointer; scroll wheel zooms, trackpad scroll pans.
/// - Drawings: with a tool selected, drag from one point to the other (or tap / click
///   both points). Drag a selected drawing's line to move it, or a handle to reshape it.
///   On touch screens a drawing must be selected (tap) before it can be dragged.
/// - Price alerts: placed with the bell (the line follows the finger, released where it should
///   be), then selected and dragged like a level. A tap on what is already selected selects
///   what lies under it (an alert set on a drawn level).
@MainActor
final class ChartInteraction {
    private enum Mode: Equatable {
        case idle, pending, panning, crosshair, pinching, afterPinch
        case drawing
        case movingDrawing(id: UUID, original: [ChartPoint], start: CGPoint)
        case movingHandle(id: UUID, index: Int)
        case movingAlert(id: UUID, original: Double, start: CGPoint)
        /// Placing a new alert: its line follows the finger until released.
        case placingAlert
        /// Dragging the price axis, from the prices displayed when the drag began.
        case scalingPrice(start: ClosedRange<Double>)
        /// Dragging the time axis.
        case scalingTime
    }

    private var mode: Mode = .idle
    /// Drawings and alerts under the touch, and whether it grabbed what was already selected.
    private var tapHits: [ChartSelection] = []
    private var grabbedSelection = false
    private var draftStartedThisGesture = false
    private var isDragging = false
    private var lastTranslation: CGFloat = 0
    private var lastVerticalTranslation: CGFloat = 0
    private var lastLocation: CGPoint = .zero
    private var lastMagnification: CGFloat = 1
    private var longPressTask: Task<Void, Never>?
    /// Last time a touch moved: a double tap right after a drag is two small drags (on an axis,
    /// say), not a request to reset the view.
    private var lastMove = Date.distantPast

    /// Whether a touch moved within the time two taps of a double tap take.
    var movedRecently: Bool { Date().timeIntervalSince(lastMove) < 0.6 }
    private var inertiaTask: Task<Void, Never>?
    #if os(macOS)
    private var scrollAxisIsHorizontal: Bool?
    #endif

    // MARK: Drag

    func dragChanged(_ value: DragGesture.Value, model: ChartModel, layout: ChartLayout) {
        lastLocation = value.location
        isDragging = true
        if hypot(value.translation.width, value.translation.height) > 3 { lastMove = Date() }
        switch mode {
        case .idle:
            stopInertia()
            lastTranslation = 0
            lastVerticalTranslation = 0
            tapHits = []
            grabbedSelection = false
            if let axis = axisMode(at: value.startLocation, model: model, layout: layout) {
                mode = axis
                #if os(iOS)
                model.crosshair = nil
                #endif
                return
            }
            if beginDrawingInteraction(at: value.startLocation, model: model, layout: layout) { return }
            mode = .pending
            #if os(iOS)
            model.crosshair = nil
            scheduleLongPress(model: model)
            #endif
            fallthrough
        case .pending:
            if hypot(value.translation.width, value.translation.height) > 6 {
                longPressTask?.cancel()
                tapHits = []
                mode = .panning
                model.pan(by: value.translation.width)
                model.shiftPrice(by: value.translation.height, layout: layout)
                lastTranslation = value.translation.width
                lastVerticalTranslation = value.translation.height
            }
        case .panning:
            model.pan(by: value.translation.width - lastTranslation)
            model.shiftPrice(by: value.translation.height - lastVerticalTranslation, layout: layout)
            lastTranslation = value.translation.width
            lastVerticalTranslation = value.translation.height
        case .crosshair:
            model.crosshair = value.location
        case .pinching:
            break
        case .afterPinch:
            lastTranslation = value.translation.width
            lastVerticalTranslation = value.translation.height
            mode = .panning
        case .scalingPrice(let start):
            // Up stretches the prices (zoom in), down squeezes them. A mere touch on the
            // axis leaves the auto-scale on.
            guard abs(value.translation.height) > 3 || !model.isAutoScale else { return }
            model.scalePrice(from: start, by: exp(Double(value.translation.height) * 0.005))
        case .scalingTime:
            // The right edge stays put. Mac: right stretches the bars (zoom in), left squeezes them.
            // iPhone: the other way round, the finger pulling the bars toward it as on a map: left
            // zooms in, right zooms out.
            #if os(iOS)
            let direction = -1.0
            #else
            let direction = 1.0
            #endif
            model.zoom(by: exp(direction * (value.translation.width - lastTranslation) * 0.006), anchorX: layout.plotWidth)
            lastTranslation = value.translation.width
        case .drawing:
            model.updateDraftEnd(to: value.location, layout: layout)
        case .movingDrawing(let id, let original, let start):
            model.translateDrawing(id, original: original, from: start, to: value.location, layout: layout)
        case .movingHandle(let id, let index):
            model.moveHandle(id, index: index, to: value.location, layout: layout)
        case .movingAlert(let id, let original, let start):
            model.dragAlert(id, from: original, start: start, to: value.location, layout: layout)
        case .placingAlert:
            model.previewAlertPlacement(at: value.location, layout: layout)
        }
    }

    func dragEnded(_ value: DragGesture.Value, model: ChartModel) {
        longPressTask?.cancel()
        isDragging = false
        switch mode {
        case .panning:
            startInertia(velocity: value.velocity.width, model: model)
        case .pending:
            // A tap: selects what is under the finger, or clears the selection.
            model.selection = model.selectionAfterTap(tapHits)
        case .drawing:
            finishDrawing(value, model: model)
        case .placingAlert:
            model.placeAlert()
        case .movingDrawing, .movingHandle, .movingAlert:
            let moved = hypot(value.translation.width, value.translation.height) > 3
            if case .movingAlert = mode {
                if moved { model.commitAlertDrag() } else { model.alertPreview = nil }
            } else if moved {
                model.persistDrawings()
            }
            // A tap on what was already selected: what lies under it.
            if !moved, grabbedSelection {
                model.selection = model.selectionAfterTap(tapHits)
            }
        default:
            break
        }
        tapHits = []
        grabbedSelection = false
        mode = .idle
    }

    /// Price axis (beside the main pane) or time axis (below the panes) under a touch.
    private func axisMode(at location: CGPoint, model: ChartModel, layout: ChartLayout) -> Mode? {
        if Self.isOnPriceAxis(location, layout: layout) {
            return .scalingPrice(start: model.displayedPriceRange(layout: layout))
        }
        if Self.isOnTimeAxis(location, layout: layout) {
            return .scalingTime
        }
        return nil
    }

    static func isOnPriceAxis(_ location: CGPoint, layout: ChartLayout) -> Bool {
        location.x > layout.plotWidth && location.y < layout.main.maxY
    }

    static func isOnTimeAxis(_ location: CGPoint, layout: ChartLayout) -> Bool {
        location.y > layout.plotBottom && location.x < layout.plotWidth
    }

    /// Touch-down when drawings are involved. Returns true when the touch is consumed.
    private func beginDrawingInteraction(at location: CGPoint, model: ChartModel, layout: ChartLayout) -> Bool {
        if model.isPlacingAlert {
            guard layout.main.contains(location) else { return true }
            model.previewAlertPlacement(at: location, layout: layout)
            mode = .placingAlert
            return true
        }
        if model.activeTool != nil {
            guard layout.main.contains(location) else { return true }
            if model.draft != nil, model.isAwaitingSecondPoint {
                model.updateDraftEnd(to: location, layout: layout)
                draftStartedThisGesture = false
            } else {
                model.beginDraft(at: location, layout: layout)
                draftStartedThisGesture = true
            }
            mode = .drawing
            return true
        }
        tapHits = model.selectables(at: location, layout: layout)
        guard !tapHits.isEmpty else { return false }
        // What is selected can be dragged even when something else lies on it.
        let current = model.selection
        let target = current.flatMap { tapHits.contains($0) ? $0 : nil } ?? tapHits[0]
        grabbedSelection = target == current
        // A real position's line can't be moved: a tap selects it (on release), a drag pans.
        if case .positionLine = target { return false }
        #if os(iOS)
        // Touch screens: a drawing or an alert must already be selected to be dragged,
        // so that panning across a line never moves it by accident.
        guard grabbedSelection else { return false }
        #endif
        model.selection = target
        switch target {
        case .drawing(let id):
            if let hit = model.hitTestDrawing(at: location, layout: layout), hit.id == id, case .handle(let index) = hit.part {
                mode = .movingHandle(id: id, index: index)
            } else if let drawing = model.drawings.first(where: { $0.id == id }) {
                mode = .movingDrawing(id: id, original: drawing.points, start: location)
            } else {
                return false
            }
        case .alert(let id):
            guard let alert = model.alertSource().first(where: { $0.id == id }) else { return false }
            mode = .movingAlert(id: id, original: alert.price, start: location)
        case .positionLine:
            return false
        }
        return true
    }

    private func finishDrawing(_ value: DragGesture.Value, model: ChartModel) {
        guard let draft = model.draft else { return }
        let moved = hypot(value.translation.width, value.translation.height) > 6
        if draft.kind.pointCount > 1, draftStartedThisGesture, !moved {
            // First point placed with a tap / click: wait for the second one.
            model.isAwaitingSecondPoint = true
            return
        }
        model.commitDraft()
    }

    // MARK: Pinch

    func magnifyChanged(_ value: MagnifyGesture.Value, model: ChartModel) {
        lastMove = Date()
        if mode != .pinching {
            if mode == .drawing {
                // A pinch is not a drawing: drop the shape that the first finger started.
                model.draft = nil
                model.isAwaitingSecondPoint = false
            }
            mode = .pinching
            lastMagnification = 1
            longPressTask?.cancel()
            stopInertia()
        }
        let factor = value.magnification / lastMagnification
        lastMagnification = value.magnification
        model.zoom(by: factor, anchorX: value.startLocation.x)
    }

    func magnifyEnded() {
        guard mode == .pinching else { return }
        mode = isDragging ? .afterPinch : .idle
    }

    // MARK: Long press (touch screens)

    private func scheduleLongPress(model: ChartModel) {
        longPressTask?.cancel()
        longPressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, self.mode == .pending else { return }
            self.mode = .crosshair
            model.crosshair = self.lastLocation
            model.crosshairActivations += 1
        }
    }

    // MARK: Inertia (touch screens; macOS trackpads already send momentum events)

    private func startInertia(velocity: CGFloat, model: ChartModel) {
        #if os(iOS)
        guard abs(velocity) > 120 else { return }
        inertiaTask = Task {
            var speed = Double(velocity)
            var last = ContinuousClock.now
            while !Task.isCancelled, abs(speed) > 15 {
                try? await Task.sleep(for: .milliseconds(8))
                let now = ContinuousClock.now
                let dt = min(0.05, (now - last).timeInterval)
                last = now
                model.pan(by: CGFloat(speed * dt))
                speed *= pow(0.04, dt) // ~96 % of the speed lost per second
            }
        }
        #endif
    }

    func stopInertia() {
        inertiaTask?.cancel()
        inertiaTask = nil
    }

    // MARK: Scroll wheel / trackpad (macOS)

    #if os(macOS)
    func scrolled(_ event: NSEvent, at location: CGPoint, model: ChartModel, layout: ChartLayout) {
        stopInertia()
        if Self.isOnPriceAxis(location, layout: layout) {
            // Over the price axis: up stretches the prices, down squeezes them.
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return }
            let factor = event.hasPreciseScrollingDeltas ? exp(-delta * 0.006) : (delta > 0 ? 1 / 1.12 : 1.12)
            model.scalePrice(from: model.displayedPriceRange(layout: layout), by: Double(factor))
            return
        }
        if event.hasPreciseScrollingDeltas {
            // Trackpad / Magic Mouse: lock the axis for the whole gesture.
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                scrollAxisIsHorizontal = nil
            }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if scrollAxisIsHorizontal == nil, dx != 0 || dy != 0 {
                scrollAxisIsHorizontal = abs(dx) >= abs(dy)
            }
            if scrollAxisIsHorizontal ?? true {
                model.pan(by: dx)
            } else {
                model.zoom(by: exp(dy * 0.006), anchorX: location.x)
            }
        } else {
            // Classic mouse wheel: zoom, or pan with ⇧.
            let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            guard delta != 0 else { return }
            if event.modifierFlags.contains(.shift) || event.scrollingDeltaY == 0 {
                model.pan(by: delta * 12)
            } else {
                model.zoom(by: delta > 0 ? 1.12 : 1 / 1.12, anchorX: location.x)
            }
        }
    }

    /// Resize cursors over the axes, which can be dragged to scale.
    func updateCursor(at location: CGPoint?, layout: ChartLayout) {
        let cursor: NSCursor
        if let location, Self.isOnPriceAxis(location, layout: layout) {
            cursor = .resizeUpDown
        } else if let location, Self.isOnTimeAxis(location, layout: layout) {
            cursor = .resizeLeftRight
        } else {
            cursor = .arrow
        }
        if NSCursor.current != cursor { cursor.set() }
    }
    #endif
}

#if os(macOS)
/// Captures scroll events over the view it backs (SwiftUI has no scroll-wheel
/// API for arbitrary views on macOS 14). Transparent to clicks.
struct ScrollWheelMonitor: NSViewRepresentable {
    var onScroll: (NSEvent, CGPoint) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onScroll = onScroll
    }

    final class MonitorView: NSView {
        var onScroll: ((NSEvent, CGPoint) -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    self.onScroll?(event, point)
                    return true
                }
                return consumed ? nil : event
            }
        }
    }
}
#endif
