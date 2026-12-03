import Foundation
import Testing
@testable import Dusk

@Suite("Profile picker after a while away")
struct ProfileReturnPolicyTests {
    private let leftAt = Date(timeIntervalSince1970: 1_000_000)

    @Test func asksFromTenMinutesOn() {
        #expect(!wasAway(for: 0))
        #expect(!wasAway(for: 599))
        #expect(wasAway(for: 600))
        #expect(wasAway(for: 8 * 3600))
    }

    @Test func aLaunchIsNotAReturn() {
        #expect(!ProfileReturnPolicy.wasAwayLongEnough(since: nil, now: leftAt))
    }

    @Test func asksOnlyWhenLaunchWould() {
        #expect(decision() == .ask)
        #expect(decision(asksAtLaunch: false) == .skip)
    }

    @Test func neverInterruptsPlaybackOrDownloads() {
        #expect(decision(isPlaying: true, isPlayerOpen: true) == .skip)
        #expect(decision(isDownloading: true) == .skip)
    }

    @Test func waitsForAPausedPlayerAndForTheNetwork() {
        #expect(decision(isPlayerOpen: true) == .wait)
        #expect(decision(needsNetwork: true) == .wait)
    }

    private func wasAway(for seconds: TimeInterval) -> Bool {
        ProfileReturnPolicy.wasAwayLongEnough(since: leftAt, now: leftAt.addingTimeInterval(seconds))
    }

    private func decision(
        asksAtLaunch: Bool = true,
        isDownloading: Bool = false,
        isPlaying: Bool = false,
        isPlayerOpen: Bool = false,
        needsNetwork: Bool = false
    ) -> ProfileReturnPolicy.Decision {
        ProfileReturnPolicy.decision(
            asksAtLaunch: asksAtLaunch,
            isDownloading: isDownloading,
            isPlaying: isPlaying,
            isPlayerOpen: isPlayerOpen,
            needsNetwork: needsNetwork
        )
    }
}
