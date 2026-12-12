import Foundation

struct PlaybackAttemptContext: Sendable {
    let attemptID: UUID
    let title: String
    let itemID: String
    let engine: PlaybackEngineType
    let resolverReason: String
    let mediaID: String
    let partID: String
    let sanitizedPlaybackURL: String

    var attemptLabel: String {
        attemptID.uuidString
    }
}

/// The little we know about an item at the instant the user presses Play,
/// used to fill the loading screen before `getMediaDetails` returns. Carries
/// relative Plex art paths rather than resolved URLs so the loading view can
/// size them itself via `MediaService.imageURL(for:size:)`.
struct PlaybackPlaceholder: Sendable {
    /// How the loading screen leads. Library items lead with their poster;
    /// Live TV leads with the channel, whose logo is the one image that is
    /// reliably present — program art frequently is not, and a 2:3 poster
    /// frame around a missing program image is just an empty rectangle.
    enum Artwork: Sendable {
        case poster
        case liveChannel(logoPath: String?)
    }

    let title: String
    let subtitle: String?
    let posterPath: String?
    let backdropPath: String?
    let artwork: Artwork
    /// The server the art paths belong to. Image paths are server-relative, so
    /// the loading screen has to ask that server for them rather than whichever
    /// one happens to be primary.
    let serverID: String?

    init(
        title: String,
        subtitle: String?,
        posterPath: String?,
        backdropPath: String?,
        artwork: Artwork = .poster,
        serverID: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.artwork = artwork
        self.serverID = serverID
    }
}

extension PlaybackPlaceholder {
    init(item: MediaItem) {
        self.init(
            title: item.continueWatchingDisplayTitle,
            subtitle: item.standardPosterSubtitle,
            posterPath: item.preferredPoster?.locator,
            backdropPath: item.preferredLandscape?.locator,
            serverID: item.serverID
        )
    }

    init(queueItem item: PlaybackQueueItem) {
        if item.isEpisode {
            self.init(
                title: item.grandparentTitle ?? item.title,
                subtitle: item.upNextDetailLabel ?? item.title,
                posterPath: item.grandparentThumb ?? item.thumb ?? item.art,
                backdropPath: item.thumb ?? item.art ?? item.grandparentThumb,
                serverID: item.serverID
            )
        } else {
            self.init(
                title: item.title,
                subtitle: item.upNextDetailLabel,
                posterPath: item.thumb ?? item.art,
                backdropPath: item.art ?? item.thumb,
                serverID: item.serverID
            )
        }
    }

    init(episode: Episode) {
        self.init(
            title: episode.grandparentTitle ?? episode.title,
            subtitle: MediaTextFormatter.seasonEpisodeLabel(
                season: episode.parentIndex,
                episode: episode.index
            ) ?? episode.title,
            posterPath: episode.grandparentThumb ?? episode.thumb ?? episode.art,
            backdropPath: episode.thumb ?? episode.art ?? episode.grandparentThumb,
            serverID: episode.serverID
        )
    }

    init(details: MediaDetails) {
        switch details.type {
        case .episode:
            self.init(
                title: details.grandparentTitle ?? details.title,
                subtitle: MediaTextFormatter.seasonEpisodeLabel(
                    season: details.parentIndex,
                    episode: details.index
                ) ?? details.title,
                posterPath: details.grandparentThumb ?? details.parentThumb ?? details.thumb ?? details.art,
                backdropPath: details.art ?? details.thumb ?? details.grandparentThumb,
                serverID: details.serverID
            )
        default:
            self.init(
                title: details.title,
                subtitle: MediaTextFormatter.joinedWithEdition(details.year.map(String.init), edition: details.editionTitle),
                posterPath: details.thumb ?? details.art,
                backdropPath: details.art ?? details.thumb,
                serverID: details.serverID
            )
        }
    }
}

/// What the engine needs to know to ask for a stutter transcode.
struct StutterTranscodeContext: Sendable, Equatable {
    /// The server flags the playing video as interlaced.
    var isInterlaced: Bool

    /// The context for a session, or nil when a stutter transcode must not
    /// happen: the setting is off, the session is not an online direct play,
    /// or the video is HDR or Dolby Vision (the transcode is H.264 SDR and
    /// would cost the HDR picture; such files play through AVPlayer anyway).
    static func make(enabled: Bool, decision: PlaybackDecision, part: MediaPart) -> StutterTranscodeContext? {
        guard enabled, decision.isDirectPlay, !StreamResolver.containsHDRVideo(inPart: part) else { return nil }
        return StutterTranscodeContext(isInterlaced: StreamResolver.containsInterlacedVideo(inPart: part))
    }
}

