import Foundation
import OSLog

private let jellyfinDownloadLogger = Logger(subsystem: "com.dusk-player.app", category: "JellyfinDownloads")

/// Jellyfin's converted downloads (docs/jellyfin/04-architecture.md §15.2):
/// the server has no download queue, so a preset is the HLS fragmented-MP4
/// transcode of the title, saved segment by segment and joined on the device.
///
/// Measured on jellyfin-demo 12.4:
/// - the media playlist is complete VOD from the first request; the profile's
///   `SegmentLength` is honoured (12 s: 600 transfers for a 2 h film);
/// - a job without a ping or a finished request for 60 s is killed, even while
///   a request waits for it, and the segments it was writing are then served
///   cut short with a 200 (200 of 720 frames missing, #114). Hence the
///   keep-alive, and segments short enough that a slow encoder finishes one in
///   time when Dusk is suspended and cannot ping;
/// - the encoder is restarted for a segment more than `24 / SegmentLength`
///   ahead of the one being written: 30 s segments allowed no gap at all;
/// - an H.264 + AAC init segment is readable for the sources tried (Paddington 2
///   SDR HEVC, Knives Out Dolby Vision 8.1 MKV). J-06's unreadable init for the
///   same Knives Out re-encode asked for `eac3,ac3,aac`; its `dby1` brand points
///   at the Dolby audio, which AAC avoids (inferred, the E-AC-3 variant was not
///   fetched again);
/// - a segment asked for after an idle gap, or from a new `PlaybackInfo`
///   session, restarts the encoder with continuous `tfdt` and a byte-identical
///   init segment, so a download resumes across sessions;
/// - `MaxStreamingBitrate` minus 384 kbit/s is the video bitrate with stereo
///   AAC, so the preset's bitrate is asked for as the video's, like Plex;
/// - the output is often well under bitrate × duration (Sintel at 12 and
///   8 Mbps: 412 and 395 MB for 888 s): the server's encoder treats the
///   bitrate as a cap;
/// - the stream's `DeviceId` names the encode: downloads use their own, so a
///   download and playback on the same device never share (or kill) a job,
///   and J-06's `/Sessions?deviceId=` confirmation never reads a download.
enum JellyfinDownloadProfile {
    /// Bits per second the server sets aside for stereo AAC.
    static let audioAllowance = 384_000
    static let segmentLength = 12

    static func downloadDeviceID(_ deviceID: String) -> String { deviceID + "-download" }

    /// No direct play, no copies: the preset's H.264 + stereo AAC in fMP4,
    /// the source's default audio track, no subtitle (Plex's converted
    /// downloads carry none either; text tracks are saved as sidecars).
    static func request(source: JellyfinMediaSourceDTO, quality: DownloadQuality) -> JellyfinPlaybackInfoRequestDTO? {
        guard let kbps = quality.bitrate else { return nil }
        let maxBitrate = kbps * 1000 + audioAllowance
        var transcoding = JellyfinTranscodingProfileDTO(
            protocol: "hls", container: "mp4", videoCodec: "h264", audioCodec: "aac",
            maxAudioChannels: "2", minSegments: 1
        )
        transcoding.segmentLength = segmentLength
        var conditions = [JellyfinProfileConditionDTO(condition: "EqualsAny", property: "VideoRangeType", value: "SDR")]
        let size = (quality.resolution ?? "").split(separator: "x").compactMap { Int($0) }
        if size.count == 2 {
            conditions += [
                JellyfinProfileConditionDTO(condition: "LessThanEqual", property: "Width", value: String(size[0]), isRequired: true),
                JellyfinProfileConditionDTO(condition: "LessThanEqual", property: "Height", value: String(size[1]), isRequired: true),
            ]
        }
        var profile = JellyfinDeviceProfileDTO(
            name: "Dusk Download",
            transcodingProfiles: [transcoding],
            codecProfiles: [JellyfinCodecProfileDTO(codec: "h264", conditions: conditions)]
        )
        profile.maxStreamingBitrate = maxBitrate
        var request = JellyfinPlaybackInfoRequestDTO(
            mediaSourceID: source.id,
            audioStreamIndex: defaultAudio(of: source)?.index ?? -1,
            subtitleStreamIndex: -1,
            deviceProfile: profile
        )
        request.maxStreamingBitrate = maxBitrate
        request.enableDirectPlay = false
        request.allowVideoStreamCopy = false
        request.allowAudioStreamCopy = false
        return request
    }

    static func defaultAudio(of source: JellyfinMediaSourceDTO) -> JellyfinMediaStreamDTO? {
        let audios = source.streams.filter { $0.type == .audio }
        return source.defaultAudioStreamIndex.flatMap { index in audios.first { $0.index == index } } ?? audios.first
    }

