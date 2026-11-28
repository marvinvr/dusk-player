import Foundation
import OSLog

private let jellyfinLiveTVLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
    category: "JellyfinLiveTV"
)

/// Jellyfin's `LiveTVProviding` (02 §15, 04 §14): one Live TV per server, its
/// channels (`/LiveTv/Channels`), the guide (`POST /LiveTv/Programs`),
/// recordings as catch-up (`/LiveTv/Recordings`) and the tune
/// (`PlaybackInfo` on the channel with `AutoOpenLiveStream`).
///
/// - A server has Live TV when the user may watch it and it has a channel.
///   `/LiveTv/Info` cannot say: `IsEnabled` is always true and `Tuners` is
///   empty even with a tuner.
/// - The tune opens a live stream on the server and plays its HLS
///   (`TranscodingUrl`), never the tuner's own URL. The stream ends with the
///   session: the stopped report names it (`JellyfinLiveReportKey`), which
///   ends the ffmpeg job and closes the stream; a tune the player never used
///   is closed by `release`.
/// - No tuner devices: channels carry no grouping, so the guide is one section.
@MainActor
struct JellyfinLiveTV: LiveTVProviding {
    let server: JellyfinServerProvider

    nonisolated init(server: JellyfinServerProvider) {
        self.server = server
    }

    private typealias Mapper = JellyfinLiveTVMapper

    // MARK: - Source, channels, devices

    func source() async throws -> LiveTVProvider? {
        guard server.account.record(forServer: server.descriptor.id)?.policy.enableLiveTvAccess != false else {
            return nil
        }
        let client = try server.client()
        do {
            let channels = try await client.send(JellyfinAPI.channels(
                limit: 1, addCurrentProgram: false, enableFavoriteSorting: false
            ))
            guard (channels.totalRecordCount ?? channels.items.count) > 0 else { return nil }
        } catch let error as JellyfinError where error == .forbidden || error == .notFound {
            return nil
        }
        return Mapper.source(serverID: server.descriptor.id)
    }