struct PlaybackSource: Sendable {
    let url: URL
    let startPosition: TimeInterval?
    /// Replacement handoffs normally resume immediately. AirPlay route/track
    /// changes preserve an explicitly paused session by loading without autoplay.
    var shouldAutoPlay: Bool = true
    let context: PlaybackAttemptContext
    /// Position of the automatically preferred audio stream among the part's
    /// audio streams (libvlc `:audio-track` semantics), computed from Plex
    /// metadata BEFORE playback starts. VLCKit passes it as a media option so
    /// the audio output opens directly on the winning track. Switching tracks
    /// after start restarts libvlc's audio output for the format change, and
    /// a restart landing in the startup window can leave playback silent
    /// until a manual pause/resume — pre-selecting removes the switch
    /// entirely. `nil` leaves the container/libvlc default untouched.
    var preferredAudioTrackPosition: Int? = nil
    /// Channel count of the audio stream playback is expected to open on, from
    /// Plex metadata, resolved BEFORE the engine sees a single track. tvOS needs
    /// it that early: libvlc reads the route's `maximumOutputNumberOfChannels`
    /// while bringing its audio output up, and if the session has not been
    /// opened to multichannel by then it locks the output to stereo and folds
    /// 5.1/7.1 down in software for the rest of the session (see
    /// `VLCKitEngine.configureAudioOutputPolicy`). The engine's own track list
    /// only arrives after that decision has already been made. `nil` when the
    /// metadata does not say.
    var preferredAudioChannelCount: Int? = nil
    /// Where the bytes come from (downloaded file / LAN server / remote
    /// server), resolved by the coordinator. VLCKit sizes its protective
    /// caching — and with it the audible start/seek latency — from this.
    /// Remote is the safe default for callers that cannot tell.
    var locality: PlaybackSourceLocality = .remoteNetwork
    /// Restore the Dolby Atmos signaling Plex's fMP4 remux drops (through
    /// `RemuxHLSLoader`). AVPlayer only; `.spatialAudio` sessions whose audio
    /// is Dolby Atmos.
    var restoresDolbyAtmos = false
    /// Restore Dolby Vision signaling on the remuxed video (through
    /// `RemuxHLSLoader`). AVPlayer only; `.spatialAudio` sessions of Dolby
    /// Vision profile 5 and 8.1/8.4.
    var dolbyVisionRemux: DolbyVisionConfiguration? = nil
    /// Convert a Dolby Vision profile 7 remux to this 8.1 configuration on
    /// device (through `DolbyVision7HLSProxy`, which also restores Atmos).
    /// AVPlayer only; nil for every other session.
    var dolbyVision7Conversion: DolbyVisionConfiguration? = nil
    /// `CODECS` for the remux variant when Plex's master omits it
    /// (`RemuxVariantCodecs`); set only with Dolby Vision signaling.
    var remuxVariantCodecs: String? = nil

    /// Startup recovery rungs after a failed HDR signaling/remux attempt.
    var hdrRemuxFallback: HDRRemuxFallback? = nil
    /// Retag a `hev1` HEVC init segment `hvc1` (through `RemuxHLSLoader`).
    /// AVPlayer only; `.spatialAudio` sessions of a hev1 MP4 without Dolby
    /// Vision signaling.
    var retagsHEV1SampleEntry = false
    /// Relay the video segments through `RemuxSegmentRelay` to repair the
    /// first keyframe timestamp Plex misplaces in each segment of an
    /// open-GOP copy (`RemuxKeyframeTimestampRepair`). AVPlayer only; every
    /// `.spatialAudio` (video copy) session. The Dolby Vision 7 proxy repairs
    /// its segments itself.
    var repairsKeyframeTimestamps = false
    /// Where the server's credential may travel: the engines and
    /// `RemuxHLSLoader` refuse a request it does not allow. The default is the
    /// Plex policy every source carried before providers; the coordinator
    /// sets the playing server's own.
    var credentialPolicy: any CredentialTransportPolicy = TransportSecurity.defaultPolicy
    /// What the server's HLS output needs from `RemuxHLSLoader` (which
    /// init-segment patches run). Defaults like `credentialPolicy`.
    var traits: PlaybackTraits = .plex
    /// A server HLS stream whose master must be cut to its first variant
    /// (`PlaybackTraits.remuxNeedsVariantFilter`): never set for Plex.
    var filtersServerVariants = false

