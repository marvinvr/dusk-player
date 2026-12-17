import Foundation
import Testing
@testable import Dusk

/// J-08b: the converted-download profile and the HLS plan parsing behind
/// Jellyfin's segmented downloads (docs/jellyfin/04-architecture.md §15.2).
@Suite("Jellyfin converted downloads")
struct JellyfinConvertedDownloadsTests {
    private static let base = URL(string: "http://jellyfin.example:8096/jf/videos/980dffd6-dfa0-d8cf-d69e-5bd6b350e983/")!

    private static func knivesOut() throws -> JellyfinMediaSourceDTO {
        try #require(try JellyfinFixtures.decode(JellyfinItemDTO.self, "item-knives-out").mediaSources?.first)
    }

    // MARK: Profile

    @MainActor @Test func everyPresetIsOffered() {
        let downloads = JellyfinDownloads(server: JellyfinServerProvider(
            account: JellyfinAccountProvider(),
            seed: ServerSessionSeed(serverID: "99d23e4060434e129f9ae072bf97d30d", name: "Demo", version: nil, owned: true, sourceTitle: nil)
        ))
        #expect(downloads.qualities(for: MediaItemID(serverID: nil, itemID: "x")) == DownloadQuality.allCases)
        #expect(downloads.conversionKind == .segmentedStream)
    }

    /// The preset's bitrate is the video's (Plex's meaning); the server sets
    /// 384 kbit/s aside for stereo AAC out of `MaxStreamingBitrate`.
    @Test func presetRequestsH264AndStereoAACInFMP4() throws {
        let source = try Self.knivesOut()
        let request = try #require(JellyfinDownloadProfile.request(source: source, quality: .p720))

        #expect(request.maxStreamingBitrate == 4_384_000)
        #expect(request.enableDirectPlay == false)
        #expect(request.allowVideoStreamCopy == false)
        #expect(request.allowAudioStreamCopy == false)
        #expect(request.subtitleStreamIndex == -1)
        #expect(request.mediaSourceID == source.id)
        #expect(request.audioStreamIndex == JellyfinDownloadProfile.defaultAudio(of: source)?.index)

        let profile = try #require(request.deviceProfile)
        #expect(profile.maxStreamingBitrate == 4_384_000)
        #expect(profile.directPlayProfiles.isEmpty)
        let transcoding = try #require(profile.transcodingProfiles.first)
        #expect(transcoding.protocol == "hls")
        #expect(transcoding.container == "mp4")
        #expect(transcoding.videoCodec == "h264")
        #expect(transcoding.audioCodec == "aac")
        #expect(transcoding.maxAudioChannels == "2")
        #expect(transcoding.segmentLength == 12)

        let conditions = try #require(profile.codecProfiles.first?.conditions)
        #expect(conditions.contains { $0.property == "VideoRangeType" && $0.value == "SDR" })
        #expect(conditions.contains { $0.property == "Width" && $0.value == "1280" && $0.isRequired })
        #expect(conditions.contains { $0.property == "Height" && $0.value == "720" && $0.isRequired })
    }

    @Test func originalHasNoConversionRequest() throws {
        #expect(JellyfinDownloadProfile.request(source: try Self.knivesOut(), quality: .original) == nil)
    }

    // MARK: Playlists

    @Test func deviceIDIsReplaced() throws {
        let url = URL(string: "http://jellyfin.example:8096/jf/videos/x/master.m3u8?DeviceId=device-1&MediaSourceId=x&ApiKey=0123abcd")!
        let replaced = try #require(JellyfinDownloadProfile.replacingDeviceID(in: url, with: "device-1-download"))
        let items = URLComponents(url: replaced, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.filter { $0.name == "DeviceId" }.map(\.value) == ["device-1-download"])
        #expect(items.contains { $0.name == "ApiKey" && $0.value == "0123abcd" })
        #expect(replaced.path == url.path)
    }

    @Test func masterPlaylistGivesTheVariantAndItsSize() throws {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=4000000,AVERAGE-BANDWIDTH=4000000,VIDEO-RANGE=SDR,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1280x692,FRAME-RATE=23.976
        main.m3u8?DeviceId=device-1-download&PlaySessionId=abc123&ApiKey=0123abcd
        #EXT-X-IMAGE-STREAM-INF:BANDWIDTH=9871,RESOLUTION=320x132,CODECS="jpeg",URI="Trickplay/320/tiles.m3u8"
        """
        let masterURL = Self.base.appendingPathComponent("master.m3u8")
        let variant = try #require(JellyfinDownloadProfile.variant(masterPlaylist: master, masterURL: masterURL))
        #expect(variant.url.absoluteString.hasPrefix(Self.base.absoluteString + "main.m3u8?"))
        #expect(variant.width == 1280)
        #expect(variant.height == 692)
        #expect(JellyfinDownloadProfile.playSessionID(in: variant.url) == "abc123")
    }

    @Test func mediaPlaylistGivesInitAndEverySegment() throws {
        let media = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:31
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-MAP:URI="hls1/main/-1.mp4?ApiKey=0123abcd"
        #EXTINF:30.030000, nodesc
        hls1/main/0.mp4?ApiKey=0123abcd&runtimeTicks=0
        #EXTINF:30.030000, nodesc
        hls1/main/1.mp4?ApiKey=0123abcd&runtimeTicks=300300000
        #EXTINF:12.000000, nodesc
        hls1/main/2.mp4?ApiKey=0123abcd&runtimeTicks=600600000
        #EXT-X-ENDLIST
        """
        let playlistURL = Self.base.appendingPathComponent("main.m3u8")
        let plan = try #require(JellyfinDownloadProfile.segments(mediaPlaylist: media, playlistURL: playlistURL))
        #expect(plan.initSegment.absoluteString == Self.base.absoluteString + "hls1/main/-1.mp4?ApiKey=0123abcd")
        #expect(plan.segments.map(\.lastPathComponent) == ["0.mp4", "1.mp4", "2.mp4"])
        #expect(plan.segments.allSatisfy { $0.absoluteString.hasPrefix(Self.base.absoluteString + "hls1/main/") })
    }

