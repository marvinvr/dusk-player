import Foundation

/// Jellyfin Live TV → the shared `Live*` models (04 §14). Pure; tests read it.
///
/// - The source is the server itself: Jellyfin has one Live TV per server and
///   no DVR id, grid key or device sections, so those Plex-shaped fields of
///   `LiveTVProvider` / `LiveChannel` stay inert (`0`, `""`).
/// - A guide entry's `Name` is the show and `EpisodeTitle` the episode, which
///   becomes `grandparentTitle` / `title` the way Plex guides carry them.
/// - `guid` is the entry's own id: it keys the recording lookup
///   (`LiveTVViewModel.findRecordings`) per airing.
/// - Images are `JellyfinArtworkLocator` paths on the channel or entry id.
enum JellyfinLiveTVMapper {
    /// `LiveTVProvider.providerIdentifier` of a Jellyfin server's Live TV.
    static let providerIdentifier = "tv.jellyfin.livetv"

    static func source(serverID: String) -> LiveTVProvider {
        LiveTVProvider(
            identifier: "jellyfin-livetv:\(serverID)",
            providerIdentifier: providerIdentifier,
            title: "Live TV",
            dvrID: 0,
            gridKey: "",
            serverID: serverID
        )
    }

    // MARK: Channels and guide

    static func channel(_ dto: JellyfinItemDTO) -> LiveChannel {
        let id = JellyfinID.normalized(dto.id)
        return LiveChannel(
            id: id,
            gridKey: "",
            vcn: (dto.channelNumber ?? dto.number)?.nilIfEmpty,
            isHD: false,
            thumb: JellyfinArtworkLocator.path(itemID: id, type: .primary, tag: dto.imageTag(.primary)),
            title: dto.name ?? "",
            callSign: nil,
            language: nil
        )
    }

    /// nil for an entry without times or channel, which no guide row can show.
    static func program(_ dto: JellyfinProgramDTO) -> LiveProgram? {
        guard let start = dto.startDate?.date, let end = dto.endDate?.date,
              let channelID = dto.channelID?.nilIfEmpty.map(JellyfinID.normalized) else { return nil }
        let id = JellyfinID.normalized(dto.id)
        let show = dto.name?.nilIfEmpty
        let episode = dto.episodeTitle?.nilIfEmpty
        let isEpisode = episode != nil && episode != show
        let kind: MediaKind = dto.isMovie == true ? .movie : (dto.isSeries == true || isEpisode) ? .episode : .unknown
        let primaryTag = dto.imageTags?.first { JellyfinImageType(rawValue: $0.key).matches(.primary) }?.value
        let thumbTag = dto.imageTags?.first { JellyfinImageType(rawValue: $0.key).matches(.thumb) }?.value
        let art = JellyfinArtworkLocator.path(itemID: id, type: .thumb, tag: thumbTag)
            ?? JellyfinArtworkLocator.path(itemID: id, type: .backdrop, tag: dto.backdropImageTags?.first)
        let duration = dto.runTimeTicks?.milliseconds ?? Int(end.timeIntervalSince(start) * 1000)

        return LiveProgram(
            itemID: id,
            key: nil,
            guid: id,
            title: (isEpisode ? episode : show ?? episode) ?? "",
            summary: dto.overview?.nilIfEmpty,
            thumb: JellyfinArtworkLocator.path(itemID: id, type: .primary, tag: primaryTag),
            art: art,
            grandparentTitle: isEpisode ? show : nil,
            parentTitle: nil,
            type: kind,
            duration: duration,
            airings: [LiveAiring(
                id: nil,
                beginsAt: start.timeIntervalSince1970,
                endsAt: end.timeIntervalSince1970,
                channelID: nil,
                channelIdentifier: channelID,
                channelThumb: nil,
                channelTitle: dto.channelName?.nilIfEmpty,
                channelVCN: dto.channelNumber?.nilIfEmpty,
                channelCallSign: nil,
                gridKey: nil,
                videoResolution: nil
            )]
        )
    }