    /// The item's duration from the server's metadata. VLCKit falls back to
    /// it when libvlc cannot measure the input (MPEG-TS over HTTP), for the
    /// play bar and to seek by position (`VLCPositionSeekEmulation`).
    var expectedDuration: TimeInterval? = nil
    /// Set when this direct play may leave for a server transcode once the
    /// picture stutters (`VLCStutterTranscodeFallback`): the setting is on
    /// and the item is an online library file. Nil keeps the engine's
    /// recoveries exactly as they are without it.
    var stutterTranscode: StutterTranscodeContext? = nil
    /// The audio the stream should carry: the server's decision on a remux
    /// (codec and channel count), the file's own track on direct play. Nil
    /// for every other session. AVPlayer falls back to it in Playback Info
    /// when its own track read is empty, and the hidden spatialisation
    /// switch keys off it (`AVPlayerAudioDebugSwitches`).
    var expectedAudio: PlaybackAudioDelivery? = nil

    /// Route the HLS playlists and init segment through `RemuxHLSLoader`.
    var usesRemuxHLSLoader: Bool {
        (restoresDolbyAtmos || dolbyVisionRemux != nil || retagsHEV1SampleEntry || repairsKeyframeTimestamps
            || filtersServerVariants)
            && dolbyVision7Conversion == nil
    }
    /// Present only for a tuned Plex Live TV session. The player uses it for
    /// channel identity, channel switching, and live-window seek semantics.
    var liveTVContext: LivePlaybackContext? = nil
    /// Present only for an IPTV channel. Always AVPlayer: the engine opens it
    /// with the source's headers and a FairPlay key session (`IPTVAsset`).
    var iptvStream: IPTVPlayableChannel? = nil
    /// Present only for a past IPTV programme played back (catch-up): what
    /// the on-demand player's header names, since there are no Plex details.
    var iptvCatchUp: IPTVCatchUpPlayback? = nil

    /// A live window that only grows: a tuned Plex channel or a live IPTV
    /// channel (not a catch-up programme).
    var isLiveStream: Bool {
        liveTVContext != nil || (iptvStream.map { !$0.isCatchUp } ?? false)
    }
}

struct IPTVCatchUpPlayback: Sendable, Hashable {
    let program: LiveProgram
    /// "Channel · Tue 18:00".
    let subtitle: String
}

struct PlaybackDebugInfo: Sendable {
    let title: String
    let engine: PlaybackEngineType
    let decision: PlaybackDecision
    let media: MediaVersion
    let part: MediaPart
    let attemptID: UUID
    let resolverReason: String
    let sanitizedPlaybackURL: String

    var engineLabel: String {
        switch engine {
        case .avPlayer: "AVPlayer"
        case .vlcKit: "VLCKit"
        }
    }

    var transcodeLabel: String {
        switch decision {
        case .directPlay, .localDownload:
            "No"
        case let .transcode(preset):
            preset.displayName
        case .serverStream:
            StreamResolver.containsAV1(media) ? "Video Conversion (HLS)" : "Direct Stream (HLS)"
        case .spatialAudio:
            "Remux (HLS, original quality)"
        case .airPlay:
            "AirPlay HLS"
        case .liveTV:
            "Live HLS"
        }
    }

    var directPlayLabel: String {
        switch decision {
        case .directPlay:
            "Yes"
        case .localDownload:
            "Local"
        case .transcode, .serverStream, .spatialAudio, .airPlay, .liveTV:
            "No"
        }
    }

    var decisionLabel: String {
        switch decision {
        case .directPlay: "Direct Play"
        case .localDownload: "Local Download"
        case let .transcode(preset): "Transcode \(preset.displayName)"
        case .serverStream: "Server Stream (HLS)"
        case .spatialAudio: StreamResolver.containsAV1(media) ? "AV1 Remux (HLS)" : "Dolby Atmos / Spatial Audio (HLS)"
        case .airPlay: "AirPlay (HLS)"
        case .liveTV: "Live TV"
        }
    }

    var qualityPreset: PlaybackQualityPreset {
        switch decision {
        case .directPlay, .localDownload, .airPlay, .liveTV:
            .original
        case let .transcode(preset):
            preset
        case .serverStream, .spatialAudio:
            // The server copies the original video track when it can, so the
            // effective quality is the original's; no preset cap applies.
            .original
        }
    }

