import Foundation
import QuartzCore

// VLCKit's video reaches the glass on the panel's vsync grid, but libvlc 3
// never looks at that grid.
//
// Field reports (Apple TV 4K, 1080p H.264 MKV through VLCKit, Match Frame
// Rate on): after ~8–30 min the picture turns choppy while the audio carries
// on, it clears up by itself a few minutes later, and a seek or stop/resume
// cures it at once. libvlc's own counters stay clean all along (no
// `dropped_frames`, the re-seek watchdog never fires).
//
// Verified in libvlc 3.0.23 and the shipped binary: the video output waits
// until a picture's date on the host clock (`mwait(todisplay->date)` in
// `ThreadDisplayRenderedPicture`) and presents straight away, with no target
// vsync. The native view does `[_eaglContext presentRenderbuffer:]`, and the
// raw vmem path hands the frame to our Metal renderer, which did
// `commandBuffer.present(drawable)`. For a file the clock runs at exactly the
// content rate in host time (`b_can_pace_control`: no drift tracking, audio
// is resampled to follow it).
//
// Inferred: the panel's refresh and the host clock differ by a few tens of
// ppm, so the present walks slowly across the vsync grid. While it sits on a
// vsync edge, ±ms of render and scheduling jitter decide frame by frame
// whether it makes this refresh or the next, so one frame shows twice and the
// next never does. That lasts as long as the drift takes to cross the jitter
// band (minutes), then clears. A seek re-anchors libvlc's clock to a new
// random phase. At 20 ppm a 41.7 ms period takes ~35 min to walk round.
//
// The fix is `VideoPresentationPacer`. It presents each frame at a chosen
// vsync with a locked offset, so jitter can no longer split frames between
// two refreshes, and drift costs one deliberate slip per walk-round instead
// of minutes of judder. `VideoCadenceRecoveryMonitor` watches what the Metal
// path actually put on the glass and re-seeks fast if that still goes bad.

/// One frame handed to the display on the Metal path.
struct VideoPresentedFrame: Equatable, Sendable {
    /// Host time (`CACurrentMediaTime`) when libvlc asked for it to show.
    var submitted: CFTimeInterval
    /// Host time it reached the glass; nil when the compositor never showed it.
    var presented: CFTimeInterval?
    /// The vsync it was paced to, nil when presented as soon as possible.
    var target: CFTimeInterval?
}

struct VideoPresentationSummary: Equatable, Sendable {
    var frames = 0
    /// Drawables the compositor never showed (`presentedTime == 0`).
    var unpresented = 0
    /// Consecutive frames whose on-glass gap differs from libvlc's gap by
    /// most of a refresh or more: a frame shown a refresh early or late.
    var irregular = 0
    /// Paced frames that reached the glass a refresh or more after their target.
    var missedTargets = 0
    var paced = 0
    /// Median gap between libvlc's submissions (the content frame period).
    var framePeriod: CFTimeInterval?
    /// Share of presented frames whose latency sits a refresh above the
    /// window's usual latency. 0 or 1 means one steady phase; in between, the
    /// present straddles a vsync edge.
    var lateLatencyShare: Double = 0

    var badEvents: Int { unpresented + irregular }
    var badShare: Double { frames > 0 ? Double(badEvents) / Double(frames) : 0 }
}

enum VideoPresentationCadence {
    /// Panel refresh rates tvOS can switch to (Match Frame Rate) or run at.
    static let refreshRates: [Double] = [23.976, 24, 25, 29.97, 30, 47.952, 48, 50, 59.94, 60, 100, 119.88, 120]

    /// A gap counts as "a refresh off" past this share of the refresh period.
    /// 24 fps on 60 Hz legitimately alternates 2 and 3 refreshes (±0.5).
    static let irregularShareOfRefresh = 0.75