    /// Files `programs` under `channels` by channel id, each entry once (the
    /// guide's inclusive bounds return an entry at a day's edge for both
    /// days), in start order. Every channel gets a guide.
    static func lineup(source: LiveTVProvider, channels: [LiveChannel], programs: [LiveProgram]) -> LiveTVLineup {
        var seen = Set<String>()
        var byChannel: [String: [LiveProgram]] = [:]
        for program in programs {
            guard let channelID = program.channelIdentifier.map(JellyfinID.normalized),
                  seen.insert(program.itemID).inserted else { continue }
            byChannel[channelID, default: []].append(program)
        }
        return LiveTVLineup(
            provider: source,
            guides: channels.map { channel in
                LiveChannelGuide(
                    channel: channel,
                    programs: (byChannel[JellyfinID.normalized(channel.id)] ?? [])
                        .sorted { ($0.beginsAt ?? .distantPast) < ($1.beginsAt ?? .distantPast) }
                )
            }
        )
    }

    // MARK: Recordings

    /// The recording of `program` among `recordings`, by title and time.
    ///
    /// Measured on 12.4: while it records, an entry is a `Recording` with
    /// `ChannelName`, `StartDate` and `EndDate` (`ChannelId` null); once done
    /// it is a plain `Movie` / `Episode` in the recordings folder that keeps
    /// only its title, `DateCreated` (when recording began, so the start less
    /// any padding) and `RunTimeTicks`. So: the show's title, a start (or
    /// creation) from `recordingLeadIn` before the airing to before its end,
    /// and, when the recording's end is known (`EndDate`, or creation plus
    /// runtime), a recording that covers the airing's midpoint, so a padded
    /// start does not also claim the airing before; the channel too when the
    /// entry still names it. A failed or cancelled recording is none.
    static func recording(for program: LiveProgram, in recordings: [JellyfinRecordingDTO]) -> JellyfinRecordingDTO? {
        guard let begins = program.beginsAt, let ends = program.endsAt else { return nil }
        let titles = Set([program.seriesTitle, program.title.nilIfEmpty].compactMap { $0?.lowercased() })
        let channelID = program.channelIdentifier.map(JellyfinID.normalized)
        let channelName = program.primaryAiring?.channelTitle?.nilIfEmpty
        return recordings.first { recording in
            guard !unplayableRecordingStatuses.contains(recording.status ?? "") else { return false }
            let names = [recording.item.seriesName, recording.item.name].compactMap { $0?.nilIfEmpty?.lowercased() }
            guard names.contains(where: titles.contains),
                  let start = recording.startDate?.date ?? recording.item.dateCreated?.date,
                  start >= begins.addingTimeInterval(-recordingLeadIn), start < ends else { return false }
            let midpoint = begins.addingTimeInterval(ends.timeIntervalSince(begins) / 2)
            let end = recording.endDate?.date ?? recording.item.runTimeTicks.map { start.addingTimeInterval($0.seconds) }
            if let end, start > midpoint || end < midpoint { return false }
            if let id = recording.channelID?.nilIfEmpty, let channelID {
                return JellyfinID.same(id, channelID)
            }
            if let name = recording.channelName?.nilIfEmpty, let channelName {
                return name.caseInsensitiveCompare(channelName) == .orderedSame
            }
            return true
        }
    }

    /// The most a recording may start before its airing (pre-padding).
    static let recordingLeadIn: TimeInterval = 15 * 60

    private static let unplayableRecordingStatuses: Set<String> = ["Cancelled", "Error", "ConflictedNotOk"]

    // MARK: Tune