    var availableQualityPresets: [PlaybackQualityPreset] {
        PlaybackQualityPreset.displayOrder(forOriginalMedia: media)
    }

    var canSelectPlaybackQuality: Bool {
        switch decision {
        case .localDownload, .airPlay, .liveTV:
            false
        case .directPlay, .transcode, .serverStream, .spatialAudio:
            true
        }
    }

    var canLoadScrubPreviews: Bool {
        switch decision {
        case .localDownload, .liveTV:
            false
        case .directPlay, .transcode, .serverStream, .spatialAudio, .airPlay:
            true
        }
    }

    var containerLabel: String {
        (part.container ?? media.container ?? "Unknown").uppercased()
    }

    var resolutionLabel: String {
        if let width = media.width, let height = media.height {
            return "\(width)x\(height)"
        }
        if let height = media.height {
            return "\(height)p"
        }
        if let resolution = media.videoResolution {
            return resolution.uppercased()
        }
        return "Unknown"
    }

    var bitrateLabel: String {
        if let bitrate = media.bitrate {
            return Self.formatBitrateKbps(bitrate)
        }
        if let bitrate = selectedVideoStream?.bitrate {
            return Self.formatBitrateKbps(bitrate)
        }
        return "Unknown"
    }

    var videoLabel: String {
        let rawCodec = selectedVideoStream?.codec ?? media.videoCodec
        let codec = StreamResolver.isAV1Codec(rawCodec) ? "AV1" : rawCodec?.uppercased() ?? "Unknown"
        if let profile = media.videoProfile?.uppercased() {
            return "\(codec) (\(profile))"
        }
        return codec
    }

    var audioLabel: String {
        let codec = media.audioCodec?.uppercased() ?? selectedAudioStream?.codec?.uppercased() ?? "Unknown"
        let channels = media.audioChannels ?? selectedAudioStream?.channels
        if let channels {
            return "\(codec) \(channels)ch"
        }
        return codec
    }

    /// What the engine decodes, which a remux can make differ from the
    /// source (`audioLabel`): AVPlayer's reading of the playing audio track,
    /// or the source track itself when VLCKit decodes the file directly.
    /// "Unknown" until the first segment's track appears, and for VLCKit
    /// server streams, whose decoded format libvlc does not expose here.
    func deliveredAudioLabel(live: PlaybackAudioDelivery?) -> String {
        if engine == .vlcKit {
            switch decision {
            case .directPlay, .localDownload: return "\(audioLabel) · decoded by VLCKit"
            default: return "Unknown"
            }
        }
        return live?.summary ?? "Unknown"
    }