    /// In channel-number order, like Plex's lineup (the server puts
    /// favourites first).
    func channels(of source: LiveTVProvider) async throws -> [LiveChannel] {
        let client = try server.client()
        let result = try await client.send(JellyfinAPI.channels(addCurrentProgram: false, enableFavoriteSorting: false))
        return result.items.map(Mapper.channel).enumerated().sorted { lhs, rhs in
            let left = Self.channelSortKey(lhs.element)
            let right = Self.channelSortKey(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left.lexicographicallyPrecedes(right)
        }.map(\.element)
    }

    func devices(of source: LiveTVProvider) async throws -> [LiveTVDevice] { [] }

    // MARK: - Guide

    func onNow(source: LiveTVProvider, channels: [LiveChannel]) async throws -> LiveTVLineup {
        let now = Date.now
        let programs = try await programs(channelIDs: channels.map(\.id), from: now, to: now)
        return lineup(source: source, channels: channels, programs: programs.filter { $0.isAiring(at: now) })
    }

    func airings(source: LiveTVProvider, window: LiveTVGuideWindow) async throws -> [LiveProgram] {
        try await programs(channelIDs: [], from: window.start, to: window.end).filter { window.contains($0) }
    }

    /// One request for every channel and day: the programs query takes any
    /// range, so this never needs one per channel (Plex's fallback).
    func guide(source: LiveTVProvider, channels: [LiveChannel], days: [Date]) async throws -> LiveTVLineup {
        let calendar = Calendar.current
        guard let first = days.min(), let last = days.max() else {
            return lineup(source: source, channels: channels, programs: [])
        }
        let start = calendar.startOfDay(for: first)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last))
            ?? last.addingTimeInterval(24 * 60 * 60)
        let window = LiveTVGuideWindow(start: start, end: end)
        let programs = try await programs(channelIDs: channels.map(\.id), from: start, to: end)
        return lineup(source: source, channels: channels, programs: programs.filter { window.contains($0) })
    }

    nonisolated func lineup(source: LiveTVProvider, channels: [LiveChannel], programs: [LiveProgram]) -> LiveTVLineup {
        Mapper.lineup(source: source, channels: channels, programs: programs)
    }

    /// Entries that end at or after `start` and begin at or before `end`
    /// (both inclusive on the server). No channel ids: every channel.
    private func programs(channelIDs: [String], from start: Date, to end: Date) async throws -> [LiveProgram] {
        let client = try server.client()
        var query = JellyfinProgramsQueryDTO(channelIDs: channelIDs, minEndDate: start, maxStartDate: end)
        query.fields = [.overview, JellyfinItemField(rawValue: "ChannelInfo")]
        query.enableTotalRecordCount = false
        query.enableUserData = false
        return try await client.send(JellyfinAPI.programs(query)).items.compactMap(Mapper.program)
    }

    // MARK: - Recordings

    /// The user's recording of a past airing. One recordings list serves a
    /// whole lookup pass (`JellyfinLiveRecordings`).
    func recording(for program: LiveProgram, source: LiveTVProvider) async throws -> MediaItem? {
        let client = try server.client()
        let key = "\(server.descriptor.id)|\(client.credentials?.userID ?? "")"
        let recordings = try await JellyfinLiveRecordings.shared.recordings(key: key) {
            try await client.send(JellyfinAPI.recordings()).items
        }
        guard let match = Mapper.recording(for: program, in: recordings) else { return nil }
        return JellyfinItemMapper.map(match.item, serverID: server.descriptor.id)
    }

    // MARK: - Tune

    /// `allowsDirectPlay`: the server may copy what fits (an H.264 tuner
    /// stream plays as it is sent); false forces the re-encode, the
    /// coordinator's retry when the copied stream failed.
    func tune(_ channel: LiveChannel, source: LiveTVProvider, allowsDirectPlay: Bool) async throws -> LiveTuneResult {
        let client = try server.client()
        let channelID = JellyfinID.normalized(channel.id)
        let answer = try await client.send(JellyfinAPI.playbackInfo(
            itemID: channelID,
            Mapper.tuneRequest(copies: allowsDirectPlay)
        ))
        guard let mediaSource = answer.mediaSources.first, let liveStreamID = mediaSource.liveStreamID?.nilIfEmpty else {
            jellyfinLiveTVLogger.notice("No live stream for \(channelID, privacy: .public): \(answer.errorCode ?? "none", privacy: .public)")
            throw MediaServiceError.serverMessage("Jellyfin could not tune this channel.")
        }
        func fail(_ error: Error) async -> Error {
            _ = try? await client.send(JellyfinAPI.closeLiveStream(liveStreamID: liveStreamID))
            return error
        }
        guard let transcodingURL = mediaSource.transcodingURL else {
            throw await fail(MediaServiceError.serverMessage("Jellyfin could not tune this channel."))
        }
        let url: URL
        do {
            url = try client.resolveServerURL(transcodingURL)
        } catch {
            throw await fail(MediaServiceError.invalidURL)
        }
        guard JellyfinCredentialPolicy.shared.allowsCredential(in: url) else {
            throw await fail(MediaServiceError.invalidURL)
        }

        // The play session's ping and encoding stop are the playback facet's
        // (`keepAlive` / `close`), keyed by a stream session id of Dusk's.
        let playSessionID = answer.playSessionID?.nilIfEmpty
        let streamSessionID = UUID().uuidString
        if let playSessionID {
            _ = JellyfinServerStreams.shared.register(streamSessionID: streamSessionID, playSessionID: playSessionID)
        }
        let media = Mapper.tunedMedia(mediaSource, copies: allowsDirectPlay)
        let isCopy = Mapper.copiesVideo(mediaSource, copies: allowsDirectPlay)
        jellyfinLiveTVLogger.notice(
            "Tuned \(channelID, privacy: .public) (\(isCopy ? "copy" : "re-encode", privacy: .public)): \(PlaybackURLRedaction.redacted(url.absoluteString), privacy: .public)"
        )
        return LiveTuneResult(
            serverID: server.descriptor.id,
            sessionID: liveStreamID,
            reportKey: JellyfinLiveReportKey(channelID: channelID, liveStreamID: liveStreamID).rawValue,
            playbackSessionIdentifier: playSessionID ?? streamSessionID,
            transcodeSessionID: playSessionID == nil ? nil : streamSessionID,
            playbackURL: url,
            media: media,
            part: media.parts[0],
            isDirectPlay: isCopy
        )
    }

    /// Closes the live stream of a tune whose player never started, and
    /// forgets its play session.
    func release(_ tune: LiveTuneResult) async {
        if let streamSessionID = tune.transcodeSessionID {
            _ = JellyfinServerStreams.shared.close(streamSessionID: streamSessionID)
        }
        guard let client = try? server.client() else { return }
        do {
            _ = try await client.send(JellyfinAPI.closeLiveStream(liveStreamID: tune.sessionID))
        } catch {
            jellyfinLiveTVLogger.error("Closing live stream failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func channelSortKey(_ channel: LiveChannel) -> [Int] {
        let components = (channel.vcn ?? "")
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
        return components.isEmpty ? [Int.max] : components
    }
}

/// The recordings list of each server and user, for a minute: a lookup pass
/// asks once per ended airing, four at a time, and they share one request.
@MainActor
final class JellyfinLiveRecordings {
    static let shared = JellyfinLiveRecordings()

    private var entries: [String: (loadedAt: Date, task: Task<[JellyfinRecordingDTO], Error>)] = [:]
    private static let lifetime: TimeInterval = 60

    func recordings(
        key: String,
        load: @escaping @MainActor () async throws -> [JellyfinRecordingDTO]
    ) async throws -> [JellyfinRecordingDTO] {
        if let entry = entries[key], Date.now.timeIntervalSince(entry.loadedAt) < Self.lifetime {
            return try await entry.task.value
        }
        let task = Task { try await load() }
        entries[key] = (.now, task)
        do {
            return try await task.value
        } catch {
            if entries[key]?.task == task { entries[key] = nil }
            throw error
        }
    }
}
