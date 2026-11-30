import CoreGraphics

/// Turns the scroll events of a two-finger trackpad swipe over the Mac Home
/// hero into page steps: one swipe is exactly one step, however long it is
/// and however long its momentum runs. `MacHeroScrollSwipeMonitor` feeds it.
///
/// - Only a gesture that began over the hero counts (`beganInside`).
/// - The first few points of travel lock the gesture to an axis. A vertical
///   lock (Home scrolling) never steps, even if the swipe veers sideways
///   later; a horizontal one needs to be clearly sideways.
/// - The step fires once the horizontal travel passes `stepDistance`, finger
///   still down. A quick flick that lifts before that can still complete it
///   with its momentum, but momentum never adds a second step.
/// - A mouse wheel (no gesture phase) is ignored: it scrolls Home.
///
/// Direction follows the scroll deltas, like a horizontal scroll view: with
/// natural scrolling, swipe left (content moving left) → next page.
///
/// Platform-neutral so the iOS test target can cover it.
struct HeroScrollSwipeTracker {
    /// `NSEvent.Phase` / `NSEvent.momentumPhase`, one case each.
    enum Phase: Equatable {
        case none
        case mayBegin
        case began
        case changed
        case stationary
        case ended
        case cancelled
    }

    struct Event: Equatable {
        var phase: Phase
        var momentumPhase: Phase = .none
        /// `scrollingDeltaX` / `scrollingDeltaY`, as delivered.
        var deltaX: CGFloat
        var deltaY: CGFloat
    }

    /// Travel (in scroll points) after which the gesture's axis is decided.
    static let axisLockDistance: CGFloat = 6
    /// Horizontal travel must be this many times the vertical one.
    static let horizontalDominance: CGFloat = 1.5
    /// Horizontal travel that turns the page.
    static let stepDistance: CGFloat = 36

    private enum Axis {
        case undecided
        case horizontal
        case vertical
    }

    /// The tracked gesture's axis, `nil` while no hero gesture is tracked.
    private var axis: Axis?
    private var travelX: CGFloat = 0
    private var travelY: CGFloat = 0
    private var hasStepped = false

    /// Feeds one scroll event. Returns `1` for the next page, `-1` for the
    /// previous one, `nil` for no step. `beganInside` is only read on a
    /// gesture's `.began`.
    mutating func handle(_ event: Event, beganInside: Bool) -> Int? {
        if event.momentumPhase != .none {
            return handleMomentum(event)
        }

        switch event.phase {
        case .none, .mayBegin:
            // A mouse wheel, or fingers resting before they move.
            return nil
        case .began:
            guard beganInside else {
                axis = nil
                return nil
            }
            axis = .undecided
            travelX = 0
            travelY = 0
            hasStepped = false
            return accumulate(event)
        case .changed, .stationary:
            return accumulate(event)
        case .ended:
            // Momentum may follow; it belongs to this gesture.
            return nil
        case .cancelled:
            axis = nil
            return nil
        }
    }

    private mutating func handleMomentum(_ event: Event) -> Int? {
        guard axis == .horizontal else { return nil }
        let step = hasStepped ? nil : addTravel(event)
        if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
            axis = nil
        }
        return step
    }

    private mutating func accumulate(_ event: Event) -> Int? {
        guard axis != nil else { return nil }
        travelY += event.deltaY
        if axis == .undecided {
            travelX += event.deltaX
            guard hypot(travelX, travelY) >= Self.axisLockDistance else { return nil }
            axis = abs(travelX) >= Self.horizontalDominance * abs(travelY) ? .horizontal : .vertical
            return stepIfNeeded()
        }
        guard axis == .horizontal, !hasStepped else { return nil }
        return addTravel(event)
    }

    private mutating func addTravel(_ event: Event) -> Int? {
        travelX += event.deltaX
        return stepIfNeeded()
    }

    private mutating func stepIfNeeded() -> Int? {
        guard axis == .horizontal, !hasStepped, abs(travelX) >= Self.stepDistance else { return nil }
        hasStepped = true
        return travelX < 0 ? 1 : -1
    }
}
