import Foundation
import Testing
@testable import Dusk

/// A deterministic model of libvlc's presents against a panel's vsync grid.
/// libvlc hands a frame over exactly on its host-clock date (`T0 + n·F`); the
/// panel refreshes every `P = F·(1 + drift)`. Unpaced, a frame reaches the
/// glass on the first vsync at least `compositorLead` after it is ready,
/// and two frames on one vsync leave the earlier never shown. Paced, it reaches
/// the glass on its target when it is ready in time.
private struct PresentTimeline {
    var framePeriod: Double = 1001.0 / 24000
    var driftPPM: Double = 25
    /// Puts the unpaced present 15 ms clear of a vsync edge at the start.
    var vsyncOrigin: Double = -0.008
    var renderBase: Double = 0.004
    var renderJitter: Double = 0.002
    var compositorLead: Double = 0.003
    /// How late the render queue gets to a frame: 0.5 ms plus up to this.
    var nowJitter: Double = 0.0015

    var refreshPeriod: Double { framePeriod * (1 + driftPPM / 1_000_000) }

    struct Generator {
        var state: UInt64
        /// Uniform in -1...1.
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    private func vsync(onOrAfter time: Double) -> Double {
        vsyncOrigin + ((time - vsyncOrigin) / refreshPeriod).rounded(.up) * refreshPeriod
    }

    func run(frames count: Int, paced: Bool, seed: UInt64 = 7) -> (frames: [VideoPresentedFrame], slips: Int) {
        var generator = Generator(state: seed)
        var pacer = VideoPresentationPacer()
        var frames: [VideoPresentedFrame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let submitted = Double(index) * framePeriod
            let now = submitted + 0.0005 + nowJitter * abs(generator.next())
            let ready = now + renderBase + renderJitter * generator.next()
            var shown = vsync(onOrAfter: ready + compositorLead)
            var target: Double?
            if paced {
                let chosen = pacer.target(
                    submitted: submitted,
                    now: now,
                    anchor: vsyncOrigin,
                    period: refreshPeriod
                )
                target = chosen
                shown = ready + compositorLead <= chosen ? chosen : vsync(onOrAfter: ready + compositorLead)
            }
            if let last = frames.indices.last, let lastShown = frames[last].presented, shown <= lastShown {
                // The later present replaces the earlier one on that refresh.
                frames[last].presented = nil
                shown = max(shown, lastShown)
            }
            frames.append(VideoPresentedFrame(submitted: submitted, presented: shown, target: target))
        }
        return (frames, pacer.slips)
    }

    /// Start times (s) of the bad 6 s windows.
    func badWindows(_ frames: [VideoPresentedFrame]) -> [Double] {
        let perWindow = Int(VideoCadenceRecoveryMonitor.window / framePeriod)
        return stride(from: 0, to: frames.count - perWindow, by: perWindow).compactMap { start in
            let summary = VideoPresentationCadence.summarize(
                Array(frames[start..<(start + perWindow)]),
                refreshPeriod: refreshPeriod
            )
            return VideoCadenceRecoveryMonitor.isBad(summary) ? frames[start].submitted : nil
        }
    }
}

@Suite("Video presentation cadence")
struct VideoPresentationCadenceTests {
    // MARK: - The field symptom, modelled

    @Test("Unpaced presents turn bad after minutes, for minutes, then clear by themselves")
    func unpacedPresentsReproduceTheFieldPattern() {
        let timeline = PresentTimeline()
        let oneHour = Int(3600 / timeline.framePeriod)
        let bad = timeline.badWindows(timeline.run(frames: oneHour, paced: false).frames)

        #expect(!bad.isEmpty)
        guard let first = bad.first else { return }
        // Fine for the first ~8 minutes…
        #expect(first > 8 * 60)
        // …then it comes in stretches separated by long clean stretches: the
        // drift walks a whole refresh (~28 min at 25 ppm) between edges.
        var episodes: [(start: Double, end: Double)] = []
        for start in bad {
            if let last = episodes.last, start - last.end <= 30 {
                episodes[episodes.count - 1].end = start
            } else {
                episodes.append((start, start))
            }
        }
        #expect(episodes.count == 2)
        for episode in episodes {
            let minutes = (episode.end - episode.start + VideoCadenceRecoveryMonitor.window) / 60
            #expect(minutes >= 0.5 && minutes <= 6)
        }
        if episodes.count == 2 {
            #expect(episodes[1].start - episodes[0].start > 20 * 60)
        }
    }