    /// The refresh period that explains vsync timestamps (display-link ticks,
    /// which may skip refreshes when the main thread is busy). Every gap must
    /// be a whole number of refreshes. Rates are tried lowest first, then the
    /// period is refined over the whole span, because 23.976 and 24 Hz differ
    /// by only 0.1 %.
    static func estimateRefreshPeriod(vsyncTimes: [CFTimeInterval]) -> CFTimeInterval? {
        let times = vsyncTimes.sorted()
        var gaps: [Double] = []
        for (earlier, later) in zip(times, times.dropFirst()) {
            let gap = later - earlier
            if gap > 0.002, gap < 0.25 { gaps.append(gap) }
        }
        guard gaps.count >= 8, let origin = times.first, let minimumGap = gaps.min() else { return nil }
        let medianGap = gaps.sorted()[gaps.count / 2]

        for rate in refreshRates {
            let candidate = 1 / rate
            // The shortest gap is one refresh unless every tick was skipped.
            guard minimumGap > candidate * 0.85 else { continue }
            // A display link fires on (nearly) every refresh, so the typical
            // gap is one refresh. Without this, a 24 Hz history with one
            // stray short gap, or one spanning a 60 → 24 Hz mode switch,
            // fits 120 Hz (every gap a whole number of 8.3 ms refreshes) and
            // 23.976 fps content was paced as 5:1 on a grid the panel never had.
            guard (medianGap / candidate).rounded() == 1 else { continue }
            let fitting = gaps.filter { gap in
                let refreshes = gap / candidate
                return abs(refreshes - refreshes.rounded()) <= 0.12
            }.count
            guard Double(fitting) >= 0.9 * Double(gaps.count) else { continue }

            var period = candidate
            for time in times.dropFirst() {
                let refreshes = ((time - origin) / period).rounded()
                if refreshes >= 1 { period = (time - origin) / refreshes }
            }
            return isOnGrid(times, origin: origin, period: period) ? period : nil
        }
        return nil
    }

    /// Ticks this far off the fitted grid mean it is not a vsync grid (a
    /// display mode switch, a starved display link): better unpaced than
    /// paced to the wrong refreshes.
    static let maximumGridResidual: CFTimeInterval = 0.0015

    private static func isOnGrid(_ times: [CFTimeInterval], origin: CFTimeInterval, period: CFTimeInterval) -> Bool {
        guard let nearestRate = refreshRates.min(by: { abs(1 / $0 - period) < abs(1 / $1 - period) }),
              abs(period * nearestRate - 1) < 0.003 else { return false }
        let tolerance = min(maximumGridResidual, period * 0.1)
        // Refit the phase as the mean residual, then every tick must sit on it.
        let residuals = times.map { time -> Double in
            let offset = time - origin
            return offset - (offset / period).rounded() * period
        }
        let phase = residuals.reduce(0, +) / Double(residuals.count)
        return residuals.allSatisfy { abs($0 - phase) <= tolerance }
    }

    /// Every frame owns the same number of refreshes: 24 fps on 24/48 Hz, 25 on
    /// 50, 30 on 60. 24 fps on 60 Hz is 3:2 and is not, so pacing stays off.
    static func isIntegralCadence(framePeriod: CFTimeInterval, refreshPeriod: CFTimeInterval) -> Bool {
        guard framePeriod > 0, refreshPeriod > 0 else { return false }
        let ratio = framePeriod / refreshPeriod
        return ratio.rounded() >= 1 && abs(ratio - ratio.rounded()) < 0.02
    }

    static func summarize(_ frames: [VideoPresentedFrame], refreshPeriod: CFTimeInterval?) -> VideoPresentationSummary {
        let ordered = frames.sorted { $0.submitted < $1.submitted }
        var summary = VideoPresentationSummary()
        summary.frames = ordered.count
        summary.unpresented = ordered.filter { $0.presented == nil }.count
        summary.paced = ordered.filter { $0.target != nil }.count

        let submitGaps = zip(ordered, ordered.dropFirst())
            .map { $1.submitted - $0.submitted }
            .filter { $0 > 0 }
            .sorted()
        if !submitGaps.isEmpty {
            summary.framePeriod = submitGaps[submitGaps.count / 2]
        }

        guard let period = refreshPeriod ?? summary.framePeriod, period > 0 else { return summary }
        let tolerance = period * irregularShareOfRefresh
        for (earlier, later) in zip(ordered, ordered.dropFirst()) {
            guard let shownEarlier = earlier.presented, let shownLater = later.presented else { continue }
            let drift = (shownLater - shownEarlier) - (later.submitted - earlier.submitted)
            if abs(drift) > tolerance { summary.irregular += 1 }
        }
        for frame in ordered {
            if let target = frame.target, let presented = frame.presented, presented - target > period / 2 {
                summary.missedTargets += 1
            }
        }

        let latencies = ordered.compactMap { frame in frame.presented.map { $0 - frame.submitted } }.sorted()
        if latencies.count >= 8 {
            let baseline = latencies[latencies.count / 10]
            let late = latencies.filter { $0 > baseline + period / 2 }.count
            summary.lateLatencyShare = Double(late) / Double(latencies.count)
        }
        return summary
    }
}

