import Foundation

/// The complete vocabulary of error reports. Like `AnalyticsEventName`, a
/// report can only be one of these; it goes over the wire as a Rybbit `error`
/// event whose name is the raw value. See `docs/analytics.md` → Error reports.
enum AnalyticsErrorCategory: String, CaseIterable, Sendable {
    /// No server could start the item: the viewer saw the error screen.
    /// `reason`: `remote_refused` or `all_candidates_failed`; `count`: servers tried.
    case playbackStartFailed = "playback_start_failed"
    /// A running engine entered its error state (AVPlayer item failed, VLCKit
    /// error, a load that never validated). The ladder may still recover.
    case playbackEngineFailed = "playback_engine_failed"
    /// An AVPlayer error-log entry: a segment or playlist fetch AVPlayer
    /// rejected, usually an HTTP status or CoreMedia code. Sent once its
    /// `outcome` is known (`AnalyticsStreamOutcome`), at most
    /// `AnalyticsStreamOutcome.followUpDelay` after the entry.
    case playbackStreamError = "playback_stream_error"
    /// AVPlayer ran out of buffer while playing.
    case playbackStalled = "playback_stalled"
    /// Playback made no progress for 12 s and the player reloaded the item.
    /// `count`: recovery attempt (1 or 2).
    case playbackStallRecovery = "playback_stall_recovery"
    /// A decoder or converter could not run: `truehd` (VLCKit could not open
    /// it), `dv7_conversion` (Dolby Vision 7 → 8.1 failed mid-stream) or
    /// `videotoolbox` (libvlc's hardware video decoder gave up mid-play;
    /// `count`: failures on the item, `position_min`).
    case decoderFailed = "decoder_failed"
    /// The engine dropped frames above the threshold
    /// (`DroppedFrameThreshold`). `count`: dropped frames, bucketed. With a
    /// `reason`, VLCKit's video watchdog re-seeked in place
    /// (`VLCVideoDegradationWatchdog`); `count` is then the frames dropped in
    /// its window.
    case droppedFrames = "dropped_frames"
    /// What VLCKit's video put on the glass went off cadence, or its vsync
    /// pacer slipped (`VideoPresentationCadence.swift`). `surface`,
    /// `refresh_hz`, `position_min`; recoveries add `cadence` and `count` =
    /// off-cadence frames in the 6 s window, slips `count` = slips on the item.
    case pictureCadence = "picture_cadence"
    /// The automatic delivery ladder moved a failed session to another rung.
    /// `reason` names the rung.
    case engineFallback = "engine_fallback"
    /// The ladder had nowhere left to go: the error screen stays up.
    case engineFallbackFailed = "engine_fallback_failed"
    /// The server refused or failed a transcode/stream session. `reason` names which.
    case transcodeFailed = "transcode_failed"
    /// A download ended in the failed state. `reason`: the stage.
    case downloadFailed = "download_failed"
    /// Sign-in could not complete. `reason`: `pin_request` or `timeout`
    /// (Plex), `jf_signin` or `jf_quick_connect` (Jellyfin).
    case signInFailed = "sign_in_failed"
    /// A server had no usable connection. `reason`: `unreachable` or
    /// `unauthorized`; `count`: connection candidates tried; `tried` /
    /// `failed`: candidate classes (`AnalyticsErrorSanitizer.connectionClass`);
    /// domain/code or `http_status`: the best-ranked candidate's failure.
    case connectionFailed = "connection_failed"

    /// Synthetic path, like the usage events: groups errors by area in Rybbit.
    var path: String {
        switch self {
        case .downloadFailed: "/downloads"
        case .signInFailed: "/sign-in"
        case .connectionFailed: "/connection"
        default: "/player"
        }
    }

    /// Playback categories carry the playing media's profile.
    var isPlayback: Bool {
        switch self {
        case .downloadFailed, .signInFailed, .connectionFailed: false
        default: true
        }
    }
}

