import CoreGraphics
import Testing
@testable import Dusk

@Suite("Mac hero trackpad swipe → page steps")
struct HeroScrollSwipeTrackerTests {
    private typealias Event = HeroScrollSwipeTracker.Event

    /// A trackpad swipe as macOS delivers it: `.began`, `.changed` events,
    /// `.ended`, then (if `momentum`) a momentum tail of decaying deltas.
    private static func swipe(
        dx: [CGFloat],
        dy: [CGFloat]? = nil,
        momentum: Int = 0,
        momentumScale: CGFloat = 1
    ) -> [Event] {
        let dy = dy ?? Array(repeating: 0, count: dx.count)
        var events: [Event] = []
        for index in dx.indices {
            events.append(Event(phase: index == 0 ? .began : .changed, deltaX: dx[index], deltaY: dy[index]))
        }
        events.append(Event(phase: .ended, deltaX: 0, deltaY: 0))
        guard momentum > 0 else { return events }
        let last = dx.last ?? 0
        let lastY = dy.last ?? 0
        for index in 0 ..< momentum {
            let decay = CGFloat(momentum - index) / CGFloat(momentum) * momentumScale
            let phase: HeroScrollSwipeTracker.Phase = index == 0 ? .began : .changed
            events.append(Event(phase: .none, momentumPhase: phase, deltaX: last * decay, deltaY: lastY * decay))
        }
        events.append(Event(phase: .none, momentumPhase: .ended, deltaX: 0, deltaY: 0))
        return events
    }

    private static func steps(_ events: [Event], inside: Bool = true) -> [Int] {
        var tracker = HeroScrollSwipeTracker()
        return events.compactMap { tracker.handle($0, beganInside: inside) }
    }

    @Test func swipeLeftWithLongMomentumIsOneNextStep() {
        let events = Self.swipe(dx: [-3, -8, -14, -20, -26, -30], momentum: 60)
        #expect(Self.steps(events) == [1])
    }

    @Test func swipeRightWithLongMomentumIsOnePreviousStep() {
        let events = Self.swipe(dx: [4, 9, 15, 22, 28], momentum: 60)
        #expect(Self.steps(events) == [-1])
    }

    @Test func veryLongSwipeIsOneStep() {
        let events = Self.swipe(dx: Array(repeating: -25, count: 80), momentum: 40)
        #expect(Self.steps(events) == [1])
    }

    @Test func twoSwipesAreTwoSteps() {
        // The second swipe's fingers land while the first one's momentum
        // still runs: macOS stops the momentum and starts a new gesture.
        var events = Self.swipe(dx: [-6, -14, -22, -30], momentum: 20)
        events.removeLast(12)
        events += Self.swipe(dx: [-6, -14, -22, -30], momentum: 30)
        #expect(Self.steps(events) == [1, 1])
    }

    @Test func oppositeSwipesGoBackAndForth() {
        let events = Self.swipe(dx: [-10, -20, -30], momentum: 10)
            + Self.swipe(dx: [10, 20, 30], momentum: 10)
        #expect(Self.steps(events) == [1, -1])
    }

    @Test func verticalScrollWithDriftNeverSteps() {
        let events = Self.swipe(
            dx: [1, 2, 3, 4, 5, 6, 6, 6],
            dy: [-10, -20, -30, -40, -40, -40, -40, -40],
            momentum: 60
        )
        #expect(Self.steps(events).isEmpty)
    }

    @Test func diagonalSwipeNeverSteps() {
        let events = Self.swipe(dx: [-6, -12, -20, -30], dy: [-5, -10, -16, -24], momentum: 20)
        #expect(Self.steps(events).isEmpty)
    }

    @Test func verticalThenSidewaysNeverSteps() {
        // Locked vertical by its first points: Home keeps scrolling.
        let events = Self.swipe(dx: [0, 0, -30, -40, -50], dy: [-8, -6, 0, 0, 0], momentum: 20)
        #expect(Self.steps(events).isEmpty)
    }

    @Test func smallSwipeBelowThresholdNeverSteps() {
        let events = Self.swipe(dx: [-4, -6, -8, -6])
        #expect(Self.steps(events).isEmpty)
    }

    @Test func quickFlickCompletesWithItsMomentum() {
        // Lifted after 20 points, but flung: the momentum finishes the step.
        let events = Self.swipe(dx: [-8, -12], momentum: 30)
        #expect(Self.steps(events) == [1])
    }

    @Test func reversalMidSwipeIsAtMostOneStep() {
        let events = Self.swipe(dx: [-10, -10, -10, 20, 30, 30, 30], momentum: 30)
        #expect(Self.steps(events).count <= 1)
    }

    @Test func mouseWheelWithoutPhasesIsIgnored() {
        // A plain wheel, and shift + wheel (which macOS turns into deltaX).
        let wheel = (0 ..< 30).map { _ in Event(phase: .none, deltaX: 0, deltaY: -10) }
        let shiftWheel = (0 ..< 30).map { _ in Event(phase: .none, deltaX: -10, deltaY: 0) }
        #expect(Self.steps(wheel + shiftWheel).isEmpty)
    }

    @Test func momentumWithoutATrackedGestureIsIgnored() {
        let momentum = [Event(phase: .none, momentumPhase: .began, deltaX: -40, deltaY: 0)]
            + (0 ..< 20).map { _ in Event(phase: .none, momentumPhase: .changed, deltaX: -40, deltaY: 0) }
            + [Event(phase: .none, momentumPhase: .ended, deltaX: 0, deltaY: 0)]
        #expect(Self.steps(momentum).isEmpty)
    }

    @Test func cancelledGestureNeverSteps() {
        let events = [
            Event(phase: .mayBegin, deltaX: 0, deltaY: 0),
            Event(phase: .began, deltaX: -3, deltaY: 0),
            Event(phase: .changed, deltaX: -10, deltaY: 0),
            Event(phase: .cancelled, deltaX: 0, deltaY: 0),
            Event(phase: .none, momentumPhase: .began, deltaX: -40, deltaY: 0),
            Event(phase: .none, momentumPhase: .changed, deltaX: -40, deltaY: 0),
        ]
        #expect(Self.steps(events).isEmpty)
    }

    @Test func swipeThatBeganOutsideTheHeroNeverSteps() {
        let events = Self.swipe(dx: [-10, -20, -30, -40], momentum: 30)
        #expect(Self.steps(events, inside: false).isEmpty)
    }

    @Test func pageScrollMomentumAfterAHeroSwipeIsNotReused() {
        // A hero swipe, then a vertical scroll that began elsewhere: its
        // momentum (sideways or not) belongs to that scroll.
        var tracker = HeroScrollSwipeTracker()
        let hero = Self.swipe(dx: [-10, -20, -30], momentum: 5)
        let page = Self.swipe(dx: [-2, -4, -60], dy: [-20, -30, -10], momentum: 20)
        let heroSteps = hero.compactMap { tracker.handle($0, beganInside: true) }
        let pageSteps = page.compactMap { tracker.handle($0, beganInside: false) }
        #expect(heroSteps == [1])
        #expect(pageSteps.isEmpty)
    }
}