    var fileSizeLabel: String {
        guard let size = part.size else { return "Unknown" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var subtitleLabel: String {
        guard let subtitle = selectedSubtitleStream else { return "None" }
        return subtitle.extendedDisplayTitle ?? subtitle.displayTitle ?? subtitle.codec?.uppercased() ?? "Selected"
    }

    var attemptLabel: String {
        attemptID.uuidString
    }

    var resolverLabel: String {
        resolverReason
    }

    var urlLabel: String {
        sanitizedPlaybackURL
    }

    private var selectedVideoStream: MediaStream? {
        part.streams.first { $0.kind == .video }
    }

    private var selectedAudioStream: MediaStream? {
        part.streams.first { $0.kind == .audio && ($0.isServerSelected ?? false) }
            ?? part.streams.first { $0.kind == .audio }
    }

    private var selectedSubtitleStream: MediaStream? {
        part.streams.first { $0.kind == .subtitle && ($0.isServerSelected ?? false) }
    }

    private static func formatBitrateKbps(_ value: Int) -> String {
        if value >= 1_000 {
            return String(format: "%.1f Mbps", Double(value) / 1_000.0)
        }
        return "\(value) kbps"
    }
}

/// Bounded HDR startup recovery. Both rungs require copied video; the second
/// lets Plex replace problematic audio with E-AC-3 before the VLC last resort.
enum HDRRemuxFallback: Sendable {
    case copiedAudio
    case convertedAudio
}

enum PlaybackDecision: Sendable, Equatable {
    case directPlay
    case localDownload
    case transcode(PlaybackQualityPreset)
    /// Delivery-ladder rung below direct play: the server packages the item as
    /// HLS with direct-stream enabled (video/audio copied when possible, only
    /// re-encoded when it must be). No quality preset applies — the video
    /// quality stays the original's.
    case serverStream
    /// Explicit external-playback delivery: Plex packages the selected version
    /// as receiver-compatible HLS and AVPlayer hands it to the AirPlay route.
    case airPlay
    /// Plex DVR tune session delivered as a sliding HLS time-shift window.
    case liveTV
    /// Dolby Atmos / spatial-audio delivery: Plex remuxes (copies) a file only
    /// VLCKit could direct play into fMP4 HLS for AVPlayer, which is what
    /// renders Atmos over HDMI and spatial audio on AirPods. Original quality;
    /// see `StreamIntent.losslessRemux` and `.convertedAudioRemux`.
    case spatialAudio
}

extension PlaybackDecision {
    var isDirectPlay: Bool {
        if case .directPlay = self { return true }
        return false
    }

    var isSpatialAudio: Bool {
        if case .spatialAudio = self { return true }
        return false
    }

    /// A server HLS stream AVPlayer loads itself: a remux, the server-stream
    /// rung or a manual quality. Not AirPlay (the receiver fetches the URL)
    /// and not Live TV.
    var isServerHLSStream: Bool {
        switch self {
        case .spatialAudio, .serverStream, .transcode: true
        case .directPlay, .localDownload, .airPlay, .liveTV: false
        }
    }
}

enum PlaybackQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case original
    case p1080_20Mbps
    case p1080_12Mbps
    case p1080_10Mbps
    case p1080_8Mbps
    case p720_4Mbps
    case p720_3Mbps
    case p720_2Mbps
    case p480_1_5Mbps
    case p320_720Kbps
    case p240_320Kbps

    var id: String { rawValue }

    var isOriginal: Bool {
        self == .original
    }

    var displayName: String {
        switch self {
        case .original: "Original"
        case .p1080_20Mbps: "1080p • 20 Mbps"
        case .p1080_12Mbps: "1080p • 12 Mbps"
        case .p1080_10Mbps: "1080p • 10 Mbps"
        case .p1080_8Mbps: "1080p • 8 Mbps"
        case .p720_4Mbps: "720p • 4 Mbps"
        case .p720_3Mbps: "720p • 3 Mbps"
        case .p720_2Mbps: "720p • 2 Mbps"
        case .p480_1_5Mbps: "480p • 1.5 Mbps"
        case .p320_720Kbps: "320p • 720 kbps"
        case .p240_320Kbps: "240p • 320 kbps"
        }
    }

    var detailTitle: String? {
        switch self {
        case .original:
            "Direct Play"
        default:
            "Transcoded"
        }
    }

    var videoHeight: Int? {
        switch self {
        case .original: nil
        case .p1080_20Mbps, .p1080_12Mbps, .p1080_10Mbps, .p1080_8Mbps:
            1080
        case .p720_4Mbps, .p720_3Mbps, .p720_2Mbps:
            720
        case .p480_1_5Mbps:
            480
        case .p320_720Kbps:
            320
        case .p240_320Kbps:
            240
        }
    }

    var videoBitrateKbps: Int? {
        switch self {
        case .original: nil
        case .p1080_20Mbps: 20_000
        case .p1080_12Mbps: 12_000
        case .p1080_10Mbps: 10_000
        case .p1080_8Mbps: 8_000
        case .p720_4Mbps: 4_000
        case .p720_3Mbps: 3_000
        case .p720_2Mbps: 2_000
        case .p480_1_5Mbps: 1_500
        case .p320_720Kbps: 720
        case .p240_320Kbps: 320
        }
    }

    var videoResolution: String? {
        switch self {
        case .original: nil
        case .p1080_20Mbps, .p1080_12Mbps, .p1080_10Mbps, .p1080_8Mbps:
            "1920x1080"
        case .p720_4Mbps, .p720_3Mbps, .p720_2Mbps:
            "1280x720"
        case .p480_1_5Mbps:
            "720x480"
        case .p320_720Kbps:
            "576x320"
        case .p240_320Kbps:
            "420x240"
        }
    }

    var videoQuality: Int? {
        switch self {
        case .original: nil
        case .p1080_20Mbps: 100
        case .p1080_12Mbps: 90
        case .p1080_10Mbps: 75
        case .p1080_8Mbps: 60
        case .p720_4Mbps: 100
        case .p720_3Mbps: 75
        case .p720_2Mbps: 60
        case .p480_1_5Mbps: 60
        case .p320_720Kbps: 40
        case .p240_320Kbps: 30
        }
    }

    static let displayOrder: [PlaybackQualityPreset] = [
        .original,
        .p1080_20Mbps,
        .p1080_12Mbps,
        .p1080_10Mbps,
        .p1080_8Mbps,
        .p720_4Mbps,
        .p720_3Mbps,
        .p720_2Mbps,
        .p480_1_5Mbps,
        .p320_720Kbps,
        .p240_320Kbps,
    ]

    static func displayOrder(forOriginalMedia media: MediaVersion) -> [PlaybackQualityPreset] {
        let videoStreams = media.parts.flatMap { $0.streams }.filter { $0.kind == .video }
        let originalHeight = media.height
            ?? videoStreams.compactMap(\.height).first
            ?? height(fromVideoResolution: media.videoResolution)
        let originalBitrate = media.bitrate ?? videoStreams.compactMap(\.bitrate).first

        return displayOrder.filter { preset in
            preset.isOriginal || preset.isBelowOriginal(height: originalHeight, bitrate: originalBitrate)
        }
    }

    private func isBelowOriginal(height originalHeight: Int?, bitrate originalBitrate: Int?) -> Bool {
        guard let presetHeight = videoHeight else { return true }

        if let originalHeight {
            if presetHeight < originalHeight {
                return true
            }

            if presetHeight > originalHeight {
                return false
            }

            guard let presetBitrate = videoBitrateKbps,
                  let originalBitrate else {
                return false
            }

            return presetBitrate < originalBitrate
        }

        guard let presetBitrate = videoBitrateKbps,
              let originalBitrate else {
            return true
        }

        return presetBitrate < originalBitrate
    }

    private static func height(fromVideoResolution videoResolution: String?) -> Int? {
        guard let videoResolution else { return nil }

        let normalized = videoResolution.lowercased()
        if normalized.contains("4k") || normalized.contains("uhd") {
            return 2160
        }

        if normalized.contains("1080") { return 1080 }
        if normalized.contains("720") { return 720 }
        if normalized.contains("576") { return 576 }
        if normalized.contains("480") || normalized.contains("sd") { return 480 }
        if normalized.contains("320") { return 320 }
        if normalized.contains("240") { return 240 }

        return nil
    }
}

struct UpNextPresentation: Sendable {
    enum Source: Sendable {
        case playbackEnded
    }

