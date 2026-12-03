import AVFoundation
import Foundation
import Testing
@testable import Dusk

@Suite("AirPlay receiver classification")
struct AirPlayReceiverClassifierTests {
    private let homePod = AirPlayReceiverClassifier.Port(uid: "a", name: "HomePod")
    private let appleTV = AirPlayReceiverClassifier.Port(uid: "b", name: "Apple TV")

    private func classified(_ port: AirPlayReceiverClassifier.Port, isExternal: Bool) -> AirPlayReceiverClassifier {
        var classifier = AirPlayReceiverClassifier()
        classifier.routeChanged(to: port)
        classifier.observe(isExternal: isExternal, at: 0)
        classifier.observe(isExternal: isExternal, at: 10)
        return classifier
    }

    @Test func localOutputIsNeverAReceiver() {
        var classifier = AirPlayReceiverClassifier()
        classifier.observe(isExternal: true, at: 0)
        classifier.observe(isExternal: true, at: 10)
        #expect(classifier.receiver == .none)
    }

    @Test func anAirPlayPortAloneIsNotVideo() {
        var classifier = AirPlayReceiverClassifier()
        classifier.routeChanged(to: homePod)
        #expect(classifier.receiver == .undetermined)
    }

    @Test func aPlayerThatStaysLocalMeansAudioOnly() {
        var classifier = AirPlayReceiverClassifier()
        classifier.routeChanged(to: homePod)
        classifier.observe(isExternal: false, at: 0)
        classifier.observe(isExternal: false, at: 4.9)
        #expect(classifier.receiver == .undetermined)
        classifier.observe(isExternal: false, at: 5)
        #expect(classifier.receiver == .audioOnly)
    }

    @Test func aPlayerThatGoesExternalMeansVideo() {
        var classifier = AirPlayReceiverClassifier()
        classifier.routeChanged(to: appleTV)
        classifier.observe(isExternal: true, at: 0)
        #expect(classifier.receiver == .undetermined)
        classifier.observe(isExternal: true, at: 1)
        #expect(classifier.receiver == .video)
    }

    @Test func aSlowReceiverStillBecomesVideo() {
        var classifier = classified(appleTV, isExternal: false)
        #expect(classifier.receiver == .audioOnly)
        classifier.observe(isExternal: true, at: 12)
        classifier.observe(isExternal: true, at: 13)
        #expect(classifier.receiver == .video)
    }

    @Test func videoHoldsThroughTheHandoff() {
        var classifier = classified(appleTV, isExternal: true)
        classifier.observe(isExternal: nil, at: 20)
        classifier.observe(isExternal: false, at: 30)
        classifier.observe(isExternal: false, at: 32)
        classifier.routeChanged(to: appleTV)
        #expect(classifier.receiver == .video)
    }

    @Test func movingFromAppleTVToHomePodStartsOver() {
        var classifier = classified(appleTV, isExternal: true)
        classifier.routeChanged(to: homePod)
        #expect(classifier.receiver == .undetermined)
        // The player still reports the old receiver for a moment.
        classifier.observe(isExternal: true, at: 20)
        classifier.observe(isExternal: false, at: 20.5)
        classifier.observe(isExternal: false, at: 26)
        #expect(classifier.receiver == .audioOnly)
    }

    @Test func disconnectingClearsTheReceiver() {
        var classifier = classified(appleTV, isExternal: true)
        classifier.routeChanged(to: nil)
        #expect(classifier.receiver == .none)
    }

    @Test func theProbeClipCanGoToAReceiver() async throws {
        let url = try #require(Bundle.main.url(forResource: "AirPlayProbe", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let (isPlayable, isCompatible, duration) = try await asset.load(
            .isPlayable, .isCompatibleWithAirPlayVideo, .duration
        )
        #expect(isPlayable)
        #expect(isCompatible)
        #expect(duration.seconds > 29)
    }
}