/// Fixed sub-reasons. Never free text: only these spellings can be sent.
enum AnalyticsErrorReason: String, Sendable {
    // playback_start_failed
    case remoteRefused = "remote_refused"
    case allCandidatesFailed = "all_candidates_failed"
    // playback_engine_failed
    case itemFailed = "item_failed"
    case loadFailed = "load_failed"
    case engineError = "engine_error"
    // decoder_failed
    case trueHD = "truehd"
    case dolbyVision7Conversion = "dv7_conversion"
    /// libvlc's VideoToolbox decoder gave up mid-play and fell back to
    /// software (`VLCHardwareDecoderRecovery`); the engine reopens in place.
    case videoToolbox = "videotoolbox"
    // dropped_frames (VLCKit video watchdog re-seeked in place)
    case lateFramesReseek = "late_frames_reseek"
    /// The same item needed the watchdog again: the last re-seek did not hold.
    case lateFramesReseekRepeat = "late_frames_reseek_repeat"
    case frozenPictureReseek = "frozen_picture_reseek"
    // picture_cadence (`VideoCadenceRecoveryMonitor` re-seeked in place)
    /// Unpaced Metal presents went off cadence.
    case cadenceReseek = "cadence_reseek"
    /// The same item needed it again.
    case cadenceReseekRepeat = "cadence_reseek_repeat"
    /// Paced presents went off cadence anyway: pacing is off for the item.
    case pacedCadenceReseek = "paced_cadence_reseek"
    /// The pacer deliberately slipped one refresh (TestFlight/debug only).
    case pacerSlip = "pacer_slip"
    // engine_fallback
    case av1ServerStream = "av1_server_stream"
    case dolbyVision7ConversionRetry = "dv7_conversion_retry"
    /// The server's lossless audio was undecodable (32-bit FLAC); the remux
    /// was rebuilt with ALAC (up to 5.1) or E-AC-3 (`FLACStreamInfo`).
    case losslessAudioRefused = "lossless_audio_refused"
    case hdrRemuxRecovery = "hdr_remux_recovery"
    case remuxToDirectPlay = "remux_to_direct_play"
    /// The display refused an HLS master (-11868); reloaded from its media playlist.
    case mediaPlaylist = "media_playlist"
    case directPlayToServerStream = "direct_play_to_server_stream"
    case liveTVTranscode = "live_tv_transcode"
    case remoteRefusalToLocal = "remote_refusal_to_local"
    /// A stuttering direct play moved to a server transcode
    /// (`VLCStutterTranscodeFallback`); with `engine_fallback_failed`, the
    /// server could not deliver one.
    case interlacedStutterTranscode = "interlaced_stutter_transcode"
    case interlacedThermalTranscode = "interlaced_thermal_transcode"
    case decoderStutterTranscode = "decoder_stutter_transcode"
    // engine_fallback_failed / transcode_failed
    case serverStreamUnavailable = "server_stream_unavailable"
    case serverStreamRequestFailed = "server_stream_request_failed"
    case qualitySwitch = "quality_switch"
    case airPlay = "airplay"
    // download_failed
    case prepare
    case transfer
    case finalize
    case validate
    // sign_in_failed
    case pinRequest = "pin_request"
    case timeout
    /// Jellyfin's address check or password sign-in failed (not a wrong password).
    case jellyfinSignIn = "jf_signin"
    /// Jellyfin Quick Connect could not get or approve a code.
    case jellyfinQuickConnect = "jf_quick_connect"
    // transcode_failed (Jellyfin)
    /// Jellyfin's `PlaybackInfo` answered with an error code.
    case playbackInfo = "playback_info"
    // connection_failed
    case unreachable
    case unauthorized
}

/// A finer classification than `PlaybackError`'s case, from the error's
/// domain, code or HTTP status, or from the failing code path itself. Fixed
/// spellings only, like `AnalyticsErrorReason`.
enum AnalyticsErrorKind: String, Sendable {
    // `PlaybackError` cases
    case unsupportedFormat = "unsupported_format"
    case sourceUnavailable = "source_unavailable"
    case network
    case serverUnreachable = "server_unreachable"
    case unauthorized
    case unknown
    // From the cause
    case http4xx = "http_4xx"
    case http5xx = "http_5xx"
    case httpOther = "http_other"
    case timeout
    case tls
    case transportPolicy = "transport_policy"
    case invalidResponse = "invalid_response"
    case redirect
    case wrongServer = "wrong_server"
    case decode
    case unsupportedMedia = "unsupported_media"
    case mediaServicesReset = "media_services_reset"
    // From the failing path
    case drm
    case dolbyVision7Conversion = "dv7_conversion"
    case channelUnresponsive = "channel_unresponsive"
    case catchUp = "catch_up"
    case resumeFailed = "resume_failed"
    // `JellyfinSignInFlow.Failure` cases
    case invalidAddress = "invalid_address"
    case unreachable
    case notJellyfin = "not_jellyfin"
    case wrongCredentials = "wrong_credentials"
    case wrongPassword = "wrong_password"
    case userUnavailable = "user_unavailable"
    case serverAlreadyAdded = "server_already_added"
    /// Local Network access is off for Dusk (`LocalNetworkAccess`); domain and
    /// code stay the transport error's.
    case localNetworkDenied = "local_network_denied"
    // `DownloadManagerError` cases (a bad HTTP status is `http_4xx` etc.)
    case insufficientStorage = "insufficient_storage"
    case wrongContentType = "wrong_content_type"
    case emptyFile = "empty_file"
    case incompleteFile = "incomplete_file"
    case unexpectedPayload = "unexpected_payload"
    // `DownloadPreparationError` cases (a malformed answer is `invalid_response`)
    case wrongProfile = "wrong_profile"
    case conversionExpired = "conversion_expired"
    /// Plex before 1.41.9: no download queue.
    case serverTooOld = "server_too_old"
    /// The server gave up on the job (`decision_code` says why, when known).
    case conversionFailed = "conversion_failed"
    /// The server refuses to convert this item (Jellyfin).
    case conversionUnavailable = "conversion_unavailable"
    /// The converted file is not the format Dusk asked for.
    case wrongOutput = "wrong_output"
}

/// An error that knows its reportable cause better than its own bridged
/// `NSError` domain and code: a provider error that wraps a `URLError` or an
/// HTTP status, or a flow failure whose case name is the `kind`. Nil keeps
/// the bridged domain and code.
protocol AnalyticsCauseCarrying: Error {
    var analyticsCause: AnalyticsErrorCause? { get }
}

