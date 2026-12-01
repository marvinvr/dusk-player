import Foundation
import Testing
@testable import Dusk

@Suite("VLCKit stutter transcode fallback")
struct VLCStutterTranscodeFallbackTests {
    private typealias Fallback = VLCStutterTranscodeFallback
    private typealias Watchdog = VLCVideoDegradationWatchdog

    private func input(
        interlaced: Bool = false,
        spent: Bool = false,
        symptom: Watchdog.Symptom? = nil,
        thermal: ProcessInfo.ThermalState = .nominal,
        eligible: Bool = true
    ) -> Fallback.Input {
        Fallback.Input(
            interlaced: interlaced, hardwareRecoverySpent: spent, symptom: symptom,
            thermalState: thermal, eligible: eligible
        )
    }

    // MARK: Interlaced

    @Test("Interlaced video asks for the transcode at the first real stutter, once")
    func interlacedStutterAsksOnce() {
        var fallback = Fallback()
        #expect(fallback.evaluate(input(interlaced: true)) == nil)
        #expect(fallback.evaluate(input(interlaced: true, symptom: .lateFrames(dropped: 120))) == .interlacedStutter)
        #expect(fallback.request == .interlacedStutter)
        // A declined transcode must not be asked for again on this item.
        #expect(fallback.evaluate(input(interlaced: true, symptom: .lateFrames(dropped: 200))) == nil)
        #expect(fallback.evaluate(input(interlaced: true, symptom: .frozenPicture)) == nil)
    }

    @Test("A frozen picture counts as a stutter for interlaced video")
    func interlacedFrozenPicture() {
        var fallback = Fallback()
        #expect(fallback.evaluate(input(interlaced: true, symptom: .frozenPicture)) == .interlacedStutter)
    }

    @Test("Interlaced video that plays smoothly never leaves direct play")
    func smoothInterlacedStays() {
        var fallback = Fallback()
        for _ in 0..<1500 {
            #expect(fallback.evaluate(input(interlaced: true, thermal: .fair)) == nil)
        }
        #expect(fallback.request == nil)
    }