    @Test("Paced presents stay on cadence across the same hour and slip once per walk")
    func pacedPresentsStayClean() {
        let timeline = PresentTimeline()
        let oneHour = Int(3600 / timeline.framePeriod)
        let run = timeline.run(frames: oneHour, paced: true)

        #expect(timeline.badWindows(run.frames).isEmpty)
        // The content runs faster than the panel here, so each slip drops the
        // one frame there is no refresh for; nothing else goes missing.
        #expect(run.frames.filter { $0.presented == nil }.count <= run.slips)
        // 25 ppm over an hour is 90 ms of drift: about two refreshes.
        #expect(run.slips >= 1 && run.slips <= 3)
    }

    @Test("With the panel faster than the clock, paced presents re-lock early instead of straddling")
    func pacedPresentsHoldWithNegativeDrift() {
        var timeline = PresentTimeline()
        timeline.driftPPM = -25
        let oneHour = Int(3600 / timeline.framePeriod)

        #expect(!timeline.badWindows(timeline.run(frames: oneHour, paced: false).frames).isEmpty)
        let paced = timeline.run(frames: oneHour, paced: true)
        #expect(timeline.badWindows(paced.frames).isEmpty)
        #expect(paced.slips >= 1 && paced.slips <= 3)
        // Re-locking early means no frame ever missed its slot.
        #expect(paced.frames.filter { $0.presented == nil }.count == 0)
    }

    static let drifts: [Double] = [25, -25]

    @Test("Paced presents hold at 1:1 on 60 Hz too", arguments: drifts)
    func pacedPresentsHoldAtSixty(drift: Double) {
        var timeline = PresentTimeline()
        timeline.framePeriod = 1 / 60.0
        timeline.driftPPM = drift
        timeline.renderJitter = 0.001
        let thirtyMinutes = Int(1800 / timeline.framePeriod)
        let paced = timeline.run(frames: thirtyMinutes, paced: true)
        #expect(timeline.badWindows(paced.frames).isEmpty)
        #expect(paced.slips <= 3)
    }

    @Test("Paced presents hold with the present sitting right on a vsync edge")
    func pacedPresentsHoldOnAnEdge() {
        var timeline = PresentTimeline()
        timeline.driftPPM = 0
        // Ready + lead lands on the edge on average, for every frame, forever.
        timeline.vsyncOrigin = timeline.renderBase + timeline.compositorLead + 0.0005 + timeline.nowJitter / 2
        let tenMinutes = Int(600 / timeline.framePeriod)

        #expect(!timeline.badWindows(timeline.run(frames: tenMinutes, paced: false).frames).isEmpty)
        let paced = timeline.run(frames: tenMinutes, paced: true)
        #expect(timeline.badWindows(paced.frames).isEmpty)
        #expect(paced.slips == 0)
    }

    // MARK: - Refresh grid

    private func ticks(rate: Double, count: Int = 96, skipEvery: Int = 0, origin: Double = 1_000) -> [Double] {
        var times: [Double] = []
        var refresh = 0
        while times.count < count {
            if skipEvery == 0 || refresh % skipEvery != skipEvery - 1 {
                times.append(origin + Double(refresh) / rate)
            }
            refresh += 1
        }
        return times
    }