/// What became of playback after an AVPlayer error-log entry, checked
/// `followUpDelay` after it (or as soon as the item fails or goes away).
enum AnalyticsStreamOutcome: String, Sendable {
    /// Playback time moved on: AVPlayer retried and carried on.
    case recovered
    /// The item or the engine failed.
    case fatal
    /// Still on the same item, wanting to play, but time did not move.
    case stalled
    /// Paused by the viewer: says nothing either way.
    case paused
    /// The item was replaced or stopped first (fallback rung, next item,
    /// viewer left) without failing.
    case ended

    static let followUpDelay: Duration = .seconds(10)
    /// Time must move at least this far to count as recovered.
    static let minimumAdvance: Double = 1

    static func evaluate(failed: Bool, advanced: Double, wantsToPlay: Bool) -> Self {
        if failed { return .fatal }
        if advanced >= minimumAdvance { return .recovered }
        return wantsToPlay ? .stalled : .paused
    }
}

/// The reportable part of an error: domain + code (and the underlying
/// error's), an HTTP status, a kind. Built from an error the same way
/// `AnalyticsErrorReport.capture` is, so it can travel where the error
/// itself cannot (a probe outcome, a validation result).
struct AnalyticsErrorCause: Sendable, Equatable {
    var domain: String?
    var code: Int?
    var underlyingDomain: String?
    var underlyingCode: Int?
    var httpStatus: Int?
    var kind: AnalyticsErrorKind?
    /// Plex's numeric decision code, never its text.
    var decisionCode: Int?

    init(
        domain: String? = nil, code: Int? = nil,
        underlyingDomain: String? = nil, underlyingCode: Int? = nil,
        httpStatus: Int? = nil, kind: AnalyticsErrorKind? = nil, decisionCode: Int? = nil
    ) {
        self.domain = domain.map(AnalyticsErrorSanitizer.domain)
        self.code = code
        self.underlyingDomain = underlyingDomain.map(AnalyticsErrorSanitizer.domain)
        self.underlyingCode = underlyingCode
        self.httpStatus = httpStatus
        self.kind = kind
        self.decisionCode = AnalyticsErrorSanitizer.decisionCode(decisionCode)
    }

    /// Domain and code only, never `localizedDescription` or `userInfo`
    /// beyond `NSUnderlyingErrorKey`. A `PlaybackError` has neither.
    init(error: any Error, kind: AnalyticsErrorKind? = nil) {
        if let carried = (error as? any AnalyticsCauseCarrying)?.analyticsCause {
            self = carried
            if let kind { self.kind = kind }
            return
        }
        self.init(kind: kind)
        guard !(error is PlaybackError) else { return }
        let nsError = error as NSError
        domain = AnalyticsErrorSanitizer.domain(nsError.domain)
        code = nsError.code
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            underlyingDomain = AnalyticsErrorSanitizer.domain(underlying.domain)
            underlyingCode = underlying.code
        }
    }

    static func http(_ status: Int) -> Self { Self(httpStatus: status) }
}

/// The anonymous technical profile of what was playing. Every field is a
/// bucket or an allowlisted token, never a value read verbatim from a server.
struct AnalyticsMediaProfile: Sendable, Equatable {
    var engine: String?
    var delivery: String?
    var network: String?
    var container: String?
    var videoCodec: String?
    var audioCodec: String?
    var hdr: String?
    var resolution: String?
}

/// What the playing engine knows about itself when a playback error is
/// reported: which decoder runs, how hot the device is, how the picture
/// reaches the screen. Added to every playback report so a field report of a
/// degrading picture names its own cause. Technical state only; every value
/// goes through `AnalyticsErrorSanitizer` on the way out.
struct AnalyticsPlaybackDiagnostics: Sendable, Equatable {
    /// libvlc's video decoder module (`videotoolbox`, `avcodec`, …). VLCKit only.
    var decoder: String?
    /// Times VideoToolbox gave up mid-play on this item. VLCKit only.
    var hardwareDecoderFailures: Int?
    var thermalState: ProcessInfo.ThermalState?
    /// `metal` (raw frames into Dusk's renderer) or `native` (libvlc's own
    /// view). VLCKit only.
    var surface: String?
    /// `interlaced` once libvlc saw interlaced pictures on this item, else
    /// `progressive` once it showed any. VLCKit only.
    var scan: String?
    var frameRate: Double?
    /// Wall-clock time since the item was opened (not the position in it).
    var secondsSinceOpen: TimeInterval?
    /// Pictures libvlc lost in the last minute of playback, to tell a freeze
    /// from a steady trickle. VLCKit only.
    var lostFramesLastMinute: Int?
}

/// Lost pictures over the last minute, from libvlc's running total. Fed with
/// every statistics sample; a total that goes down (the input was reopened)
/// starts over.
struct LostFrameWindow: Sendable, Equatable {
    static let span: TimeInterval = 60

    private var samples: [(date: Date, lost: Int)] = []

