import Foundation
import Testing
@testable import Dusk

@Suite("VLCKit video degradation watchdog")
struct VLCVideoDegradationWatchdogTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private typealias Watchdog = VLCVideoDegradationWatchdog

    /// One sample every 2 s from `from` seconds of playback; `fps` shown and
    /// `lostPerSecond` dropped by libvlc (renderer drops separately).
    private struct Feed {
        var position: TimeInterval
        var displayed = 0
        var lost = 0
        var rendererDropped = 0
        var date: Date

        mutating func advance(seconds: TimeInterval = 2, fps: Double = 24, lostPerSecond: Double = 0,
                              rendererDropsPerSecond: Double = 0, clock: Bool = true) -> Watchdog.Sample {
            date += seconds
            if clock { position += seconds }
            displayed += Int(fps * seconds)
            lost += Int(lostPerSecond * seconds)
            rendererDropped += Int(rendererDropsPerSecond * seconds)
            return Watchdog.Sample(date: date, position: position, displayed: displayed,
                                   lost: lost, rendererDropped: rendererDropped)
        }
    }

    private func feed(at position: TimeInterval = 600) -> Feed {
        Feed(position: position, displayed: 10_000, lost: 20, date: start)
    }

    /// Clean playback for `seconds`, so the settle time has passed.
    private func settled(_ watchdog: inout Watchdog, _ feed: inout Feed, seconds: Int = 20) {
        for _ in 0..<(seconds / 2) {
            #expect(watchdog.evaluate(feed.advance(), eligible: true) == nil)
        }
    }

    @Test func cleanPlaybackNeverFires() {
        var watchdog = Watchdog()
        var feed = feed()
        for _ in 0..<600 {
            #expect(watchdog.evaluate(feed.advance(lostPerSecond: 0.5), eligible: true) == nil)
        }
        #expect(watchdog.recoveries == 0)
    }

    @Test func sustainedLateFramesFireOnceTheWindowIsFull() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        var fired: [Watchdog.Symptom] = []
        var samples = 0
        while fired.isEmpty, samples < 20 {
            samples += 1
            if let symptom = watchdog.evaluate(feed.advance(fps: 14, lostPerSecond: 10), eligible: true) {
                fired.append(symptom)
            }
        }
        #expect(samples <= 5) // within one 10 s window of choppy playback
        guard case let .lateFrames(dropped)? = fired.first else {
            Issue.record("expected lateFrames, got \(fired)")
            return
        }
        #expect(dropped >= Watchdog.minimumDropped)
        #expect(watchdog.recoveries == 1)
    }

    @Test func rendererDropsCount() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        var fired = false
        for _ in 0..<6 {
            fired = fired || watchdog.evaluate(feed.advance(fps: 12, rendererDropsPerSecond: 12), eligible: true) != nil
        }
        #expect(fired)
    }

    @Test func aShortBurstDoesNotFire() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        // 2 s of heavy drops inside otherwise clean playback.
        #expect(watchdog.evaluate(feed.advance(fps: 6, lostPerSecond: 18), eligible: true) == nil)
        for _ in 0..<20 {
            #expect(watchdog.evaluate(feed.advance(), eligible: true) == nil)
        }
    }

    @Test func frozenPictureWithRunningClockFires() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        var symptom: Watchdog.Symptom?
        for _ in 0..<6 where symptom == nil {
            symptom = watchdog.evaluate(feed.advance(fps: 0), eligible: true)
        }
        #expect(symptom == .frozenPicture)
    }

    @Test func lateFramesNeedTheClockToKeepPace() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        // A starving stream: pictures dropped late while the clock crawls
        // between refills. Left to refill, never re-seeked.
        for _ in 0..<30 {
            #expect(watchdog.evaluate(feed.advance(fps: 8, lostPerSecond: 12, clock: false), eligible: true) == nil)
            #expect(watchdog.evaluate(feed.advance(fps: 8, lostPerSecond: 12), eligible: true) == nil)
        }
    }

    @Test func aFrozenPictureIsReseekedOncePerItem() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        var firings = 0
        // A still-image track: the clock runs, no new pictures, for 10 minutes.
        for _ in 0..<300 where watchdog.evaluate(feed.advance(fps: 0), eligible: true) != nil {
            firings += 1
        }
        for _ in 0..<300 {
            if watchdog.evaluate(feed.advance(fps: 0), eligible: true) != nil { firings += 1 }
        }
        #expect(firings == 1)
        // Late frames are still handled after the frozen re-seek.
        var late = false
        for _ in 0..<80 {
            late = late || watchdog.evaluate(feed.advance(fps: 10, lostPerSecond: 14), eligible: true) != nil
        }
        #expect(late)
    }

    @Test func nothingCountsDuringSettleAfterStartOrSeek() {
        var watchdog = Watchdog()
        var feed = feed()
        // Choppy right from the start: ignored until 15 s of eligibility.
        for _ in 0..<7 {
            #expect(watchdog.evaluate(feed.advance(fps: 10, lostPerSecond: 14), eligible: true) == nil)
        }
        // A seek (ineligible sample) restarts the settle time.
        #expect(watchdog.evaluate(feed.advance(fps: 0, clock: false), eligible: false) == nil)
        for _ in 0..<7 {
            #expect(watchdog.evaluate(feed.advance(fps: 10, lostPerSecond: 14), eligible: true) == nil)
        }
    }

    @Test func ineligibleTimeNeverCountsAsFrozen() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        // Paused / buffering / rate ≠ 1: no pictures, but ineligible.
        for _ in 0..<20 {
            #expect(watchdog.evaluate(feed.advance(fps: 0), eligible: false) == nil)
        }
    }

    @Test func cooldownAndPerItemCapStopALoop() {
        var watchdog = Watchdog()
        var feed = feed()
        var firings: [TimeInterval] = []
        for _ in 0..<1_000 {
            if watchdog.evaluate(feed.advance(fps: 10, lostPerSecond: 14), eligible: true) != nil {
                firings.append(feed.date.timeIntervalSince(start))
            }
        }
        #expect(firings.count == Watchdog.maximumRecoveries)
        for (earlier, later) in zip(firings, firings.dropFirst()) {
            #expect(later - earlier >= Watchdog.cooldown)
        }
        watchdog.reset()
        #expect(watchdog.recoveries == 0)
    }

    @Test func countersGoingBackwardsRestartTheWindow() {
        var watchdog = Watchdog()
        var feed = feed()
        settled(&watchdog, &feed)
        // The input was reopened: libvlc's counters start from zero again.
        feed.displayed = 0
        feed.lost = 0
        #expect(watchdog.evaluate(feed.advance(), eligible: true) == nil)
        for _ in 0..<6 {
            #expect(watchdog.evaluate(feed.advance(fps: 10, lostPerSecond: 14), eligible: true) == nil)
        }
    }
}
