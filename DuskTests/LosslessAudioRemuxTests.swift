import Foundation
import Testing
@testable import Dusk

/// Lossless audio on the HDR remux: a TrueHD/MLP or DTS-HD MA track asks the
/// server for FLAC (the decoded PCM, bit for bit) before today's E-AC-3.
/// Measured 2026-11-30 on jellyfin-demo 12.4 and plex-demo PMS 1.43.5
/// (docs/playback.md → "Lossless audio on the HDR remux").
@MainActor
@Suite("Lossless audio remux (FLAC before E-AC-3)")
struct LosslessAudioRemuxTests {
    // MARK: Which sources ask for FLAC

    @Test("TrueHD, MLP, DTS-HD MA and DTS:X are lossless; DTS core, HRA, E-AC-3 are not")
    func losslessSources() throws {
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "truehd")))
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "mlp")))
        // Plex: `dca` + profile, or `dca-ma` in the media summary.
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "dca", profile: "ma")))
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "dca", profile: "x")))
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "dca-ma")))
        // Jellyfin: `dts` + its display profile.
        #expect(StreamResolver.isLosslessAudio(try audio(codec: "dts", profile: "DTS-HD MA")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "dca", profile: "dts")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "dca", profile: "hra")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "dts", profile: "DTS-HD HRA")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "dts", profile: "DTS Express")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "dca")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "eac3", profile: "Dolby Digital Plus + Dolby Atmos")))
        #expect(!StreamResolver.isLosslessAudio(try audio(codec: "flac")))
    }

    @Test("the Jellyfin mapper's DTS-HD MA + DTS:X stream counts as lossless")
    func jellyfinDTSHDMA() throws {
        let item = try JellyfinFixtures.decode(JellyfinItemDTO.self, "item-dts-hd-ma-dts-x-gravity-demo-2020")
        let details = JellyfinItemMapper.mapDetails(item, serverID: "feedfacefeedfacefeedfacefeedface")
        let stream = try #require(details.media.first?.parts.first?.streams.first { $0.kind == .audio })
        #expect(StreamResolver.isLosslessAudio(stream))
    }

    // MARK: Track choice

    @Test("Dune: TrueHD 7.1 is tried as FLAC before the AC-3 5.1 startup pick")
    func losslessSiblingBeatsLossyPick() throws {
        let part = try media(audio: """
            { "id": 2, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "eng", "default": true, "displayTitle": "English (TrueHD 7.1 Atmos)" },
            { "id": 3, "streamType": 2, "codec": "ac3", "channels": 6, "languageCode": "eng", "displayTitle": "English (AC3 5.1)" }
            """).parts[0]
        let pick = PlayerViewModel.preferredRemuxAudioStream(inPart: part, preferredLanguage: nil)
        #expect(pick?.id == "3")
        #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: pick, inPart: part)?.id == "2")
    }

    @Test("DTS-HD MA beside AC-3 and E-AC-3 picks is tried as FLAC")
    func dtsHDMASibling() throws {
        for lossy in ["ac3", "eac3"] {
            let part = try media(audio: """
                { "id": 2, "streamType": 2, "codec": "dca", "profile": "ma", "channels": 8, "languageCode": "eng", "displayTitle": "English (DTS-HD MA 7.1)" },
                { "id": 3, "streamType": 2, "codec": "\(lossy)", "channels": 6, "languageCode": "eng", "default": true, "displayTitle": "English (5.1)" }
                """).parts[0]
            let pick = try #require(part.streams.first { $0.id == "3" })
            #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: pick, inPart: part)?.id == "2")
        }
    }

    @Test("an E-AC-3 Atmos pick keeps Atmos: no lossless try")
    func atmosPickStays() throws {
        let part = try media(audio: """
            { "id": 2, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "eng", "default": true, "displayTitle": "English (TrueHD 7.1 Atmos)" },
            { "id": 3, "streamType": 2, "codec": "eac3", "channels": 8, "languageCode": "eng", "profile": "dolby digital plus + dolby atmos", "displayTitle": "English (EAC3 7.1 Atmos)" }
            """).parts[0]
        let pick = PlayerViewModel.preferredRemuxAudioStream(inPart: part, preferredLanguage: nil)
        #expect(pick?.id == "3")
        #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: pick, inPart: part) == nil)
    }

    @Test("no lossless try for a lossless pick, another language, fewer channels, commentary or lossy DTS")
    func noLosslessTry() throws {
        let truehdOnly = try media(audio: """
            { "id": 2, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "eng", "default": true }
            """).parts[0]
        let truehdPick = PlayerViewModel.preferredRemuxAudioStream(inPart: truehdOnly, preferredLanguage: nil)
        #expect(truehdPick?.id == "2")
        #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: truehdPick, inPart: truehdOnly) == nil)

        let cases: [String] = [
            // German TrueHD beside the English pick.
            #"{ "id": 2, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "ger", "displayTitle": "Deutsch (TrueHD 7.1)" }"#,
            // Lossless stereo beside a 5.1 pick.
            #"{ "id": 2, "streamType": 2, "codec": "truehd", "channels": 2, "languageCode": "eng", "displayTitle": "English (TrueHD Stereo)" }"#,
            // Commentary.
            #"{ "id": 2, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "eng", "displayTitle": "Director's Commentary (TrueHD 7.1)" }"#,
            // Lossy DTS core.
            #"{ "id": 2, "streamType": 2, "codec": "dca", "profile": "dts", "channels": 6, "languageCode": "eng", "displayTitle": "English (DTS 5.1)" }"#,
        ]
        for other in cases {
            let part = try media(audio: """
                \(other),
                { "id": 3, "streamType": 2, "codec": "ac3", "channels": 6, "languageCode": "eng", "default": true, "displayTitle": "English (AC3 5.1)" }
                """).parts[0]
            let pick = try #require(part.streams.first { $0.id == "3" })
            #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: pick, inPart: part) == nil)
        }
    }

    @Test("the richest lossless sibling wins")
    func richestLosslessSibling() throws {
        let part = try media(audio: """
            { "id": 2, "streamType": 2, "codec": "dca", "profile": "ma", "channels": 6, "languageCode": "eng", "displayTitle": "English (DTS-HD MA 5.1)" },
            { "id": 3, "streamType": 2, "codec": "truehd", "channels": 8, "languageCode": "eng", "displayTitle": "English (TrueHD 7.1)" },
            { "id": 4, "streamType": 2, "codec": "ac3", "channels": 6, "languageCode": "eng", "default": true, "displayTitle": "English (AC3 5.1)" }
            """).parts[0]
        let pick = try #require(part.streams.first { $0.id == "4" })
        #expect(PlayerViewModel.losslessRemuxAudioAlternative(to: pick, inPart: part)?.id == "3")
    }

    @Test("Plex's 5.1 FLAC from a 7.1 DTS-HD MA sibling is refused, so the lossy pick plays")
    func plexDTSDownmixRefused() {
        let decision = StreamDecisions(
            container: "mp4", video: PlexTranscodeDecisionDTO.track("copy"), videoCodec: "hevc",
            audio: PlexTranscodeDecisionDTO.track("transcode"), audioCodec: "flac", audioChannels: 6
        )
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 8, target: .losslessFLAC))
    }

    // MARK: Acceptance

    @Test("FLAC is accepted only as FLAC with every source channel")
    func flacAcceptance() {
        let track = PlexTranscodeDecisionDTO.track
        var decision = StreamDecisions(
            container: "mp4", video: track("copy"), videoCodec: "hevc",
            audio: track("transcode"), audioCodec: "flac", audioChannels: 8
        )
        #expect(decision.isConvertedAudioRemux(sourceChannels: 8, target: .losslessFLAC))
        // The E-AC-3 request never takes a FLAC answer, nor the reverse.
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 8))
        decision.audioCodec = "eac3"
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 8, target: .losslessFLAC))
        #expect(decision.isConvertedAudioRemux(sourceChannels: 8))

        // Measured on Plex: 6 channels from a 7.1 TrueHD request meant the
        // part's selected AC-3 sibling had been converted instead.
        decision.audioCodec = "flac"
        decision.audioChannels = 6
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 8, target: .losslessFLAC))
        #expect(decision.isConvertedAudioRemux(sourceChannels: 6, target: .losslessFLAC))
        decision.audio = track("copy")
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 6, target: .losslessFLAC))
        decision.audio = track("transcode")
        decision.container = "mpegts"
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 6, target: .losslessFLAC))
        decision.container = "mp4"
        decision.video = track("transcode")
        #expect(!decision.isConvertedAudioRemux(sourceChannels: 6, target: .losslessFLAC))
    }

    // MARK: Plex request

    @Test("the Plex FLAC request offers only FLAC, up to 8 channels, video copied")
    func plexFLACRequest() {
        let items = MediaService().transcodeQueryItems(
            itemID: "1", mediaIndex: 0, sourcePath: nil,
            intent: .convertedAudioRemux(target: .losslessFLAC),
            sessionIdentifier: "session", transcodeSessionID: "transcode",
            audioStreamID: "2", subtitleStreamID: nil, token: nil
        )
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["directStream"] == "1")
        #expect(query["directStreamAudio"] == "0")
        #expect(query["audioStreamID"] == "2")
        let profile = query["X-Plex-Client-Profile-Extra"] ?? ""
        #expect(profile.contains("container=mp4&videoCodec=hevc,h264&audioCodec=flac)"))
        #expect(profile.contains("add-transcode-target-audio-codec(type=videoProfile&context=streaming&protocol=hls&audioCodec=flac)"))
        #expect(profile.contains("scopeName=flac&type=upperBound&name=audio.channels&value=8"))
        #expect(!profile.contains("eac3"))
        #expect(!profile.contains("audioCodec=ac3"))
        #expect(!profile.contains("container=mpegts"))
    }

    @Test("the E-AC-3 fallback request is unchanged")
    func plexEAC3RequestUnchanged() {
        let items = MediaService().transcodeQueryItems(
            itemID: "1", mediaIndex: 0, sourcePath: nil,
            intent: .convertedAudioRemux(target: .surroundEAC3),
            sessionIdentifier: "session", transcodeSessionID: "transcode",
            audioStreamID: "2", subtitleStreamID: nil, token: nil
        )
        let profile = items.first { $0.name == "X-Plex-Client-Profile-Extra" }?.value ?? ""
        #expect(profile.contains("audioCodec=eac3)"))
        #expect(profile.contains("scopeName=eac3&type=upperBound&name=audio.channels&value=8"))
        #expect(!profile.contains("flac"))
    }

    // MARK: Jellyfin request and prediction

    @Test("Jellyfin: FLAC transcoding profile, and the answer predicts FLAC 7.1 with the video copied")
    func jellyfinFLAC() throws {
        let answer = try JellyfinFixtures.decode(JellyfinPlaybackInfoResponseDTO.self, "playback-info-dune-converted-dv7")
        let dune = try #require(answer.mediaSources.first)
        let tracks = JellyfinStreamProfile.Tracks(
            audio: dune.streams.first { $0.index == 1 }, subtitle: nil, subtitleDelivery: .inManifest
        )
        let request = JellyfinStreamProfile.request(
            intent: .convertedAudioRemux(target: .losslessFLAC), source: dune, tracks: tracks,
            dolbyVision: .profile7Conversion, av1HardwareDecode: false
        )
        #expect(request.deviceProfile?.transcodingProfiles.first?.audioCodec == "flac")
        #expect(request.deviceProfile?.transcodingProfiles.first?.maxAudioChannels == "8")
        #expect(request.deviceProfile?.transcodingProfiles.first?.container == "mp4")
        #expect(request.allowVideoStreamCopy == true)

        // The transcoding URL jellyfin-demo 12.4 answered for that profile
        // (Dune Part Two, TrueHD Atmos 7.1; key and session redacted).
        let url = "/videos/64affd12-20e9-438c-4d1d-3cb12aaa2d84/master.m3u8?DeviceId=dusk-qa&MediaSourceId=64affd1220e9438c4d1d3cb12aaa2d84"
            + "&VideoCodec=hevc&AudioCodec=flac&AudioStreamIndex=1&VideoBitrate=396416000&AudioBitrate=3584000"
            + "&MaxFramerate=23.976025&SegmentContainer=mp4&MinSegments=1&PlaySessionId=REDACTED&ApiKey=REDACTED"
            + "&TranscodingMaxAudioChannels=8&RequireAvc=false&EnableAudioVbrEncoding=true&SubtitleMethod=Encode"
            + "&hevc-level=153&hevc-videobitdepth=10&hevc-profile=main10"
            + "&hevc-rangetype=SDR,HDR10,HDR10Plus,HLG,DOVI,DOVIWithHDR10,DOVIWithHLG,DOVIWithSDR"
            + "&TranscodeReasons=AudioCodecNotSupported,DirectPlayError"
        let decisions = JellyfinStreamProfile.predictedDecisions(transcodingURL: url, source: dune, tracks: tracks)
        #expect(decisions.video == .copy)
        #expect(decisions.audio == .convert)
        #expect(decisions.audioCodec == "flac")
        // FLAC has no 5.1 encoder cap: all 8 TrueHD channels survive.
        #expect(decisions.audioChannels == 8)
        #expect(decisions.isConvertedAudioRemux(sourceChannels: 8, target: .losslessFLAC))
        #expect(!decisions.hasDolbyAtmosAudio)
    }

    // MARK: Plex master CODECS

    @Test("synthesized CODECS declare FLAC as fLaC")
    func flacCodecsString() throws {
        #expect(RemuxVariantCodecs.audioCodecString("flac") == "fLaC")
        let video = try #require(try media(audio: #"{ "id": 2, "streamType": 2, "codec": "truehd", "channels": 8 }"#)
            .parts[0].streams.first { $0.kind == .video })
        #expect(RemuxVariantCodecs.codecs(video: video, audioCodec: "flac", hasAudio: true) == "hvc1.2.4.L153.b0,fLaC")
    }

    // MARK: Dolby Vision 7 → 8.1 keeps the FLAC track

    /// The init segment plex-demo (PMS 1.43.5) wrote for Dune Part Two as a
    /// FLAC remux: `hvc1` + `dvcC` (profile 7) video, `fLaC` + `dfLa` 7.1.
    private static let plexDV7FLACInit = Data(base64Encoded: """
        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
        """, options: .ignoreUnknownCharacters)!

    @Test("the DV7 init rewrite turns dvcC into an 8.1 dvvC and leaves the fLaC entry byte-identical")
    func dolbyVision7InitKeepsFLAC() throws {
        let input = Self.plexDV7FLACInit
        let target = DolbyVisionConfiguration(
            profile: 7, level: 6, blSignalCompatibilityID: 6,
            lumaSampleRate: nil, lumaPictureSize: nil, bitrateKbps: nil
        ).convertedToProfile81()
        let (output, info) = try DolbyVision7InitRewriter.rewrite(input, target: target)
        #expect(info.video.trackID == 1)
        #expect(contains(output, "dvvC"))
        #expect(!contains(output, "dvcC"))
        let inputEntry = try #require(flacSampleEntry(in: input))
        #expect(flacSampleEntry(in: output) == inputEntry)
    }

    // MARK: Helpers

    private func audio(codec: String, profile: String? = nil) throws -> MediaStream {
        let profileField = profile.map { #", "profile": "\#($0)""# } ?? ""
        let stream = #"{ "id": 2, "streamType": 2, "codec": "\#(codec)", "channels": 8\#(profileField) }"#
        return try #require(try media(audio: stream).parts[0].streams.first { $0.kind == .audio })
    }

    private func media(audio: String) throws -> MediaVersion {
        let json = """
        {
            "id": 10,
            "container": "mkv",
            "Part": [{
                "id": 20,
                "key": "/library/parts/20/file.mkv",
                "container": "mkv",
                "Stream": [
                    { "id": 1, "streamType": 1, "codec": "hevc", "profile": "main 10", "level": 153, "bitDepth": 10, "colorTrc": "smpte2084" },
                    \(audio)
                ]
            }]
        }
        """
        return try JSONDecoder().decode(MediaVersion.self, from: Data(json.utf8))
    }

    private func contains(_ data: Data, _ type: String) -> Bool {
        data.range(of: Data(type.utf8)) != nil
    }

    /// The whole `fLaC` sample entry box (header through its `dfLa` child).
    private func flacSampleEntry(in slice: Data) -> Data? {
        let data = Data(slice)
        guard let type = data.range(of: Data("fLaC".utf8)), type.lowerBound >= 4 else { return nil }
        let start = type.lowerBound - 4
        let size = data[start..<type.lowerBound].reduce(0) { $0 << 8 | Int($1) }
        guard size >= 8, start + size <= data.count else { return nil }
        return Data(data[start..<(start + size)])
    }
}
