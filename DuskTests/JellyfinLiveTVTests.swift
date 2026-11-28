import Foundation
import Testing
@testable import Dusk

/// J-09 (docs/jellyfin/05-plan.md): Live TV on Jellyfin. The JSON below is
/// trimmed from a 12.4 server with an M3U tuner and an XMLTV guide (a local
/// container; jellyfin-demo has no tuner), ids kept, token and host replaced.
@MainActor
@Suite("Jellyfin Live TV")
struct JellyfinLiveTVTests {
    nonisolated static let serverID = "a3ecc3fcbb394b8299822bb9939892c9"
    nonisolated static let userID = "e361a2ee3d1f4808a8bd802efc2caa34"
    nonisolated static let news = "0d9cb158ee85080e52226f1fefcbf012"
    nonisolated static let sports = "26631d33d48a5e5304ea58a4382bc776"
    nonisolated static let cinema = "2db8d1779fc69b46f2d1570249fcb92e"
    nonisolated static let liveStreamID = "e2329f4997b378e64ccf8fa396deb76e_af999c25a00715699361240d4c6c7a53_0072f44a6a2fa097a621407a3131e8c4"

    nonisolated static let channelsJSON = """
    {"Items":[
     {"Name":"Test Sports","Id":"\(sports)","Number":"2","ChannelNumber":"2","Type":"TvChannel","ImageTags":{"Primary":"a5ffc312b06b772fde0ac2b3c6277495"},"ChannelType":"TV"},
     {"Name":"Test News","Id":"\(news)","Number":"1","ChannelNumber":"1","Type":"TvChannel","ImageTags":{"Primary":"2979e5f1e20b130eb936ff855e3e4446"},"ChannelType":"TV",
      "CurrentProgram":{"Name":"Evening News","Id":"eb29ad944371926f685eaf4a44f9b68d","ChannelId":"\(news)","Type":"Program","StartDate":"2026-11-28T16:00:00.0000000Z","EndDate":"2026-11-28T17:00:00.0000000Z","IsNews":true}},
     {"Name":"Test Cinema","Id":"\(cinema)","Number":"3","ChannelNumber":"3","Type":"TvChannel","ImageTags":{},"ChannelType":"TV"}
    ],"TotalRecordCount":3,"StartIndex":0}
    """

    /// `POST /LiveTv/Programs` with `Fields=Overview,ChannelInfo`, 15:30 – 17:00.
    nonisolated static let programsJSON = """
    {"Items":[
     {"Name":"Highlights","Id":"phighlights","ChannelId":"\(sports)","ChannelName":"Test Sports","ChannelNumber":"2","RunTimeTicks":36000000000,"Type":"Program","StartDate":"2026-11-28T15:30:00.0000000Z","EndDate":"2026-11-28T16:30:00.0000000Z","EpisodeTitle":"Round 4","IsSeries":true,"ImageTags":{}},
     {"Name":"World Report","Id":"pworld","ChannelId":"\(news)","ChannelName":"Test News","ChannelNumber":"1","Overview":"Stories from around the globe.","RunTimeTicks":18000000000,"Type":"Program","StartDate":"2026-11-28T15:30:00.0000000Z","EndDate":"2026-11-28T16:00:00.0000000Z","EpisodeTitle":"Episode 12","IsSeries":true,"IsNews":true,"ImageTags":{"Primary":"tag-world"}},
     {"Name":"Evening News","Id":"pevening","ChannelId":"\(news)","ChannelName":"Test News","ChannelNumber":"1","RunTimeTicks":36000000000,"Type":"Program","StartDate":"2026-11-28T16:00:00.0000000Z","EndDate":"2026-11-28T17:00:00.0000000Z","IsNews":true},
     {"Name":"Night Movie","Id":"pnight","ChannelId":"\(cinema)","ChannelName":"Test Cinema","ChannelNumber":"3","Overview":"A late-night film.","Type":"Program","StartDate":"2026-11-28T16:00:00.0000000Z","EndDate":"2026-11-28T17:00:00.0000000Z","IsMovie":true},
     {"Name":"Without Times","Id":"pbroken","ChannelId":"\(cinema)","Type":"Program"}
    ]}
    """

