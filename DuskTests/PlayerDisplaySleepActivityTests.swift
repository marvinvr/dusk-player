import Foundation
import Testing
@testable import Dusk

@Suite("Player display sleep activity")
@MainActor
struct PlayerDisplaySleepActivityTests {
    private final class Recorder {
        var begun: [NSObject] = []
        var ended: [ObjectIdentifier] = []

        @MainActor
        func makeActivity(isEnabled: Bool) -> PlayerDisplaySleepActivity {
            PlayerDisplaySleepActivity(
                isEnabled: isEnabled,
                begin: {
                    let token = NSObject()
                    self.begun.append(token)
                    return token
                },
                end: { self.ended.append(ObjectIdentifier($0)) }
            )
        }
    }

    @Test func holdsOneActivityAndEndsItOnce() {
        let recorder = Recorder()
        let activity = recorder.makeActivity(isEnabled: true)

        activity.update(preventsSleep: false)
        #expect(recorder.begun.isEmpty)

        activity.update(preventsSleep: true)
        activity.update(preventsSleep: true)
        #expect(recorder.begun.count == 1)
        #expect(recorder.ended.isEmpty)

        activity.update(preventsSleep: false)
        activity.update(preventsSleep: false)
        #expect(recorder.ended == recorder.begun.map { ObjectIdentifier($0) })
    }

    @Test func resumingAfterPauseHoldsANewActivity() {
        let recorder = Recorder()
        let activity = recorder.makeActivity(isEnabled: true)

        for _ in 0..<2 {
            activity.update(preventsSleep: true)
            activity.update(preventsSleep: false)
        }
        #expect(recorder.begun.count == 2)
        #expect(recorder.ended == recorder.begun.map { ObjectIdentifier($0) })
    }

    @Test func neverHoldsOutsideTheIPadAppOnMac() {
        let recorder = Recorder()
        let activity = recorder.makeActivity(isEnabled: false)

        activity.update(preventsSleep: true)
        activity.update(preventsSleep: false)
        #expect(recorder.begun.isEmpty)
        #expect(recorder.ended.isEmpty)
    }

    #if os(iOS)
    /// The flag that drives the activity in `PlayerView`.
    @Test func coordinatorReleasesOnPauseEndErrorAndClose() {
        let playback = PlaybackCoordinator(media: MediaService())
        for state: PlaybackState in [.paused, .stopped, .error, .idle] {
            playback.noteActivePlaybackState(.playing)
            #expect(playback.isIdleTimerSuppressed)
            playback.noteActivePlaybackState(state)
            #expect(!playback.isIdleTimerSuppressed)
        }

        playback.noteActivePlaybackState(.playing)
        playback.onPlayerDismissed()
        #expect(!playback.isIdleTimerSuppressed)
    }
    #endif
}
