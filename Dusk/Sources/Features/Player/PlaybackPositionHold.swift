import Foundation

/// Decides which position the play bar shows while the engine is still on its
/// way to one: the resume point during a load, or the target of a seek.
///
/// An engine's clock is not a steady readout around those moments. It reports
/// 0 while an item opens, keeps reporting the old position while a seek is in
/// flight, and can land a keyframe short of where it was sent. Shown as is,
/// the bar jumps to the old time (or 0:00) and back. The hold keeps the bar on
/// the target until the engine reports a position that belongs to it, so the
/// bar only ever moves to the target and on from there.
///
/// Pure value type: `PlayerViewModel` arms it and feeds it one engine sample
/// per sync tick. It never touches the engine, so stall recovery and server
/// reports keep reading the engine's own clock.
struct PlaybackPositionHold: Equatable {
    /// How close to the target an engine position counts as the seek having
    /// landed. Skips use AVPlayer's keyframe tolerance of 2 s either side.
    static let landingTolerance: TimeInterval = 2.5
    /// How long a running engine may keep reporting the old position before
    /// the bar gives up on the target and shows it.
    static let staleLimit: TimeInterval = 2
    /// The same while the engine is loading or refilling, which a far seek on
    /// a slow link legitimately takes a while to finish.
    static let settlingLimit: TimeInterval = 12
    /// Slack around the pre-seek position when telling "still the old clock"
    /// from "moved somewhere else".
    private static let staleSlack: TimeInterval = 2
    /// Fastest the old clock can have advanced since the seek (speed control).
    private static let maximumRate: Double = 4
    /// How long the old clock is given to have advanced. A hold can stay
    /// armed far longer (a skip while paused), and must not then mistake a
    /// seek from elsewhere for the old clock.
    private static let oldClockAdvanceLimit: TimeInterval = 3

    private struct Pending: Equatable {
        let target: TimeInterval
        /// Where the engine can still be reporting from: its position when
        /// the target was set, widened by every target this one replaced (a
        /// burst of skips leaves the engine anywhere between the first
        /// position and the last target).
        let origin: ClosedRange<TimeInterval>
        let startedAt: Date
        /// When the engine first reported a position away from the target.
        var divergedAt: Date?
        /// The engine has reported a position next to the target, so the
        /// old clock is gone for good.
        var hasLanded = false
    }

    private var pending: Pending?

    /// The position being held, while one is.
    var target: TimeInterval? { pending?.target }

    /// Holds `target` from now on. `origin` is the engine position it replaces.
    mutating func hold(_ target: TimeInterval, origin: TimeInterval, now: Date) {
        var range = origin...origin
        if let pending {
            let lower = min(range.lowerBound, pending.origin.lowerBound, pending.target)
            let upper = max(range.upperBound, pending.origin.upperBound, pending.target)
            range = lower...upper
        }
        pending = Pending(
            target: target,
            origin: range,
            startedAt: pending?.startedAt ?? now,
            divergedAt: nil
        )
    }

    mutating func reset() {
        pending = nil
    }

    /// The position to show for one engine sample. `isSettling` is true while
    /// the engine is loading or buffering.
    mutating func position(
        engine enginePosition: TimeInterval,
        isSettling: Bool,
        now: Date
    ) -> TimeInterval {
        guard var hold = pending else { return enginePosition }
        guard enginePosition.isFinite else { return hold.target }

        // Both engines publish the target themselves when asked to seek. That
        // echo is not the seek landing, so the hold stays armed behind it.
        if enginePosition == hold.target { return hold.target }

        let distance = enginePosition - hold.target
        if abs(distance) <= Self.landingTolerance {
            // Landed. A keyframe short of the target, the bar waits on the
            // target for playback to reach it instead of stepping back.
            if distance < 0 {
                hold.hasLanded = true
                pending = hold
                return hold.target
            }
            pending = nil
            return enginePosition
        }

        // Away from the target. Only the old clock is worth waiting out: any
        // other position is a seek from somewhere else (the system remote,
        // SharePlay), and the bar follows it at once.
        let elapsed = min(max(0, now.timeIntervalSince(hold.startedAt)), Self.oldClockAdvanceLimit)
        let oldClockStart = hold.origin.lowerBound - Self.staleSlack
        let oldClockEnd = hold.origin.upperBound + elapsed * Self.maximumRate + Self.staleSlack
        guard !hold.hasLanded, enginePosition >= oldClockStart, enginePosition <= oldClockEnd else {
            pending = nil
            return enginePosition
        }

        let divergedAt = hold.divergedAt ?? now
        hold.divergedAt = divergedAt
        let limit = isSettling ? Self.settlingLimit : Self.staleLimit
        guard now.timeIntervalSince(divergedAt) < limit else {
            pending = nil
            return enginePosition
        }
        pending = hold
        return hold.target
    }
}