    /// `PlaybackInfo` on Test News with `AutoOpenLiveStream`.
    nonisolated static let tuneJSON = """
    {"MediaSources":[{"Protocol":"Http","Id":"0072f44a6a2fa097a621407a3131e8c4","Path":"http://tuner.example/ch-one.ts","Container":"ts",
      "SupportsTranscoding":true,"SupportsDirectStream":false,"SupportsDirectPlay":false,"IsInfiniteStream":true,"RequiresOpening":true,"RequiresClosing":true,
      "LiveStreamId":"\(liveStreamID)","Bitrate":8004959,
      "MediaStreams":[{"Codec":"h264","Type":"Video","Index":-1,"Width":1280,"Height":720,"BitRate":8000000,"VideoRangeType":"SDR"},
                      {"Codec":"aac","Type":"Audio","Index":-1,"Channels":2,"SampleRate":48000}],
      "TranscodingUrl":"/videos/0d9cb158-ee85-080e-5222-6f1fefcbf012/master.m3u8?DeviceId=dusk&MediaSourceId=0072f44a6a2fa097a621407a3131e8c4&VideoCodec=h264&AudioCodec=aac,ac3,eac3&PlaySessionId=776015c00ba94fafb770a92a3c834721&ApiKey=REDACTED_TOKEN&LiveStreamId=\(liveStreamID)&TranscodeReasons=DirectPlayError",
      "TranscodingSubProtocol":"hls","TranscodingContainer":"ts"}],
     "PlaySessionId":"776015c00ba94fafb770a92a3c834721"}
    """

    private static func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func channels() throws -> [LiveChannel] {
        try JellyfinJSON.decode(JellyfinAPI.Items.self, from: Data(Self.channelsJSON.utf8)).items.map(JellyfinLiveTVMapper.channel)
    }

    private func programs() throws -> [LiveProgram] {
        try JellyfinJSON.decode(JellyfinQueryResult<JellyfinProgramDTO>.self, from: Data(Self.programsJSON.utf8))
            .items.compactMap(JellyfinLiveTVMapper.program)
    }

