import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Dusk

/// #92: the Up Next poster looped on some episodes. As it came up the engine
/// landed a second or two before the credits on its own, the poster was
/// dismissed, playback crossed the marker again and raised it again — forever.
@Suite("Up Next credits latch")
@MainActor
struct UpNextCreditsLatchTests {
    private static let credits = Marker(id: "7", type: "credits", startTimeOffset: 70_000, endTimeOffset: 120_000)

    @Test func engineSlipBeforeTheCreditsNeverDismissesOrReraisesThePoster() {
        let harness = Harness(markers: [Self.credits])
        defer { harness.viewModel.cleanup() }

        harness.at(69.5)
        #expect(harness.events.isEmpty)

        // The loop from the report: cross the marker, the engine snaps back to
        // the keyframe before it, plays across it again — over and over.
        for _ in 0..<8 {
            harness.at(70.25)
            harness.at(68.5)
            harness.at(69.75)
        }
        harness.at(71)

        #expect(harness.events == ["7"])
        #expect(harness.engine.seekTargets.isEmpty)
    }

    @Test func reloadReadingNoDurationKeepsThePoster() {
        let harness = Harness(markers: [Self.credits])
        defer { harness.viewModel.cleanup() }

        harness.at(72)
        harness.engine.duration = 0
        harness.at(0)
        harness.engine.duration = 120
        harness.at(70.5)

        #expect(harness.events == ["7"])
    }

    @Test func viewerSeekingBackOutOfTheCreditsStillDismisses() {
        let harness = Harness(markers: [Self.credits])
        defer { harness.viewModel.cleanup() }

        harness.at(72)
        // A short skip back, well inside the slip tolerance, still counts:
        // the viewer asked for it.
        harness.viewModel.seek(to: 67, revealControls: false)
        harness.viewModel.sync()
        #expect(harness.events == ["7", nil])

        // Playing into the credits again raises it once more. The engine
        // plays on from where the seek landed: a position that jumped
        // straight back near the pre-seek one would read as the seek still
        // being in flight (`PlaybackPositionHold`).
        harness.at(67.5)
        harness.at(70.5)
        harness.at(71)
        #expect(harness.events == ["7", nil, "7"])
    }

    @Test func systemSeekFarBeforeTheCreditsDismisses() {
        let harness = Harness(markers: [Self.credits])
        defer { harness.viewModel.cleanup() }

        harness.at(72)
        // A remote command seeks the engine directly, not through the player.
        harness.at(30)
        #expect(harness.events == ["7", nil])
    }

    @Test func estimatedCreditsHoldThroughASlipToo() {
        let harness = Harness(markers: [])
        defer { harness.viewModel.cleanup() }

        // 120 s: estimated credits start 45 s before the end, at 75 s.
        harness.at(75.5)
        harness.at(73.5)
        harness.at(75.5)
        #expect(harness.events == [Marker.estimatedCreditsID])
    }
}

@MainActor
private final class Harness {
    let engine = LatchPlaybackEngine()
    let viewModel: PlayerViewModel
    private(set) var events: [String?] = []

    init(markers: [Marker]) {
        viewModel = PlayerViewModel(engine: engine, markers: markers)
        viewModel.upNextPosterHandler = { [weak self] marker in
            self?.events.append(marker?.id)
        }
    }

    func at(_ position: TimeInterval) {
        engine.currentTime = position
        viewModel.sync()
    }
}

@MainActor
private final class LatchPlaybackEngine: PlaybackEngine {
    let state: PlaybackState = .playing
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 120
    private(set) var seekTargets: [TimeInterval] = []
    let isBuffering = false
    let error: PlaybackError? = nil
    let videoEnhancementStatus = VideoEnhancementStatus.disabled
    var onPlaybackEnded: (@MainActor () -> Void)?
    let availableSubtitleTracks: [SubtitleTrack] = []
    let availableAudioTracks: [AudioTrack] = []
    let selectedSubtitleTrackID: Int? = nil
    let selectedAudioTrackID: Int? = nil
    private let player = AVPlayer()

    var playbackCoordinator: AVPlaybackCoordinator { player.playbackCoordinator }

    func load(source: PlaybackSource) {}
    func configureVideoEnhancement(_ request: VideoEnhancementRequest) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(to position: TimeInterval) {
        seekTargets.append(position)
        currentTime = position
    }
    func setPlaybackRate(_ rate: Float) {}
    func configureCoordinatedPlayback(itemIdentifier: String?) {}
    func recoverFromStall() {}
    func handleReturnToForeground() {}
    func selectSubtitleTrack(_ track: SubtitleTrack?) {}
    func selectAudioTrack(_ track: AudioTrack) {}
    func makePlayerView() -> AnyView { AnyView(EmptyView()) }
}