    static func == (lhs: LostFrameWindow, rhs: LostFrameWindow) -> Bool {
        lhs.samples.count == rhs.samples.count
            && zip(lhs.samples, rhs.samples).allSatisfy { $0.date == $1.date && $0.lost == $1.lost }
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    mutating func record(lost: Int, at date: Date) {
        if let last = samples.last, lost < last.lost || date < last.date { samples.removeAll(keepingCapacity: true) }
        samples.append((date, lost))
        // Keep one sample at or before the start of the window as its baseline.
        let start = date.addingTimeInterval(-Self.span)
        while samples.count > 1, samples[1].date <= start { samples.removeFirst() }
    }

    /// Nil until there is something to compare against.
    var lostInWindow: Int? {
        guard let first = samples.first, let last = samples.last, samples.count > 1 else { return nil }
        return max(0, last.lost - first.lost)
    }
}

/// One error report. Built only through typed fields; `properties` is the
/// complete list of what leaves the device besides the shared envelope
/// (`app_version`, `platform`, `os_version`, `device_model`, `language`).
struct AnalyticsErrorReport: Sendable, Equatable {
    let category: AnalyticsErrorCategory
    var reason: AnalyticsErrorReason?
    /// `PlaybackError` case, e.g. `network`, `source_unavailable`.
    var kind: String?
    var domain: String?
    var code: Int?
    var underlyingDomain: String?
    var underlyingCode: Int?
    var httpStatus: Int?
    /// `download_failed` only: why Plex could not convert, e.g. 4005.
    var decisionCode: Int?
    var count: Int?
    /// `playback_stream_error` only.
    var outcome: AnalyticsStreamOutcome?
    /// Playback position when it happened, in whole minutes
    /// (`AnalyticsErrorSanitizer.positionMinutes`). `dropped_frames` and
    /// `playback_stall_recovery`, to see whether they cluster in time.
    var positionMinutes: Int?
    /// Gates `position_min` on the wire. Debug and TestFlight only
    /// (`BuildChannel.isTestFlight`). Tests set this to cover both sides;
    /// production leaves the default.
    var includesPositionMinutes = BuildChannel.isTestFlight
    /// `major.minor.patch` of the media server involved, when known.
    var serverVersion: String?
    /// `picture_cadence` only: which VLCKit surface, the panel refresh in
    /// whole Hz (`AnalyticsErrorSanitizer.refreshHz`), and what the bad
    /// window looked like.
    var surface: AnalyticsVideoSurface?
    var refreshHz: Int?
    var cadence: AnalyticsCadencePattern?
    /// The playing server's provider for playback reports, else the
    /// install's (`ErrorReporter`).
    var provider: AnalyticsProvider?
    /// `connection_failed` only: candidate classes tried / failed, sorted,
    /// comma-separated (`AnalyticsErrorSanitizer.connectionClasses`).
    var triedConnections: String?
    var failedConnections: String?
    /// `sign_in_failed`: whether the server address is a LAN one that needs
    /// Local Network access (`LocalNetworkAccess.requiresPermission`). Never
    /// the address itself.
    var targetPrivate: Bool?
    var media = AnalyticsMediaProfile()
    /// The engine's own state when it happened (`ErrorReporter` fills it in).
    var diagnostics = AnalyticsPlaybackDiagnostics()
    /// Set once `ErrorReporter` filled in the playback profile and server
    /// version, so a report sent later (stream outcome) keeps the context of
    /// when it happened.
    var hasPlaybackContext = false

    init(
        _ category: AnalyticsErrorCategory,
        reason: AnalyticsErrorReason? = nil,
        error: (any Error)? = nil,
        count: Int? = nil
    ) {
        self.category = category
        self.reason = reason
        self.count = count
        if let error { capture(error) }
    }

    /// Takes the error's domain and code (and its underlying error's) and
    /// nothing else: `localizedDescription` and `userInfo` can carry URLs,
    /// hostnames, paths and file names, so they are never read.
    mutating func capture(_ error: any Error) {
        if let playbackError = error as? PlaybackError {
            kind = AnalyticsErrorSanitizer.kind(of: playbackError)
            return
        }
        capture(AnalyticsErrorCause(error: error))
    }

    /// Takes the cause's fields and refines `kind` from them: a
    /// `PlaybackError` that came out `unknown` (or a report with no kind)
    /// gets the cause's classification when it has one.
    mutating func capture(_ cause: AnalyticsErrorCause) {
        if let value = cause.domain { domain = value; code = cause.code }
        if let value = cause.underlyingDomain { underlyingDomain = value; underlyingCode = cause.underlyingCode }
        if let value = cause.httpStatus { httpStatus = value }
        if let value = cause.decisionCode { decisionCode = value }
        if kind == nil || kind == AnalyticsErrorKind.unknown.rawValue,
           let refined = AnalyticsErrorSanitizer.kind(of: cause) {
            kind = refined.rawValue
        }
    }

    /// A `PlaybackError` plus whatever the failing path knew about its cause.
    init(
        _ category: AnalyticsErrorCategory,
        reason: AnalyticsErrorReason? = nil,
        playbackError: PlaybackError,
        cause: AnalyticsErrorCause?
    ) {
        self.init(category, reason: reason, error: playbackError)
        if let cause { capture(cause) }
    }

    /// `download_failed` · `prepare`. A failed conversion depends on the
    /// server's release, so it also carries the version.
    static func downloadPreparation(error: any Error, serverVersion: String?) -> Self {
        var report = Self(.downloadFailed, reason: .prepare, error: error)
        if error is DownloadPreparationError {
            report.serverVersion = AnalyticsErrorSanitizer.serverVersion(serverVersion)
        }
        return report
    }