    @Test("The hardware decoder recovery never reopens for interlaced video")
    func interlacedSkipsHardwareReopen() {
        #expect(!Fallback.allowsHardwareDecoderReopen(interlaced: true))
        #expect(Fallback.allowsHardwareDecoderReopen(interlaced: false))

        var recovery = VLCHardwareDecoderRecovery()
        recovery.reset(failureBaseline: 0)
        _ = recovery.evaluate(bridgeFailures: 0, displayed: 100, position: 88, eligible: true, allowsReopen: false)
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 150, position: 90, eligible: true, allowsReopen: false) == .failed)
        #expect(recovery.pendingReopenPosition == nil)
        #expect(recovery.failures == 1)
        for second in stride(from: 92.0, through: 200, by: 2) {
            #expect(recovery.evaluate(
                bridgeFailures: 1, displayed: Int(second) * 30, position: second, eligible: true, allowsReopen: false
            ) == nil)
        }
        #expect(recovery.recoveries == 0)
    }

    @Test("A reopen scheduled before libvlc found the video interlaced is dropped")
    func interlaceFoundAfterFailureCancelsReopen() {
        var recovery = VLCHardwareDecoderRecovery()
        recovery.reset(failureBaseline: 0)
        _ = recovery.evaluate(bridgeFailures: 0, displayed: 100, position: 88, eligible: true)
        // MKV: VideoToolbox reports bad data first, "Detected interlaced video" follows.
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 150, position: 90, eligible: true) == .failed)
        #expect(recovery.pendingReopenPosition != nil)
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 200, position: 92, eligible: true, allowsReopen: false) == nil)
        #expect(recovery.pendingReopenPosition == nil)
        #expect(recovery.evaluate(bridgeFailures: 1, displayed: 900, position: 120, eligible: true, allowsReopen: false) == nil)
        #expect(recovery.recoveries == 0)
    }

    // MARK: Heat

    @Test("Interlaced video heating the device up to serious asks for the transcode")
    func interlacedThermalRise() {
        var fallback = Fallback()
        #expect(fallback.evaluate(input(interlaced: true, thermal: .fair)) == nil)
        for _ in 1..<Fallback.thermalSamples {
            #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == nil)
        }
        #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == .interlacedThermal)
    }

    @Test("A device that was already hot when the item started does not count as a rise")
    func alreadyHotDeviceIsNotARise() {
        var fallback = Fallback()
        for _ in 0..<50 {
            #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == nil)
        }
        // It cooled down and heated up again during the item: that is a rise.
        #expect(fallback.evaluate(input(interlaced: true, thermal: .fair)) == nil)
        for _ in 1..<Fallback.thermalSamples {
            #expect(fallback.evaluate(input(interlaced: true, thermal: .critical)) == nil)
        }
        #expect(fallback.evaluate(input(interlaced: true, thermal: .critical)) == .interlacedThermal)
    }

    @Test("A short heat spike, or heat while paused or seeking, does not count")
    func heatNeedsSteadySamples() {
        var fallback = Fallback()
        _ = fallback.evaluate(input(interlaced: true, thermal: .nominal))
        #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == nil)
        #expect(fallback.evaluate(input(interlaced: true, thermal: .fair)) == nil)
        #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == nil)
        for _ in 0..<20 {
            #expect(fallback.evaluate(input(interlaced: true, thermal: .serious, eligible: false)) == nil)
        }
        #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == nil)
        #expect(fallback.evaluate(input(interlaced: true, thermal: .serious)) == .interlacedThermal)
    }

    @Test("Heat alone never moves progressive video")
    func progressiveIgnoresHeat() {
        var fallback = Fallback()
        _ = fallback.evaluate(input(thermal: .nominal))
        for _ in 0..<50 {
            #expect(fallback.evaluate(input(spent: true, thermal: .critical)) == nil)
        }
    }

    // MARK: Progressive

    @Test("Progressive video keeps the re-seek and the reopens until they are spent")
    func progressiveWaitsForSpentRecovery() {
        var fallback = Fallback()
        #expect(fallback.evaluate(input(symptom: .lateFrames(dropped: 300))) == nil)
        #expect(fallback.evaluate(input(symptom: .frozenPicture)) == nil)
        #expect(fallback.request == nil)
        #expect(fallback.evaluate(input(spent: true)) == nil)
        #expect(fallback.evaluate(input(spent: true, symptom: .lateFrames(dropped: 300))) == .stutterAfterDecoderRecovery)
        #expect(fallback.evaluate(input(spent: true, symptom: .lateFrames(dropped: 300))) == nil)
    }

    @Test("Two reopens spend the hardware decoder recovery")
    func recoveryIsSpentAfterItsReopens() {
        var recovery = VLCHardwareDecoderRecovery()
        recovery.reset(failureBaseline: 0)
        var failures = 0
        var position = 100.0
        for round in 1...VLCHardwareDecoderRecovery.maximumRecoveries {
            _ = recovery.evaluate(bridgeFailures: failures, displayed: 100, position: position, eligible: true)
            failures += 1
            #expect(recovery.evaluate(bridgeFailures: failures, displayed: 150, position: position + 2, eligible: true) == .failed)
            #expect(!recovery.isSpent)
            position += 2 + VLCHardwareDecoderRecovery.margin
            #expect(recovery.evaluate(bridgeFailures: failures, displayed: 600, position: position, eligible: true) == .reopen)
            #expect(recovery.isSpent == (round == VLCHardwareDecoderRecovery.maximumRecoveries))
            recovery.inputReopened(failureBaseline: failures)
            position += 60
        }
    }

    // MARK: Scope

    private func part(_ video: String) throws -> MediaPart {
        MediaPart(plex: try JSONDecoder().decode(PlexMediaPartDTO.self, from: Data("""
        {"id":1,"key":"/fixture.mkv","Stream":[{"id":1,"streamType":1,"codec":"h264",\(video)}]}
        """.utf8)))
    }

    @Test("Only an online SDR direct play with the setting on may leave for the transcode")
    func contextScope() throws {
        let interlaced = try part(#""scanType":"interlaced""#)
        let progressive = try part(#""scanType":"progressive""#)
        let make = StutterTranscodeContext.make
        #expect(make(true, .directPlay, interlaced) == StutterTranscodeContext(isInterlaced: true))
        #expect(make(true, .directPlay, progressive) == StutterTranscodeContext(isInterlaced: false))
        #expect(make(false, .directPlay, interlaced) == nil)
        for decision in [PlaybackDecision.localDownload, .serverStream, .spatialAudio, .liveTV, .airPlay] {
            #expect(make(true, decision, interlaced) == nil)
        }
    }

    @Test("HDR and Dolby Vision never get the H.264 SDR transcode")
    func hdrIsNeverTranscoded() throws {
        let make = StutterTranscodeContext.make
        for video in [
            #""colorTrc":"smpte2084","bitDepth":10"#,
            #""colorTrc":"arib-std-b67","bitDepth":10"#,
            #""DOVIPresent":true,"DOVIProfile":8,"bitDepth":10"#,
            #""DOVIProfile":5"#,
            #""scanType":"interlaced","colorTrc":"smpte2084""#,
        ] {
            #expect(make(true, .directPlay, try part(video)) == nil)
        }
    }

    // MARK: Seeks, start-up, buffering

    @Test("Nothing is asked for while playback is not steady, whatever the sample says")
    func ineligibleSamplesNeverAsk() {
        var fallback = Fallback()
        _ = fallback.evaluate(input(thermal: .nominal))
        for _ in 0..<50 {
            #expect(fallback.evaluate(
                input(interlaced: true, spent: true, symptom: .lateFrames(dropped: 500), thermal: .critical, eligible: false)
            ) == nil)
        }
        #expect(fallback.request == nil)
    }

    /// The stutter signal is the watchdog's symptom, so its own guards are
    /// what keeps start-up, seeks and network refills from triggering.
    @Test("Lost frames during start-up, after a seek and while the network starves give no symptom")
    func watchdogGuardsFeedTheDecision() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        func sample(_ second: Double, position: Double, displayed: Int, lost: Int) -> Watchdog.Sample {
            Watchdog.Sample(
                date: start.addingTimeInterval(second), position: position,
                displayed: displayed, lost: lost, rendererDropped: 0
            )
        }

        // Start-up: half the frames lost, but inside the settle time.
        var fallback = Fallback()
        var watchdog = Watchdog()
        for step in 0...6 {
            let second = Double(step) * 2
            let symptom = watchdog.evaluate(
                sample(second, position: second, displayed: step * 30, lost: step * 30), eligible: true
            )
            #expect(fallback.evaluate(input(interlaced: true, symptom: symptom)) == nil)
        }

        // A seek: the engine reports ineligible samples, which restart the window.
        fallback = Fallback()
        watchdog = Watchdog()
        for step in 0...30 {
            let second = Double(step) * 2
            let seeking = step % 6 == 5
            let symptom = watchdog.evaluate(
                sample(second, position: second, displayed: step * 30, lost: step * 30), eligible: !seeking
            )
            #expect(fallback.evaluate(input(interlaced: true, symptom: symptom, eligible: !seeking)) == nil)
        }

        // Network starving: frames are lost but the clock does not keep pace.
        fallback = Fallback()
        watchdog = Watchdog()
        for step in 0...40 {
            let second = Double(step) * 2
            let symptom = watchdog.evaluate(
                sample(second, position: second * 0.5, displayed: step * 30, lost: step * 30), eligible: true
            )
            #expect(fallback.evaluate(input(interlaced: true, symptom: symptom)) == nil)
        }

        // The real thing: steady playback, the clock keeps pace, half the frames are lost.
        fallback = Fallback()
        watchdog = Watchdog()
        var asked: Fallback.Reason?
        for step in 0...20 where asked == nil {
            let second = Double(step) * 2
            let symptom = watchdog.evaluate(
                sample(second, position: second, displayed: step * 30, lost: step * 30), eligible: true
            )
            asked = fallback.evaluate(input(interlaced: true, symptom: symptom))
        }
        #expect(asked == .interlacedStutter)
    }
}
