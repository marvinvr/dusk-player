import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Dusk

/// 32-bit FLAC from the server (Tenet's DTS-HD MA 5.1 on Jellyfin 12.4):
/// AVFoundation cannot decode it, so the init segment is refused and the
/// remux rebuilt with E-AC-3 (`FLACStreamInfo`, `UnplayableRemuxAudio`).
@Suite("Undecodable lossless remux audio", .serialized)
@MainActor
struct UnplayableRemuxAudioTests {
    // MARK: FLAC STREAMINFO

    @Test func jellyfin32BitFLACInitIsRefused() throws {
        let data = try #require(Data(base64Encoded: UnplayableRemuxAudioFixtures.jellyfinFLAC32Init, options: .ignoreUnknownCharacters))
        #expect(FLACStreamInfo.bitsPerSample(inInitSegment: data) == 32)
        let refusal = try #require(FLACStreamInfo.unplayableAudio(inInitSegment: data))
        #expect(refusal.description.contains("32-bit FLAC"))
    }

    @Test func twentyFourBitFLACInitPlays() throws {
        let data = try #require(Data(base64Encoded: UnplayableRemuxAudioFixtures.ffmpegFLAC24Init, options: .ignoreUnknownCharacters))
        #expect(FLACStreamInfo.bitsPerSample(inInitSegment: data) == 24)
        #expect(FLACStreamInfo.unplayableAudio(inInitSegment: data) == nil)
        #expect(FLACStreamInfo.header(inInitSegment: data) == FLACStreamInfo.Header(
            sampleRate: 48_000, channels: 6, bitsPerSample: 24
        ))
    }

    @Test func eac3InitHasNoFLAC() throws {
        let data = try #require(Data(base64Encoded: UnplayableRemuxAudioFixtures.jellyfinEAC3Init, options: .ignoreUnknownCharacters))
        #expect(FLACStreamInfo.bitsPerSample(inInitSegment: data) == nil)
        #expect(FLACStreamInfo.unplayableAudio(inInitSegment: data) == nil)
    }

    @Test func truncatedFLACBoxIsIgnored() throws {
        var data = try #require(Data(base64Encoded: UnplayableRemuxAudioFixtures.jellyfinFLAC32Init, options: .ignoreUnknownCharacters))
        let tag = try #require(data.range(of: Data("dfLa".utf8)))
        data = data.prefix(tag.upperBound + 10)
        #expect(FLACStreamInfo.bitsPerSample(inInitSegment: data) == nil)
        #expect(FLACStreamInfo.bitsPerSample(inInitSegment: Data()) == nil)
    }

    // MARK: Expected audio (Delivered Audio fallback)

    @Test func expectedAudioFollowsTheDecisionThenTheSourceTrack() throws {
        let details = try JSONDecoder().decode(MediaDetails.self, from: Data("""
            {"ratingKey":"1","key":"/library/metadata/1","type":"movie","title":"HDR",
             "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","Part":[{"id":2,"key":"/clip.mkv","Stream":[
               {"id":3,"streamType":1,"codec":"hevc"},
               {"id":4,"streamType":2,"codec":"truehd","channels":8}
             ]}]}]}
            """.utf8))
        let part = try #require(details.media.first?.parts.first)
        let playback = PlaybackCoordinator(media: MediaService())
        playback.activeAudioStreamID = "4"

        // A lossless conversion keeps the source's channels.
        playback.remuxAudioConversion = RemuxAudioConversion(audioStreamID: "4", codec: "flac")
        let flac = playback.expectedAudioDelivery(decision: .spatialAudio, part: part)
        #expect(flac?.summary == "FLAC · 8ch (server decision)")
        // E-AC-3 says only what the decision said.
        playback.remuxAudioConversion = RemuxAudioConversion(audioStreamID: "4", codec: "eac3")
        #expect(playback.expectedAudioDelivery(decision: .spatialAudio, part: part)?.channels == nil)
        playback.remuxAudioConversion = RemuxAudioConversion(audioStreamID: "4", codec: "eac3", channels: 6)
        #expect(playback.expectedAudioDelivery(decision: .spatialAudio, part: part)?.summary == "E-AC-3 · 6ch (server decision)")

        playback.remuxAudioConversion = nil
        #expect(playback.expectedAudioDelivery(decision: .directPlay, part: part)?.summary == "TrueHD · 8ch (source track)")
        #expect(playback.expectedAudioDelivery(decision: .serverStream, part: part) == nil)
    }

    // MARK: Coordinator

    /// A failed remux of a lossless track that was playing as FLAC, against
    /// a Plex fake that answers FLAC whenever it is asked for it. SDR video by
    /// default: the simulator's display closes the HDR remux gate.
    private func failedFLACRemux(
        streams: String, activeAudioStreamID: String,
        host: String = "plex.invalid",
        videoFields: String = #""bitDepth":8,"colorTrc":"bt709""#
    ) throws -> (PlaybackCoordinator, RefusedAudioEngine) {
        FLACDecisionProtocol.reset()
        let service = MediaService(urlProtocolClasses: [FLACDecisionProtocol.self])
        let server = try JSONDecoder().decode(AccountServer.self, from: Data(#"{"name":"Test","clientIdentifier":"flac-server","connections":[]}"#.utf8))
        service.pool.adopt(server: server, baseURL: URL(string: "https://\(host)")!, token: "test", connection: nil)
        let playback = PlaybackCoordinator(media: service)
        let details = try JSONDecoder().decode(MediaDetails.self, from: Data("""
            {"ratingKey":"1","key":"/library/metadata/1","type":"movie","title":"HDR",
             "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","Part":[{"id":2,"key":"/clip.mkv","Stream":[
               {"id":3,"streamType":1,"codec":"hevc",\(videoFields)},
               \(streams)
             ]}]}]}
            """.utf8))
        let media = try #require(details.media.first)
        let engine = RefusedAudioEngine()
        engine.unplayableRemuxAudio = UnplayableRemuxAudio(description: "the server wrote 32-bit FLAC")
        playback.showPlayer = true
        playback.engine = engine
        playback.itemID = "1"
        playback.activeItemDetails = details
        playback.activePlaybackServerID = "flac-server"
        playback.activeAudioStreamID = activeAudioStreamID
        playback.activeTranscodeSessionID = "flac-remux"
        playback.remuxAudioConversion = RemuxAudioConversion(audioStreamID: activeAudioStreamID, codec: "flac")
        playback.playbackSource = PlaybackSource(url: URL(string: "https://plex.invalid/remux.m3u8")!, startPosition: 123, context: PlaybackAttemptContext(
            attemptID: UUID(), title: "HDR", itemID: "1", engine: .avPlayer,
            resolverReason: "HDR remux", mediaID: "1", partID: "2", sanitizedPlaybackURL: "https://plex.invalid/remux.m3u8"
        ))
        playback.debugInfo = PlaybackDebugInfo(
            title: "HDR", engine: .avPlayer, decision: .spatialAudio,
            media: media, part: media.parts[0], attemptID: UUID(),
            resolverReason: "HDR remux", sanitizedPlaybackURL: "https://plex.invalid/remux.m3u8"
        )
        return (playback, engine)
    }

    /// Tenet: DTS-HD MA 5.1 → 32-bit FLAC refused → ALAC (24-bit, lossless).
    @Test func refusedFLACOfAFiveOneSourceRebuildsWithALAC() async throws {
        let (playback, _) = try failedFLACRemux(
            streams: #"{"id":4,"streamType":2,"codec":"dca","profile":"ma","channels":6}"#,
            activeAudioStreamID: "4"
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        await playback.performDirectPlayServerStreamFallback()
        #expect(playback.isFLACRemuxAudioRefused)
        #expect(FLACDecisionProtocol.flacRequests == 0)
        #expect(FLACDecisionProtocol.alacRequests > 0)
        #expect(playback.remuxAudioConversion?.codec == "alac")
        #expect(playback.debugInfo?.engine == .avPlayer)
        #expect(playback.playbackSource?.startPosition == 123)
        #expect(playback.activeTranscodeSessionID != "flac-remux")
    }

    @Test func aFiveOneLosslessSiblingStaysAndGetsALAC() async throws {
        let (playback, _) = try failedFLACRemux(
            streams: #"""
                {"id":4,"streamType":2,"codec":"ac3","channels":2},
                {"id":5,"streamType":2,"codec":"truehd","channels":6}
                """#,
            activeAudioStreamID: "5"
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        playback.losslessSiblingReplacedAudioStreamID = "4"
        await playback.performDirectPlayServerStreamFallback()
        #expect(playback.activeAudioStreamID == "5")
        #expect(playback.remuxAudioConversion?.codec == "alac")
        #expect(FLACDecisionProtocol.flacRequests == 0)
    }

    /// 7.1 has no ALAC layout: E-AC-3.
    @Test func refusedFLACRebuildsTheRemuxWithEAC3() async throws {
        let (playback, _) = try failedFLACRemux(
            streams: #"{"id":4,"streamType":2,"codec":"truehd","channels":8}"#,
            activeAudioStreamID: "4"
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        await playback.performDirectPlayServerStreamFallback()
        #expect(playback.isFLACRemuxAudioRefused)
        #expect(FLACDecisionProtocol.flacRequests == 0)
        #expect(FLACDecisionProtocol.transcodeRequests > 0)
        #expect(FLACDecisionProtocol.alacRequests == 0)
        #expect(playback.remuxAudioConversion?.codec == "eac3")
        #expect(playback.debugInfo?.decision.isSpatialAudio == true)
        #expect(playback.debugInfo?.engine == .avPlayer)
        // The rebuild, not the HDR recovery ladder.
        #expect(playback.playbackSource?.hdrRemuxFallback == nil)
        #expect(playback.playbackSource?.startPosition == 123)
        #expect(playback.activeTranscodeSessionID != "flac-remux")
        #expect(playback.activeAudioStreamID == "4")
    }

    @Test func refusedLosslessSiblingGoesBackToTheLossyPick() async throws {
        let (playback, _) = try failedFLACRemux(
            streams: #"""
                {"id":4,"streamType":2,"codec":"ac3","channels":6},
                {"id":5,"streamType":2,"codec":"truehd","channels":8}
                """#,
            activeAudioStreamID: "5"
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        playback.losslessSiblingReplacedAudioStreamID = "4"
        await playback.performDirectPlayServerStreamFallback()
        #expect(playback.isFLACRemuxAudioRefused)
        #expect(playback.losslessSiblingReplacedAudioStreamID == nil)
        #expect(playback.activeAudioStreamID == "4")
        #expect(FLACDecisionProtocol.flacRequests == 0)
        // The pick plays as itself: an AC-3 copy remux (iOS spatial audio)
        // or direct play (tvOS, SDR); never the sibling, never FLAC.
        #expect(playback.activeTranscodeSessionID != "flac-remux")
        #expect(playback.remuxAudioConversion == nil)
    }

    /// No E-AC-3 remux either (the server refuses, or the SDR simulator
    /// display closes the HDR gate): the HDR rungs and direct play follow.
    @Test func aDeclinedRebuildContinuesDownTheLadder() async throws {
        let (playback, _) = try failedFLACRemux(
            streams: #"{"id":4,"streamType":2,"codec":"truehd","channels":8}"#,
            activeAudioStreamID: "4",
            host: "refuse.plex.invalid",
            videoFields: #""bitDepth":10,"colorTrc":"smpte2084""#
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        await playback.performDirectPlayServerStreamFallback()
        #expect(playback.isFLACRemuxAudioRefused)
        #expect(FLACDecisionProtocol.flacRequests == 0)
        #expect(playback.debugInfo?.decision.isDirectPlay == true)
        #expect(playback.debugInfo?.engine == .vlcKit)
    }

    @Test func anOrdinaryFailureStillWalksTheHDRLadder() async throws {
        let (playback, engine) = try failedFLACRemux(
            streams: #"{"id":4,"streamType":2,"codec":"truehd","channels":8}"#,
            activeAudioStreamID: "4",
            videoFields: #""bitDepth":10,"colorTrc":"smpte2084""#
        )
        defer { playback.engine?.stop(); playback.cancelDirectPlayFallbackWatch() }
        engine.unplayableRemuxAudio = nil
        await playback.performDirectPlayServerStreamFallback()
        #expect(!playback.isFLACRemuxAudioRefused)
        #expect(playback.playbackSource?.hdrRemuxFallback != nil)
    }

}

/// Real init segments (2-3 KB), shared with `DolbyVision7ProxyTests`.
enum UnplayableRemuxAudioFixtures {
    /// Jellyfin 12.4 HLS fMP4 remux of Tenet (HEVC DV 8.1 copy + DTS-HD MA
    /// 5.1 → FLAC): `dfLa` STREAMINFO 48 kHz, 6 ch, 32 bits per sample.
    static let jellyfinFLAC32Init = """
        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
        """

    /// ffmpeg 9 with `-bits_per_raw_sample 24` on the same source: 24-bit FLAC.
    static let ffmpegFLAC24Init = """
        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
        Mg==
        """

    /// Jellyfin 12.4, same request with `AudioCodec=eac3`.
    static let jellyfinEAC3Init = """
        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
        HWRhdGEAAAABAAAAAExhdmY2Mi4xMi4xMDM=
        """

    static func data(_ base64: String) -> Data {
        Data(base64Encoded: base64, options: .ignoreUnknownCharacters) ?? Data()
    }
}


/// Plex decisions: FLAC 8 ch when the profile asks for FLAC, else E-AC-3.
/// Counts the transcode decision requests and those asking for FLAC.
private final class FLACDecisionProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var flacRequests = 0
    nonisolated(unsafe) static var transcodeRequests = 0
    nonisolated(unsafe) static var alacRequests = 0
    static func reset() { flacRequests = 0; transcodeRequests = 0; alacRequests = 0 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let headers = (request.allHTTPHeaderFields ?? [:]).values.joined(separator: " ")
        let text = (url.absoluteString.removingPercentEncoding ?? url.absoluteString) + " " + headers
        let isDecision = url.path.contains("/transcode/")
        let asksFLAC = text.contains("audioCodec=flac")
        let asksALAC = text.contains("audioCodec=alac")
        let refused = url.host == "refuse.plex.invalid"
        if isDecision { Self.transcodeRequests += 1 }
        if isDecision, asksFLAC { Self.flacRequests += 1 }
        if isDecision, asksALAC { Self.alacRequests += 1 }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let convertsAudio = query.first { $0.name == "directStreamAudio" }?.value == "0"
        let audio = asksFLAC
            ? #"{"streamType":2,"codec":"flac","decision":"transcode","channels":8}"#
            : asksALAC
            ? #"{"streamType":2,"codec":"alac","decision":"transcode","channels":6}"#
            : #"{"streamType":2,"codec":"eac3","decision":"\#(convertsAudio ? "transcode" : "copy")","channels":6}"#
        let body = """
            {"MediaContainer":{"generalDecisionCode":\(refused ? 2000 : 1001),"Metadata":[{"Media":[{
            "container":"mp4","Part":[{"Stream":[
            {"streamType":1,"codec":"hevc","decision":"copy"},\(audio)
            ]}]}]}]}}
            """
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class RefusedAudioEngine: PlaybackEngine {
    var state: PlaybackState = .error
    var error: PlaybackError? { state == .error ? .unknown("This stream's audio cannot be played.") : nil }
    var unplayableRemuxAudio: UnplayableRemuxAudio?
    var currentTime: TimeInterval = 0
    let duration: TimeInterval = 0
    var isBuffering = false
    let videoEnhancementStatus = VideoEnhancementStatus.disabled
    var onPlaybackEnded: (@MainActor () -> Void)?
    let availableSubtitleTracks: [SubtitleTrack] = []
    let availableAudioTracks: [AudioTrack] = []
    let selectedSubtitleTrackID: Int? = nil
    let selectedAudioTrackID: Int? = nil
    var playbackCoordinator: AVPlaybackCoordinator { player.playbackCoordinator }
    private let player = AVPlayer()

    func load(source: PlaybackSource) {}
    func configureVideoEnhancement(_ request: VideoEnhancementRequest) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(to position: TimeInterval) {}
    func setPlaybackRate(_ rate: Float) {}
    func configureCoordinatedPlayback(itemIdentifier: String?) {}
    func recoverFromStall() {}
    func handleReturnToForeground() {}
    func selectSubtitleTrack(_ track: SubtitleTrack?) {}
    func selectAudioTrack(_ track: AudioTrack) {}
    func makePlayerView() -> AnyView { AnyView(EmptyView()) }
}