    @Test("The refresh period comes out of display-link ticks, skipped ticks included", arguments: [
        23.976, 24, 25, 29.97, 50, 59.94, 60,
    ])
    func estimatesRefreshPeriod(rate: Double) throws {
        let period = try #require(VideoPresentationCadence.estimateRefreshPeriod(
            vsyncTimes: ticks(rate: rate, skipEvery: 7)
        ))
        #expect(abs(period - 1 / rate) < 1e-6)
    }

    @Test("Ticks that are not on any grid give no period")
    func noPeriodWithoutGrid() {
        var generator = PresentTimeline.Generator(state: 11)
        var time = 1_000.0
        var random: [Double] = []
        for _ in 0..<64 {
            time += 0.020 + 0.011 * generator.next()
            random.append(time)
        }
        #expect(VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: random) == nil)
        #expect(VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: [1, 1.04, 1.08]) == nil)
    }

    @Test("Ticks that drift off the grid (a starved display link) give no period")
    func noPeriodOffGrid() {
        var generator = PresentTimeline.Generator(state: 5)
        // 60 Hz on average, but each tick lands up to 3 ms off its vsync.
        let jittered = (0..<96).map { 1_000 + Double($0) / 60 + 0.003 * generator.next() }
        #expect(VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: jittered) == nil)
        // Sub-millisecond timestamp noise is still a grid.
        let noisy = (0..<96).map { 1_000 + Double($0) / 60 + 0.0002 * generator.next() }
        let period = VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: noisy)
        #expect(period.map { abs($0 - 1 / 60.0) < 2e-5 } == true)
    }

    @Test("24 Hz ticks with one stray tick on the 120 Hz grid are not read as 120 Hz")
    func strayTickIsNotAFasterGrid() {
        let film = 1001.0 / 24000
        var times = ticks(rate: 1 / film, count: 120)
        times.insert(times[50] + film / 5, at: 51)
        // Before: 119.88 Hz, which made 23.976 fps an integral 5:1 cadence.
        #expect(VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: times) == nil)
    }

    @Test("A history spanning a 60 → 23.976 Hz mode switch gives no period", arguments: [0.05, 0.0123, 0.031])
    func modeSwitchHistoryGivesNoPeriod(gap: Double) {
        let sixty = ticks(rate: 60, count: 60)
        let film = ticks(rate: 24000.0 / 1001, count: 60, origin: sixty[sixty.count - 1] + gap)
        #expect(VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: sixty + film) == nil)
        // Once the 60 Hz ticks have aged out, the new rate is found.
        let period = VideoPresentationCadence.estimateRefreshPeriod(vsyncTimes: film)
        #expect(period.map { abs($0 - 1001.0 / 24000) < 1e-6 } == true)
    }

    @Test("Pacing is off unless the default opts in")
    func pacingIsOptIn() throws {
        let suite = "VideoPresentationCadenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(VideoPresentationPacingMode.current(in: defaults) == .off)
        defaults.set("on", forKey: "videoPresentationPacing")
        #expect(VideoPresentationPacingMode.current(in: defaults) == .on)
        defaults.set("off", forKey: "videoPresentationPacing")
        #expect(VideoPresentationPacingMode.current(in: defaults) == .off)
    }

    @Test("Only a whole number of refreshes per frame is paced")
    func integralCadence() {
        let film = 1001.0 / 24000
        #expect(VideoPresentationCadence.isIntegralCadence(framePeriod: film, refreshPeriod: film))
        #expect(VideoPresentationCadence.isIntegralCadence(framePeriod: film, refreshPeriod: 1 / 24.0))
        #expect(VideoPresentationCadence.isIntegralCadence(framePeriod: film, refreshPeriod: film / 2))
        #expect(VideoPresentationCadence.isIntegralCadence(framePeriod: 1 / 30.0, refreshPeriod: 1 / 60.0))
        #expect(!VideoPresentationCadence.isIntegralCadence(framePeriod: film, refreshPeriod: 1 / 59.94))
        #expect(!VideoPresentationCadence.isIntegralCadence(framePeriod: 1 / 25.0, refreshPeriod: 1 / 60.0))
    }

    // MARK: - Summary

    @Test("Clean 3:2 on 60 Hz is not off cadence")
    func threeTwoIsClean() {
        let film = 1001.0 / 24000
        let refresh = 1 / 59.94
        let frames = (0..<144).map { index -> VideoPresentedFrame in
            let submitted = Double(index) * film
            let shown = (submitted / refresh).rounded(.up) * refresh + refresh
            return VideoPresentedFrame(submitted: submitted, presented: shown)
        }
        let summary = VideoPresentationCadence.summarize(frames, refreshPeriod: refresh)
        #expect(summary.badEvents == 0)
        #expect(!VideoCadenceRecoveryMonitor.isBad(summary))
    }

    /// (frame period, refresh period): 24 fps on 50 Hz, 50 on 60, 3:2.
    static let nonIntegralCadences: [[Double]] = [
        [1001.0 / 24000, 0.02], [0.02, 1.0 / 60], [1001.0 / 24000, 1.0 / 59.94],
    ]

    @Test("A non-integral cadence never triggers a re-seek", arguments: nonIntegralCadences)
    func nonIntegralCadenceNeverTriggers(cadence: [Double]) {
        let frame = cadence[0]
        let refresh = cadence[1]
        var monitor = VideoCadenceRecoveryMonitor()
        var submitted = 0.0
        var now = 0.0
        for _ in 0..<300 {
            var frames: [VideoPresentedFrame] = []
            for _ in 0..<Int(2 / frame) {
                let shown = (submitted / refresh).rounded(.up) * refresh + refresh
                frames.append(VideoPresentedFrame(submitted: submitted, presented: shown))
                submitted += frame
            }
            now += 2
            #expect(monitor.evaluate(newFrames: frames, now: now, eligible: true,
                                     refreshPeriod: refresh, isPacing: false) == nil)
        }
    }

    @Test("A present alternating between two refreshes reads as a straddle")
    func straddleSummary() {
        let film = 1001.0 / 24000
        let frames = (0..<144).map { index -> VideoPresentedFrame in
            let submitted = Double(index) * film
            let late = index % 3 == 0
            return VideoPresentedFrame(submitted: submitted, presented: submitted + 0.01 + (late ? film : 0))
        }
        let summary = VideoPresentationCadence.summarize(frames, refreshPeriod: film)
        #expect(summary.irregular > 40)
        #expect(summary.lateLatencyShare > 0.2 && summary.lateLatencyShare < 0.5)
        #expect(VideoCadenceRecoveryMonitor.isBad(summary))
    }

    // MARK: - Pacer

    @Test("The pacer keeps one vsync per frame through ±3 ms of submission jitter")
    func pacerHysteresis() {
        let period = 1001.0 / 24000
        var pacer = VideoPresentationPacer()
        var generator = PresentTimeline.Generator(state: 3)
        var targets: [Double] = []
        for index in 0..<2_000 {
            let submitted = Double(index) * period + 0.003 * generator.next()
            targets.append(pacer.target(submitted: submitted, now: submitted, anchor: 0.030, period: period))
        }
        let gaps = zip(targets, targets.dropFirst()).map { ($1 - $0) / period }
        #expect(gaps.allSatisfy { abs($0 - 1) < 1e-6 })
        #expect(pacer.slips == 0)
    }

    @Test("The pacer never targets a vsync it cannot make")
    func pacerRespectsBudget() {
        let period = 1 / 60.0
        var pacer = VideoPresentationPacer()
        for index in 0..<600 {
            let submitted = Double(index) * (1 / 30.0)
            let now = submitted + (index % 50 == 0 ? 0.03 : 0.001)
            let target = pacer.target(submitted: submitted, now: now, anchor: 0, period: period)
            #expect(target >= now + VideoPresentationPacer.renderBudget(period: period) - 1e-9)
            let refreshes = target / period
            #expect(abs(refreshes - refreshes.rounded()) < 1e-6)
        }
    }

    @Test("A frame the render queue is late for goes out late once and keeps the lock")
    func transientLatenessKeepsTheLock() {
        let period = 1 / 60.0
        let frame = 1 / 30.0
        var pacer = VideoPresentationPacer()
        var lockedPhase: Double?
        for index in 0..<1_800 {
            let submitted = Double(index) * frame
            // Every 40th frame the render queue only gets to it 20 ms later.
            let now = submitted + (index % 40 == 39 ? 0.020 : 0.0005)
            let target = pacer.target(submitted: submitted, now: now, anchor: 0.004, period: period)
            if index % 40 != 39 {
                let phase = (target - submitted).truncatingRemainder(dividingBy: frame)
                if let lockedPhase { #expect(abs(phase - lockedPhase) < 1e-6) } else { lockedPhase = phase }
            }
        }
        #expect(pacer.slips == 0)
    }

    @Test("A re-lock after a gap is not counted as drift")
    func relockIsNotASlip() {
        let period = 1001.0 / 24000
        var pacer = VideoPresentationPacer()
        for index in 0..<100 {
            let submitted = Double(index) * period
            _ = pacer.target(submitted: submitted, now: submitted, anchor: 0, period: period)
        }
        // A seek re-anchors libvlc's clock half a refresh away.
        let resumed = 200 * period + period / 2
        _ = pacer.target(submitted: resumed, now: resumed, anchor: 0, period: period, continuous: false)
        #expect(pacer.slips == 0)
    }

    // MARK: - Recovery monitor

    private struct MonitorFeed {
        var now: Double = 0
        var submitted: Double = 0
        let film = 1001.0 / 24000

        /// Two seconds of frames, `badEvery`th frame shown a refresh late.
        mutating func tick(badEvery: Int = 0) -> [VideoPresentedFrame] {
            var frames: [VideoPresentedFrame] = []
            let count = Int(2 / film)
            for index in 0..<count {
                let late = badEvery > 0 && index % badEvery == 0
                frames.append(VideoPresentedFrame(
                    submitted: submitted,
                    presented: submitted + 0.012 + (late ? film : 0)
                ))
                submitted += film
            }
            now += 2
            return frames
        }
    }

    @Test("A low-motion or clean picture never triggers, however long it plays")
    func cleanNeverTriggers() {
        var monitor = VideoCadenceRecoveryMonitor()
        var feed = MonitorFeed()
        for _ in 0..<900 {
            let frames = feed.tick()
            #expect(monitor.evaluate(newFrames: frames, now: feed.now, eligible: true,
                                     refreshPeriod: feed.film, isPacing: false) == nil)
        }
    }

    @Test("A bad picture triggers within one window after the settle, then cools down")
    func badTriggersFast() throws {
        var monitor = VideoCadenceRecoveryMonitor()
        var feed = MonitorFeed()
        for _ in 0..<10 {
            #expect(monitor.evaluate(newFrames: feed.tick(), now: feed.now, eligible: true,
                                     refreshPeriod: feed.film, isPacing: false) == nil)
        }
        let goneBadAt = feed.now
        var decision: VideoCadenceRecoveryMonitor.Decision?
        while decision == nil, feed.now - goneBadAt < 30 {
            decision = monitor.evaluate(newFrames: feed.tick(badEvery: 4), now: feed.now, eligible: true,
                                        refreshPeriod: feed.film, isPacing: false)
        }
        let first = try #require(decision)
        #expect(feed.now - goneBadAt <= VideoCadenceRecoveryMonitor.window + 4)
        #expect(!first.isRepeat)
        #expect(!first.wasPaced)

        // Still bad straight after: the re-seek restarts the settle, and the
        // cooldown holds the next one back.
        for _ in 0..<20 {
            #expect(monitor.evaluate(newFrames: feed.tick(badEvery: 4), now: feed.now, eligible: true,
                                     refreshPeriod: feed.film, isPacing: true) == nil)
        }
        var second: VideoCadenceRecoveryMonitor.Decision?
        while second == nil, feed.now - goneBadAt < 200 {
            second = monitor.evaluate(newFrames: feed.tick(badEvery: 4), now: feed.now, eligible: true,
                                      refreshPeriod: feed.film, isPacing: true)
        }
        #expect(second?.isRepeat == true)
        #expect(second?.wasPaced == true)
    }

    @Test("Pauses, seeks and rate changes restart the settle and never trigger")
    func ineligibleNeverTriggers() {
        var monitor = VideoCadenceRecoveryMonitor()
        var feed = MonitorFeed()
        for round in 0..<200 {
            // 12 s eligible, then a pause: never past the 15 s settle.
            let eligible = round % 8 != 7
            #expect(monitor.evaluate(newFrames: feed.tick(badEvery: 2), now: feed.now, eligible: eligible,
                                     refreshPeriod: feed.film, isPacing: false) == nil)
        }
    }

    @Test("A handful of hitches in a window is not a bad picture")
    func occasionalHitchesDoNotTrigger() {
        var monitor = VideoCadenceRecoveryMonitor()
        var feed = MonitorFeed()
        for _ in 0..<300 {
            #expect(monitor.evaluate(newFrames: feed.tick(badEvery: 40), now: feed.now, eligible: true,
                                     refreshPeriod: feed.film, isPacing: false) == nil)
        }
    }

    // MARK: - Report

    @Test("picture_cadence carries surface, refresh and cadence")
    func reportProperties() {
        var report = AnalyticsErrorReport(.pictureCadence, reason: .cadenceReseek, count: 37)
        report.surface = .metal
        report.refreshHz = AnalyticsErrorSanitizer.refreshHz(period: 1001.0 / 24000)
        report.cadence = .straddle
        report.includesPositionMinutes = true
        report.positionMinutes = AnalyticsErrorSanitizer.positionMinutes(1_234)
        let properties = report.properties
        #expect(string(properties["surface"]) == "metal")
        #expect(int(properties["refresh_hz"]) == 24)
        #expect(string(properties["cadence"]) == "straddle")
        #expect(string(properties["reason"]) == "cadence_reseek")
        #expect(AnalyticsErrorSanitizer.refreshHz(period: 1 / 59.94) == 60)
        #expect(AnalyticsErrorSanitizer.refreshHz(period: 1 / 37.0) == nil)
        #expect(AnalyticsErrorSanitizer.refreshHz(period: nil) == nil)
    }

    private func string(_ value: AnalyticsValue?) -> String? {
        guard case let .string(text)? = value else { return nil }
        return text
    }

    private func int(_ value: AnalyticsValue?) -> Int? {
        guard case let .int(number)? = value else { return nil }
        return number
    }
}