    var item: PlaybackQueueItem
    /// Where the item sits in the playback queue; nil outside a playlist
    /// session (the next episode of the show).
    var queueIndex: Int? = nil
    /// The playlist being played through, for the "Next in …" eyebrow.
    var queueTitle: String? = nil
    let source: Source
    var shouldAutoplay: Bool
    let countdownDuration: Int
    var countdownStartedAt: Date?
    var secondsRemaining: Int?
    var autoplayProgress: Double?
    let autoplayBlockedByPassoutProtection: Bool
    let passoutProtectionEpisodeLimit: Int?
    var isStarting = false
    var errorMessage: String?
}

/// Where an Up Next countdown is, as a value that only changes when the
/// countdown starts, pauses, resumes or ends. `UpNextCountdownSweep` hands it to
/// Core Animation, so the sweep needs no per-frame or per-tick work on the main
/// thread and nothing has to republish a progress fraction to move it.
struct UpNextCountdownClock: Equatable, Sendable {
    let duration: TimeInterval
    /// Time counted up to `runningSince`, or in total while frozen.
    var elapsed: TimeInterval = 0
    /// Nil while frozen.
    var runningSince: Date?

    func elapsed(at date: Date) -> TimeInterval {
        let running = runningSince.map { max(date.timeIntervalSince($0), 0) } ?? 0
        return min(max(elapsed + running, 0), duration)
    }

    /// 0...1. A countdown of no length is already over.
    func progress(at date: Date) -> Double {
        duration > 0 ? elapsed(at: date) / duration : 1
    }

    /// The whole seconds a viewer reads: 15 until the first second has passed,
    /// 1 during the last one.
    func secondsRemaining(at date: Date) -> Int {
        max(0, Int(ceil(duration - elapsed(at: date))))
    }

    mutating func resume(at date: Date) {
        if runningSince == nil { runningSince = date }
    }