    /// The `PlaybackInfo` body that opens the channel's live stream and asks
    /// for HLS in MPEG-TS: what a Jellyfin tuner stream is served as (live
    /// transcodes are TS unless the tuner allows fMP4), and what AVPlayer
    /// plays from TS: H.264 with AAC, AC-3 or E-AC-3. `copies` lets the
    /// server copy what already fits (measured: H.264 + AAC from an M3U
    /// tuner is copied both ways); false forces the re-encode.
    static func tuneRequest(copies: Bool) -> JellyfinPlaybackInfoRequestDTO {
        let transcoding = JellyfinTranscodingProfileDTO(
            protocol: "hls",
            container: "ts",
            videoCodec: "h264",
            audioCodec: copies ? "aac,ac3,eac3" : "aac",
            maxAudioChannels: copies ? "6" : "2",
            minSegments: 1,
            breakOnNonKeyFrames: false
        )
        var profile = JellyfinDeviceProfileDTO(
            name: "Dusk",
            directPlayProfiles: [],
            transcodingProfiles: [transcoding]
        )
        profile.maxStreamingBitrate = JellyfinStreamProfile.uncappedBitrate
        var request = JellyfinPlaybackInfoRequestDTO(
            mediaSourceID: nil,
            audioStreamIndex: nil,
            subtitleStreamIndex: nil,
            deviceProfile: profile
        )
        request.maxStreamingBitrate = JellyfinStreamProfile.uncappedBitrate
        request.autoOpenLiveStream = true
        request.enableDirectPlay = false
        request.enableDirectStream = false
        request.enableTranscoding = true
        request.allowVideoStreamCopy = copies
        request.allowAudioStreamCopy = copies
        return request
    }

    /// Whether the tuned stream's video is copied into the HLS (`copies` and
    /// a source in a codec the request lets through).
    static func copiesVideo(_ source: JellyfinMediaSourceDTO, copies: Bool) -> Bool {
        copies && JellyfinCodecAliases.codec(source.streams.first { $0.type == .video }?.codec) == "h264"
    }

    /// What the HLS delivers, not what the tuner sends: the source's codecs
    /// when they are copied, else the re-encode's. A live stream's streams
    /// all carry `Index` -1, so none are mapped (they would share one id).
    static func tunedMedia(_ source: JellyfinMediaSourceDTO, copies: Bool) -> MediaVersion {
        let sourceID = JellyfinID.normalized(source.id)
        let video = source.streams.first { $0.type == .video }
        let audio = source.streams.first { $0.type == .audio }
        let sourceAudio = JellyfinCodecAliases.codec(audio?.codec)
        let copiesAudio = copies && ["aac", "ac3", "eac3"].contains(sourceAudio ?? "")
        let part = MediaPart(
            id: sourceID,
            key: "",
            file: nil,
            size: nil,
            container: "mpegts",
            duration: nil,
            videoProfile: nil,
            audioProfile: nil,
            accessible: true,
            exists: true,
            streams: []
        )
        return MediaVersion(
            id: sourceID,
            container: "hls",
            videoCodec: "h264",
            audioCodec: copiesAudio ? sourceAudio : "aac",
            videoResolution: JellyfinMediaMapper.videoResolution(width: video?.width, height: video?.height),
            videoProfile: nil,
            audioProfile: nil,
            audioChannels: copiesAudio ? audio?.channels : min(audio?.channels ?? 2, 2),
            width: video?.width,
            height: video?.height,
            bitrate: JellyfinMediaMapper.kilobits(source.bitrate),
            duration: nil,
            optimizedForStreaming: nil,
            parts: [part]
        )
    }
}

/// What a Jellyfin live session's progress reports carry
/// (`LiveTuneResult.reportKey` → `PlaybackReport.liveSessionPath`): the
/// channel the reports name (the coordinator's item id is the guide entry)
/// and the opened stream, which the stopped report closes.
struct JellyfinLiveReportKey: Hashable, Sendable {
    let channelID: String
    let liveStreamID: String

    private static let prefix = "jellyfin-live:"

    init(channelID: String, liveStreamID: String) {
        self.channelID = JellyfinID.normalized(channelID)
        self.liveStreamID = liveStreamID
    }

    init?(rawValue: String?) {
        guard let rawValue, rawValue.hasPrefix(Self.prefix) else { return nil }
        let parts = rawValue.dropFirst(Self.prefix.count).split(separator: ":", maxSplits: 1)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(channelID: String(parts[0]), liveStreamID: String(parts[1]))
    }

    var rawValue: String { "\(Self.prefix)\(channelID):\(liveStreamID)" }
}