    private func json(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Mapping

    @Test("a channel keeps its number, name and logo; the Plex-only fields stay inert")
    func channelMapping() throws {
        let news = try #require(try channels().first { $0.id == Self.news })
        #expect(news.displayNumber == "1")
        #expect(news.displayTitle == "Test News")
        #expect(news.thumb == "jf:\(Self.news):Primary:0:2979e5f1e20b130eb936ff855e3e4446")
        #expect(news.gridKey.isEmpty)
        #expect(news.iptv == nil)
        let cinema = try #require(try channels().first { $0.id == Self.cinema })
        #expect(cinema.thumb == nil)

        let source = JellyfinLiveTVMapper.source(serverID: Self.serverID)
        #expect(source.serverID == Self.serverID)
        #expect(!source.isIPTV)
    }

    @Test("Name is the show and EpisodeTitle the episode, like Plex guides; movies and news map their kind")
    func programMapping() throws {
        let all = try programs()
        #expect(all.count == 4, "an entry without times is dropped")

        let highlights = try #require(all.first { $0.itemID == "phighlights" })
        #expect(highlights.primaryDisplayTitle == "Highlights")
        #expect(highlights.episodeDisplayTitle == "Round 4")
        #expect(highlights.type == .episode)
        #expect(highlights.guid == "phighlights")
        #expect(highlights.channelIdentifier == Self.sports)
        #expect(highlights.beginsAt == Self.date("2026-11-28T15:30:00Z"))
        #expect(highlights.duration == 3_600_000)

        let world = try #require(all.first { $0.itemID == "pworld" })
        #expect(world.summary == "Stories from around the globe.")
        #expect(world.thumb == "jf:pworld:Primary:0:tag-world")
        #expect(world.primaryAiring?.channelTitle == "Test News")

        let evening = try #require(all.first { $0.itemID == "pevening" })
        #expect(evening.primaryDisplayTitle == "Evening News")
        #expect(evening.episodeDisplayTitle == nil)
        #expect(evening.type == .unknown)
        #expect(evening.duration == 3_600_000)

        #expect(all.first { $0.itemID == "pnight" }?.type == .movie)
    }

    @Test("the lineup files each entry once under its channel, in start order; every channel gets a row")
    func lineupFiling() throws {
        let source = JellyfinLiveTVMapper.source(serverID: Self.serverID)
        let all = try programs()
        // The guide's bounds are inclusive: adjacent day windows both return
        // the entry at their edge.
        let lineup = JellyfinLiveTVMapper.lineup(source: source, channels: try channels(), programs: all + all.reversed())
        let news = try #require(lineup.guides.first { $0.channel.id == Self.news })
        #expect(news.programs.map(\.itemID) == ["pworld", "pevening"])
        #expect(lineup.guides.count == 3)
        #expect(lineup.guides.first { $0.channel.id == Self.cinema }?.programs.map(\.itemID) == ["pnight"])

        let empty = JellyfinLiveTVMapper.lineup(source: source, channels: try channels(), programs: [])
        let emptyRows = empty.guides.filter { !$0.programs.isEmpty }
        #expect(emptyRows.isEmpty)
    }

    // MARK: - Recordings

    private func recordings(_ items: String) throws -> [JellyfinRecordingDTO] {
        try JellyfinJSON.decode(JellyfinQueryResult<JellyfinRecordingDTO>.self, from: Data(#"{"Items":[\#(items)]}"#.utf8)).items
    }

    private func airing(_ name: String, episode: String? = nil, start: String, end: String, channel: String = cinema, channelName: String = "Test Cinema") throws -> LiveProgram {
        let episodeField = episode.map { #","EpisodeTitle":"\#($0)""# } ?? ""
        let dto = try JellyfinJSON.decode(JellyfinProgramDTO.self, from: Data("""
        {"Id":"p-\(name.count)","Name":"\(name)"\(episodeField),"ChannelId":"\(channel)","ChannelName":"\(channelName)","StartDate":"\(start)","EndDate":"\(end)"}
        """.utf8))
        return try #require(JellyfinLiveTVMapper.program(dto))
    }

    @Test("a recording still running names its airing by channel name and times")
    func inProgressRecordingMatches() throws {
        let running = try recordings("""
        {"Name":"Short Clip","Id":"4c5e735ff6d12d69edecf7b12ae66d62","Type":"Recording","ChannelId":null,"ChannelName":"Test Cinema",
         "StartDate":"2026-11-28T17:04:00.0000000Z","EndDate":"2026-11-28T17:07:00.0000000Z","Status":"InProgress","DateCreated":"2026-11-28T17:04:03.0000000Z"}
        """)
        let program = try airing("Short Clip", start: "2026-11-28T17:04:00Z", end: "2026-11-28T17:07:00Z")
        #expect(JellyfinLiveTVMapper.recording(for: program, in: running)?.item.id == "4c5e735ff6d12d69edecf7b12ae66d62")

        let otherChannel = try airing("Short Clip", start: "2026-11-28T17:04:00Z", end: "2026-11-28T17:07:00Z", channel: Self.news, channelName: "Test News")
        #expect(JellyfinLiveTVMapper.recording(for: otherChannel, in: running) == nil)
    }

    @Test("a finished recording only keeps its title and DateCreated; it still matches, and only its own airing")
    func finishedRecordingMatches() throws {
        let finished = try recordings("""
        {"Name":"Short Clip","Id":"4c5e735ff6d12d69edecf7b12ae66d62","Type":"Movie","ChannelId":null,"RunTimeTicks":1777413330,
         "DateCreated":"2026-11-28T17:04:03.0000000Z","MediaType":"Video"}
        """)
        let program = try airing("Short Clip", start: "2026-11-28T17:04:00Z", end: "2026-11-28T17:07:00Z")
        let match = try #require(JellyfinLiveTVMapper.recording(for: program, in: finished))
        let item = JellyfinItemMapper.map(match.item, serverID: Self.serverID)
        #expect(item.itemID == "4c5e735ff6d12d69edecf7b12ae66d62")
        #expect(item.type == .movie)

        let later = try airing("Short Clip", start: "2026-11-28T19:04:00Z", end: "2026-11-28T19:07:00Z")
        #expect(JellyfinLiveTVMapper.recording(for: later, in: finished) == nil)
        let otherShow = try airing("Classic Feature", start: "2026-11-28T17:00:00Z", end: "2026-11-28T17:30:00Z")
        #expect(JellyfinLiveTVMapper.recording(for: otherShow, in: finished) == nil)
    }

    @Test("a padded recording of the second of two same-title airings does not claim the first")
    func backToBackAirings() throws {
        // News 17:30–18:00 and 18:00–18:30; the 18:00 one was recorded with a
        // minute of pre-padding, so it was created inside the first airing.
        let padded = try recordings(#"{"Name":"News","Id":"rec-late","Type":"Movie","DateCreated":"2026-11-28T17:59:00.0000000Z","RunTimeTicks":18600000000}"#)
        let first = try airing("News", start: "2026-11-28T17:30:00Z", end: "2026-11-28T18:00:00Z")
        let second = try airing("News", start: "2026-11-28T18:00:00Z", end: "2026-11-28T18:30:00Z")
        #expect(JellyfinLiveTVMapper.recording(for: first, in: padded) == nil)
        #expect(JellyfinLiveTVMapper.recording(for: second, in: padded)?.item.id == "rec-late")
    }

    @Test("a series recording matches by show; a padded start still counts; failed recordings do not")
    func recordingEdges() throws {
        let program = try airing("World Report", episode: "Episode 12", start: "2026-11-28T15:30:00Z", end: "2026-11-28T16:00:00Z")
        let episode = try recordings(#"{"Name":"Episode 12","SeriesName":"World Report","Id":"rec-1","Type":"Episode","DateCreated":"2026-11-28T15:28:00.0000000Z"}"#)
        #expect(JellyfinLiveTVMapper.recording(for: program, in: episode)?.item.id == "rec-1")

        let failed = try recordings(#"{"Name":"World Report","Id":"rec-2","Type":"Recording","Status":"Error","StartDate":"2026-11-28T15:30:00.0000000Z","EndDate":"2026-11-28T16:00:00.0000000Z"}"#)
        #expect(JellyfinLiveTVMapper.recording(for: program, in: failed) == nil)
    }

    // MARK: - Tune

    @Test("the tune opens the live stream and asks for MPEG-TS HLS AVPlayer plays, copying what fits")
    func tuneRequest() throws {
        let copy = JellyfinLiveTVMapper.tuneRequest(copies: true)
        #expect(copy.autoOpenLiveStream == true)
        #expect(copy.enableDirectPlay == false)
        #expect(copy.enableTranscoding == true)
        #expect(copy.allowVideoStreamCopy == true)
        #expect(copy.mediaSourceID == nil && copy.audioStreamIndex == nil)
        let profile = try #require(copy.deviceProfile?.transcodingProfiles.first)
        #expect(profile.protocol == "hls")
        #expect(profile.container == "ts")
        #expect(profile.videoCodec == "h264")
        #expect(profile.audioCodec == "aac,ac3,eac3")

        let reencode = JellyfinLiveTVMapper.tuneRequest(copies: false)
        #expect(reencode.allowVideoStreamCopy == false)
        #expect(reencode.allowAudioStreamCopy == false)
        #expect(reencode.deviceProfile?.transcodingProfiles.first?.audioCodec == "aac")
    }

    @Test("the tuned media is what the HLS delivers: H.264 copied, anything else re-encoded")
    func tunedMedia() throws {
        let answer = try JellyfinJSON.decode(JellyfinPlaybackInfoResponseDTO.self, from: Data(Self.tuneJSON.utf8))
        let source = try #require(answer.mediaSources.first)
        let media = JellyfinLiveTVMapper.tunedMedia(source, copies: true)
        #expect(media.id == "0072f44a6a2fa097a621407a3131e8c4")
        #expect(media.videoCodec == "h264")
        #expect(media.audioCodec == "aac")
        #expect(media.videoResolution == "720")
        #expect(media.parts.first?.streams.isEmpty == true, "live streams all carry Index -1")
        #expect(JellyfinLiveTVMapper.copiesVideo(source, copies: true))
        #expect(!JellyfinLiveTVMapper.copiesVideo(source, copies: false))
        #expect(StreamResolver.evaluateLiveTV(media: media).engine == .avPlayer)

        let mpeg2 = try JellyfinJSON.decode(JellyfinMediaSourceDTO.self, from: Data("""
        {"Id":"s2","MediaStreams":[{"Codec":"mpeg2video","Type":"Video","Index":-1,"Width":720,"Height":576},{"Codec":"mp2","Type":"Audio","Index":-1,"Channels":2}]}
        """.utf8))
        let reencoded = JellyfinLiveTVMapper.tunedMedia(mpeg2, copies: true)
        #expect(reencoded.videoCodec == "h264")
        #expect(reencoded.audioCodec == "aac")
        #expect(!JellyfinLiveTVMapper.copiesVideo(mpeg2, copies: true))
        #expect(StreamResolver.evaluateLiveTV(media: reencoded).engine == .avPlayer)
    }

    // MARK: - Reports

    @Test("live reports name the channel and the stream, so the stopped report closes it")
    func liveReports() throws {
        let key = JellyfinLiveReportKey(channelID: Self.news, liveStreamID: Self.liveStreamID)
        #expect(JellyfinLiveReportKey(rawValue: key.rawValue) == key)
        #expect(JellyfinLiveReportKey(rawValue: "/livetv/sessions/abc") == nil)
        #expect(JellyfinLiveReportKey(rawValue: nil) == nil)

        func event(_ state: PlaybackReport.State) -> PlaybackReport {
            PlaybackReport(
                item: MediaItemID(serverID: Self.serverID, itemID: "eb29ad944371926f685eaf4a44f9b68d"),
                state: state, positionMs: 10_000, durationMs: 0,
                sessionID: "776015c00ba94fafb770a92a3c834721", liveSessionPath: key.rawValue,
                versionID: "0072f44a6a2fa097a621407a3131e8c4", playMethod: nil
            )
        }
        let context = JellyfinRequestContext(userID: Self.userID)
        let (start, _) = JellyfinPlaybackSessions.requests(for: event(.progress))
        let startBody = try json(try start.body.map { try JellyfinJSON.encode($0.make(context)) })
        #expect(startBody["ItemId"] as? String == Self.news)
        #expect(startBody["LiveStreamId"] as? String == Self.liveStreamID)
        #expect(startBody["MediaSourceId"] as? String == "0072f44a6a2fa097a621407a3131e8c4")
        #expect(startBody["PlayMethod"] as? String == "Transcode")

        let (_, stopped) = JellyfinPlaybackSessions.requests(for: event(.stopped))
        #expect(stopped.path == "/Sessions/Playing/Stopped")
        let stoppedBody = try json(try stopped.body.map { try JellyfinJSON.encode($0.make(context)) })
        #expect(stoppedBody["ItemId"] as? String == Self.news)
        #expect(stoppedBody["LiveStreamId"] as? String == Self.liveStreamID)
    }

    // MARK: - Facet

    private func server(host: String, liveTVAccess: Bool = true, handler: @escaping JellyfinStubURLProtocol.Handler) -> JellyfinServerProvider {
        JellyfinStubURLProtocol.register(host: host, handler: handler)
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        var policy = JellyfinPolicySnapshot.serverDefaults
        policy.enableLiveTvAccess = liveTVAccess
        let record = JellyfinAccountRecord(
            serverID: Self.serverID, serverName: "Local", serverVersion: "12.4.0", userID: Self.userID,
            userName: "duskcompare", baseURL: URL(string: "http://\(host)")!, localAddress: nil,
            deviceID: "device-\(host)", policy: policy, hasPrimaryImage: false
        )
        account.state.records = [record]
        account.state.tokens = [record.id: "t"]
        account.state.activeAccountID = record.id
        return JellyfinServerProvider(
            account: account,
            seed: ServerSessionSeed(serverID: Self.serverID, name: "Local", version: nil, owned: false, sourceTitle: nil)
        )
    }

    private static func host(_ name: String) -> String {
        "livetv-\(name)-\(UUID().uuidString.prefix(8).lowercased()).test"
    }

    @Test("a server has Live TV when the user may watch it and it has a channel")
    func sourceDiscovery() async throws {
        let withChannels = Self.host("channels")
        let tuned = server(host: withChannels) { _ in (200, #"{"Items":[],"TotalRecordCount":3}"#) }
        defer { JellyfinStubURLProtocol.unregister(host: withChannels) }
        let source = try await tuned.liveTV?.source()
        #expect(source?.serverID == Self.serverID)

        let none = Self.host("none")
        let untuned = server(host: none) { _ in (200, #"{"Items":[],"TotalRecordCount":0,"StartIndex":0}"#) }
        defer { JellyfinStubURLProtocol.unregister(host: none) }
        #expect(try await untuned.liveTV?.source() == nil)

        let refused = Self.host("refused")
        let forbidden = server(host: refused) { _ in (403, "") }
        defer { JellyfinStubURLProtocol.unregister(host: refused) }
        #expect(try await forbidden.liveTV?.source() == nil)

        let noAccess = Self.host("noaccess")
        let paths = LiveTVPathBox()
        let policyOff = server(host: noAccess, liveTVAccess: false) { request in
            paths.append(request.url?.path ?? "")
            return (200, #"{"Items":[],"TotalRecordCount":3}"#)
        }
        defer { JellyfinStubURLProtocol.unregister(host: noAccess) }
        #expect(try await policyOff.liveTV?.source() == nil)
        #expect(paths.values.isEmpty)
    }

    @Test("channels come in number order; the guide is one programs request for every channel")
    func channelsAndGuide() async throws {
        let host = Self.host("guide")
        let paths = LiveTVPathBox()
        let provider = server(host: host) { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            switch request.url?.path {
            case "/LiveTv/Channels": return (200, Self.channelsJSON)
            case "/LiveTv/Programs": return (200, Self.programsJSON)
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let liveTV = try #require(provider.liveTV)
        let source = JellyfinLiveTVMapper.source(serverID: Self.serverID)

        let channels = try await liveTV.channels(of: source)
        #expect(channels.map(\.displayNumber) == ["1", "2", "3"])
        #expect(try await liveTV.devices(of: source).isEmpty)

        let window = LiveTVGuideWindow(start: Self.date("2026-11-28T16:00:00Z"), end: Self.date("2026-11-28T17:00:00Z"))
        let airings = try await liveTV.airings(source: source, window: window)
        // World Report ends at 16:00 exactly: the server sends it, the window does not hold it.
        #expect(Set(airings.map(\.itemID)) == ["phighlights", "pevening", "pnight"])

        let guide = try await liveTV.guide(source: source, channels: channels, days: [Self.date("2026-11-28T12:00:00Z")])
        #expect(guide.guides.count == 3)
        #expect(paths.values.filter { $0 == "POST /LiveTv/Programs" }.count == 2)
    }

    @Test("the tune plays the server's HLS, registers its play session and names the stream for the reports")
    func tune() async throws {
        let host = Self.host("tune")
        let paths = LiveTVPathBox()
        let provider = server(host: host) { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            switch request.url?.path {
            case "/Items/\(Self.news)/PlaybackInfo": return (200, Self.tuneJSON)
            case "/LiveStreams/Close": return (204, "")
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let liveTV = try #require(provider.liveTV)
        let source = JellyfinLiveTVMapper.source(serverID: Self.serverID)
        let channel = try #require(try channels().first { $0.id == Self.news })

        let tune = try await liveTV.tune(channel, source: source, allowsDirectPlay: true)
        #expect(tune.serverID == Self.serverID)
        #expect(tune.sessionID == Self.liveStreamID)
        #expect(tune.playbackSessionIdentifier == "776015c00ba94fafb770a92a3c834721")
        #expect(tune.playbackURL.host == host)
        #expect(tune.playbackURL.path == "/videos/0d9cb158-ee85-080e-5222-6f1fefcbf012/master.m3u8")
        #expect(tune.isDirectPlay)
        #expect(JellyfinLiveReportKey(rawValue: tune.reportKey) == JellyfinLiveReportKey(channelID: Self.news, liveStreamID: Self.liveStreamID))
        let streamSessionID = try #require(tune.transcodeSessionID)
        #expect(JellyfinServerStreams.shared.playSessionID(for: streamSessionID) == "776015c00ba94fafb770a92a3c834721")

        // A tune the player never used is closed and forgotten.
        await liveTV.release(tune)
        #expect(JellyfinServerStreams.shared.playSessionID(for: streamSessionID) == nil)
        #expect(paths.values == ["POST /Items/\(Self.news)/PlaybackInfo", "POST /LiveStreams/Close"])
    }

    @Test("a tune without a live stream is an error; without a stream URL its live stream is closed")
    func tuneFailures() async throws {
        let host = Self.host("tunefail")
        let paths = LiveTVPathBox()
        let noURL = Self.tuneJSON.replacingOccurrences(of: #""TranscodingUrl""#, with: #""Unused""#)
        let provider = server(host: host) { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            switch request.url?.path {
            case "/Items/\(Self.news)/PlaybackInfo": return (200, noURL)
            case "/Items/\(Self.sports)/PlaybackInfo": return (200, #"{"MediaSources":[],"ErrorCode":"NoCompatibleStream"}"#)
            case "/LiveStreams/Close": return (204, "")
            default: return (404, "")
            }
        }
        defer { JellyfinStubURLProtocol.unregister(host: host) }
        let liveTV = try #require(provider.liveTV)
        let source = JellyfinLiveTVMapper.source(serverID: Self.serverID)
        let all = try channels()

        await #expect(throws: (any Error).self) {
            _ = try await liveTV.tune(all.first { $0.id == Self.news }!, source: source, allowsDirectPlay: true)
        }
        #expect(paths.values.last == "POST /LiveStreams/Close")
        await #expect(throws: (any Error).self) {
            _ = try await liveTV.tune(all.first { $0.id == Self.sports }!, source: source, allowsDirectPlay: true)
        }
    }
}

private final class LiveTVPathBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] { lock.withLock { stored } }
    func append(_ value: String) { lock.withLock { stored.append(value) } }
}