    mutating func freeze(at date: Date) {
        guard runningSince != nil else { return }
        elapsed = elapsed(at: date)
        runningSince = nil
    }

    mutating func finish() {
        elapsed = duration
        runningSince = nil
    }
}

/// The small bottom-right "next episode" poster shown over the play bar once
/// the credits marker is reached. It replaces the old "Skip Credits" button and
/// stays visible until the episode ends (or the user acts on it). Its `mode`
/// captures how the session should continue, derived once from preferences when
/// the credits marker is first reached:
///
/// - `timedAutoplay`: continuous play + auto-skip credits are both on. A visible
///   countdown runs from the credits marker; when it ends the next episode plays
///   immediately, skipping the rest of the credits and never showing the
///   full-screen Up Next screen.
/// - `autoAdvanceAtEnd`: continuous play on, auto-skip credits off. No countdown;
///   the credits play out and the next episode starts at the natural episode end
///   without the full-screen Up Next screen.
/// - `manual`: continuous play off, or the passout-protection streak was hit. No
///   countdown and no automatic advance; the natural episode end shows the
///   full-screen Up Next screen ("Are You Still Watching?" / "Autoplay Paused").
///
/// In every mode, tapping the poster plays the next episode now, and dragging it
/// down (iOS) / swiping down (tvOS) cancels any timer and opens the full-screen
/// Up Next screen with no countdown so the user can wait indefinitely.
/// Which way the player's Previous / Next Episode controls step.
enum AdjacentEpisodeDirection: Sendable {
    case previous
    case next
}

/// Previous / Next targets for the item now playing: the neighbouring
/// episodes of the show, or the neighbouring playlist items in a queue
/// session. Resolved once per item
/// (`PlaybackCoordinator.refreshAdjacentEpisodesIfNeeded`); a Quality switch
/// or a delivery fallback of the same item keeps them.
struct PlaybackAdjacentEpisodes: Sendable {
    struct Neighbour: Sendable {
        let item: PlaybackQueueItem
        /// The neighbour's position in the playback queue (queue sessions).
        var queueIndex: Int? = nil
    }

    let itemID: MediaItemID
    /// The queue position they were read for. A playlist may hold the same
    /// item twice in a row, so the item alone cannot say they are stale.
    var queuePosition: Int? = nil
    /// False while the lookup is still running.
    var isResolved = false
    var previous: Neighbour?
    var next: Neighbour?
    /// True when the show's online episode lookup answered, so `next` is the
    /// same episode `MediaService.getNextEpisode` would return and Up Next can
    /// use it without asking the server again. False for the downloaded-only
    /// fallback (offline, or a failed lookup) and for queue sessions.
    var isOnlineEpisodeLookup = false

    func episode(_ direction: AdjacentEpisodeDirection) -> PlaybackQueueItem? {
        neighbour(direction)?.item
    }

    func neighbour(_ direction: AdjacentEpisodeDirection) -> Neighbour? {
        switch direction {
        case .previous: previous
        case .next: next
        }
    }
}

struct UpNextPosterPresentation: Sendable {
    enum Mode: Sendable, Equatable {
        case timedAutoplay(countdown: Int)
        case autoAdvanceAtEnd
        case manual

        var isTimed: Bool {
            if case .timedAutoplay = self { return true }
            return false
        }
    }

    var item: PlaybackQueueItem
    /// See `UpNextPresentation.queueIndex` / `queueTitle`.
    var queueIndex: Int? = nil
    var queueTitle: String? = nil
    /// `var` so Back on tvOS can turn a running countdown into
    /// `autoAdvanceAtEnd` (`PlaybackCoordinator.haltUpNextPosterCountdown`).
    var mode: Mode
    /// Identifies the credits marker that triggered this poster, so repeat
    /// notifications for the same marker don't re-resolve the next episode.
    let creditsMarkerID: String
    /// The credits point is Dusk's guess (no Plex credits marker), so the
    /// poster shows the compact pill rather than the big card (#84).
    var isEstimatedCredits = false
    var secondsRemaining: Int?
    var countdownClock: UpNextCountdownClock?
    var isStarting = false

    var isTimed: Bool { mode.isTimed }

    /// Whether the natural episode end should advance directly to the next
    /// episode (no full-screen Up Next screen) rather than surfacing it.
    var autoAdvancesAtEnd: Bool {
        switch mode {
        case .timedAutoplay, .autoAdvanceAtEnd:
            return true
        case .manual:
            return false
        }
    }
}
