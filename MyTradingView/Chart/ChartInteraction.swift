import SwiftUI
import TradingCore
#if os(macOS)
import AppKit
#endif

/// Gesture state machine shared by macOS and iOS.
///
/// - Drag: pans the time axis (with inertia on touch screens).
/// - Pinch / trackpad magnify: zooms around the fingers.
/// - iPhone / iPad: long-press shows the crosshair, which then follows the finger;
///   it stays visible after lifting and the next touch dismisses it.
/// - Mac: the crosshair follows the pointer; scroll wheel zooms, trackpad scroll pans.
/// - Drawings: with a tool selected, drag from one point to the other (or tap / click
///   both points). Drag a selected drawing's line to move it, or a handle to reshape it.
///   On touch screens a drawing must be selected (tap) before it can be dragged.
@MainActor
final class ChartInteraction {
    private enum Mode: Equatable {
        case idle, pending, panning, crosshair, pinching, afterPinch
        case drawing
        case movingDrawing(id: UUID, original: [ChartPoint], start: CGPoint)
        case movingHandle(id: UUID, index: Int)
    }

    private var mode: Mode = .idle
    private var tapCandidate: UUID?
    private var draftStartedThisGesture = false
    private var isDragging = false
    private var lastTranslation: CGFloat = 0
    private var lastLocation: CGPoint = .zero
    private var lastMagnification: CGFloat = 1
    private var longPressTask: Task<Void, Never>?
    private var inertiaTask: Task<Void, Never>?
    #if os(macOS)
    private var scrollAxisIsHorizontal: Bool?
    #endif

    // MARK: Drag

    func dragChanged(_ value: DragGesture.Value, model: ChartModel, layout: ChartLayout) {
        lastLocation = value.location
        isDragging = true
        switch mode {
        case .idle:
            stopInertia()
            lastTranslation = 0
            tapCandidate = nil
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
                tapCandidate = nil
                mode = .panning
                model.pan(by: value.translation.width)
                lastTranslation = value.translation.width
            }
        case .panning:
            model.pan(by: value.translation.width - lastTranslation)
            lastTranslation = value.translation.width
        case .crosshair:
            model.crosshair = value.location
        case .pinching:
            break
        case .afterPinch:
            lastTranslation = value.translation.width
            mode = .panning
        case .drawing:
            model.updateDraftEnd(to: value.location, layout: layout)
        case .movingDrawing(let id, let original, let start):
            model.translateDrawing(id, original: original, from: start, to: value.location, layout: layout)
        case .movingHandle(let id, let index):
            model.moveHandle(id, index: index, to: value.location, layout: layout)
        }
    }

    func dragEnded(_ value: DragGesture.Value, model: ChartModel) {
        longPressTask?.cancel()
        isDragging = false
        switch mode {
        case .panning:
            startInertia(velocity: value.velocity.width, model: model)
        case .pending:
            // A tap: selects the drawing under the finger, or clears the selection.
            model.selectedDrawingID = tapCandidate
        case .drawing:
            finishDrawing(value, model: model)
        case .movingDrawing, .movingHandle:
            model.persistDrawings()
        default:
            break
        }
        tapCandidate = nil
        mode = .idle
    }

    /// Touch-down when drawings are involved. Returns true when the touch is consumed.
    private func beginDrawingInteraction(at location: CGPoint, model: ChartModel, layout: ChartLayout) -> Bool {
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
        guard let hit = model.hitTestDrawing(at: location, layout: layout) else { return false }
        #if os(iOS)
        // Touch screens: a drawing must already be selected to be dragged,
        // so that panning across a line never moves it by accident.
        guard model.selectedDrawingID == hit.id else {
            tapCandidate = hit.id
            return false
        }
        #endif
        model.selectedDrawingID = hit.id
        switch hit.part {
        case .handle(let index):
            mode = .movingHandle(id: hit.id, index: index)
        case .body:
            guard let drawing = model.drawings.first(where: { $0.id == hit.id }) else { return false }
            mode = .movingDrawing(id: hit.id, original: drawing.points, start: location)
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
    func scrolled(_ event: NSEvent, at location: CGPoint, model: ChartModel) {
        stopInertia()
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
