#if os(macOS)
import AppKit
import SwiftUI

/// Two-finger trackpad swipes on the Mac Home hero: one swipe, one page,
/// like swiping on iPad. The steps themselves come from
/// `HeroScrollSwipeTracker`.
///
/// Sits behind the hero as a view that takes no clicks. It watches the app's
/// scroll events (a local monitor) rather than receiving them, because
/// SwiftUI hands them to the hero's content in front of it, and it never
/// consumes one: Home's scroll view sees every event of every gesture, so
/// vertical scrolling stays exactly as it was. A vertical-only scroll view
/// ignores the sideways ones (predominant-axis scrolling).
struct MacHeroScrollSwipeMonitor: NSViewRepresentable {
    /// Pointer over the hero, more than one page, nothing covering Home.
    let isEnabled: Bool
    /// `1` = next page, `-1` = previous.
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isEnabled = isEnabled
        view.onStep = onStep
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onStep = onStep
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onStep: (Int) -> Void = { _ in }
        private var tracker = HeroScrollSwipeTracker()
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                stopMonitoring()
            } else {
                startMonitoring()
            }
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    _ = self?.handle(event)
                }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        /// One scroll event of this view's window.
        @discardableResult
        func handle(_ event: NSEvent) -> Int? {
            guard event.window === window else { return nil }
            return feed(HeroScrollSwipeTracker.Event(event), locationInWindow: event.locationInWindow)
        }

        /// Feeds one scroll event to the tracker and steps the hero if it
        /// says so. Returns the step, for tests.
        @discardableResult
        func feed(_ event: HeroScrollSwipeTracker.Event, locationInWindow: NSPoint) -> Int? {
            let step = tracker.handle(event, beganInside: isEnabled && isOver(locationInWindow))
            guard let step, isEnabled else { return nil }
            onStep(step)
            return step
        }

        private func isOver(_ locationInWindow: NSPoint) -> Bool {
            guard !isHiddenOrHasHiddenAncestor else { return false }
            let point = convert(locationInWindow, from: nil)
            // Outside a window `visibleRect` is unbounded.
            return bounds.contains(point) && visibleRect.contains(point)
        }
    }
}

extension HeroScrollSwipeTracker.Event {
    init(_ event: NSEvent) {
        self.init(
            phase: HeroScrollSwipeTracker.Phase(event.phase),
            momentumPhase: HeroScrollSwipeTracker.Phase(event.momentumPhase),
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY
        )
    }
}

extension HeroScrollSwipeTracker.Phase {
    init(_ phase: NSEvent.Phase) {
        if phase.contains(.began) {
            self = .began
        } else if phase.contains(.changed) {
            self = .changed
        } else if phase.contains(.stationary) {
            self = .stationary
        } else if phase.contains(.ended) {
            self = .ended
        } else if phase.contains(.cancelled) {
            self = .cancelled
        } else if phase.contains(.mayBegin) {
            self = .mayBegin
        } else {
            self = .none
        }
    }
}
#endif