/// Picks the vsync each frame is presented at, instead of "whenever the GPU
/// finishes". The offset from submission to target is carried from frame to
/// frame, so jitter no longer decides between two refreshes. When the clocks
/// have drifted a whole refresh it slips once (one repeated or skipped
/// frame) instead of juddering for minutes. Only for an integral cadence
/// (`VideoPresentationCadence.isIntegralCadence`): with 3:2 the nearest vsync
/// is a tie on every other frame.
struct VideoPresentationPacer: Sendable {
    /// `target - submitted` of the locked slot.
    private(set) var offset: CFTimeInterval?
    /// Deliberate one-refresh re-locks during continuous playback: the drift.
    private(set) var slips = 0
    /// Smoothed spare time between "could be presented" and the target.
    private(set) var smoothedSpare: CFTimeInterval?
    private var lateStreak = 0
    private var lowStreak = 0
    private var highStreak = 0

    /// The spare time is kept between these shares of a refresh. Re-locking
    /// moves it by one refresh, which lands 0.15 refresh inside the other
    /// bound: the hysteresis that stops it flapping.
    static let lowSpareShare = 0.1
    static let highSpareShare = 1.25
    /// Consecutive frames with the smoothed spare outside the band before a
    /// re-lock. Drift is microseconds per frame, so waiting costs nothing.
    static let relockFrames = 12
    /// Consecutive frames that cannot make the locked slot at all before
    /// re-locking straight away. Fewer is a transient (a busy render queue):
    /// those frames go out a refresh late and the lock stays.
    static let relockLateFrames = 3
    static let spareSmoothing = 0.1
    /// A new lock puts the spare in [0.175, 1.175) refresh: one refresh wide,
    /// 0.075 refresh clear of both bounds.
    static let freshLockSpareShare = 0.175

    /// Time needed between deciding and the vsync: render plus compositor lead.
    static func renderBudget(period: CFTimeInterval, extraLead: CFTimeInterval = 0) -> CFTimeInterval {
        max(0.010, period * 0.25) + extraLead
    }

    mutating func reset() {
        offset = nil
        smoothedSpare = nil
        lateStreak = 0
        lowStreak = 0
        highStreak = 0
    }

    /// The vsync to present at. `anchor` is any vsync time (they all sit on
    /// the grid) and `period` the refresh period. `continuous` is false after a
    /// gap, seek or pause, where a re-lock is not drift.
    mutating func target(
        submitted: CFTimeInterval,
        now: CFTimeInterval,
        anchor: CFTimeInterval,
        period: CFTimeInterval,
        extraLead: CFTimeInterval = 0,
        continuous: Bool = true
    ) -> CFTimeInterval {
        let budget = Self.renderBudget(period: period, extraLead: extraLead)
        let earliest = max(submitted, now) + budget
        func vsync(onOrAfter time: CFTimeInterval) -> CFTimeInterval {
            anchor + ((time - anchor) / period).rounded(.up) * period
        }
        func vsync(nearest time: CFTimeInterval) -> CFTimeInterval {
            anchor + ((time - anchor) / period).rounded() * period
        }
        func lock(_ target: CFTimeInterval) -> CFTimeInterval {
            offset = target - submitted
            smoothedSpare = target - earliest
            lateStreak = 0
            lowStreak = 0
            highStreak = 0
            return target
        }

        guard let offset, continuous else {
            // A fresh lock sits mid-band, clear of both re-lock bounds.
            return lock(vsync(onOrAfter: earliest + period * Self.freshLockSpareShare))
        }

        let target = vsync(nearest: submitted + offset)
        if target < earliest {
            lateStreak += 1
            if lateStreak >= Self.relockLateFrames {
                slips += 1
                return lock(vsync(onOrAfter: earliest + period * Self.freshLockSpareShare))
            }
            // A one-off: this frame goes out late, the slot stays.
            return vsync(onOrAfter: earliest)
        }
        lateStreak = 0

        let spare = target - earliest
        let smoothed = (smoothedSpare ?? spare) * (1 - Self.spareSmoothing) + spare * Self.spareSmoothing
        smoothedSpare = smoothed
        if smoothed < period * Self.lowSpareShare {
            lowStreak += 1
            highStreak = 0
            if lowStreak >= Self.relockFrames {
                slips += 1
                return lock(target + period)
            }
        } else if smoothed > period * Self.highSpareShare, target - period >= earliest {
            highStreak += 1
            lowStreak = 0
            if highStreak >= Self.relockFrames {
                slips += 1
                return lock(target - period)
            }
        } else {
            lowStreak = 0
            highStreak = 0
        }
        // Follows the drift inside the slot. The slot itself only moves above.
        self.offset = target - submitted
        return target
    }
}