    /// What makes two reports "the same error" for rate limiting. Media is
    /// left out on purpose: a loop on one file must collapse to one report.
    var signature: String {
        [
            category.rawValue, reason?.rawValue, kind, media.engine,
            domain, code.map(String.init), underlyingDomain, underlyingCode.map(String.init),
            httpStatus.map(String.init), decisionCode.map(String.init), outcome?.rawValue,
        ]
        .map { $0 ?? "-" }
        .joined(separator: "|")
    }

    /// Rybbit's error dashboard groups by event name and `message`, which it
    /// requires. Built from the sanitized fields only.
    var message: String {
        var parts = [reason?.rawValue ?? category.rawValue]
        if let kind { parts.append(kind) }
        if let domain { parts.append("\(domain) \(code.map(String.init) ?? "?")") }
        if let underlyingDomain {
            parts.append("← \(underlyingDomain) \(underlyingCode.map(String.init) ?? "?")")
        }
        if let httpStatus { parts.append("HTTP \(httpStatus)") }
        if let decisionCode { parts.append("decision \(decisionCode)") }
        if let outcome { parts.append(outcome.rawValue) }
        return parts.joined(separator: " · ")
    }

    var properties: [String: AnalyticsValue] {
        var result: [String: AnalyticsValue] = ["message": .string(message)]
        func put(_ key: String, _ value: String?) {
            if let value { result[key] = .string(value) }
        }
        put("reason", reason?.rawValue)
        put("kind", kind)
        put("domain", domain)
        if let code { result["code"] = .int(code) }
        put("underlying_domain", underlyingDomain)
        if let underlyingCode { result["underlying_code"] = .int(underlyingCode) }
        if let httpStatus { result["http_status"] = .int(httpStatus) }
        if let decisionCode { result["decision_code"] = .int(decisionCode) }
        if let count { result["count"] = .int(AnalyticsErrorSanitizer.bucket(count)) }
        put("outcome", outcome?.rawValue)
        // Whole-minute position is a TestFlight/debug diagnostic. App Store
        // builds omit it. `includesPositionMinutes` is the injectable gate.
        if includesPositionMinutes, let positionMinutes {
            result["position_min"] = .int(positionMinutes)
        }
        put("server_version", serverVersion)
        put("surface", surface?.rawValue)
        if let refreshHz { result["refresh_hz"] = .int(refreshHz) }
        put("cadence", cadence?.rawValue)
        put("provider", provider?.rawValue)
        put("tried", triedConnections)
        put("failed", failedConnections)
        put("target_private", targetPrivate.map { $0 ? "true" : "false" })
        put("engine", media.engine)
        put("delivery", media.delivery)
        put("network", media.network)
        put("container", media.container)
        put("video_codec", media.videoCodec)
        put("audio_codec", media.audioCodec)
        put("hdr", media.hdr)
        put("resolution", media.resolution)
        put("decoder", AnalyticsErrorSanitizer.decoder(diagnostics.decoder))
        if let failures = diagnostics.hardwareDecoderFailures, failures > 0 {
            result["vt_failures"] = .int(AnalyticsErrorSanitizer.bucket(failures))
        }
        put("thermal", diagnostics.thermalState.map(AnalyticsErrorSanitizer.thermal))
        put("surface", AnalyticsErrorSanitizer.surface(diagnostics.surface))
        put("scan", AnalyticsErrorSanitizer.scan(diagnostics.scan))
        put("fps", AnalyticsErrorSanitizer.frameRate(diagnostics.frameRate))
        // Time since the item opened, not where in it: all builds.
        if let minutes = AnalyticsErrorSanitizer.positionMinutes(diagnostics.secondsSinceOpen) {
            result["open_min"] = .int(minutes)
        }
        if let lost = diagnostics.lostFramesLastMinute {
            result["lost_1m"] = .int(AnalyticsErrorSanitizer.bucket(lost))
        }
        return result
    }
}

/// The surface VLCKit's picture is on: the raw vmem tap into the Metal
/// renderer, or libvlc's own OpenGL ES view (while a subtitle is drawn).
enum AnalyticsVideoSurface: String, Sendable {
    case metal
    case native
}

/// What an off-cadence window looked like (`VideoCadenceRecoveryMonitor`).
enum AnalyticsCadencePattern: String, Sendable {
    /// Latency split between two refreshes: the present sat on a vsync edge.
    case straddle
    /// Mostly drawables the compositor never showed.
    case unpresented
    case irregular
}

/// Allowlists and buckets. Anything that does not match comes out as
/// `other`, so an unexpected value can never carry identifying text.
enum AnalyticsErrorSanitizer {
    static let other = "other"

    private static let knownDomains: Set<String> = [
        "NSURLErrorDomain", "NSOSStatusErrorDomain", "NSPOSIXErrorDomain", "NSCocoaErrorDomain",
        "AVFoundationErrorDomain", "CoreMediaErrorDomain", "AVKitErrorDomain",
        "kCFErrorDomainCFNetwork", "NSMachErrorDomain", "SKErrorDomain",
    ]