    /// `url` with its `DeviceId` replaced (the server carries it into the
    /// media playlist and every segment URL).
    static func replacingDeviceID(in url: URL, with deviceID: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = components.queryItems ?? []
        items.removeAll { $0.name.caseInsensitiveCompare("DeviceId") == .orderedSame }
        items.insert(URLQueryItem(name: "DeviceId", value: deviceID), at: 0)
        components.queryItems = items
        return components.url
    }

    struct Variant: Equatable {
        let url: URL
        let width: Int?
        let height: Int?
    }

    /// The first `EXT-X-STREAM-INF` variant of a master playlist.
    static func variant(masterPlaylist: String, masterURL: URL) -> Variant? {
        let lines = playlistLines(masterPlaylist)
        guard let infoIndex = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }),
              let uri = lines[(infoIndex + 1)...].first(where: { !$0.hasPrefix("#") }),
              let url = URL(string: uri, relativeTo: masterURL)?.absoluteURL else { return nil }
        let resolution = attribute("RESOLUTION", in: lines[infoIndex])?.split(separator: "x").compactMap { Int($0) }
        return Variant(url: url, width: resolution?.count == 2 ? resolution?[0] : nil,
                       height: resolution?.count == 2 ? resolution?[1] : nil)
    }

    struct Segments: Equatable {
        let initSegment: URL
        let segments: [URL]
    }

    /// The init segment and every media segment of a complete fMP4 VOD
    /// playlist. nil without `EXT-X-MAP` or `EXT-X-ENDLIST`: a live or MPEG-TS
    /// playlist cannot become one MP4.
    static func segments(mediaPlaylist: String, playlistURL: URL) -> Segments? {
        let lines = playlistLines(mediaPlaylist)
        guard lines.contains("#EXT-X-ENDLIST"),
              let map = lines.first(where: { $0.hasPrefix("#EXT-X-MAP:") }),
              let mapURI = attribute("URI", in: map),
              let initURL = URL(string: mapURI, relativeTo: playlistURL)?.absoluteURL else { return nil }
        var segments: [URL] = []
        for line in lines where !line.hasPrefix("#") {
            guard let url = URL(string: line, relativeTo: playlistURL)?.absoluteURL else { return nil }
            segments.append(url)
        }
        return segments.isEmpty ? nil : Segments(initSegment: initURL, segments: segments)
    }

    static func playSessionID(in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("PlaySessionId") == .orderedSame }?.value?.nilIfEmpty
    }

    /// The same for every plan of the same output, whichever server session
    /// produced it.
    static func fingerprint(itemID: String, sourceID: String, quality: DownloadQuality, audioIndex: Int?, segmentCount: Int) -> String {
        [
            "jellyfin", JellyfinID.normalized(itemID), JellyfinID.normalized(sourceID), quality.rawValue,
            audioIndex.map(String.init) ?? "-", String(segmentLength), String(segmentCount),
        ].joined(separator: "|")
    }

    /// What the joined file is: H.264 + stereo AAC in MP4, the source
    /// version's id and part id kept for version matching.
    static func convertedMedia(sourceMedia: MediaVersion, quality: DownloadQuality, variant: Variant) -> MediaVersion {
        let part = MediaPart(
            id: sourceMedia.firstAvailablePart?.id ?? sourceMedia.id,
            key: "",
            file: nil,
            size: nil,
            container: "mp4",
            duration: sourceMedia.duration,
            videoProfile: nil, audioProfile: nil, accessible: true, exists: true, streams: []
        )
        return MediaVersion(
            id: sourceMedia.id, container: "mp4", videoCodec: "h264", audioCodec: "aac",
            videoResolution: videoResolution(quality), videoProfile: nil, audioProfile: nil,
            audioChannels: 2, width: variant.width, height: variant.height, bitrate: quality.bitrate,
            duration: sourceMedia.duration, optimizedForStreaming: nil, parts: [part]
        )
    }

    /// Plex's resolution labels, which the quality line reads. By preset:
    /// a letterboxed 720p copy is 1280×536.
    private static func videoResolution(_ quality: DownloadQuality) -> String? {
        switch quality {
        case .original: nil
        case .p1080High, .p1080: "1080"
        case .p720, .p720Low: "720"
        case .p480: "480"
        case .p320: "sd"
        }
    }

    private static func playlistLines(_ playlist: String) -> [String] {
        playlist.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// An attribute of an HLS tag line, quoted or not.
    private static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: name + "=") else { return nil }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            return rest.dropFirst().split(separator: "\"", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
        }
        return rest.split(separator: ",", maxSplits: 1).first.map(String.init)
    }
}

extension JellyfinDownloads {
    nonisolated var conversionKind: DownloadConversionKind { .segmentedStream }