/// Whether VLCKit video is paced to vsync. Off on every platform unless the
/// `videoPresentationPacing` default says `on` (a diagnostic opt-in).
///
/// It was on by default on tvOS from c0e8c4c5. Apple TVs at 24 Hz (Match
/// Frame Rate, or a fixed 24 Hz output) then sometimes dropped to about one
/// frame a second, across files, until the output mode changed. 24 Hz is
/// where 24p is a whole-number cadence, so it is the only common case where
/// pacing engages; at 60 Hz (3:2) it never does. At 24 Hz a paced target sits
/// 18–59 ms ahead, more than one 41.7 ms frame. Inferred, not measured: the
/// next picture then waits behind a timed present that has not reached the
/// glass. On the native view (any subtitle) that wait is on libvlc's video
/// output thread, which turns pictures late and dropped. That view has no
/// presented-time feedback and no recovery. On Metal,
/// `VideoCadenceRecoveryMonitor` needs 30 frames per window, so it cannot see
/// a slideshow. The drift judder pacing was built for was never shown in the
/// field (Match Content was off for those reports), so libvlc's own timing is
/// the default again.
enum VideoPresentationPacingMode: String, Sendable {
    case on
    case off

    static var current: Self {
        current(in: .standard)
    }

    static func current(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: "videoPresentationPacing").flatMap(Self.init(rawValue:)) ?? .off
    }
}

/// Judges what the Metal path put on the glass in short windows and asks for
/// a re-seek in place when it has gone bad. A re-seek re-anchors libvlc's
/// clock, which is what used to end the choppy stretch minutes later. Content
/// is irrelevant: low-motion scenes are submitted and presented like any
/// other, and frames libvlc itself dropped never reach this count.
struct VideoCadenceRecoveryMonitor {
    struct Decision: Equatable, Sendable {
        var summary: VideoPresentationSummary
        /// A re-seek already ran on this item and the picture went bad again.
        var isRepeat: Bool
        /// Pacing was on when it went bad. The engine turns it off for the item.
        var wasPaced: Bool
        var straddlesVsync: Bool
    }

    static let window: TimeInterval = 6
    /// Clean playback needed after start, seek, resume or recovery.
    static let settle: TimeInterval = 15
    static let minimumFrames = 30
    static let minimumBadEvents = 10
    static let minimumBadShare = 0.08
    static let cooldown: TimeInterval = 60
    static let maximumRecoveries = 3

    private var frames: [VideoPresentedFrame] = []
    private var eligibleSince: CFTimeInterval?
    private var windowStart: CFTimeInterval?
    private var lastRecoveryAt: CFTimeInterval?
    private(set) var recoveries = 0
    private(set) var lastSummary: VideoPresentationSummary?

    mutating func reset() {
        self = Self()
    }

    static func isBad(_ summary: VideoPresentationSummary) -> Bool {
        summary.frames >= minimumFrames
            && summary.badEvents >= minimumBadEvents
            && summary.badShare >= minimumBadShare
    }