    /// An error domain is a type name, never data, when it looks like one:
    /// identifier characters only and an `…Error`/`…ErrorDomain` suffix, or
    /// a known framework domain. A host name (`plex.example.com`) fails the
    /// suffix rule, anything with a space, slash, colon or `@` fails the
    /// character rule.
    static func domain(_ raw: String) -> String {
        guard !raw.isEmpty, raw.count <= 64,
              raw.range(of: #"^[A-Za-z_][A-Za-z0-9_.]*$"#, options: .regularExpression) != nil else {
            return other
        }
        if knownDomains.contains(raw) { return raw }
        if raw.hasSuffix("ErrorDomain") || raw.hasSuffix("Error") { return raw }
        return other
    }

    private static let containers: Set<String> = [
        "mkv", "mp4", "mov", "m4v", "avi", "ts", "mpegts", "m2ts", "webm", "wmv", "asf",
        "flv", "ogg", "mpeg", "mpg", "vob", "hls", "mka", "m4a", "3gp",
    ]
    private static let videoCodecs: Set<String> = [
        "h264", "hevc", "h265", "av1", "vp9", "vp8", "mpeg2video", "mpeg4", "mpeg1video",
        "vc1", "wmv3", "wmv2", "msmpeg4v3", "h263", "mjpeg", "prores", "theora",
    ]
    private static let audioCodecs: Set<String> = [
        "aac", "ac3", "eac3", "dts", "dca", "truehd", "mlp", "flac", "mp3", "mp2", "opus",
        "vorbis", "pcm", "alac", "wmapro", "wmav2", "wmav1",
    ]

    static func container(_ raw: String?) -> String? { token(raw, allowed: containers) }
    static func videoCodec(_ raw: String?) -> String? { token(raw, allowed: videoCodecs) }

    static func audioCodec(_ raw: String?) -> String? {
        // Plex spells PCM per sample format (pcm_s16le, pcm_s24le, …).
        if let raw, raw.lowercased().hasPrefix("pcm") { return "pcm" }
        return token(raw, allowed: audioCodecs)
    }

    private static func token(_ raw: String?, allowed: Set<String>) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
        return allowed.contains(raw) ? raw : other
    }

    /// `sd`, `720p`, `1080p`, `1440p`, `4k`, `8k` from the picture height.
    static func resolution(height: Int?) -> String? {
        guard let height, height > 0 else { return nil }
        switch height {
        case ...576: return "sd"
        case ...800: return "720p"
        case ...1200: return "1080p"
        case ...1600: return "1440p"
        case ...2400: return "4k"
        default: return "8k"
        }
    }

    /// `sdr`, `hdr10`, `hlg`, `hdr`, or `dv<profile>[.<compat>]` from the
    /// video stream's signalling. Profile and compatibility ID are small
    /// integers, so only those digits make it into the string.
    static func hdr(of stream: MediaStream?) -> String? {
        guard let stream else { return nil }
        if let profile = stream.dolbyVision?.profile, (0...10).contains(profile) {
            if let compat = stream.dolbyVision?.blCompatID, (0...10).contains(compat) {
                return "dv\(profile).\(compat)"
            }
            return "dv\(profile)"
        }
        switch StreamResolver.hdrTransfer(of: stream) {
        case .pq: return "hdr10"
        case .hlg: return "hlg"
        case nil: return stream.isHDRVideo ? "hdr" : "sdr"
        }
    }

    static func delivery(_ decision: PlaybackDecision) -> String {
        switch decision {
        case .directPlay: "direct_play"
        case .localDownload: "download"
        case .transcode: "transcode"
        case .serverStream: "server_stream"
        case .airPlay: "airplay"
        case .liveTV: "live_tv"
        case .spatialAudio: "remux"
        }
    }

    private static let decoders: Set<String> = ["videotoolbox", "avcodec", "dav1d", "libmpeg2", "vpx", "aom"]
    private static let surfaces: Set<String> = ["metal", "native"]
    private static let scans: Set<String> = ["interlaced", "progressive"]

    static func decoder(_ raw: String?) -> String? { token(raw, allowed: decoders) }
    static func surface(_ raw: String?) -> String? { token(raw, allowed: surfaces) }
    static func scan(_ raw: String?) -> String? { token(raw, allowed: scans) }

