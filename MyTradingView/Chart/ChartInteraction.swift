import SwiftUI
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
@MainActor
final class ChartInteraction {
    private enum Mode {
        case idle, pending, panning, crosshair, pinching, afterPinch
    }

    private var mode: Mode = .idle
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

    func dragChanged(_ value: DragGesture.Value, model: ChartModel) {
        lastLocation = value.location
        isDragging = true
        switch mode {
        case .idle:
            stopInertia()
            mode = .pending
            lastTranslation = 0
            #if os(iOS)
            model.crosshair = nil
            scheduleLongPress(model: model)
            #endif
            fallthrough
        case .pending:
            if hypot(value.translation.width, value.translation.height) > 6 {
                longPressTask?.cancel()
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
        }
    }

    func dragEnded(_ value: DragGesture.Value, model: ChartModel) {
        longPressTask?.cancel()
        isDragging = false
        if mode == .panning {
            startInertia(velocity: value.velocity.width, model: model)
        }
        mode = .idle
    }

    // MARK: Pinch

    func magnifyChanged(_ value: MagnifyGesture.Value, model: ChartModel) {
        if mode != .pinching {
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