    mutating func evaluate(
        newFrames: [VideoPresentedFrame],
        now: CFTimeInterval,
        eligible: Bool,
        refreshPeriod: CFTimeInterval?,
        isPacing: Bool
    ) -> Decision? {
        guard eligible else {
            frames.removeAll()
            eligibleSince = nil
            windowStart = nil
            return nil
        }
        if eligibleSince == nil { eligibleSince = now }
        guard let eligibleSince, now - eligibleSince >= Self.settle else { return nil }
        guard let start = windowStart else {
            // Frames delivered before the window opened belong to the settle.
            windowStart = now
            frames.removeAll()
            return nil
        }
        frames.append(contentsOf: newFrames)
        guard now - start >= Self.window else { return nil }

        let summary = VideoPresentationCadence.summarize(frames, refreshPeriod: refreshPeriod)
        frames.removeAll()
        windowStart = now
        lastSummary = summary

        // A non-integral cadence (24 fps on 50 Hz, 50 on 60) holds some
        // frames a refresh longer by design, which reads as off cadence here,
        // and a re-seek could not change it anyway.
        guard let refreshPeriod, let framePeriod = summary.framePeriod,
              VideoPresentationCadence.isIntegralCadence(framePeriod: framePeriod, refreshPeriod: refreshPeriod)
        else { return nil }
        guard Self.isBad(summary), recoveries < Self.maximumRecoveries else { return nil }
        if let lastRecoveryAt, now - lastRecoveryAt < Self.cooldown { return nil }

        recoveries += 1
        lastRecoveryAt = now
        // The re-seek makes the next ticks ineligible; settle starts over.
        self.eligibleSince = nil
        self.windowStart = nil
        let straddles = summary.lateLatencyShare >= 0.15 && summary.lateLatencyShare <= 0.85
        return Decision(summary: summary, isRepeat: recoveries > 1, wasPaced: isPacing, straddlesVsync: straddles)
    }
}

/// The panel's vsync grid, from a display link. Read from any thread (the
/// render queue, libvlc's video output thread); a lock guards a few words.
final class VideoDisplayGrid: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        /// A recent vsync time (host seconds).
        var anchor: CFTimeInterval
        var period: CFTimeInterval
    }

    static let shared = VideoDisplayGrid()

    private let lock = NSLock()
    private var ticks: [CFTimeInterval] = []
    private var period: CFTimeInterval?
    private var anchor: CFTimeInterval?
    private var ticksSinceEstimate = 0
    private var leases = 0
    #if !os(macOS)
    /// Only touched on the main actor (`updateDisplayLink`).
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    nonisolated(unsafe) private var displayLinkTarget: VideoDisplayGridTicker?
    #endif

    static let maximumTicks = 120
    /// Ticks between re-estimating the period (a display mode switch changes it).
    static let estimateInterval = 12
    /// An anchor older than this means the display link stopped: no grid.
    static let maximumAnchorAge: CFTimeInterval = 0.5

    var snapshot: Snapshot? {
        snapshot(now: CACurrentMediaTime())
    }

    func snapshot(now: CFTimeInterval) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let anchor, let period, now - anchor < Self.maximumAnchorAge else { return nil }
        return Snapshot(anchor: anchor, period: period)
    }

    func record(vsync time: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        if let last = ticks.last, time <= last { return }
        ticks.append(time)
        if ticks.count > Self.maximumTicks { ticks.removeFirst(ticks.count - Self.maximumTicks) }
        anchor = time
        ticksSinceEstimate += 1
        if period == nil || ticksSinceEstimate >= Self.estimateInterval {
            ticksSinceEstimate = 0
            period = VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: ticks)
        }
    }

    func clear() {
        lock.lock()
        ticks.removeAll()
        period = nil
        anchor = nil
        ticksSinceEstimate = 0
        lock.unlock()
    }

    /// Keeps the display link running while the returned lease lives.
    func lease() -> VideoDisplayGridLease {
        lock.lock()
        leases += 1
        let first = leases == 1
        lock.unlock()
        if first {
            Task { @MainActor in self.updateDisplayLink() }
        }
        return VideoDisplayGridLease(grid: self)
    }

    fileprivate func endLease() {
        lock.lock()
        leases = max(0, leases - 1)
        let last = leases == 0
        lock.unlock()
        if last {
            Task { @MainActor in self.updateDisplayLink() }
        }
    }

    @MainActor private func updateDisplayLink() {
        #if !os(macOS)
        lock.lock()
        let wanted = leases > 0
        lock.unlock()
        if wanted, displayLink == nil {
            let target = VideoDisplayGridTicker(grid: self)
            let link = CADisplayLink(target: target, selector: #selector(VideoDisplayGridTicker.tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLinkTarget = target
            displayLink = link
        } else if !wanted, let displayLink {
            displayLink.invalidate()
            self.displayLink = nil
            displayLinkTarget = nil
            clear()
        }
        #endif
    }
}

