import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Dusk

/// The position the play bar shows while the engine is still on its way to a
/// resume point or a seek target (`PlaybackPositionHold`): never the old time,
/// never 0:00, no step back when the seek lands.
@MainActor
struct PlaybackPositionHoldTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // MARK: - The hold itself

    @Test func withoutAHoldTheEnginePositionIsShown() {
        var hold = PlaybackPositionHold()
        #expect(hold.position(engine: 42, isSettling: false, now: start) == 42)
        #expect(hold.target == nil)
    }

    @Test func staleEngineClockDoesNotPullTheBarBackDuringASeek() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)

        // AVPlayer's observer and libvlc both keep reporting the old clock
        // while the seek is in flight.
        #expect(hold.position(engine: 306.7, isSettling: false, now: at(0.1)) == 321.5)
        #expect(hold.position(engine: 307.1, isSettling: false, now: at(0.5)) == 321.5)
        // Landed past the target: the bar follows the engine from here.
        #expect(hold.position(engine: 321.9, isSettling: false, now: at(0.8)) == 321.9)
        #expect(hold.target == nil)
        #expect(hold.position(engine: 322.4, isSettling: false, now: at(1.3)) == 322.4)
    }

    @Test func engineEchoingTheTargetDoesNotReleaseTheHold() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)

        // Both engines publish the target themselves; the old clock can
        // still follow that echo.
        #expect(hold.position(engine: 321.5, isSettling: false, now: at(0.1)) == 321.5)
        #expect(hold.target == 321.5)
        #expect(hold.position(engine: 307.0, isSettling: false, now: at(0.4)) == 321.5)
        #expect(hold.position(engine: 321.5, isSettling: false, now: at(0.6)) == 321.5)
        #expect(hold.position(engine: 321.8, isSettling: false, now: at(0.9)) == 321.8)
    }

    @Test func landingAKeyframeShortWaitsOnTheTargetInsteadOfSteppingBack() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)

        // A skip lands on the keyframe before the target (AVPlayer, ±2 s).
        #expect(hold.position(engine: 320.0, isSettling: false, now: at(0.3)) == 321.5)
        #expect(hold.position(engine: 320.9, isSettling: false, now: at(1.2)) == 321.5)
        #expect(hold.position(engine: 321.6, isSettling: false, now: at(1.9)) == 321.6)
        #expect(hold.target == nil)
    }

    @Test func backwardSkipNeverShowsThePreSkipTime() {
        var hold = PlaybackPositionHold()
        hold.hold(357.3, origin: 372.3, now: start)

        #expect(hold.position(engine: 372.5, isSettling: false, now: at(0.2)) == 357.3)
        #expect(hold.position(engine: 356.0, isSettling: false, now: at(0.4)) == 357.3)
        #expect(hold.position(engine: 357.4, isSettling: false, now: at(1.8)) == 357.4)
    }

    @Test func repeatedSkipsNeverFlickerBackToAnEarlierPosition() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)
        #expect(hold.position(engine: 306.8, isSettling: false, now: at(0.25)) == 321.5)

        // Second skip before the first landed: the engine may still be on the
        // original clock, or have landed the first skip.
        hold.hold(336.5, origin: 321.5, now: at(0.5))
        #expect(hold.position(engine: 307.2, isSettling: false, now: at(0.6)) == 336.5)
        #expect(hold.position(engine: 321.7, isSettling: false, now: at(0.9)) == 336.5)

        hold.hold(351.5, origin: 336.5, now: at(1.0))
        #expect(hold.position(engine: 322.0, isSettling: false, now: at(1.2)) == 351.5)
        #expect(hold.position(engine: 336.6, isSettling: false, now: at(1.4)) == 351.5)
        #expect(hold.position(engine: 352.0, isSettling: false, now: at(1.7)) == 352.0)
        #expect(hold.target == nil)
    }

    @Test func resumePointIsHeldWhileTheItemOpensAtZero() {
        var hold = PlaybackPositionHold()
        hold.hold(300, origin: 0, now: start)

        // The engine echoes the resume point, then reports the opening
        // item's own clock before the resume seek lands.
        #expect(hold.position(engine: 300, isSettling: true, now: at(0.2)) == 300)
        #expect(hold.position(engine: 0, isSettling: true, now: at(3)) == 300)
        #expect(hold.position(engine: 0.4, isSettling: false, now: at(3.5)) == 300)
        #expect(hold.position(engine: 300, isSettling: false, now: at(3.8)) == 300)
        #expect(hold.position(engine: 300.3, isSettling: false, now: at(4.1)) == 300.3)
        #expect(hold.target == nil)
    }

    @Test func runningEngineThatNeverReachesTheTargetIsShownAfterTheStaleLimit() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)

        #expect(hold.position(engine: 306.7, isSettling: false, now: at(0.2)) == 321.5)
        #expect(hold.position(engine: 308.0, isSettling: false, now: at(1.5)) == 321.5)
        let late = 0.2 + PlaybackPositionHold.staleLimit + 0.1
        #expect(hold.position(engine: 308.9, isSettling: false, now: at(late)) == 308.9)
        #expect(hold.target == nil)
    }

    @Test func bufferingEngineKeepsTheTargetUntilTheSettlingLimit() {
        var hold = PlaybackPositionHold()
        hold.hold(900, origin: 306.5, now: start)

        // A far seek refilling over a slow link outlasts the stale limit.
        #expect(hold.position(engine: 306.5, isSettling: true, now: at(0.2)) == 900)
        #expect(hold.position(engine: 306.5, isSettling: true, now: at(8)) == 900)
        let late = 0.2 + PlaybackPositionHold.settlingLimit + 0.1
        #expect(hold.position(engine: 306.5, isSettling: true, now: at(late)) == 306.5)
    }

    @Test func staleLimitCountsFromTheFirstDivergingSampleNotFromTheSeek() {
        var hold = PlaybackPositionHold()
        hold.hold(300, origin: 0, now: start)

        // A load that echoes the resume point for a long time must not use
        // up the allowance for the stale clock that follows it.
        #expect(hold.position(engine: 300, isSettling: true, now: at(30)) == 300)
        #expect(hold.position(engine: 0.2, isSettling: false, now: at(30.2)) == 300)
        #expect(hold.position(engine: 1.0, isSettling: false, now: at(31.5)) == 300)
        #expect(hold.position(engine: 300.2, isSettling: false, now: at(31.8)) == 300.2)
    }

    @Test func seekFromElsewhereReleasesTheHoldAtOnce() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)

        // Neither the old clock nor the target: the system remote or
        // SharePlay moved the engine.
        #expect(hold.position(engine: 900, isSettling: false, now: at(0.3)) == 900)
        #expect(hold.target == nil)
    }

    @Test func holdLeftArmedByAPausedSkipStillFollowsASeekFromElsewhere() {
        var hold = PlaybackPositionHold()
        hold.hold(321.5, origin: 306.5, now: start)
        // Paused: the engine only ever echoes the target.
        #expect(hold.position(engine: 321.5, isSettling: false, now: at(0.3)) == 321.5)
        #expect(hold.position(engine: 321.5, isSettling: false, now: at(60)) == 321.5)

        // A minute on, the system remote moves the engine 30 s ahead.
        #expect(hold.position(engine: 351.5, isSettling: false, now: at(60.2)) == 351.5)
        #expect(hold.target == nil)
    }

    @Test func afterLandingShortAnyOtherPositionIsFollowedAtOnce() {
        var hold = PlaybackPositionHold()
        hold.hold(357.3, origin: 372.3, now: start)
        #expect(hold.position(engine: 356.0, isSettling: false, now: at(0.4)) == 357.3)

        // The old clock is gone once the seek has landed: a position back
        // where it was is a new seek, not a stale report.
        #expect(hold.position(engine: 372.0, isSettling: false, now: at(0.8)) == 372.0)
        #expect(hold.target == nil)
    }

    @Test func nonFiniteEnginePositionKeepsTheTarget() {
        var hold = PlaybackPositionHold()
        hold.hold(60, origin: 30, now: start)
        #expect(hold.position(engine: .nan, isSettling: true, now: at(0.1)) == 60)
        #expect(hold.target == 60)
    }

    // MARK: - Wired into the view model

    @Test func seekShowsTheTargetBeforeTheNextSync() {
        let engine = PositionEngine(currentTime: 306.5)
        let viewModel = PlayerViewModel(engine: engine)
        viewModel.sync()
        defer { viewModel.cleanup() }
        #expect(viewModel.displayPosition == 306.5)

        // The tvOS bar drops its skip preview the moment the seek is issued.
        viewModel.seek(to: 321.5, revealControls: false, precise: false)
        #expect(viewModel.displayPosition == 321.5)
        #expect(engine.seeks == [321.5])

        // The engine has not moved yet.
        engine.currentTime = 306.8
        viewModel.sync()
        #expect(viewModel.displayPosition == 321.5)
        #expect(viewModel.enginePosition == 306.8)

        engine.currentTime = 322.0
        viewModel.sync()
        #expect(viewModel.displayPosition == 322.0)
    }

    @Test func repeatedSkipsCountFromTheShownTarget() {
        let engine = PositionEngine(currentTime: 306.5)
        let viewModel = PlayerViewModel(engine: engine)
        viewModel.sync()
        defer { viewModel.cleanup() }

        viewModel.seek(by: 15)
        engine.currentTime = 306.9
        viewModel.sync()
        viewModel.seek(by: 15)
        #expect(engine.seeks == [321.5, 336.5])
        #expect(viewModel.displayPosition == 336.5)

        engine.currentTime = 307.1
        viewModel.sync()
        #expect(viewModel.displayPosition == 336.5)
    }

    @Test func scrubCommitShowsTheChosenPosition() {
        let engine = PositionEngine(currentTime: 100)
        let viewModel = PlayerViewModel(engine: engine)
        viewModel.sync()
        defer { viewModel.cleanup() }

        viewModel.beginScrub()
        viewModel.updateScrub(to: 400)
        viewModel.commitScrub(shouldPlay: false)
        #expect(viewModel.displayPosition == 400)

        engine.currentTime = 100.3
        viewModel.sync()
        #expect(viewModel.displayPosition == 400)
    }

    @Test func freshPlayerShowsTheResumePointAndServerDurationWhileLoading() {
        let engine = PositionEngine(currentTime: 0, duration: 0, state: .idle)
        let viewModel = PlayerViewModel(engine: engine)
        defer { viewModel.cleanup() }
        viewModel.primeTimeline(for: Self.source(startPosition: 300, expectedDuration: 1_200))

        #expect(viewModel.displayPosition == 300)
        #expect(viewModel.displayDuration == 1_200)
        #expect(viewModel.timelineProgress == 0.25)
        // Display only: the engine's duration is still unknown.
        #expect(viewModel.duration == 0)

        // The engine opens the item at 0 before the resume seek lands.
        engine.state = .loading
        viewModel.sync()
        #expect(viewModel.displayPosition == 300)
        #expect(!viewModel.hasStartedPlayback)

        engine.state = .playing
        engine.duration = 1_199
        engine.currentTime = 300.4
        viewModel.sync()
        #expect(viewModel.displayPosition == 300.4)
        #expect(viewModel.displayDuration == 1_199)
    }

    @Test func resumePointOutlastsAnEngineThatHasNotBeenAskedToLoad() {
        let engine = PositionEngine(currentTime: 0, duration: 0, state: .idle)
        let viewModel = PlayerViewModel(engine: engine)
        defer { viewModel.cleanup() }
        viewModel.primeTimeline(for: Self.source(startPosition: 300, expectedDuration: 1_200))

        // Sync ticks before the load neither show 0:00 nor count the primed
        // position as playback having started.
        viewModel.sync()
        viewModel.sync()
        #expect(viewModel.displayPosition == 300)
        #expect(viewModel.positionHold.target == 300)
        #expect(!viewModel.hasStartedPlayback)
    }

    @Test func playerOverALiveEngineStartsOnItsPosition() {
        // Returning from Picture in Picture: a new model over a playing engine.
        let engine = PositionEngine(currentTime: 512, duration: 1_200, state: .playing)
        let viewModel = PlayerViewModel(engine: engine)
        defer { viewModel.cleanup() }
        viewModel.primeTimeline(for: Self.source(startPosition: 300, expectedDuration: 1_200))

        #expect(viewModel.displayPosition == 512)
        #expect(viewModel.positionHold.target == nil)
    }

    private static func source(startPosition: TimeInterval?, expectedDuration: TimeInterval?) -> PlaybackSource {
        var source = PlaybackSource(
            url: URL(string: "https://example.invalid/video.mp4")!,
            startPosition: startPosition,
            context: PlaybackAttemptContext(
                attemptID: UUID(), title: "Clip", itemID: "1", engine: .avPlayer,
                resolverReason: "test", mediaID: "1", partID: "2",
                sanitizedPlaybackURL: "https://example.invalid/video.mp4"
            )
        )
        source.expectedDuration = expectedDuration
        return source
    }
}