    /// An MPEG-TS or live playlist cannot become one MP4.
    @Test func playlistsThatCannotBeJoinedAreRefused() {
        let url = Self.base.appendingPathComponent("main.m3u8")
        let ts = "#EXTM3U\n#EXTINF:3.0,\nhls1/main/0.ts\n#EXT-X-ENDLIST\n"
        let live = "#EXTM3U\n#EXT-X-MAP:URI=\"hls1/main/-1.mp4\"\n#EXTINF:3.0,\nhls1/main/0.mp4\n"
        let empty = "#EXTM3U\n#EXT-X-MAP:URI=\"hls1/main/-1.mp4\"\n#EXT-X-ENDLIST\n"
        #expect(JellyfinDownloadProfile.segments(mediaPlaylist: ts, playlistURL: url) == nil)
        #expect(JellyfinDownloadProfile.segments(mediaPlaylist: live, playlistURL: url) == nil)
        #expect(JellyfinDownloadProfile.segments(mediaPlaylist: empty, playlistURL: url) == nil)
    }

    // MARK: Identity and output

    /// Saved segments survive a new server session: the fingerprint never
    /// carries a session, token or URL.
    @Test func fingerprintIgnoresTheSession() {
        let a = JellyfinDownloadProfile.fingerprint(
            itemID: "980dffd6-dfa0-d8cf-d69e-5bd6b350e983", sourceID: "980dffd6dfa0d8cfd69e5bd6b350e983",
            quality: .p720, audioIndex: 1, segmentCount: 261
        )
        let b = JellyfinDownloadProfile.fingerprint(
            itemID: "980dffd6dfa0d8cfd69e5bd6b350e983", sourceID: "980dffd6-dfa0-d8cf-d69e-5bd6b350e983",
            quality: .p720, audioIndex: 1, segmentCount: 261
        )
        #expect(a == b)
        #expect(a != JellyfinDownloadProfile.fingerprint(
            itemID: "980dffd6dfa0d8cfd69e5bd6b350e983", sourceID: "980dffd6dfa0d8cfd69e5bd6b350e983",
            quality: .p720Low, audioIndex: 1, segmentCount: 261
        ))
    }

    @Test func convertedMediaDescribesTheJoinedFile() {
        let part = MediaPart(id: "src", key: "/Videos/src/stream", file: "/movies/k.mkv", size: 9_000_000_000,
                             container: "mkv", duration: 7_800_000, videoProfile: "main 10", audioProfile: nil,
                             accessible: true, exists: true, streams: [])
        let source = MediaVersion(id: "src", container: "mkv", videoCodec: "hevc", audioCodec: "eac3",
                                  videoResolution: "1080", videoProfile: "main 10", audioProfile: nil, audioChannels: 6,
                                  width: 1920, height: 1038, bitrate: 9000, duration: 7_800_000,
                                  optimizedForStreaming: nil, parts: [part])
        let variant = JellyfinDownloadProfile.Variant(url: Self.base, width: 1280, height: 692)
        let media = JellyfinDownloadProfile.convertedMedia(sourceMedia: source, quality: .p720, variant: variant)

        #expect(media.id == "src")
        #expect(media.container == "mp4")
        #expect(media.videoCodec == "h264")
        #expect(media.audioCodec == "aac")
        #expect(media.audioChannels == 2)
        #expect(media.width == 1280)
        #expect(media.height == 692)
        #expect(media.videoResolution == "720")
        #expect(media.bitrate == 4000)
        #expect(media.duration == 7_800_000)
        #expect(media.parts.count == 1)
        #expect(media.parts[0].id == "src")
        #expect(media.parts[0].container == "mp4")
        // Never an estimate: a size here would fail the finished file's check.
        #expect(media.parts[0].size == nil)
    }

    // MARK: Segment requests (#114)

    @Test func httpsAsksForOneSegmentAtATime() {
        func next(saved: Set<Int>, running: Set<Int> = [], busy: Bool = false) -> [Int] {
            SegmentedDownloadTransfers.segmentsToRequest(
                count: 4, running: running, queuesAhead: false, isServerBusy: busy, isSaved: saved.contains
            )
        }
        #expect(next(saved: []) == [-1])
        #expect(next(saved: [-1, 0]) == [1])
        #expect(next(saved: [-1, 0], running: [1]).isEmpty)
        // Another download on the same server has its turn.
        #expect(next(saved: [-1, 0], busy: true).isEmpty)
        // A failed or damaged segment comes before the ones after it.
        #expect(next(saved: [-1, 0, 2, 3]) == [1])
        #expect(next(saved: [-1, 0, 1, 2, 3]).isEmpty)
    }

    @Test func plainHTTPQueuesEveryMissingSegmentInOrder() {
        let next = SegmentedDownloadTransfers.segmentsToRequest(
            count: 4, running: [1], queuesAhead: true, isServerBusy: true, isSaved: { $0 == -1 }
        )
        #expect(next == [0, 2, 3])
    }
}