    static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: other
        }
    }

    /// A standard rate as text (`23.976`, `25`, `59.94`), anything else as a
    /// whole number capped at 240.
    static func frameRate(_ raw: Double?) -> String? {
        guard let raw, raw.isFinite, raw > 1 else { return nil }
        let value = PlaybackVideoQuality.snappedFrameRate(raw) ?? raw.rounded()
        let capped = min(value, 240)
        return capped == capped.rounded() ? String(Int(capped)) : String(format: "%.3f", capped)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    static func engine(_ type: PlaybackEngineType) -> String {
        switch type {
        case .avPlayer: "avplayer"
        case .vlcKit: "vlckit"
        }
    }

    static func network(_ locality: PlaybackSourceLocality) -> String {
        switch locality {
        case .localFile: "file"
        case .localNetwork: "lan"
        case .remoteNetwork: "remote"
        }
    }

    /// `PlaybackError`'s case, never its associated text.
    static func kind(of error: PlaybackError) -> String {
        let kind: AnalyticsErrorKind = switch error {
        case .unsupportedFormat: .unsupportedFormat
        case .sourceUnavailable: .sourceUnavailable
        case .networkError: .network
        case .serverUnreachable: .serverUnreachable
        case .unauthorized: .unauthorized
        case .unknown: .unknown
        }
        return kind.rawValue
    }

    /// What a cause says about the failure, when it says anything: the
    /// failing path's own kind first, then the HTTP status, then well-known
    /// URL / AVFoundation codes (the error's own, then the underlying one's).
    static func kind(of cause: AnalyticsErrorCause) -> AnalyticsErrorKind? {
        if let kind = cause.kind { return kind }
        if let status = cause.httpStatus {
            switch status {
            case 400...499: return .http4xx
            case 500...599: return .http5xx
            default: return .httpOther
            }
        }
        return kind(domain: cause.domain, code: cause.code)
            ?? kind(domain: cause.underlyingDomain, code: cause.underlyingCode)
    }

    private static func kind(domain: String?, code: Int?) -> AnalyticsErrorKind? {
        guard let domain, let code else { return nil }
        switch domain {
        case NSURLErrorDomain:
            switch code {
            case NSURLErrorTimedOut: return .timeout
            case NSURLErrorAppTransportSecurityRequiresSecureConnection: return .transportPolicy
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return .tls
            case NSURLErrorBadServerResponse, NSURLErrorCannotParseResponse: return .invalidResponse
            case NSURLErrorBadURL: return .transportPolicy
            default: return .network
            }
        case "AVFoundationErrorDomain":
            switch code {
            case -11819: return .mediaServicesReset // mediaServicesWereReset
            case -11821, -11833: return .decode // decodeFailed, decoderNotFound
            case -11828, -11829, -11838: return .unsupportedMedia // formatNotRecognized, failedToParse, operationNotSupported
            default: return nil // incl. -11800 AVErrorUnknown: the underlying error says more
            }
        default:
            return nil
        }
    }

    /// `major.minor.patch` from a Plex version such as `1.43.0.10162-abc1234`
    /// or a Jellyfin one such as `10.11.2`: the build number and hash are
    /// dropped. Anything else is `other`.
    static func serverVersion(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        guard let match = raw.firstMatch(of: /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:[.\-]|$)/) else { return other }
        return "\(Int(match.1) ?? 0).\(Int(match.2) ?? 0).\(Int(match.3) ?? 0)"
    }

    /// Plex's decision codes have four digits; any other number is left out.
    static func decisionCode(_ raw: Int?) -> Int? {
        raw.flatMap { (1000...9999).contains($0) ? $0 : nil }
    }

    /// The class of one connection candidate: `<lan|tailscale|remote|relay>`,
    /// `_plex_direct` for a `*.plex.direct` name, `_http` / `_https`. Built
    /// from fixed spellings only; the host is read for its suffix, never sent.
    static func connectionClass(locality: ConnectionLocality, isSecure: Bool, host: String?) -> String {
        let place = switch locality {
        case .local: "lan"
        case .tailnet: "tailscale"
        case .remote: "remote"
        case .relay: "relay"
        }
        let plexDirect = host?.lowercased().hasSuffix(".plex.direct") == true ? "_plex_direct" : ""
        return "\(place)\(plexDirect)_\(isSecure ? "https" : "http")"
    }

    /// Distinct classes, sorted, comma-separated; nil when there are none.
    static func connectionClasses(_ classes: [String]) -> String? {
        let unique = Set(classes).sorted()
        return unique.isEmpty ? nil : unique.joined(separator: ",")
    }

    /// Counts are bucketed so they describe magnitude, not a fingerprint.
    /// Whole minutes into the item, capped at 600 (10 h).
    /// Whole Hz for the refresh rates a panel runs at (23.976 → 24, 59.94 →
    /// 60); anything else is left out.
    static func refreshHz(period: TimeInterval?) -> Int? {
        guard let period, period > 0 else { return nil }
        let hz = Int((1 / period).rounded())
        return [24, 25, 30, 48, 50, 60, 100, 120].contains(hz) ? hz : nil
    }

    static func positionMinutes(_ seconds: TimeInterval?) -> Int? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return min(Int(seconds / 60), 600)
    }

    static func bucket(_ count: Int) -> Int {
        switch count {
        case ..<0: 0
        case 0...10: count
        case ...100: (count / 10) * 10
        case ...1_000: (count / 100) * 100
        default: (count / 1_000) * 1_000
        }
    }

    /// The technical profile of a playing item, from server metadata only
    /// through the allowlists above.
    static func profile(
        engine: PlaybackEngineType?,
        decision: PlaybackDecision?,
        locality: PlaybackSourceLocality?,
        media: MediaVersion?,
        part: MediaPart?
    ) -> AnalyticsMediaProfile {
        let video = part?.streams.first { $0.kind == .video }
        return AnalyticsMediaProfile(
            engine: engine.map(Self.engine),
            delivery: decision.map(Self.delivery),
            network: locality.map(Self.network),
            container: container(media?.container),
            videoCodec: videoCodec(media?.videoCodec ?? video?.codec),
            audioCodec: audioCodec(media?.audioCodec),
            hdr: hdr(of: video),
            resolution: resolution(height: media?.height ?? video?.height)
        )
    }
}