    /// `PlaybackInfo` for the preset, then the master and media playlists,
    /// fetched with the download's own `DeviceId`.
    func segmentedConversion(
        itemID: String,
        sourceMedia: MediaVersion,
        mediaIndex: Int,
        quality: DownloadQuality
    ) async throws -> ConvertedDownload {
        let client = try server.client()
        let item = try await client.send(JellyfinAPI.item(id: JellyfinID.normalized(itemID)))
        let sources = item.mediaSources ?? []
        guard let source = sources.first(where: { JellyfinID.same($0.id, sourceMedia.id) })
                ?? (sources.indices.contains(mediaIndex) ? sources[mediaIndex] : nil),
              let body = JellyfinDownloadProfile.request(source: source, quality: quality) else {
            throw DownloadPreparationError.invalidResponse("The selected version is no longer on the server.")
        }
        let answer = try await client.send(JellyfinAPI.playbackInfo(itemID: JellyfinID.normalized(itemID), body))
        let answered = answer.mediaSources.first { JellyfinID.same($0.id, source.id) } ?? answer.mediaSources.first
        guard answer.errorCode == nil, answered?.supportsTranscoding == true,
              let transcodingURL = answered?.transcodingURL else {
            jellyfinDownloadLogger.notice(
                "No download conversion for \(itemID, privacy: .public): \(answer.errorCode ?? "no transcoding URL", privacy: .public)"
            )
            throw DownloadPreparationError.preparationFailed(
                "This Jellyfin server can't convert this download. Download it in Original quality.",
                .conversionUnavailable
            )
        }
        let deviceID = JellyfinDownloadProfile.downloadDeviceID(client.identity.deviceID)
        guard let masterURL = JellyfinDownloadProfile.replacingDeviceID(
            in: try client.resolveServerURL(transcodingURL), with: deviceID
        ) else { throw MediaServiceError.invalidURL }
        let master = try await Self.playlist(masterURL, client: client)
        guard let variant = JellyfinDownloadProfile.variant(masterPlaylist: master, masterURL: masterURL) else {
            throw DownloadPreparationError.invalidResponse("Jellyfin returned an unexpected stream.")
        }
        let media = try await Self.playlist(variant.url, client: client)
        guard let plan = JellyfinDownloadProfile.segments(mediaPlaylist: media, playlistURL: variant.url) else {
            throw DownloadPreparationError.invalidResponse("Jellyfin returned an unexpected stream.")
        }
        let policy = JellyfinCredentialPolicy.shared
        guard ([plan.initSegment] + plan.segments).allSatisfy(policy.allowsCredential(in:)) else {
            throw MediaServiceError.invalidURL
        }

        let playSessionID = JellyfinDownloadProfile.playSessionID(in: variant.url)
        let stop = playSessionID.flatMap {
            try? client.makeURLRequest(for: JellyfinAPI.stopEncoding(deviceID: deviceID, playSessionID: $0))
        }
        let keepAlive = playSessionID.flatMap {
            try? client.makeURLRequest(for: JellyfinAPI.pingPlaybackSession(playSessionID: $0))
        }
        let fingerprint = JellyfinDownloadProfile.fingerprint(
            itemID: itemID, sourceID: source.id, quality: quality,
            audioIndex: JellyfinDownloadProfile.defaultAudio(of: source)?.index, segmentCount: plan.segments.count
        )
        let segmentPlan = HLSSegmentPlan(
            fingerprint: fingerprint,
            initSegment: URLRequest(url: plan.initSegment),
            segments: plan.segments.map { URLRequest(url: $0) },
            stop: stop,
            keepAlive: keepAlive
        )
        jellyfinDownloadLogger.notice(
            "Download conversion for \(itemID, privacy: .public) (\(quality.rawValue, privacy: .public)): \(plan.segments.count) segments, \(PlaybackURLRedaction.redacted(variant.url.absoluteString), privacy: .public)"
        )
        return ConvertedDownload(
            request: segmentPlan.initSegment,
            media: JellyfinDownloadProfile.convertedMedia(sourceMedia: sourceMedia, quality: quality, variant: variant),
            expectedBytes: nil,
            segments: segmentPlan
        )
    }

    /// A playlist as text. The URL carries the token (`ApiKey`).
    private static func playlist(_ url: URL, client: JellyfinClient) async throws -> String {
        let policy = JellyfinCredentialPolicy.shared
        guard policy.allowsCredential(in: url) else { throw MediaServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // The master playlist waits for the encoder to start.
        request.timeoutInterval = 120
        let (data, response) = try await client.transport.send(request)
        guard let http = response as? HTTPURLResponse else { throw MediaServiceError.invalidURL }
        guard (200...299).contains(http.statusCode) else {
            throw http.statusCode == 401 ? MediaServiceError.unauthorized : MediaServiceError.httpError(statusCode: http.statusCode)
        }
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U") else {
            throw DownloadPreparationError.invalidResponse("Jellyfin returned an unexpected stream.")
        }
        return text
    }
}
