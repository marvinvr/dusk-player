import Foundation
import Testing
@testable import Dusk

@Suite("Player quality menu")
struct PlaybackQualityMenuTests {
    static func media(
        _ width: Int?, _ height: Int?, kbps: Int?, label: String? = nil
    ) -> MediaVersion {
        MediaVersion(
            id: "1", container: "mkv", videoCodec: "hevc", audioCodec: "aac", videoResolution: label,
            videoProfile: nil, audioProfile: nil, audioChannels: 2, width: width, height: height,
            bitrate: kbps, duration: nil, optimizedForStreaming: nil, parts: []
        )
    }

    private func titles(_ media: MediaVersion) -> [String] {
        PlaybackQualityMenu(media: media, selected: .original).options.map(\.title)
    }

    @Test func fourKListsEveryLowerResolutionOnce() {
        let menu = PlaybackQualityMenu(media: Self.media(3840, 2160, kbps: 60_000), selected: .original)
        #expect(menu.options.map(\.title) == ["4K", "1080p", "720p", "480p", "320p", "240p"])
        #expect(menu.options.map(\.subtitle) == ["Original", nil, nil, nil, nil, nil])
        #expect(menu.options.map(\.preset) == [
            .original, .p1080_8Mbps, .p720_3Mbps, .p480_1_5Mbps, .p320_720Kbps, .p240_320Kbps,
        ])
    }

    @Test(arguments: [
        (3840, 2160, 2160), (3840, 1600, 2160), (2560, 1440, 1440),
        (1920, 1080, 1080), (1920, 800, 1080), (1440, 1080, 1080), (1080, 1920, 1080),
        (1280, 720, 720), (1280, 534, 720), (720, 576, 576), (720, 480, 480), (640, 360, 360),
        (568, 320, 320), (426, 240, 240),
    ])
    func resolutionClassCountsWidthAndHeight(width: Int, height: Int, expected: Int) {
        #expect(Self.media(width, height, kbps: nil).resolutionHeight == expected)
    }

    @Test func fullHDAndHDStartBelowTheirOwnResolution() {
        #expect(titles(Self.media(1920, 1080, kbps: 20_000)) == ["1080p", "720p", "480p", "320p", "240p"])
        #expect(titles(Self.media(1920, 800, kbps: 10_000)) == ["1080p", "720p", "480p", "320p", "240p"])
        #expect(titles(Self.media(1280, 720, kbps: 4_000)) == ["720p", "480p", "320p", "240p"])
    }

    @Test func lowBitrateTakesASmallerPresetOrDropsTheRow() {
        // 720p falls back from 3 to 2 Mbps when the source is not above 3.
        #expect(PlaybackQualityPreset.basicPresets(for: Self.media(1920, 1080, kbps: 3_000))
            == [.original, .p720_2Mbps, .p480_1_5Mbps, .p320_720Kbps, .p240_320Kbps])
        #expect(titles(Self.media(1920, 1080, kbps: 1_200)) == ["1080p", "320p", "240p"])
        #expect(titles(Self.media(1920, 1080, kbps: 300)) == ["1080p"])
    }

    @Test func unknownResolutionIsTitledOriginal() {
        let menu = PlaybackQualityMenu(media: Self.media(nil, nil, kbps: nil), selected: .original)
        #expect(menu.options.first?.title == "Original")
        #expect(menu.options.first?.subtitle == nil)
        #expect(menu.options.map(\.title) == ["Original", "1080p", "720p", "480p", "320p", "240p"])
        // Without a frame size the server's label counts.
        #expect(titles(Self.media(nil, nil, kbps: nil, label: "4k")).first == "4K")
    }

    @Test func advancedSelectionMarksItsResolutionOrOpensAdvanced() {
        let fourK = Self.media(3840, 2160, kbps: 60_000)
        let marked = PlaybackQualityMenu(media: fourK, selected: .p720_4Mbps)
        #expect(marked.selectedOptionID == PlaybackQualityPreset.p720_3Mbps.id)
        #expect(!marked.opensAdvanced)
        #expect(marked.currentTitle == "720p • 4 Mbps")
        #expect(PlaybackQualityMenu(media: fourK, selected: .p720_3Mbps).currentTitle == "720p")
        #expect(PlaybackQualityMenu(media: fourK, selected: .original).currentTitle == "4K")

        // The source's own resolution and an upscale have no basic row.
        #expect(PlaybackQualityMenu(media: Self.media(1920, 1080, kbps: 20_000), selected: .p1080_12Mbps).opensAdvanced)
        #expect(PlaybackQualityMenu(media: Self.media(1280, 720, kbps: 4_000), selected: .p1080_8Mbps).opensAdvanced)
    }

    @Test func audioFallbackNeverUpscalesAndAlwaysFindsAPreset() {
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(3840, 2160, kbps: 60_000)) == .p1080_20Mbps)
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(1920, 800, kbps: 11_000)) == .p1080_10Mbps)
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(1920, 1080, kbps: 2_000)) == .p1080_8Mbps)
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(1280, 720, kbps: 1_000)) == .p720_2Mbps)
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(320, 180, kbps: 100)) == .p240_320Kbps)
        #expect(PlaybackQualityPreset.audioFallback(for: Self.media(nil, nil, kbps: 5_000)) == .p720_4Mbps)
    }
}

@Suite("Remembered player quality")
struct RememberedPlaybackQualityTests {
    private let chosenAt = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3_600
    private var fourK: MediaVersion { PlaybackQualityMenuTests.media(3840, 2160, kbps: 60_000) }

    private func start(_ media: MediaVersion, after hours: Double = 1) -> PlaybackQualityPreset? {
        RememberedPlaybackQuality(preset: .p720_3Mbps, chosenAt: chosenAt)
            .startingPreset(for: media, now: chosenAt.addingTimeInterval(hours * hour))
    }

    @Test func appliesFor24HoursFromTheChoice() {
        #expect(start(fourK, after: 0) == .p720_3Mbps)
        #expect(start(fourK, after: 23.9) == .p720_3Mbps)
        #expect(start(fourK, after: 24) == nil)
        // A clock set back does not extend it.
        #expect(start(fourK, after: -1) == nil)
    }

    @Test func convertsOnlyWhenItSavesEnoughBitrate() {
        #expect(start(PlaybackQualityMenuTests.media(1280, 720, kbps: 4_000)) == nil)
        #expect(start(PlaybackQualityMenuTests.media(1280, 720, kbps: 4_500)) == nil)
        #expect(start(PlaybackQualityMenuTests.media(1280, 720, kbps: 4_501)) == .p720_3Mbps)
        #expect(start(PlaybackQualityMenuTests.media(720, 480, kbps: 1_500)) == nil)
    }

    @Test func unknownBitrateComparesTheResolution() {
        #expect(start(PlaybackQualityMenuTests.media(1920, 800, kbps: nil)) == .p720_3Mbps)
        #expect(start(PlaybackQualityMenuTests.media(1280, 720, kbps: nil)) == nil)
        #expect(start(PlaybackQualityMenuTests.media(nil, nil, kbps: nil)) == nil)
    }

    @Test func originalForgetsTheChoice() throws {
        let suite = "RememberedPlaybackQualityTests"
        let store = RememberedPlaybackQualityStore(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { store.defaults.removePersistentDomain(forName: suite) }
        store.remember(.p720_3Mbps, now: chosenAt)
        #expect(store.quality == RememberedPlaybackQuality(preset: .p720_3Mbps, chosenAt: chosenAt))
        store.remember(.original)
        #expect(store.quality == nil)
    }
}