/// Bounds how often errors can be sent, in memory only (no disk, like the
/// rest of reporting). The same signature goes out at most once per
/// `repeatInterval`; all errors together at most `maxPerWindow` per `window`.
struct AnalyticsErrorRateLimiter: Sendable {
    var repeatInterval: TimeInterval = 10 * 60
    var window: TimeInterval = 60 * 60
    var maxPerWindow = 20

    private var lastSent: [String: Date] = [:]
    private var recent: [Date] = []

    init(repeatInterval: TimeInterval = 10 * 60, window: TimeInterval = 60 * 60, maxPerWindow: Int = 20) {
        self.repeatInterval = repeatInterval
        self.window = window
        self.maxPerWindow = maxPerWindow
    }

    mutating func allow(_ signature: String, now: Date = .now) -> Bool {
        recent.removeAll { now.timeIntervalSince($0) >= window }
        lastSent = lastSent.filter { now.timeIntervalSince($0.value) < repeatInterval }

        if lastSent[signature] != nil { return false }
        guard recent.count < maxPerWindow else { return false }

        lastSent[signature] = now
        recent.append(now)
        return true
    }
}

/// When dropped frames count as a rendering problem rather than noise: at
/// least `minimumDropped` frames and at least `minimumRatio` of what should
/// have been shown. AVPlayer has no displayed-frame count, so its ratio is
/// estimated from watched time at 24 fps (the lowest common film rate, so
/// the estimate errs towards not reporting).
enum DroppedFrameThreshold {
    static let minimumDropped = 120
    static let minimumRatio = 0.05

    static func isExceeded(dropped: Int, displayed: Int) -> Bool {
        guard dropped >= minimumDropped else { return false }
        let total = dropped + max(0, displayed)
        return Double(dropped) / Double(total) >= minimumRatio
    }

    static func isExceeded(dropped: Int, watchedSeconds: Double) -> Bool {
        guard watchedSeconds > 0 else { return false }
        return isExceeded(dropped: dropped, displayed: Int(watchedSeconds * 24) - dropped)
    }
}

/// The one door error reports go through from code that has no environment
/// (engines, the coordinator, the download manager). Set up in `DuskApp.init`;
/// without it, every report is dropped silently.
@MainActor
enum ErrorReporter {
    static var client: AnalyticsClient?
    /// The technical profile of whatever is playing right now, read when a
    /// playback report is made. Supplied by the coordinator.
    static var playbackProfile: (@MainActor () -> AnalyticsMediaProfile?)?
    /// The raw version string of the server the current playback comes from.
    static var playbackServerVersion: (@MainActor () -> String?)?
    /// The provider of the server the current playback comes from.
    static var playbackProvider: (@MainActor () -> AnalyticsProvider?)?
    /// The signed-in accounts' providers, for reports with no playback.
    static var provider: (@MainActor () -> AnalyticsProvider?)?
    /// The playing engine's own state (decoder, thermal state, lost pictures…).
    static var playbackDiagnostics: (@MainActor () -> AnalyticsPlaybackDiagnostics?)?

    static func report(_ report: AnalyticsErrorReport) {
        guard let client else { return }
        var report = withPlaybackContext(report)
        if report.provider == nil {
            report.provider = provider?()
        }
        client.recordError(report)
    }

    /// The report with the current playback's profile and server version,
    /// for a report that is sent later but belongs to now.
    static func withPlaybackContext(_ report: AnalyticsErrorReport) -> AnalyticsErrorReport {
        guard report.category.isPlayback, !report.hasPlaybackContext else { return report }
        var report = report
        report.hasPlaybackContext = true
        if let profile = playbackProfile?() {
            let engine = report.media.engine
            report.media = profile
            // An engine reporting about itself knows best which one it is.
            if let engine { report.media.engine = engine }
        }
        if report.serverVersion == nil {
            report.serverVersion = AnalyticsErrorSanitizer.serverVersion(playbackServerVersion?())
        }
        if report.provider == nil {
            report.provider = playbackProvider?()
        }
        if let diagnostics = playbackDiagnostics?() { report.diagnostics = diagnostics }
        return report
    }

    /// A `sign_in_failed` report. `targetPrivate`: the server is a LAN
    /// address (`LocalNetworkAccess.requiresPermission`); plex.tv never is.
    static func reportSignInFailure(reason: AnalyticsErrorReason, error: (any Error)? = nil, targetPrivate: Bool) {
        var report = AnalyticsErrorReport(.signInFailed, reason: reason, error: error)
        report.targetPrivate = targetPrivate
        self.report(report)
    }

    static func report(
        _ category: AnalyticsErrorCategory,
        reason: AnalyticsErrorReason? = nil,
        error: (any Error)? = nil,
        engine: PlaybackEngineType? = nil,
        count: Int? = nil,
        position: TimeInterval? = nil
    ) {
        var report = AnalyticsErrorReport(category, reason: reason, error: error, count: count)
        report.media.engine = engine.map(AnalyticsErrorSanitizer.engine)
        report.positionMinutes = AnalyticsErrorSanitizer.positionMinutes(position)
        self.report(report)
    }
}