@MainActor
private final class PositionEngine: PlaybackEngine {
    var state: PlaybackState
    var currentTime: TimeInterval
    var duration: TimeInterval
    let isBuffering = false
    let error: PlaybackError? = nil
    let videoEnhancementStatus = VideoEnhancementStatus.disabled
    var onPlaybackEnded: (@MainActor () -> Void)?
    let availableSubtitleTracks: [SubtitleTrack] = []
    let availableAudioTracks: [AudioTrack] = []
    let selectedSubtitleTrackID: Int? = nil
    let selectedAudioTrackID: Int? = nil
    var seeks: [TimeInterval] = []
    private let player = AVPlayer()
    var playbackCoordinator: AVPlaybackCoordinator { player.playbackCoordinator }

    init(currentTime: TimeInterval, duration: TimeInterval = 1_200, state: PlaybackState = .playing) {
        self.currentTime = currentTime
        self.duration = duration
        self.state = state
    }

    func load(source: PlaybackSource) {}
    func configureVideoEnhancement(_ request: VideoEnhancementRequest) {}
    func play() {}
    func pause() {}
    func stop() {}
    /// Records the request without moving the clock: the seek is "in flight"
    /// until a test moves `currentTime`.
    func seek(to position: TimeInterval) { seeks.append(position) }
    func setPlaybackRate(_ rate: Float) {}
    func configureCoordinatedPlayback(itemIdentifier: String?) {}
    func recoverFromStall() {}
    func handleReturnToForeground() {}
    func selectSubtitleTrack(_ track: SubtitleTrack?) {}
    func selectAudioTrack(_ track: AudioTrack) {}
    func makePlayerView() -> AnyView { AnyView(EmptyView()) }
}