final class VideoDisplayGridLease: @unchecked Sendable {
    private let grid: VideoDisplayGrid

    fileprivate init(grid: VideoDisplayGrid) {
        self.grid = grid
    }

    deinit {
        grid.endLease()
    }
}

#if !os(macOS)
/// The display link's target: a plain object so the link never retains the grid's owner.
private final class VideoDisplayGridTicker: NSObject {
    private let grid: VideoDisplayGrid

    init(grid: VideoDisplayGrid) {
        self.grid = grid
    }

    @objc func tick(_ link: CADisplayLink) {
        grid.record(vsync: link.timestamp)
    }
}
#endif

/// Pacing for one video surface, shared between the thread that presents and
/// the main actor that configures it. A lock guards a handful of fields.
final class VideoPresentationPacing: @unchecked Sendable {
    private let lock = NSLock()
    private var pacer = VideoPresentationPacer()
    private var grid: VideoDisplayGrid?
    private var framePeriod: CFTimeInterval?
    private var enabled = false
    private var lastSubmitted: CFTimeInterval?
    private var extraLead: CFTimeInterval = 0
    private var reportedSlips = 0

    /// Upper bound for the lead learned from missed targets, as a share of the refresh.
    static let maximumExtraLeadShare = 0.4
    static let extraLeadStep: CFTimeInterval = 0.002

    func configure(grid: VideoDisplayGrid?, framePeriod: CFTimeInterval?, enabled: Bool) {
        lock.lock()
        if self.grid !== grid || self.framePeriod != framePeriod || self.enabled != enabled {
            pacer.reset()
        }
        self.grid = grid
        self.framePeriod = framePeriod
        self.enabled = enabled
        lock.unlock()
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    /// Slips since the last call, for reporting.
    func takeNewSlips() -> (new: Int, total: Int) {
        lock.lock()
        defer { lock.unlock() }
        let total = pacer.slips
        let new = total - reportedSlips
        reportedSlips = total
        return (new, total)
    }

    /// Slips on the item so far, without consuming them.
    func takeSlipTotal() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pacer.slips
    }

    /// Whether a target was set, for the Playback Info row.
    var isEngaged: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled && pacer.offset != nil
    }

    func reset() {
        lock.lock()
        pacer = VideoPresentationPacer()
        lastSubmitted = nil
        extraLead = 0
        reportedSlips = 0
        lock.unlock()
    }

    struct Presentation: Equatable, Sendable {
        /// The vsync the frame should reach the glass on.
        var target: CFTimeInterval
        var period: CFTimeInterval

        /// What to pass to `present(atTime:)` / `presentRenderbuffer(atTime:)`:
        /// a hair before the vsync, so "nearest" and "first at or after" agree.
        var presentTime: CFTimeInterval {
            target - min(0.002, period * 0.1)
        }
    }

    /// When to present a frame submitted at `submitted`, or nil to present as
    /// soon as possible (pacing off, no grid, 3:2 cadence).
    func presentation(submitted: CFTimeInterval, now: CFTimeInterval) -> Presentation? {
        lock.lock()
        defer { lock.unlock() }
        let previous = lastSubmitted
        lastSubmitted = submitted
        guard enabled, let framePeriod,
              let snapshot = grid?.snapshot(now: now),
              VideoPresentationCadence.isIntegralCadence(framePeriod: framePeriod, refreshPeriod: snapshot.period) else {
            pacer.reset()
            return nil
        }
        // Paused redisplays, seeks and dropped stretches are not drift.
        let continuous = previous.map { gap in
            let elapsed = submitted - gap
            return elapsed > framePeriod * 0.5 && elapsed < framePeriod * 1.5
        } ?? false
        let target = pacer.target(
            submitted: submitted,
            now: now,
            anchor: snapshot.anchor,
            period: snapshot.period,
            extraLead: extraLead,
            continuous: continuous
        )
        return Presentation(target: target, period: snapshot.period)
    }

    /// A paced frame reached the glass after its target: lead more next time.
    func noteMissedTarget(period: CFTimeInterval) {
        lock.lock()
        extraLead = min(extraLead + Self.extraLeadStep, period * Self.maximumExtraLeadShare)
        lock.unlock()
    }

    var currentExtraLead: CFTimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return extraLead
    }
}
