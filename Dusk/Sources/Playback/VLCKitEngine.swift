#if canImport(MobileVLCKit)
import MobileVLCKit
#elseif canImport(TVVLCKit)
import TVVLCKit
#elseif canImport(VLCKit)
import VLCKit
#endif
#if canImport(MobileVLCKit) || canImport(TVVLCKit) || canImport(VLCKit)
import AVFoundation
import CoreVideo
import OSLog
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#endif

#if canImport(MobileVLCKit) || canImport(TVVLCKit) || canImport(VLCKit)
private let vlcKitEngineLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
    category: "VLCKitEngine"
)

/// Bridges libvlc's internal log stream into the unified logger (category
/// "libvlc") so TestFlight/device sessions can be diagnosed from Console.app
/// or a sysdiagnose without a debugger. VLCKit DROPS all libvlc messages
/// unless a logger is attached — which is why no on-device trace of the
/// audio output's actual behavior ("deferring start", "playback way too
/// late", session activation failures, output restarts) has ever been
/// available while chasing the silent-audio bugs.
///
/// Volume control: errors and warnings always pass (rare, and exactly the
/// audio/clock complaints that matter). Info/debug chatter passes only for
/// audio/clock-related emitters and messages. The `vlcVerboseLogging` user
/// default opens the full firehose for a deep capture without rebuilding.
/// Everything is emitted at .notice or above so it persists to the log
/// store (OSLog .info/.debug are memory-only by default and would be
/// missing from a sysdiagnose).
private final class VLCLibraryLogBridge: NSObject, VLCLogging, @unchecked Sendable {
    nonisolated(unsafe) static let shared = VLCLibraryLogBridge()

    var level: VLCLogLevel = .debug

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Dusk",
        category: "libvlc"
    )
    private let verbose = UserDefaults.standard.bool(forKey: "vlcVerboseLogging")
    private let failureLock = NSLock()
    private var failures = 0

    /// How many times libvlc reported that it could not open a TrueHD/MLP
    /// decoder ("Codec `trhd' (TrueHD Audio) is not supported.", from
    /// `src/input/decoder.c`). Read by `VLCKitEngine.watchTrueHDDecoding`.
    var trueHDDecoderFailures: Int {
        failureLock.withLock { failures }
    }

    private var hardwareVideoFailures = 0
    private var videoDecoderModule: String?
    private var interlacedDetections = 0

    /// How many times libvlc's video output found interlaced pictures
    /// ("Detected interlaced video", `src/video_output/interlacing.c`) or its
    /// VideoToolbox decoder refused them ("VT decoder doesn't handle
    /// deinterlacing on iOS"). Never reset; read against a per-item baseline.
    var interlacedVideoDetections: Int {
        failureLock.withLock { interlacedDetections }
    }

    /// How many times libvlc's VideoToolbox decoder gave up and reloaded the
    /// ES onto a software decoder ("decoder failure, Abort.", only logged by
    /// `modules/codec/videotoolbox.m` on Apple platforms). Never reset; read
    /// by `VLCHardwareDecoderRecovery` against a baseline.
    var hardwareVideoDecoderFailures: Int {
        failureLock.withLock { hardwareVideoFailures }
    }

    /// The module libvlc last opened as video decoder (`videotoolbox`,
    /// `avcodec`, `dav1d`…), from `src/input/decoder.c`'s debug line. Arrives
    /// whatever the verbosity: the bridge sees every level.
    var currentVideoDecoderModule: String? {
        failureLock.withLock { videoDecoderModule }
    }

    func handleMessage(
        _ message: String,
        logLevel: VLCLogLevel,
        context: VLCLogContext?
    ) {
        if logLevel == .error, Self.isTrueHDDecoderFailure(message) {
            failureLock.withLock { failures += 1 }
        }
        if logLevel == .error, VLCHardwareDecoderRecovery.isHardwareDecoderFailure(message) {
            failureLock.withLock { hardwareVideoFailures += 1 }
        }
        if let module = VLCHardwareDecoderRecovery.videoDecoderModule(in: message) {
            failureLock.withLock { videoDecoderModule = module }
        }
        if VLCHardwareDecoderRecovery.isInterlacedVideoSign(message) {
            failureLock.withLock { interlacedDetections += 1 }
        }

        let module = context?.module ?? ""
        let objectType = context?.objectType ?? ""

        guard verbose
            || logLevel == .error
            || logLevel == .warning
            || Self.isAudioPipelineRelated(
                module: module, objectType: objectType, message: message
            ) else {
            return
        }

        let line = "[\(module)/\(objectType)] \(message)"
        switch logLevel {
        case .error:
            logger.error("\(line, privacy: .public)")
        case .warning:
            logger.warning("\(line, privacy: .public)")
        default:
            logger.notice("\(line, privacy: .public)")
        }
    }

    private static func isTrueHDDecoderFailure(_ message: String) -> Bool {
        ["Codec `trhd'", "Codec `mlp '", "Codec `mlpa'"].contains { message.contains($0) }
    }

    /// Emitters and phrases covering the audio output, the aout core, the
    /// clock, ES selection, and the session/interruption handling — the
    /// complete "why is there no sound" surface.
    private static func isAudioPipelineRelated(
        module: String,
        objectType: String,
        message: String
    ) -> Bool {
        if module.contains("audiounit") || module.contains("avsamplebuffer")
            || module.contains("aout") {
            return true
        }
        if objectType.contains("audio") {
            return true
        }

        let phrases = [
            "audio", "aout", "deferring start", "starting late", "clamping",
            "playback way too", "playback too", "underrun", "drift",
            "master clock", "resetting", "interruption", "AVAudioSession",
            "restarting output", "restart requested", "silence", "es out",
            "selecting", "mute", "volume",
        ]
        for phrase in phrases where message.localizedCaseInsensitiveContains(phrase) {
            return true
        }
        return false
    }
}

/// Platform renderer contract for the shared VLCKit playback core.
protocol VLCKitRenderingHost: AnyObject, Sendable {
    #if os(macOS)
    var playerView: NSView { get }
    #else
    var playerView: UIView { get }
    #endif

    func attach(to player: VLCMediaPlayer, engine: VLCKitEngine)
    func detach(from player: VLCMediaPlayer)
    func updatePlaybackState(
        currentTimeMs: Int64,
        durationMs: Int64,
        isPlaying: Bool,
        isSeekable: Bool
    )
    func invalidatePlaybackState()
    func setVideoFillEnabled(_ enabled: Bool)
}

@MainActor
private func makeVLCKitRenderingHost() -> any VLCKitRenderingHost {
    #if os(iOS)
    IOSVLCKitRenderingHost()
    #elseif os(tvOS)
    TVOSVLCKitRenderingHost()
    #elseif os(macOS)
    MacOSVLCKitRenderingHost()
    #else
    fatalError("VLCKit is not supported on this platform")
    #endif
}

private final class VLCKitVideoEnhancementFrameSink: NSObject, DuskVLCVideoFrameConsumer, @unchecked Sendable {
    nonisolated(unsafe) private weak var renderer: VideoEnhancementRenderer?
    #if os(iOS)
    /// Tee target for Picture in Picture. The same decoded frames feed a native
    /// sample-buffer PiP window (non-upscaled) alongside the Metal upscaler.
    nonisolated(unsafe) weak var pictureInPictureOutput: VLCKitEnhancedPictureInPictureOutput?
    #endif

    /// `renderer` is nil in Picture in Picture support mode, where the raw tap
    /// exists purely to feed the sample-buffer output (no Metal upscaling).
    init(renderer: VideoEnhancementRenderer?) {
        self.renderer = renderer
        super.init()
    }

    nonisolated func duskVLCVideoOutputDidProduce(_ pixelBuffer: CVPixelBuffer) {
        if let renderer {
            let frame = VideoEnhancementFrame(
                retaining: pixelBuffer,
                channelLayout: .rgbaBytesInBGRA
            )
            // Coalesce on the renderer instead of queueing a main-actor task per
            // frame: under GPU load this drops stale frames rather than letting an
            // unbounded backlog push the video into slow motion behind the audio.
            renderer.enqueue(frame: frame)
        }
        #if os(iOS)
        // Same coalescing discipline for the PiP feed (see the output class).
        pictureInPictureOutput?.submit(pixelBuffer: pixelBuffer)
        #endif
    }
}

/// PlaybackEngine implementation backed by the stable VLCKit 3.x line
/// (MobileVLCKit on iOS/iPadOS, TVVLCKit on tvOS).
///
/// Shared playback logic lives here. Platform-specific rendering behavior
/// lives in `VLCKitRendererIOS.swift` and `VLCKitRendererTVOS.swift`.
@MainActor
@Observable
final class VLCKitEngine: NSObject, PlaybackEngine {
    private static let seekSettleDelay: Duration = .milliseconds(150)
    private static let seekRetryDelay: Duration = .milliseconds(450)
    private static let pendingSeekTolerance: TimeInterval = 1.0
    private static let pendingSeekStaleUpdateWindow: TimeInterval = 1.5
    /// Ceiling on holding the optimistic post-seek position while the player
    /// refills (see `shouldAcceptUpdatedTime`). A refill this long is no longer
    /// a seek that is about to land — the stall recovery in `PlayerViewModel`
    /// owns it from there — so the reported time stops pretending.
    private static let pendingSeekRefillHoldWindow: TimeInterval = 12.0

    private(set) var state: PlaybackState = .idle
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    var playbackRate: Float { state == .playing ? mediaPlayer.rate : 0 }
    private(set) var isBuffering = false
    private(set) var error: PlaybackError?
    private(set) var availableSubtitleTracks: [SubtitleTrack] = []
    private(set) var availableAudioTracks: [AudioTrack] = []
    var selectedSubtitleTrackID: Int? {
        guard state == .playing || state == .paused else { return nil }
        let index = mediaPlayer.currentVideoSubTitleIndex
        return index >= 0 ? modelIDsByTrackID["spu/\(index)"] : nil
    }
    private(set) var selectedAudioTrackID: Int?
    private(set) var failedAudioDecoderTrackID: Int?
    private(set) var playbackDiagnostics: [PlaybackEngineDiagnostic] = [] {
        // Every path that resets the diagnostics starts or ends a session.
        didSet {
            guard playbackDiagnostics.isEmpty else { return }
            currentVideoQuality = nil
            currentAudioDelivery = nil
            lastVideoQualityRefresh = nil
            smoothedVideoBitrate = nil
            didReportDroppedFrames = false
            videoWatchdog.reset()
            cadenceMonitor.reset()
            isPacingDisabledForItem = false
            videoEnhancementRenderer?.presentationPacing.reset()
            if VLCNativePresentPacing.isOwned(by: self) { VLCNativePresentPacing.pacing.reset() }
            lostFrameWindow.reset()
        }
    }
    /// Lost pictures over the last minute, for error reports.
    @ObservationIgnored private var lostFrameWindow = LostFrameWindow()
    /// When the current item was opened; reopens of the same item keep it.
    @ObservationIgnored private var itemOpenedAt: Date?
    /// The log bridge's interlace count when the current item was opened.
    @ObservationIgnored private var interlacedDetectionBaseline = 0
    /// One `dropped_frames` report per session.
    @ObservationIgnored private var didReportDroppedFrames = false
    /// Re-seeks in place when the picture degrades while the clock runs.
    @ObservationIgnored private var videoWatchdog = VLCVideoDegradationWatchdog()
    /// Re-seeks in place when what the Metal path put on the glass went bad.
    @ObservationIgnored private var cadenceMonitor = VideoCadenceRecoveryMonitor()
    /// Vsync pacing for both video surfaces (`VideoPresentationPacer`).
    @ObservationIgnored private let presentationPacingMode = VideoPresentationPacingMode.current
    /// Pacing went bad once on this item: plain presents for the rest of it.
    @ObservationIgnored private var isPacingDisabledForItem = false
    /// Keeps the display link that feeds `VideoDisplayGrid` running.
    @ObservationIgnored private var displayGridLease: VideoDisplayGridLease?
    @ObservationIgnored private var loggedPacingEngaged = false
    /// Reopens in place when VideoToolbox gave up mid-play. Per item: a reopen
    /// keeps its budget (`playbackDiagnostics` resets do not touch it).
    @ObservationIgnored private var hardwareDecoderRecovery = VLCHardwareDecoderRecovery()
    /// Asks for a server transcode when the picture stutters on an item the
    /// source allows it for (`PlaybackSource.stutterTranscode`).
    @ObservationIgnored private var stutterTranscodeFallback = VLCStutterTranscodeFallback()
    var stutterTranscodeRequest: VLCStutterTranscodeFallback.Reason? { stutterTranscodeFallback.request }
    private(set) var currentVideoQuality: PlaybackVideoQuality?
    /// The route only (Playback Info's "Audio Output", read like AVPlayer's
    /// through `AudioSessionOutputReading`); libvlc's decoded format is not
    /// exposed here. Refreshed on the 2 s quality tick.
    private(set) var currentAudioDelivery: PlaybackAudioDelivery?
    @ObservationIgnored private var lastVideoQualityRefresh: Date?
    @ObservationIgnored private var smoothedVideoBitrate: Double?
    var videoEnhancementStatus: VideoEnhancementStatus {
        if usesNativeSubtitleOutput {
            return VideoEnhancementStatus(
                state: .disabled,
                reason: "Native VLC renderer retained for subtitle playback until this item ends"
            )
        }
        if let videoEnhancementRenderer {
            return videoEnhancementRenderer.status
        }
        return videoEnhancementRequest.nonRenderingStatus
    }
    var onPlaybackEnded: (@MainActor () -> Void)?

    // VLCKit feeds iOS a raw audio stream that the `.moviePlayback` spatializer
    // keeps re-negotiating on a Bluetooth route, underrunning the output and
    // stuttering the sound. Opt out of the spatialized session for a plain one.
    var prefersSpatializedAudioSession: Bool { false }

    #if os(iOS)
    private(set) var isPictureInPicturePossible = false
    private(set) var isPictureInPictureActive = false
    @ObservationIgnored private weak var pictureInPictureDelegate: (any PlaybackPictureInPictureDelegate)?
    /// Native sample-buffer PiP output. Present while Video Enhancement's raw
    /// frame tap is active, or while the on-demand PiP support mode below is.
    @ObservationIgnored private var enhancedPictureInPictureOutput: VLCKitEnhancedPictureInPictureOutput?
    /// On-demand Picture in Picture for plain (non-enhanced) sessions.
    /// VLCKit 3.x has no drawable-native PiP and libvlc has exactly one video
    /// output, so the button tap swaps the whole rendering pipeline: the raw
    /// frame tap is attached, the sample-buffer layer becomes the PRIMARY
    /// on-screen surface, media reloads in place at the current position
    /// (raw callbacks must be installed before play), and the output starts
    /// PiP once its controller can (`requestStart`). The mode persists for the
    /// rest of the session — switching back would be another visible reload.
    @ObservationIgnored private var isPipSupportModeActive = false
    #endif
    /// Bumped whenever `makePlayerView()` would return a different view
    /// (entering PiP support mode); `PlayerViewModel` re-fetches the view.
    private(set) var playerViewGeneration = 0

    nonisolated(unsafe) private let mediaPlayer: VLCMediaPlayer
    private let renderingHost: any VLCKitRenderingHost
    @ObservationIgnored private var delegatingPlaybackCoordinator: AVDelegatingPlaybackCoordinator!
    @ObservationIgnored nonisolated(unsafe) private var coordinatedItemIdentifier: String?
    @ObservationIgnored private var coordinatedCommandGeneration = UUID()

    private var pendingStartPosition: TimeInterval?
    /// True from `load` / a reopen in place until the resume seek has been
    /// issued. A time libvlc reports in that window belongs to the item being
    /// replaced or to the new one opening at 0, and must not be published.
    @ObservationIgnored private var isAwaitingStartSeek = false
    private var hasAppliedStartPosition = false
    /// libvlc reported a length for the current input.
    @ObservationIgnored private var inputHasLength = false
    /// libvlc reported a time for the current input, so its demuxer has a
    /// clock origin and a position seek keeps the clock right.
    @ObservationIgnored private var inputHasReportedTime = false
    /// A time seek waiting for the input's first reported time.
    @ObservationIgnored private var deferredPositionSeekTarget: TimeInterval?
    /// The position seek standing in for a time seek that is in flight.
    @ObservationIgnored private var positionSeekEmulation: VLCPositionSeekEmulation?
    private var hasReportedPlaybackEnded = false
    private var suppressPlaybackEndedEvent = false
    private var ignoreNextStoppedEvent = false
    private var pendingSeekTarget: TimeInterval?
    /// Count of consecutive accepted, advancing time updates while playing
    /// with no seek in flight. Reset by anything that truly disturbs the
    /// pipeline (load, seek, pause, stall recovery) — but deliberately NOT
    /// by buffering state events and NOT gated on `isBuffering`: libvlc
    /// emits buffering events continuously on network streams (cache-level
    /// churn), which kept this counter pinned at zero forever — device logs
    /// proved the audio revive and the automatic track selection never ran
    /// at all on network playback. Advancing time IS the proof the pipeline
    /// is rendering; a real refill freezes the clock and stops the count on
    /// its own.
    private var steadyPlaybackTicks = 0
    private var pendingSeekStartedAt: Date?
    /// One-shot: an audio-output disturbance (load, stall recovery, or a
    /// seek — every seek flushes the output) schedules a single pause→play
    /// "revive" once playback is up. The vendored libvlc patches recover
    /// every *detectable* audio failure, but the iOS AudioUnit output still
    /// has states where it renders silence while reporting success, and
    /// neither libvlc nor the app can observe them. The only universal cure
    /// is the pause→resume cycle (AudioOutputUnitStop → session
    /// reactivation → AudioOutputUnitStart → render unlatch, plus a fresh
    /// timing report that re-syncs the master clock).
    ///
    /// The revive is CLOSED-LOOP: every step waits for libvlc's own state
    /// confirmation instead of racing it with wall-clock timers (an
    /// open-loop pause → sleep → play provably lost the race on slow
    /// connections: the timed play was processed before the pause, which
    /// then confirmed afterwards and stranded the player paused). Phases:
    /// pause issued → wait for the .paused event → gap → play issued →
    /// wait for the .playing event (stray late pauses are re-played,
    /// bounded). The only timers are failsafes whose expiry action is safe
    /// and idempotent in every ordering.
    private enum AudioRevivePhase {
        case inactive
        case awaitingPauseConfirmation
        case awaitingResumeConfirmation
    }

    private var needsSettleAudioRevive = false
    private var audioRevivePhase: AudioRevivePhase = .inactive
    private var audioReviveResumeAttempts = 0
    /// While true (initial bring-up only, not seeks), the engine reports
    /// `.loading` instead of `.playing` until the revive completes, so the
    /// whole warmup — including the pause→resume — reads as load time and
    /// the UI never sees a play→pause→play flap.
    private var isInitialAudioWarmup = false
    /// Raw "libvlc reported playing" flag, independent of the masked
    /// user-facing `state`. Drives the revive machinery.
    private var vlcReportedPlaying = false
    private var lastAudioReviveAt: Date?
    @ObservationIgnored nonisolated(unsafe) private var audioReviveTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var audioInterruptionWatchdogTask: Task<Void, Never>?
    private var currentAttemptContext: PlaybackAttemptContext?
    private var currentSource: PlaybackSource?
    /// The user's subtitle size preference, pushed in by the coordinator.
    private var subtitleFontSize: SubtitleFontSize = .default
    /// Manual audio sync (#67). libvlc keeps the delay on the input, so a new
    /// or reopened input starts at zero; `.playing` re-applies it.
    private var audioDelayMilliseconds = 0
    private var subtitleDelayMilliseconds = 0
    /// The user's subtitle look, pushed in by the coordinator before load.
    private var subtitleStyle: SubtitleStyle = .default
    private let subtitleLiftAnimator = SubtitleLiftAnimator()
    private var subtitleRenderHeight: Double = 0
    /// Where the session wants subtitles (#111), kept so a track switch, the
    /// video size becoming known or a zoom change can place them again.
    @ObservationIgnored private var subtitlePlacement: SubtitlePlacement?
    /// What the current `sub-margin` was worked out for.
    @ObservationIgnored private var subtitlePlacementBasis: SubtitlePlacementBasis?
    @ObservationIgnored private var isVideoFillEnabled = false
    /// The text style (system caption style + Dusk's size step) the currently
    /// open media was started with. VLCKit 3.x's text renderer only reads its
    /// options when an input attaches, so a mismatch here means the session
    /// has to be reopened before the new style shows up.
    private var loadedSubtitleStyle: VLCTextRendererStyle?
    @ObservationIgnored nonisolated(unsafe) private var captionStyleObserver: NSObjectProtocol?
    /// Audio track POSITION (index among the media's audio elementary streams,
    /// what `:audio-track` takes) that was playing when an in-place reopen was
    /// started. Reopening rebuilds the input, so without this the media would
    /// come back on the automatic preselect and silently drop a manual audio
    /// choice. Preselecting via the media option rather than switching the ES
    /// afterwards keeps the reopen free of the fragile post-start ES switch.
    private var reopenAudioTrackPosition: Int?
    private var lastAppliedAudioConfigSignature: String?
    /// The caching the open media was started with (locality tier raised to
    /// the audio route's latency), shown in Playback Info.
    private var appliedCachingMilliseconds: Int?
    // VLCKit 3 identifies player tracks by libvlc elementary-stream indexes,
    // which are only unique per track kind. Key them as "audio/<index>" /
    // "spu/<index>" and map each key to a stable unique Int for the
    // `AudioTrack`/`SubtitleTrack` models, and back for selection.
    private var trackIDsByModelID: [Int: String] = [:]
    private var modelIDsByTrackID: [String: Int] = [:]
    private var nextTrackModelID = 1
    /// nil means no choice yet; -1 is an explicit Off choice. Keep the intent
    /// across input rebuilds, separately from the selection VLC reports.
    private var requestedSubtitleIndex: Int32?
    /// Plex sidecar subtitles mounted on the current media, in the order they
    /// were added. See the "External subtitles" section below.
    private var externalSubtitleAttachments: [ExternalSubtitleAttachment] = []
    /// SPU elementary-stream indexes that belong to the container itself,
    /// captured just before the first slave of the current input is added.
    /// nil means "not captured for this input yet"; a media reopen resets it.
    private var embeddedSubtitleESIndexes: Set<Int>?
    /// Sidecar that should become the active subtitle track as soon as its
    /// elementary stream shows up (a fresh `select: true` attach, or a
    /// selection being restored after an in-place media reopen).
    private var pendingExternalSubtitleSelectionURL: URL?
    @ObservationIgnored nonisolated(unsafe) private var externalSubtitleAttachTask: Task<Void, Never>?
    private var subtitleSelectionAttempts = 0
    private var lastSubtitleSelectionAttemptAt: Date?
    /// Metadata for the current audio track list, keyed by ES index. Feeds the
    /// audio-output policy and diagnostics (VLCKit 3 exposes codec/channel data
    /// only through `VLCMedia.tracksInformation`, not on the player).
    private var latestAudioTrackInfosByIndex: [Int: VLCTrackInfo] = [:]
    /// TrueHD decode watchdog (see `watchTrueHDDecoding(at:)`).
    private var trueHDDecodeWatch: TrueHDDecodeWatch?
    private var verifiedTrueHDTrackID: Int?
    private var trueHDDecoderFailureBaseline = 0
    /// Last seen (audio, text) track counts; see `refreshTracksIfCountsChanged`.
    private var lastObservedTrackCounts: (audio: Int32, text: Int32) = (-1, -1)
    @ObservationIgnored nonisolated(unsafe) private var audioSessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated(unsafe) private var seekVerificationTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var loadValidationTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var videoRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsVideoRefreshOnPlay = false
    /// Sticky until the next item: vmem cannot export SPU separately and its
    /// late-blend workaround resizes every frame on the CPU.
    private var usesNativeSubtitleOutput = false
    private var pauseAfterSubtitleOutputReopen = false
    /// Whether the last opened input rendered into vmem (raw frames) rather
    /// than VLC's native drawable; nil until one has opened. See
    /// `finishValidatedLoad`: changing kinds needs the old output destroyed.
    @ObservationIgnored private var openedRawVideoOutput: Bool?
    @ObservationIgnored private var videoOutputReplacementTask: Task<Void, Never>?
    @ObservationIgnored private var retiringRawVideoOutput: DuskVLCRawVideoOutput?
    @ObservationIgnored private var videoEnhancementRequest: VideoEnhancementRequest = .disabled
    @ObservationIgnored private var videoEnhancementRenderer: VideoEnhancementRenderer?
    @ObservationIgnored nonisolated(unsafe) private var rawVideoFrameSink: VLCKitVideoEnhancementFrameSink?
    @ObservationIgnored nonisolated(unsafe) private var rawVideoOutput: DuskVLCRawVideoOutput?

    /// Shared libvlc instance. On the stable 3.x line the iOS/tvOS audio
    /// output IS the classic pull-model AudioUnit module — the
    /// `avsamplebuffer` output that libvlc 4.0-dev defaulted to (and whose
    /// clock drift caused the cyclic audio dropouts documented in
    /// docs/audio-silence-postmortem.md) does not exist on this branch, so no
    /// `--aout` pin or A/B toggle is needed.
    /// CJK subtitle fallback to the bundled Noto Sans CJK instead of PingFang,
    /// which libvlc's FreeType cannot open (#109, #85). See
    /// DuskVLCFontFallback.h. Installed once, before the shared library.
    nonisolated static let isCJKSubtitleFallbackActive: Bool = {
        let active = DuskVLCFontFallback.install()
        if !active {
            vlcKitEngineLogger.error("VLCKit CJK subtitle fallback unavailable")
        }
        return active
    }()

    nonisolated(unsafe) private static let sharedLibrary: VLCLibrary = {
        _ = isCJKSubtitleFallbackActive
        let library = VLCLibrary(options: [])
        library.loggers = [VLCLibraryLogBridge.shared]
        return library
    }()

    /// Master switch for the pause→play audio revive machinery below.
    ///
    /// The revive was built against libvlc 4.0-dev's rewritten audio output,
    /// which could latch into rendering silence while reporting success (see
    /// docs/audio-silence-postmortem.md). The vendored stable 3.x line uses
    /// the field-proven audiounit output that has shown none of those states,
    /// so the machinery is DORMANT by default and kept only as a safety net —
    /// set the `vlcAudioReviveEnabled` user default to re-arm it without a
    /// rebuild if silent playback is ever observed on this stack.
    private static var isAudioReviveEnabled: Bool {
        UserDefaults.standard.bool(forKey: "vlcAudioReviveEnabled")
    }

    /// Audit of the VLCKit binary actually loaded into THIS process. Xcode's
    /// framework-embed step can silently reuse a stale cached copy when a
    /// checked-in binary is replaced in-place — device builds have shipped
    /// outdated VLCKit while the repo contained a newer one, making fixes
    /// look ineffective (see docs/audio-silence-postmortem.md). Build-time
    /// staleness is caught by scripts/verify_embedded_vlckit.sh (Mach-O UUID
    /// compare against Frameworks/); this runtime audit reports the loaded
    /// libvlc version so Playback Info can state definitively which build is
    /// running.
    static let vendoredVLCKitAudit: (isExpectedBuild: Bool, detail: String) = {
        let version = sharedLibrary.version
        guard version.hasPrefix("3.0.") else {
            return (false, "UNEXPECTED build (libvlc \(version)) — expected the stable 3.x line; clean build / reinstall")
        }
        guard let duskBuild = VLCKitBuildInfo.duskBuild else {
            return (false, "Stock VLCKit 3.x (libvlc \(version)) — not Dusk's build, TrueHD goes through Plex. Needs gh access to marvinvr/dusk-vlckit, then ci_scripts/install_vlckit.sh")
        }
        let trueHD = VLCKitBuildInfo.decodesTrueHD ? "TrueHD" : "no TrueHD"
        return (true, "Dusk VLCKit \(duskBuild) (libvlc \(version), \(trueHD))")
    }()

    override init() {
        let player = VLCMediaPlayer(library: Self.sharedLibrary)
        let renderingHost = makeVLCKitRenderingHost()
        self.mediaPlayer = player
        self.renderingHost = renderingHost
        super.init()

        delegatingPlaybackCoordinator = AVDelegatingPlaybackCoordinator(playbackControlDelegate: self)
        player.delegate = self
        renderingHost.attach(to: player, engine: self)
        configureAudioOutputPolicy()
        registerAudioSessionObserversIfNeeded()
        captionStyleObserver = NotificationCenter.default.addObserver(
            forName: SystemCaptionStyle.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, state == .playing else { return }
                _ = reloadForSubtitleStylingIfNeeded()
            }
        }

        let audit = Self.vendoredVLCKitAudit
        if audit.isExpectedBuild {
            vlcKitEngineLogger.notice("VLCKit audit: \(audit.detail, privacy: .public)")
        } else {
            vlcKitEngineLogger.error("VLCKit audit: \(audit.detail, privacy: .public)")
        }
    }

    deinit {
        for observer in audioSessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let captionStyleObserver {
            NotificationCenter.default.removeObserver(captionStyleObserver)
        }
        loadValidationTask?.cancel()
        seekVerificationTask?.cancel()
        videoRefreshTask?.cancel()
        audioReviveTask?.cancel()
        audioInterruptionWatchdogTask?.cancel()
        externalSubtitleAttachTask?.cancel()
        mediaPlayer.stop()
        rawVideoOutput?.detach()
        mediaPlayer.delegate = nil
        renderingHost.detach(from: mediaPlayer)
        VLCNativePresentPacing.release(owner: self)
    }

    func load(source: PlaybackSource) {
        guard (try? source.credentialPolicy.validate(URLRequest(url: source.url))) != nil else {
            stop()
            error = .networkError("A secure connection is required to send the Plex token.")
            state = .error
            return
        }
        loadValidationTask?.cancel()
        videoOutputReplacementTask?.cancel()
        videoRefreshTask?.cancel()
        videoRefreshTask = nil
        mediaPlayer.rate = 1
        if presentationPacingMode == .on, displayGridLease == nil {
            displayGridLease = VideoDisplayGrid.shared.lease()
        }
        cancelAudioRevive()
        armSettleAudioRevive(initialBringUp: true)
        vlcReportedPlaying = false
        #if os(iOS)
        // A new source starts on the native drawable; PiP support mode is
        // re-entered on demand.
        tearDownPictureInPictureSupportModeIfNeeded()
        #endif
        rawVideoOutput?.detach()
        if usesNativeSubtitleOutput {
            configureVideoEnhancement(videoEnhancementRequest)
            playerViewGeneration += 1
        }
        pauseAfterSubtitleOutputReopen = false
        currentAttemptContext = source.context
        currentSource = source
        state = .loading
        isBuffering = true
        error = nil
        // The position is where playback will start (as on AVPlayer), not 0:
        // the resume seek is only issued once the load has been validated,
        // and until then the play bar would sit on 0:00.
        currentTime = source.isLiveStream ? 0 : max(0, source.startPosition ?? 0)
        duration = 0
        resetPositionSeekEmulation()
        isAwaitingStartSeek = !source.isLiveStream && (source.startPosition ?? 0) > 0
        hasAppliedStartPosition = false
        hasReportedPlaybackEnded = false
        suppressPlaybackEndedEvent = false
        ignoreNextStoppedEvent = false
        clearPendingSeek()
        pendingStartPosition = source.startPosition
        steadyPlaybackTicks = 0
        availableSubtitleTracks = []
        subtitlePlacementBasis = nil
        if subtitleLiftAnimator.currentLift != 0 {
            subtitleLiftAnimator.reset()
            DuskVLCTextRenderer.setSubtitleMargin(0, on: mediaPlayer)
        }
        availableAudioTracks = []
        selectedAudioTrackID = nil
        playbackDiagnostics = []
        lastAppliedAudioConfigSignature = nil
        trackIDsByModelID = [:]
        modelIDsByTrackID = [:]
        nextTrackModelID = 1
        requestedSubtitleIndex = nil
        subtitleSelectionAttempts = 0
        lastSubtitleSelectionAttemptAt = nil
        resetExternalSubtitleAttachments()
        reopenAudioTrackPosition = nil
        latestAudioTrackInfosByIndex = [:]
        trueHDDecodeWatch = nil
        verifiedTrueHDTrackID = nil
        trueHDDecoderFailureBaseline = VLCLibraryLogBridge.shared.trueHDDecoderFailures
        hardwareDecoderRecovery.reset(failureBaseline: VLCLibraryLogBridge.shared.hardwareVideoDecoderFailures)
        interlacedDetectionBaseline = VLCLibraryLogBridge.shared.interlacedVideoDetections
        stutterTranscodeFallback.reset()
        itemOpenedAt = Date()
        lostFrameWindow.reset()
        failedAudioDecoderTrackID = nil
        lastObservedTrackCounts = (-1, -1)
        syncRendererPlaybackState()

        vlcKitEngineLogger.notice(
            "Playback attempt \(source.context.attemptLabel, privacy: .public) starting in VLCKit for ratingKey \(source.context.itemID, privacy: .public), media \(source.context.mediaID, privacy: .public), part \(source.context.partID, privacy: .public), URL \(source.context.sanitizedPlaybackURL, privacy: .public)"
        )

        let attemptID = source.context.attemptID
        loadValidationTask = Task { [weak self] in
            guard let self else { return }

            if let validation = await PlaybackError.validateDirectPlay(source.url) {
                guard !Task.isCancelled else { return }
                self.failLoad(
                    validation.error,
                    cause: validation.cause,
                    attemptID: attemptID,
                    message: "VLCKit direct-play validation failed"
                )
                return
            }

            guard !Task.isCancelled else { return }
            self.finishValidatedLoad(source: source, attemptID: attemptID)
        }
    }

    func configureVideoEnhancement(_ request: VideoEnhancementRequest) {
        #if os(iOS)
        tearDownPictureInPictureSupportModeIfNeeded()
        #endif
        usesNativeSubtitleOutput = false
        videoEnhancementRequest = request
        videoEnhancementRenderer = VideoEnhancementRenderer(request: request)

        if let videoEnhancementRenderer {
            renderingHost.detach(from: mediaPlayer)
            let frameSink = VLCKitVideoEnhancementFrameSink(renderer: videoEnhancementRenderer)
            rawVideoFrameSink = frameSink
            // Detach before replacing: a dropped-but-still-attached output keeps
            // feeding the renderer it was built for.
            rawVideoOutput?.detach()
            rawVideoOutput = DuskVLCRawVideoOutput(frameConsumer: frameSink)
            #if os(iOS)
            configureEnhancedPictureInPicture(frameSink: frameSink)
            #endif
        } else {
            rawVideoOutput?.detach()
            rawVideoOutput = nil
            rawVideoFrameSink = nil
            #if os(iOS)
            teardownEnhancedPictureInPicture()
            #endif
            renderingHost.attach(to: mediaPlayer, engine: self)
        }
    }

    func play() {
        pauseAfterSubtitleOutputReopen = false
        guard coordinatedItemIdentifier == nil else {
            delegatingPlaybackCoordinator.coordinateRateChange(to: 1, options: [])
            return
        }
        // A size or system caption style change made while paused is applied
        // by the reload here, which resumes playback by itself.
        if reloadForSubtitleStylingIfNeeded() { return }
        playLocally()
    }

    private func playLocally(reseekPausedAudio: Bool = true) {
        let wasPaused = state == .paused
        if wasPaused, reseekPausedAudio {
            // Stock VLC 3.x's Apple AudioUnit output flushes its queued audio
            // when pausing because it cannot recover the output delay after
            // AudioOutputUnitStop. Its own source notes that this loses 1–2 s
            // of audio on resume. Re-seeking to the paused timestamp rebuilds
            // both decoder queues before unpausing, so audio rejoins through
            // the same locality-sized cache used at startup instead of waiting
            // for the discarded audio window to pass.
            let resumePosition = Self.pausedResumePosition(
                pendingSeekTarget: pendingSeekTarget,
                observedTime: observedPlayerTime,
                currentTime: currentTime
            )
            seekLocally(to: resumePosition)

            // A real pause→resume already re-runs the session-activation +
            // AudioOutputUnitStart sequence — the exact cure the pending
            // revive would perform — so a second cycle is redundant. Clear
            // the arm after the refill seek above has had a chance to set it.
            needsSettleAudioRevive = false
            isInitialAudioWarmup = false
        }
        suppressPlaybackEndedEvent = false
        mediaPlayer.play()
        if wasPaused || needsVideoRefreshOnPlay {
            if needsVideoRefreshOnPlay {
                needsVideoRefreshOnPlay = false
                refreshVideoOutputAfterResume()
            }
            scheduleVideoOutputRefreshAfterResume()
        }
        syncRendererPlaybackState()
    }

    /// Where the resume-from-pause refill seek goes. A seek issued while
    /// paused (the tvOS scrub commit, which seeks and then resumes in the same
    /// turn) has not moved libvlc's clock yet, so `observedTime` still holds
    /// the pre-seek position; re-seeking there threw the viewer's target away.
    /// A pending target therefore wins over the observed clock.
    static func pausedResumePosition(
        pendingSeekTarget: TimeInterval?,
        observedTime: TimeInterval,
        currentTime: TimeInterval
    ) -> TimeInterval {
        if let pendingSeekTarget {
            return pendingSeekTarget
        }
        return observedTime > 0 ? observedTime : currentTime
    }

    func pause() {
        guard coordinatedItemIdentifier == nil else {
            delegatingPlaybackCoordinator.coordinateRateChange(to: 0, options: [])
            return
        }
        pauseLocally()
    }

    private func pauseLocally() {
        // User intent wins over an in-flight revive: tear its sequence down
        // (without consuming a still-pending arm — the resume on the user's
        // own play() consumes it, having run the same cure natively).
        cancelAudioReviveSequence()
        seekVerificationTask?.cancel()
        seekVerificationTask = nil
        videoRefreshTask?.cancel()
        videoRefreshTask = nil
        mediaPlayer.pause()
        state = .paused
        steadyPlaybackTicks = 0
        syncRendererPlaybackState()
    }

    #if os(macOS)
    /// libvlc's volume is 0...200 with 100 as unity; the Mac player never
    /// boosts past unity. Re-applied by the player on every state change,
    /// because libvlc only keeps it once an audio output exists.
    func setVolume(_ volume: Float, muted: Bool) {
        guard let audio = mediaPlayer.audio else { return }
        let target = Int32((max(0, min(volume, 1)) * 100).rounded())
        if audio.volume != target { audio.volume = target }
        #if DEBUG
        let muted = muted || ScreenshotMode.mutesPlayback
        #endif
        if audio.isMuted != muted { audio.isMuted = muted }
    }
    #endif

    func setPlaybackRate(_ rate: Float) {
        let resolvedRate = max(rate, 0.1)
        if coordinatedItemIdentifier != nil {
            delegatingPlaybackCoordinator.coordinateRateChange(to: resolvedRate, options: [])
        } else {
            mediaPlayer.rate = resolvedRate
        }
    }

    var playbackCoordinator: AVPlaybackCoordinator {
        delegatingPlaybackCoordinator
    }

    func configureCoordinatedPlayback(itemIdentifier: String?) {
        coordinatedCommandGeneration = UUID()
        coordinatedItemIdentifier = itemIdentifier

        guard let itemIdentifier else {
            delegatingPlaybackCoordinator.transitionToItem(
                withIdentifier: nil,
                proposingInitialTimingBasedOn: nil
            )
            return
        }

        // A freshly created engine is attached to the GroupSession before its
        // SwiftUI player view calls load(source:). Keep the identity, but do not
        // announce a current item until libvlc has an input for it.
        guard currentSource != nil else { return }
        transitionToCoordinatedItem(
            itemIdentifier,
            proposedRate: state == .playing ? Double(max(mediaPlayer.rate, 0.1)) : 0
        )
    }

    private func transitionToCoordinatedItem(
        _ itemIdentifier: String,
        proposedRate: Double
    ) {
        var snapshotTimebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &snapshotTimebase
        )
        if status == noErr, let snapshotTimebase {
            CMTimebaseSetTime(
                snapshotTimebase,
                time: CMTime(seconds: currentTime, preferredTimescale: 1_000)
            )
            CMTimebaseSetRate(
                snapshotTimebase,
                rate: proposedRate
            )
        }
        delegatingPlaybackCoordinator.transitionToItem(
            withIdentifier: itemIdentifier,
            proposingInitialTimingBasedOn: snapshotTimebase
        )
    }

    func stop() {
        pauseAfterSubtitleOutputReopen = false
        videoOutputReplacementTask?.cancel()
        loadValidationTask?.cancel()
        loadValidationTask = nil
        videoRefreshTask?.cancel()
        videoRefreshTask = nil
        cancelAudioRevive()
        isAwaitingStartSeek = false
        clearPendingSeek()
        suppressPlaybackEndedEvent = true
        ignoreNextStoppedEvent = false
        mediaPlayer.rate = 1
        mediaPlayer.stop()
        rawVideoOutput?.detach()
        #if os(iOS)
        tearDownPictureInPictureSupportModeIfNeeded()
        #endif
        videoEnhancementRenderer?.clear()
        displayGridLease = nil
        VLCNativePresentPacing.release(owner: self)
        state = .stopped
        hasReportedPlaybackEnded = false
        playbackDiagnostics = []
        currentAttemptContext = nil
        currentSource = nil
        loadedSubtitleStyle = nil
        requestedSubtitleIndex = nil
        resetExternalSubtitleAttachments()
        reopenAudioTrackPosition = nil
        syncRendererPlaybackState()
    }

    func handleReturnToForeground() {
        #if os(iOS)
        // VLCKit ignores track re-selection while paused, so defer the
        // video output refresh until play() is called.
        needsVideoRefreshOnPlay = true
        #endif
    }

    func setVideoFillEnabled(_ enabled: Bool) {
        // With Video Enhancement active the picture is drawn by the Metal
        // renderer; otherwise VLCKit draws straight into the rendering host and
        // the crop is applied there. Forward to both so whichever path is live
        // honors the zoom (the inactive one no-ops).
        videoEnhancementRenderer?.setVideoFillEnabled(enabled)
        renderingHost.setVideoFillEnabled(enabled)
        isVideoFillEnabled = enabled
        applySubtitlePlacementIfNeeded()
    }

    #if os(iOS)
    // MARK: - Picture in Picture

    /// VLCKit 3.x has no drawable-native Picture in Picture (that was a 4.x
    /// feature). The sample-buffer output built for the Video Enhancement path
    /// (`VLCKitEnhancedPictureInPictureOutput`, a real
    /// `AVPictureInPictureController` over an `AVSampleBufferDisplayLayer`) is
    /// the only PiP surface for VLC sessions: it exists while Video
    /// Enhancement's raw frame tap is active, and a plain session gets one on
    /// demand through PiP support mode.
    func setPictureInPictureDelegate(_ delegate: (any PlaybackPictureInPictureDelegate)?) {
        pictureInPictureDelegate = delegate
    }

    func startPictureInPicture() {
        // An existing sample-buffer output (Video Enhancement, or support mode
        // already entered) starts itself once its controller can — even when
        // it is not possible this instant. Never fall through to the support
        // mode swap then: that would tear down the enhancement pipeline.
        if let enhancedPictureInPictureOutput {
            enhancedPictureInPictureOutput.requestStart()
            return
        }
        guard canEnterPictureInPictureSupportMode, !isPipSupportModeActive else { return }
        enterPictureInPictureSupportMode()
    }

    func stopPictureInPicture() {
        enhancedPictureInPictureOutput?.stop()
    }

    /// A plain session can enter support mode whenever media is loaded and
    /// playback is not torn down; the reload resumes from the live position.
    private var canEnterPictureInPictureSupportMode: Bool {
        currentSource != nil && state != .idle && state != .stopped && state != .error
    }

    private func enterPictureInPictureSupportMode() {
        vlcKitEngineLogger.notice("VLCKit entering PiP support mode (pipeline swap + in-place reload)")
        isPipSupportModeActive = true

        let frameSink = VLCKitVideoEnhancementFrameSink(renderer: nil)
        rawVideoFrameSink = frameSink
        rawVideoOutput?.detach()
        rawVideoOutput = DuskVLCRawVideoOutput(frameConsumer: frameSink)
        // PiP has no native VLC drawable. Its explicit pipeline swap is the
        // sole remaining user of the more expensive composited-frame path.
        rawVideoOutput?.requiresLateSubtitleBlending = true
        configureEnhancedPictureInPicture(frameSink: frameSink)
        // The sample-buffer layer is the visible surface in this mode, so the
        // intake must run at full rate even while the floating window is closed.
        enhancedPictureInPictureOutput?.isPrimaryDisplaySurface = true
        renderingHost.detach(from: mediaPlayer)
        playerViewGeneration += 1

        // Same in-place reload as stall recovery: raw video callbacks only
        // take effect on a fresh input, and this resumes at the live position.
        recoverFromStall()
        // The window opens once the reloaded input has put a frame on the
        // layer and the controller has settled (see `requestStart`).
        enhancedPictureInPictureOutput?.requestStart()
    }

    private func tearDownPictureInPictureSupportModeIfNeeded() {
        guard isPipSupportModeActive else { return }
        isPipSupportModeActive = false
        rawVideoOutput?.detach()
        rawVideoOutput = nil
        rawVideoFrameSink = nil
        teardownEnhancedPictureInPicture()
        renderingHost.attach(to: mediaPlayer, engine: self)
        playerViewGeneration += 1
    }

    /// Builds the sample-buffer PiP output for the Video Enhancement path and
    /// bridges its readiness/active/restore events into the engine's observable
    /// PiP state and the coordinator delegate.
    private func configureEnhancedPictureInPicture(frameSink: VLCKitVideoEnhancementFrameSink) {
        // Any previous output has to be cleared before it is dropped, or its
        // render queue can outlive it and run `deinit` off the main thread.
        enhancedPictureInPictureOutput?.clear()
        let output = VLCKitEnhancedPictureInPictureOutput()
        output.playbackDelegate = self
        output.onPictureInPicturePossibleChanged = { [weak self] in
            self?.refreshPictureInPicturePossible()
        }
        output.onPictureInPictureActiveChanged = { [weak self] isActive in
            guard let self else { return }
            self.isPictureInPictureActive = isActive
            self.pictureInPictureDelegate?.pictureInPictureActiveDidChange(isActive)
        }
        output.onRestoreUI = { [weak self] completion in
            guard let self, let delegate = self.pictureInPictureDelegate else {
                completion(true)
                return
            }
            delegate.pictureInPictureRestorePlayerUI(completion: completion)
        }
        frameSink.pictureInPictureOutput = output
        enhancedPictureInPictureOutput = output
        refreshPictureInPicturePossible()
    }

    private func teardownEnhancedPictureInPicture() {
        enhancedPictureInPictureOutput?.clear()
        enhancedPictureInPictureOutput = nil
        isPictureInPictureActive = false
        refreshPictureInPicturePossible()
    }

    private func refreshPictureInPicturePossible() {
        let outputPossible = enhancedPictureInPictureOutput?.isPictureInPicturePossible ?? false
        // Plain sessions show the button too: tapping it enters support mode.
        let newValue = outputPossible || canEnterPictureInPictureSupportMode
        if isPictureInPicturePossible != newValue {
            isPictureInPicturePossible = newValue
        }
    }
    #endif

    func seek(to position: TimeInterval) {
        let clampedPosition = clampedCoordinatedSeekPosition(position)
        guard coordinatedItemIdentifier == nil else {
            delegatingPlaybackCoordinator.coordinateSeek(
                to: CMTime(seconds: clampedPosition, preferredTimescale: 1_000),
                options: []
            )
            return
        }
        seekLocally(to: clampedPosition)
    }

    private func clampedCoordinatedSeekPosition(_ position: TimeInterval) -> TimeInterval {
        if duration > 0 {
            return min(max(position, 0), duration)
        }
        return max(position, 0)
    }

    private func seekLocally(to position: TimeInterval) {
        let clampedPosition: TimeInterval
        if duration > 0 {
            clampedPosition = min(max(position, 0), duration)
        } else {
            clampedPosition = max(position, 0)
        }

        vlcKitEngineLogger.notice(
            "VLCKit seek to \(clampedPosition, format: .fixed(precision: 1), privacy: .public)s (state=\(String(describing: self.state), privacy: .public), buffering=\(self.isBuffering, privacy: .public))"
        )
        pendingSeekTarget = clampedPosition
        pendingSeekStartedAt = Date()
        currentTime = clampedPosition
        steadyPlaybackTicks = 0
        // Every seek flushes the audio output; if the flush leaves it in a
        // silent-but-"healthy" state, the settle revive brings it back once
        // playback is steady again (one revive per burst of seeks — arming is
        // idempotent and the progress clock restarts after the last seek).
        armSettleAudioRevive()

        // Seek without pausing — pausing first creates a race between
        // VLCKit's asynchronous state callbacks and the timed resume,
        // which can leave the player stuck in a paused state.
        applySeek(to: clampedPosition)
        scheduleSeekVerification(target: clampedPosition)
        syncRendererPlaybackState()
    }

    func recoverFromStall() {
        guard let source = currentSource else {
            mediaPlayer.play()
            return
        }

        let recoveryPosition = recoveryStartPosition(for: source)
        if let currentAttemptContext {
            vlcKitEngineLogger.notice(
                "Playback attempt \(currentAttemptContext.attemptLabel, privacy: .public) VLCKit recovering stalled playback at \(recoveryPosition, privacy: .public)s"
            )
        }

        // Reopening the media drops every mounted sidecar subtitle; re-queue
        // them (and remember an active external selection) before the stop.
        prepareExternalSubtitlesForMediaReopen()
        // The reopened input gets a fresh decoder (VideoToolbox again).
        hardwareDecoderRecovery.inputReopened(
            failureBaseline: VLCLibraryLogBridge.shared.hardwareVideoDecoderFailures
        )
        // Same for the audio track: capture the live choice before the stop so
        // the reopened media opens on it instead of the automatic preselect.
        reopenAudioTrackPosition = currentAudioTrackPosition()

        loadValidationTask?.cancel()
        videoRefreshTask?.cancel()
        videoRefreshTask = nil
        cancelAudioRevive()
        armSettleAudioRevive(initialBringUp: true)
        vlcReportedPlaying = false
        clearPendingSeek()
        suppressPlaybackEndedEvent = true
        ignoreNextStoppedEvent = true
        // A renderer swap stops synchronously in `finishValidatedLoad` instead:
        // one stop, one stopped event for the flag above.
        if !needsVideoOutputReplacement {
            mediaPlayer.stop()
        }
        rawVideoOutput?.detach()
        suppressPlaybackEndedEvent = false

        error = nil
        state = .loading
        isBuffering = true
        pendingStartPosition = recoveryPosition
        resetPositionSeekEmulation()
        isAwaitingStartSeek = recoveryPosition > 0
        hasAppliedStartPosition = recoveryPosition <= 0
        steadyPlaybackTicks = 0
        hasReportedPlaybackEnded = false
        availableSubtitleTracks = []
        availableAudioTracks = []
        selectedAudioTrackID = nil
        subtitleSelectionAttempts = 0
        lastSubtitleSelectionAttemptAt = nil
        lastObservedTrackCounts = (-1, -1)
        playbackDiagnostics = []
        syncRendererPlaybackState()

        finishValidatedLoad(source: source, attemptID: source.context.attemptID)
    }

    func selectSubtitleTrack(_ track: SubtitleTrack?) {
        if let track {
            guard let index = vlcTrackIndex(forModelID: track.id),
                  trackIDsByModelID[track.id]?.hasPrefix("spu/") == true else { return }
            requestedSubtitleIndex = Int32(index)
        } else {
            requestedSubtitleIndex = -1
        }
        subtitleSelectionAttempts = 0
        lastSubtitleSelectionAttemptAt = nil
        reconcileSubtitleSelection()
    }

    private func reconcileSubtitleSelection() {
        guard state == .playing || state == .paused else { return }
        let currentIndex = mediaPlayer.currentVideoSubTitleIndex
        applySubtitlePlacementIfNeeded()
        // Observe automatic/default/forced selections as well as picker intent.
        // An explicit Off request wins over a stale observed selection.
        if useNativeOutputForSubtitlesIfNeeded(index: requestedSubtitleIndex ?? currentIndex) {
            return
        }
        guard let requestedSubtitleIndex, currentIndex != requestedSubtitleIndex,
              pendingSeekTarget == nil,
              (pendingStartPosition ?? 0) <= 0 || hasAppliedStartPosition else { return }
        // Track discovery precedes decoder bring-up. Retain early requests
        // until rendering progresses; buffering events alone are not readiness.
        guard state == .paused || steadyPlaybackTicks >= 4 else { return }
        guard mediaPlayer.videoSubTitlesIndexes.contains(where: {
            ($0 as? NSNumber)?.int32Value == requestedSubtitleIndex
        }) else { return }

        let now = Date()
        if let lastSubtitleSelectionAttemptAt,
           now.timeIntervalSince(lastSubtitleSelectionAttemptAt) < 0.5 { return }
        guard subtitleSelectionAttempts < 5 else { return }
        subtitleSelectionAttempts += 1
        lastSubtitleSelectionAttemptAt = now
        // VLCKit's setter discards libvlc_video_set_spu's failure result and
        // selection is processed by the input thread. Never publish the request
        // as confirmed here: later time/state callbacks read it back and retry
        // a dropped/overridden request, even when track counts are unchanged.
        mediaPlayer.currentVideoSubTitleIndex = requestedSubtitleIndex
        vlcKitEngineLogger.notice(
            "VLCKit requesting subtitle ES \(requestedSubtitleIndex, privacy: .public), observed \(currentIndex, privacy: .public), attempt \(self.subtitleSelectionAttempts, privacy: .public)/5"
        )
        if subtitleSelectionAttempts == 5 {
            vlcKitEngineLogger.notice("VLCKit subtitle selection retry limit reached; continuing to observe selection")
        }
    }

    /// Reopen once at the live clock, retaining audio, SPU/slaves and session
    /// identity through the existing recovery flow. A media-level vout option
    /// overrides libvlc_video_set_callbacks' player-level vmem preference; just
    /// detaching callbacks would leave vmem installed with no visible output.
    private func useNativeOutputForSubtitlesIfNeeded(index: Int32) -> Bool {
        guard index >= 0, videoEnhancementRenderer != nil, !usesNativeSubtitleOutput else { return false }
        #if os(iOS)
        guard !isPipSupportModeActive else { return false }
        #endif
        // Before the first video frame there is no output for the subtitle
        // decoder to drain into (see `replaceVideoOutput`). Later time/state
        // callbacks reach this check again.
        guard mediaPlayer.hasVideoOut else { return false }
        requestedSubtitleIndex = index
        pauseAfterSubtitleOutputReopen = state == .paused
        usesNativeSubtitleOutput = true
        // The raw output stays attached and the drawable unset until the
        // blocking stop in `replaceVideoOutput` has returned: an input still
        // bringing up its output would otherwise fall through to the native one
        // on a view with no size and hold that stop for seconds.
        retiringRawVideoOutput = rawVideoOutput
        rawVideoOutput = nil
        rawVideoFrameSink = nil
        videoEnhancementRenderer?.clear()
        videoEnhancementRenderer = nil
        #if os(iOS)
        teardownEnhancedPictureInPicture()
        #endif
        playerViewGeneration += 1
        vlcKitEngineLogger.notice("VLCKit switching to native subtitle output for the rest of this item")
        recoverFromStall()
        return true
    }

    // MARK: - External subtitles

    /// A Plex sidecar subtitle mounted on the current media as a libvlc
    /// playback slave.
    private struct ExternalSubtitleAttachment {
        enum Status {
            case pending
            case preparing
            case applying
            case resolved
            case failed
        }

        let url: URL
        let codec: String?
        var playbackURL: URL?
        var status: Status = .pending
        /// The SPU elementary-stream index libvlc gave the slave, once its
        /// track has appeared in the player's track list.
        var esIndex: Int?
    }

    @ObservationIgnored private var subtitleFileStore = SubtitleFileStore()

    var supportsExternalSubtitles: Bool { true }

    /// Mounts a Plex sidecar subtitle on the running media. The track shows up
    /// asynchronously (libvlc fetches and demuxes the file on the input
    /// thread), which is why this returns acceptance rather than a track id:
    /// `availableSubtitleTracks` gains an entry carrying `externalURL == url`.
    @discardableResult
    func attachExternalSubtitle(_ url: URL, codec: String?, select: Bool) -> Bool {
        guard currentSource != nil else { return false }

        if select {
            pendingExternalSubtitleSelectionURL = url
        }

        if let existing = externalSubtitleAttachments.firstIndex(where: { $0.url == url }) {
            switch externalSubtitleAttachments[existing].status {
            case .resolved:
                if select, let esIndex = externalSubtitleAttachments[existing].esIndex {
                    pendingExternalSubtitleSelectionURL = nil
                    requestExternalSubtitleSelection(esIndex: Int32(esIndex))
                }
            case .failed:
                externalSubtitleAttachments[existing].status = .pending
                pumpExternalSubtitleAttachments()
            case .pending, .preparing, .applying:
                break
            }
            return true
        }

        externalSubtitleAttachments.append(ExternalSubtitleAttachment(url: url, codec: codec))
        vlcKitEngineLogger.notice(
            "VLCKit queued external subtitle slave (select=\(select, privacy: .public), queued=\(self.externalSubtitleAttachments.count, privacy: .public))"
        )
        pumpExternalSubtitleAttachments()
        return true
    }

    /// Adds queued sidecars one at a time. libvlc appends each slave's
    /// elementary stream after the ones already known and gives no id back
    /// (`addPlaybackSlave` returns 0 on success, not a track id), so a serial
    /// queue is what lets `refreshTracks` attribute a newly appeared SPU index
    /// to the right sidecar URL.
    private func pumpExternalSubtitleAttachments() {
        // Adding a slave before the input exists would only land in the media's
        // slave list, and attributing elementary streams needs the container's
        // own tracks to be known first.
        guard currentSource != nil, state == .playing || state == .paused else { return }
        guard !externalSubtitleAttachments.contains(where: { $0.status == .preparing || $0.status == .applying }) else { return }
        guard let next = externalSubtitleAttachments.firstIndex(where: { $0.status == .pending }) else {
            externalSubtitleAttachTask?.cancel()
            externalSubtitleAttachTask = nil
            return
        }

        let attachment = externalSubtitleAttachments[next]
        if let playbackURL = attachment.playbackURL {
            mountExternalSubtitle(at: next, playbackURL: playbackURL)
            return
        }
        externalSubtitleAttachments[next].status = .preparing
        let store = subtitleFileStore
        externalSubtitleAttachTask = Task { @MainActor [weak self] in
            let playbackURL: URL
            do {
                playbackURL = try await store.prepare(attachment.url, codec: attachment.codec)
            } catch {
                guard !Task.isCancelled else { return }
                // Preserve VLC's original delivery if fetching/detection fails.
                // Never log the error: URLSession errors can include Plex tokens.
                vlcKitEngineLogger.notice("Subtitle normalization unavailable; using original sidecar")
                playbackURL = attachment.url
            }
            guard !Task.isCancelled, let self,
                  self.externalSubtitleAttachments.indices.contains(next),
                  self.externalSubtitleAttachments[next].url == attachment.url,
                  self.externalSubtitleAttachments[next].status == .preparing else { return }
            self.externalSubtitleAttachments[next].playbackURL = playbackURL
            self.mountExternalSubtitle(at: next, playbackURL: playbackURL)
        }
    }

    private func mountExternalSubtitle(at next: Int, playbackURL: URL) {
        captureEmbeddedSubtitleESIndexesIfNeeded()
        externalSubtitleAttachments[next].status = .applying
        let url = externalSubtitleAttachments[next].url
        let shouldSelect = pendingExternalSubtitleSelectionURL == url
        let result = mediaPlayer.addPlaybackSlave(playbackURL, type: .subtitle, enforce: shouldSelect)
        vlcKitEngineLogger.notice(
            "VLCKit adding subtitle slave (enforce=\(shouldSelect, privacy: .public), result=\(result, privacy: .public))"
        )

        guard result == 0 else {
            externalSubtitleAttachments[next].status = .failed
            pumpExternalSubtitleAttachments()
            return
        }
        watchExternalSubtitleAttachment()
    }

    /// Polls for the slave's track while one is in flight: `esAdded` covers the
    /// common case, but the track-count poll only runs on time ticks, which
    /// stop while paused. Gives up after a few seconds so one unreadable
    /// sidecar cannot block the rest of the queue.
    private func watchExternalSubtitleAttachment() {
        externalSubtitleAttachTask?.cancel()
        externalSubtitleAttachTask = Task { @MainActor [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                guard self.externalSubtitleAttachments.contains(where: { $0.status == .applying }) else { return }
                self.refreshTracksIfCountsChanged()
            }
            guard !Task.isCancelled, let self,
                  let stuck = self.externalSubtitleAttachments.firstIndex(where: { $0.status == .applying }) else {
                return
            }
            vlcKitEngineLogger.notice("VLCKit external subtitle slave produced no track; dropping it")
            self.externalSubtitleAttachments[stuck].status = .failed
            self.pumpExternalSubtitleAttachments()
        }
    }

    private func captureEmbeddedSubtitleESIndexesIfNeeded() {
        guard embeddedSubtitleESIndexes == nil else { return }
        embeddedSubtitleESIndexes = Set(
            mediaPlayer.videoSubTitlesIndexes
                .compactMap { ($0 as? NSNumber)?.intValue }
                .filter { $0 >= 0 }
        )
    }

    /// Attributes a newly appeared SPU elementary stream to the slave currently
    /// being added, then reports the sidecar URL for every resolved ES index so
    /// `refreshTracks` can publish it on the track.
    private func resolveExternalSubtitleAttachments(for infos: [VLCTrackInfo]) -> [Int: URL] {
        guard !externalSubtitleAttachments.isEmpty else { return [:] }

        if let embeddedSubtitleESIndexes,
           let applying = externalSubtitleAttachments.firstIndex(where: { $0.status == .applying }) {
            let claimed = Set(externalSubtitleAttachments.compactMap(\.esIndex))
            if let newIndex = infos
                .map(\.index)
                .filter({ !embeddedSubtitleESIndexes.contains($0) && !claimed.contains($0) })
                .min() {
                externalSubtitleAttachTask?.cancel()
                externalSubtitleAttachTask = nil
                externalSubtitleAttachments[applying].esIndex = newIndex
                externalSubtitleAttachments[applying].status = .resolved
                vlcKitEngineLogger.notice(
                    "VLCKit mounted external subtitle as SPU ES \(newIndex, privacy: .public)"
                )
                if pendingExternalSubtitleSelectionURL == externalSubtitleAttachments[applying].url {
                    pendingExternalSubtitleSelectionURL = nil
                    requestExternalSubtitleSelection(esIndex: Int32(newIndex))
                }
                pumpExternalSubtitleAttachments()
            }
        }

        return Dictionary(
            externalSubtitleAttachments.compactMap { attachment in
                attachment.esIndex.map { ($0, attachment.url) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func requestExternalSubtitleSelection(esIndex: Int32) {
        requestedSubtitleIndex = esIndex
        subtitleSelectionAttempts = 0
        lastSubtitleSelectionAttemptAt = nil
        reconcileSubtitleSelection()
    }

    /// libvlc slaves live on the input, so every in-place reopen (stall
    /// recovery, the subtitle-size restyle, the PiP support-mode swap) drops
    /// them. Re-queue them in their original order — the ES attribution depends
    /// on that order — and remember an active external selection so it can be
    /// restored once the slave is back.
    private func prepareExternalSubtitlesForMediaReopen() {
        guard !externalSubtitleAttachments.isEmpty else { return }
        externalSubtitleAttachTask?.cancel()
        externalSubtitleAttachTask = nil

        let selectedIndex = requestedSubtitleIndex.map(Int.init)
            ?? Int(mediaPlayer.currentVideoSubTitleIndex)
        if let selected = externalSubtitleAttachments.first(where: { $0.esIndex == selectedIndex }) {
            pendingExternalSubtitleSelectionURL = selected.url
            // The old index is meaningless after the reopen and may now belong
            // to an embedded track; drop the intent until the remounted slave
            // reports its new index.
            requestedSubtitleIndex = nil
        }

        embeddedSubtitleESIndexes = nil
        for index in externalSubtitleAttachments.indices {
            externalSubtitleAttachments[index].esIndex = nil
            externalSubtitleAttachments[index].status = .pending
        }
    }

    private func resetExternalSubtitleAttachments() {
        externalSubtitleAttachTask?.cancel()
        externalSubtitleAttachTask = nil
        externalSubtitleAttachments = []
        subtitleFileStore = SubtitleFileStore()
        embeddedSubtitleESIndexes = nil
        pendingExternalSubtitleSelectionURL = nil
    }

    func selectAudioTrack(_ track: AudioTrack) {
        if let index = vlcTrackIndex(forModelID: track.id) {
            mediaPlayer.currentAudioTrackIndex = Int32(index)
        }
        selectedAudioTrackID = track.id
        configureAudioOutputPolicy(reason: "audio-track-selected")
    }

    /// Position of the playing audio ES among the media's audio ESes, which is
    /// what `:audio-track` addresses. nil when audio is off or there is no real
    /// choice to preserve, so single-track and HLS sources keep opening exactly
    /// as they do today.
    private func currentAudioTrackPosition() -> Int? {
        let current = Int(mediaPlayer.currentAudioTrackIndex)
        guard current >= 0 else { return nil }
        let indexes = mediaPlayer.audioTrackIndexes
            .compactMap { ($0 as? NSNumber)?.intValue }
            .filter { $0 >= 0 }
        guard indexes.count > 1 else { return nil }
        return indexes.firstIndex(of: current)
    }

    /// Track model IDs map to engine-local keys like "audio/3"/"spu/2"; the
    /// numeric part is the libvlc elementary-stream index used for selection.
    private func vlcTrackIndex(forModelID id: Int) -> Int? {
        guard let key = trackIDsByModelID[id],
              let last = key.split(separator: "/").last else { return nil }
        return Int(last)
    }

    /// Automatic audio selection must wait for steady-state playback. Switching
    /// the audio ES makes libvlc restart the audio output for the input format
    /// change (e.g. TrueHD 7.1 → AC-3 5.1); if that restart lands inside the
    /// startup window — output bring-up, passthrough probing, audio session
    /// activation, the resume seek's flush — a failed `aout_OutputNew` marks
    /// the stream dead (`mixer_format.i_format = 0`) and libvlc never retries:
    /// video plays, audio is simply absent until a pause/resume forces another
    /// restart. Note this is only the SAFETY NET: the preferred track is
    /// normally preselected via the `:audio-track` media option before play
    /// (`PlaybackSource.preferredAudioTrackPosition`), so no switch happens at
    /// all. Steady state means: actually playing, not buffering, the pending
    /// start-position seek issued AND settled, and several consecutive
    /// advancing time ticks observed (~1s at the 250 ms cadence; the counter
    /// resets on load/seek/pause/buffering) — i.e. the pipeline has
    /// demonstrably been rendering for a while, the same conditions under
    /// which manual track switches are reliable.
    var isReadyForAutomaticAudioSelection: Bool {
        // Deliberately NOT gated on `isBuffering`: libvlc's continuous
        // buffering events on network streams kept that flag flapping and
        // this gate closed forever (device logs showed the safety net never
        // ran). Advancing time — steadyPlaybackTicks — is the real signal.
        guard state == .playing else { return false }
        guard hasAppliedStartPosition || (pendingStartPosition ?? 0) <= 0 else { return false }
        // Let the settle audio revive finish first so a safety-net ES
        // switch (an audio-output restart) never interleaves with it.
        guard !needsSettleAudioRevive, audioRevivePhase == .inactive else { return false }
        return pendingSeekTarget == nil && steadyPlaybackTicks >= 4
    }

    func makePlayerView() -> AnyView {
        if let videoEnhancementRenderer {
            #if os(iOS)
            if let enhancedPictureInPictureOutput {
                // Keep the PiP sample-buffer layer in the hierarchy (occluded by
                // the opaque Metal view) so native PiP stays possible while the
                // upscaled picture is shown full-screen.
                return AnyView(
                    ZStack {
                        VLCEnhancedPiPDisplayRepresentable(
                            displayView: enhancedPictureInPictureOutput.displayView
                        )
                        VideoEnhancementRepresentable(renderer: videoEnhancementRenderer)
                    }
                )
            }
            #endif
            return AnyView(VideoEnhancementRepresentable(renderer: videoEnhancementRenderer))
        }
        #if os(iOS)
        if isPipSupportModeActive, let enhancedPictureInPictureOutput {
            // PiP support mode: the sample-buffer layer IS the on-screen
            // surface (libvlc's one video output feeds the raw tap).
            return AnyView(
                VLCEnhancedPiPDisplayRepresentable(
                    displayView: enhancedPictureInPictureOutput.displayView
                )
            )
        }
        #endif
        return AnyView(VLCPlayerRepresentable(playerView: renderingHost.playerView))
    }

    fileprivate func handleStateChange(_ vlcState: VLCMediaPlayerState) {
        logStateChange(vlcState)
        switch vlcState {
        case .opening, .buffering:
            // Do NOT reset steadyPlaybackTicks here: libvlc fires buffering
            // events continuously on network streams (cache-level updates),
            // which permanently zeroed the counter and disabled everything
            // gated on it. A genuine refill freezes the reported time, which
            // stops the counter by itself.
            isBuffering = true
            if state != .playing && state != .paused {
                state = .loading
            }

        case .playing:
            isBuffering = false
            vlcReportedPlaying = true
            suppressPlaybackEndedEvent = false
            configureAudioOutputPolicy(reason: "entered-playing-state")
            applyAudioDelayIfNeeded()
            applySubtitleDelayIfNeeded()

            if !hasAppliedStartPosition, let start = pendingStartPosition, start > 0 {
                hasAppliedStartPosition = true
                // The start position was normally applied while the input was
                // still opening (see finishValidatedLoad), before the audio
                // output existed. Only fall back to the legacy post-start
                // seek when that early seek demonstrably did not land —
                // seeking here flushes the audio output in the middle of its
                // bring-up, the most fragile moment of the whole session.
                if abs(observedPlayerTime - start) > Self.pendingSeekTolerance {
                    seek(to: start)
                }
            }

            switch audioRevivePhase {
            case .awaitingResumeConfirmation:
                // libvlc confirmed our post-revive play: the cure completed.
                completeAudioRevive()
            case .awaitingPauseConfirmation:
                // Our pause is still in flight (e.g. a buffering→playing
                // emission overtook it); keep waiting for the .paused event.
                break
            case .inactive:
                // Event-driven revive hook for SEEK revives (far seeks that
                // refill emit buffering→playing). Deliberately NOT used for
                // the initial warmup: firing the cure at the first .playing
                // proved too early on device — the silent state forms during
                // the first ~second of rendering, and a cure that runs
                // before it exists cures nothing. Warmup waits for confirmed
                // rendering progress in updateTime instead (empirically
                // reliable; the latency hides behind the loading mask).
                if needsSettleAudioRevive, !isInitialAudioWarmup, pendingSeekTarget == nil {
                    beginAudioRevive(reason: "entered-playing")
                }
            }

            // During the initial warmup the user-facing state stays .loading
            // until the revive has completed, so the pause→resume cure is
            // absorbed into perceived load time instead of flashing
            // play→pause→play in the UI.
            state = isAudioWarmupMasking ? .loading : .playing

            refreshTracks()
            if pauseAfterSubtitleOutputReopen, usesNativeSubtitleOutput, state == .playing {
                pauseAfterSubtitleOutputReopen = false
                pauseLocally()
            }

        case .paused:
            isBuffering = false
            vlcReportedPlaying = false
            switch audioRevivePhase {
            case .awaitingPauseConfirmation:
                // libvlc confirmed our revive pause — only NOW schedule the
                // resume. The resume physically cannot overtake the pause,
                // regardless of connection speed or queue latency.
                scheduleAudioReviveResume()
            case .awaitingResumeConfirmation:
                // A stray/late pause surfaced after our play was issued
                // (event raced the resume). Re-play, bounded.
                enforceAudioReviveResume()
            case .inactive:
                state = .paused
            }

        case .ended:
            // libvlc 3 signals natural end-of-stream explicitly (followed by
            // a .stopped event, which the flag below swallows).
            isBuffering = false
            vlcReportedPlaying = false
            cancelAudioReviveSequence()
            state = .stopped
            clearPendingSeek()
            ignoreNextStoppedEvent = true

            if !suppressPlaybackEndedEvent {
                currentTime = max(currentTime, duration)
                if !hasReportedPlaybackEnded {
                    hasReportedPlaybackEnded = true
                    if let currentAttemptContext {
                        vlcKitEngineLogger.notice(
                            "Playback attempt \(currentAttemptContext.attemptLabel, privacy: .public) VLCKit reached end of playback"
                        )
                    }
                    onPlaybackEnded?()
                }
            }
            suppressPlaybackEndedEvent = false

        case .esAdded:
            // Elementary stream added — the 3.x signal that the track lists
            // changed (this branch has no per-track delegate callbacks).
            refreshTracks()

        case .stopped:
            if ignoreNextStoppedEvent {
                ignoreNextStoppedEvent = false
                break
            }

            isBuffering = false
            vlcReportedPlaying = false
            // Tear down any in-flight revive so its failsafes can never
            // issue play() against a stopped player (which would restart
            // the media).
            cancelAudioReviveSequence()
            state = .stopped
            clearPendingSeek()

            if !suppressPlaybackEndedEvent, shouldTreatCurrentStopAsPlaybackEnded {
                currentTime = max(currentTime, duration)
                if !hasReportedPlaybackEnded {
                    hasReportedPlaybackEnded = true
                    if let currentAttemptContext {
                        vlcKitEngineLogger.notice(
                            "Playback attempt \(currentAttemptContext.attemptLabel, privacy: .public) VLCKit reached end of playback"
                        )
                    }
                    onPlaybackEnded?()
                }
            }

            suppressPlaybackEndedEvent = false

        case .error:
            isBuffering = false
            vlcReportedPlaying = false
            cancelAudioReviveSequence()
            state = .error
            let parsedStatus = String(describing: mediaPlayer.media?.parsedStatus)
            let attemptLabel = currentAttemptContext?.attemptLabel ?? "unknown"
            let urlLabel = currentAttemptContext?.sanitizedPlaybackURL ?? "<unknown>"
            let libraryError = VLCLibrary.currentErrorMessage
            vlcKitEngineLogger.error(
                "Playback attempt \(attemptLabel, privacy: .public) VLCKit entered error state. parsedStatus=\(parsedStatus, privacy: .public) currentTime=\(self.currentTime, privacy: .public) duration=\(self.duration, privacy: .public) URL=\(urlLabel, privacy: .public) libraryError=\(libraryError ?? "<none>", privacy: .public)"
            )
            let vlcError = PlaybackError.fromDirectPlayFailureMessage(
                libraryError ?? vlcPlaybackErrorMessage(),
                fallback: vlcPlaybackErrorMessage()
            )
            // libvlc's message is free text (it can name the URL): only the
            // classified `PlaybackError` case is reported.
            ErrorReporter.report(.playbackEngineFailed, reason: .engineError, error: vlcError, engine: .vlcKit)
            error = vlcError
            clearPendingSeek()
            loadValidationTask = nil

        @unknown default:
            break
        }

        syncRendererPlaybackState()
        renderingHost.invalidatePlaybackState()
        #if os(iOS)
        refreshPictureInPicturePossible()
        #endif
    }

    /// Driven by the time ticks, so it rests while paused, when nothing changes.
    private func refreshVideoQualityIfDue() {
        let now = Date()
        if let lastVideoQualityRefresh, now.timeIntervalSince(lastVideoQualityRefresh) < 2 { return }
        lastVideoQualityRefresh = now

        #if os(iOS) || os(tvOS)
        let output = AudioSessionOutputReading.current()
        if output != currentAudioDelivery {
            currentAudioDelivery = output
        }
        #endif

        var quality = PlaybackVideoQuality()
        let tracks = mediaPlayer.media?.tracksInformation as? [[String: Any]] ?? []
        let videoTracks = tracks.filter {
            ($0[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo
        }
        let selectedID = mediaPlayer.currentVideoTrackIndex
        let track = videoTracks.first {
            ($0[VLCMediaTracksInformationId] as? NSNumber)?.int32Value == selectedID
        } ?? videoTracks.first

        // The decoded picture when there is one: it follows an adaptive stream,
        // where the track list keeps the first variant's size.
        let pictureSize = mediaPlayer.videoSize
        if pictureSize.width > 0, pictureSize.height > 0 {
            quality.width = Int(exactly: pictureSize.width.rounded())
            quality.height = Int(exactly: pictureSize.height.rounded())
        } else if let track,
                  let width = (track[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue, width > 0,
                  let height = (track[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue, height > 0 {
            quality.width = width
            quality.height = height
        }

        if let track {
            if let codec = (track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value, codec != 0 {
                quality.codec = PlaybackVideoQuality.codecName(for: Self.fourCCDisplayString(codec))
            }
            if let rate = (track[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue,
               let denominator = (track[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue,
               denominator > 0 {
                quality.frameRate = PlaybackVideoQuality.snappedFrameRate(rate / denominator)
            }
        }

        if !didReportDroppedFrames, let stats = mediaPlayer.media?.statistics,
           DroppedFrameThreshold.isExceeded(dropped: Int(stats.lostPictures), displayed: Int(stats.displayedPictures)) {
            didReportDroppedFrames = true
            ErrorReporter.report(.droppedFrames, engine: .vlcKit, count: Int(stats.lostPictures), position: currentTime)
        }
        checkVideoPipeline(now: now)

        // libvlc's rate is in bytes per microsecond and swings with every demux
        // burst, so it is averaged and only used when Plex has no better figure.
        if let demuxRate = mediaPlayer.media?.statistics.demuxBitrate,
           let bitsPerSecond = PlaybackVideoQuality.bitsPerSecond(fromVLCDemuxRate: demuxRate) {
            let smoothed = smoothedVideoBitrate.map { $0 * 0.8 + bitsPerSecond * 0.2 } ?? bitsPerSecond
            smoothedVideoBitrate = smoothed
            quality.bitrate = Int(exactly: smoothed.rounded())
            quality.bitrateIsEstimate = true
        }

        guard !quality.isEmpty else { return }
        let settled = quality.holdingEstimatedBitrate(from: currentVideoQuality)
        if settled != currentVideoQuality {
            currentVideoQuality = settled
        }
    }

    /// Field reports: after minutes of clean VLCKit playback the picture turns
    /// choppy (libvlc drops late pictures) or freezes while the audio carries
    /// on, and seeking to the same spot plays smoothly again. This does that
    /// seek for the viewer. See `VLCVideoDegradationWatchdog`.
    private func checkVideoPipeline(now: Date) {
        guard let stats = mediaPlayer.media?.statistics else { return }
        lostFrameWindow.record(lost: max(0, Int(stats.lostPictures)), at: now)
        let steady = state == .playing
            && vlcReportedPlaying
            && pendingSeekTarget == nil
            && hasAppliedStartPosition
            && steadyPlaybackTicks >= 4
            && abs(mediaPlayer.rate - 1) < 0.01
            && mediaPlayer.hasVideoOut
            && coordinatedItemIdentifier == nil
            && currentSource?.isLiveStream == false
        // The recoveries below seek, so they need an input libvlc can seek.
        let eligible = steady && duration > 0 && mediaPlayer.isSeekable
        if checkHardwareDecoder(stats: stats, eligible: eligible) { return }
        updatePresentationPacing()
        if checkPresentationCadence(
            eligible: eligible && hardwareDecoderRecovery.pendingReopenPosition == nil
        ) { return }
        let sample = VLCVideoDegradationWatchdog.Sample(
            date: now,
            position: observedPlayerTime,
            displayed: Int(stats.displayedPictures),
            lost: Int(stats.lostPictures),
            rendererDropped: rawVideoOutput == nil ? 0 : videoEnhancementRenderer?.totalDroppedFrames ?? 0
        )
        // While software decoding plays out to a scheduled reopen, a re-seek
        // would only add a second interruption.
        // A stutter transcode needs no seek, so while one can still be asked
        // for the picture is judged on steady playback alone. MPEG-TS over
        // HTTP is the case that matters: libvlc reports no duration for it
        // (its TS demuxer only measures a stream it can seek fast), and
        // broadcast recordings are the interlaced files this is for.
        let canAskForTranscode = currentSource?.stutterTranscode != nil && stutterTranscodeFallback.request == nil
        let watchdogEligible = (canAskForTranscode ? steady : eligible)
            && hardwareDecoderRecovery.pendingReopenPosition == nil
        var symptom = videoWatchdog.evaluate(sample, eligible: watchdogEligible)
        #if DEBUG
        // `-DuskDebugForceStutter <seconds>`: fake the watchdog's verdict that
        // long after the item opened, to exercise the stutter transcode
        // hand-over where nothing stutters (the simulator).
        if symptom == nil, watchdogEligible, let delay = Self.debugForcedStutterDelay,
           let itemOpenedAt, Date().timeIntervalSince(itemOpenedAt) >= delay {
            symptom = .lateFrames(dropped: 0)
        }
        #endif
        if currentSource?.stutterTranscode != nil,
           let reason = stutterTranscodeFallback.evaluate(VLCStutterTranscodeFallback.Input(
               interlaced: isPlayingInterlacedVideo,
               hardwareRecoverySpent: hardwareDecoderRecovery.isSpent,
               symptom: symptom,
               thermalState: ProcessInfo.processInfo.thermalState,
               eligible: watchdogEligible
           )) {
            // The coordinator's direct-play watch picks the request up and
            // reopens on a server transcode; a re-seek now would only add a
            // second interruption.
            vlcKitEngineLogger.notice(
                "VLCKit asking for a server transcode (\(reason.rawValue, privacy: .public)) at \(sample.position, format: .fixed(precision: 1), privacy: .public)s: displayed \(stats.displayedPictures, privacy: .public), lost \(stats.lostPictures, privacy: .public), decoder \(VLCLibraryLogBridge.shared.currentVideoDecoderModule ?? "unknown", privacy: .public)"
            )
            return
        }
        // The re-seek needs a seekable input, as before.
        guard let symptom, eligible else { return }

        let reason: AnalyticsErrorReason
        let dropped: Int?
        switch symptom {
        case let .lateFrames(count):
            // Repeats get their own reason: the rate limiter folds the same
            // signature within 10 minutes, and a repeat is the "re-seek did
            // not cure it" signal.
            reason = videoWatchdog.recoveries > 1 ? .lateFramesReseekRepeat : .lateFramesReseek
            dropped = count
        case .frozenPicture:
            reason = .frozenPictureReseek
            dropped = nil
        }
        vlcKitEngineLogger.notice(
            "VLCKit video watchdog: \(reason.rawValue, privacy: .public) (dropped in window \(dropped ?? 0, privacy: .public), displayed \(stats.displayedPictures, privacy: .public), lost \(stats.lostPictures, privacy: .public)) at \(sample.position, format: .fixed(precision: 1), privacy: .public)s; re-seeking in place (\(self.videoWatchdog.recoveries, privacy: .public)/\(VLCVideoDegradationWatchdog.maximumRecoveries, privacy: .public))"
        )
        ErrorReporter.report(.droppedFrames, reason: reason, engine: .vlcKit, count: dropped, position: sample.position)
        // Local, never coordinated: the watchdog only runs outside SharePlay.
        seekLocally(to: sample.position)
    }

    // MARK: - Presentation cadence

    /// Which surface shows the picture: the raw vmem tap into Metal, or
    /// libvlc's own OpenGL ES view (any selected subtitle).
    private var presentationSurface: AnalyticsVideoSurface {
        rawVideoOutput != nil && videoEnhancementRenderer != nil ? .metal : .native
    }

    /// The pacing of whichever surface is live.
    private var livePresentationPacing: VideoPresentationPacing? {
        switch presentationSurface {
        case .metal: videoEnhancementRenderer?.presentationPacing
        case .native: VLCNativePresentPacing.isOwned(by: self) ? VLCNativePresentPacing.pacing : nil
        }
    }

    /// Keeps both surfaces' vsync pacing in step with the item: on (tvOS
    /// default) unless it went bad on this item, at libvlc's frame rate. See
    /// `VideoPresentationCadence.swift` for why libvlc's own presents judder.
    private func updatePresentationPacing() {
        let enabled = presentationPacingMode == .on && !isPacingDisabledForItem
        let frameRate = currentVideoQuality?.frameRate ?? videoEnhancementRequest.frameRate
        let framePeriod = frameRate.flatMap { $0 > 1 ? 1 / $0 : nil }
        switch presentationSurface {
        case .metal:
            videoEnhancementRenderer?.presentationPacing.configure(
                grid: .shared,
                framePeriod: framePeriod,
                enabled: enabled
            )
            VLCNativePresentPacing.release(owner: self)
        case .native:
            #if os(tvOS)
            VLCNativePresentPacing.configure(owner: self, framePeriod: framePeriod, enabled: enabled)
            #endif
        }
        let engaged = livePresentationPacing?.isEngaged == true
        if engaged != loggedPacingEngaged {
            loggedPacingEngaged = engaged
            vlcKitEngineLogger.notice(
                "VLCKit presentation pacing \(engaged ? "engaged" : "disengaged", privacy: .public) on \(self.presentationSurface.rawValue, privacy: .public) (\(self.presentationDiagnosticValue, privacy: .public))"
            )
        }
        reportNewPacerSlips()
    }

    /// Deliberate one-refresh slips. When pacing works there is nothing else to
    /// see, and evenly spaced slips give the clock drift directly.
    /// TestFlight/debug only: a diagnostic, not an error.
    private func reportNewPacerSlips() {
        guard let pacing = livePresentationPacing else { return }
        let slips = pacing.takeNewSlips()
        guard slips.new > 0 else { return }
        vlcKitEngineLogger.notice(
            "VLCKit presentation pacer slipped one refresh (\(slips.total, privacy: .public) on this item, \(self.presentationSurface.rawValue, privacy: .public)) at \(self.observedPlayerTime, format: .fixed(precision: 1), privacy: .public)s"
        )
        guard BuildChannel.isTestFlight else { return }
        reportPresentation(.pacerSlip, count: slips.total, summary: nil)
    }

    /// Re-seeks in place when the Metal path's picture went bad on the glass,
    /// which is what used to end the choppy stretch, minutes later and on its
    /// own. Returns true when it seeked. Only the Metal path has presented
    /// times; the native view cannot be judged.
    private func checkPresentationCadence(eligible: Bool) -> Bool {
        guard presentationSurface == .metal, let renderer = videoEnhancementRenderer else {
            _ = cadenceMonitor.evaluate(
                newFrames: [],
                now: CACurrentMediaTime(),
                eligible: false,
                refreshPeriod: nil,
                isPacing: false
            )
            return false
        }
        let isPacing = renderer.presentationPacing.isEngaged
        guard let decision = cadenceMonitor.evaluate(
            newFrames: renderer.takePresentedFrames(),
            now: CACurrentMediaTime(),
            eligible: eligible,
            refreshPeriod: VideoDisplayGrid.shared.snapshot?.period,
            isPacing: isPacing
        ) else { return false }

        let summary = decision.summary
        let reason: AnalyticsErrorReason
        if decision.wasPaced {
            // Pacing did not hold here (a compositor that ignores the target,
            // a lead it cannot meet): plain presents for the rest of the item.
            isPacingDisabledForItem = true
            renderer.presentationPacing.configure(grid: nil, framePeriod: nil, enabled: false)
            reason = .pacedCadenceReseek
        } else {
            reason = decision.isRepeat ? .cadenceReseekRepeat : .cadenceReseek
        }
        let position = observedPlayerTime
        vlcKitEngineLogger.notice(
            "VLCKit presentation went bad: \(summary.badEvents, privacy: .public)/\(summary.frames, privacy: .public) frames off cadence (\(summary.unpresented, privacy: .public) never shown, \(summary.irregular, privacy: .public) irregular, \(summary.missedTargets, privacy: .public) missed targets, late share \(summary.lateLatencyShare, format: .fixed(precision: 2), privacy: .public)), paced \(decision.wasPaced, privacy: .public); \(reason.rawValue, privacy: .public) at \(position, format: .fixed(precision: 1), privacy: .public)s (\(self.cadenceMonitor.recoveries, privacy: .public)/\(VideoCadenceRecoveryMonitor.maximumRecoveries, privacy: .public))"
        )
        reportPresentation(reason, count: summary.badEvents, summary: decision)
        seekLocally(to: position)
        return true
    }

    private func reportPresentation(
        _ reason: AnalyticsErrorReason,
        count: Int,
        summary decision: VideoCadenceRecoveryMonitor.Decision?
    ) {
        var report = AnalyticsErrorReport(.pictureCadence, reason: reason, count: count)
        report.media.engine = AnalyticsErrorSanitizer.engine(.vlcKit)
        report.positionMinutes = AnalyticsErrorSanitizer.positionMinutes(observedPlayerTime)
        report.surface = presentationSurface
        report.refreshHz = AnalyticsErrorSanitizer.refreshHz(period: VideoDisplayGrid.shared.snapshot?.period)
        if let decision {
            report.cadence = decision.straddlesVsync ? .straddle
                : decision.summary.unpresented * 2 >= decision.summary.badEvents ? .unpresented : .irregular
        }
        ErrorReporter.report(report)
    }

    /// The Playback Info row: whether frames are paced and how the last
    /// judged window looked on the glass.
    private var presentationDiagnosticValue: String {
        let surface = presentationSurface == .metal ? "Metal" : "VLC native"
        let grid = VideoDisplayGrid.shared.snapshot
        let refresh = grid.map { String(format: "%.3f Hz", 1 / $0.period) } ?? "no display grid"
        var parts = [surface, refresh]
        if presentationPacingMode == .off {
            parts.append("unpaced (off)")
        } else if isPacingDisabledForItem {
            parts.append("unpaced (went bad on this item)")
        } else if let pacing = livePresentationPacing, pacing.isEngaged {
            let lead = pacing.currentExtraLead
            parts.append(lead > 0 ? String(format: "paced, +%.0f ms lead", lead * 1000) : "paced")
        } else if presentationSurface == .native, !VLCNativePresentPacing.isInstalled {
            parts.append("unpaced (hook unavailable)")
        } else {
            parts.append("unpaced (cadence not 1:1)")
        }
        if let slips = livePresentationPacing.map({ $0.takeSlipTotal() }), slips > 0 {
            parts.append("\(slips) slip\(slips == 1 ? "" : "s")")
        }
        if presentationSurface == .metal, let summary = cadenceMonitor.lastSummary {
            parts.append("\(summary.badEvents)/\(summary.frames) off cadence")
        }
        return parts.joined(separator: " · ")
    }

    #if DEBUG
    private static let debugForcedStutterDelay: TimeInterval? = UserDefaults.standard
        .string(forKey: "DuskDebugForceStutter").flatMap(TimeInterval.init)
    #endif

    /// The server flags the video as interlaced, or libvlc found interlaced
    /// pictures on this item. Only asked while a stutter transcode is possible.
    private var isPlayingInterlacedVideo: Bool {
        currentSource?.stutterTranscode?.isInterlaced == true
            || VLCLibraryLogBridge.shared.interlacedVideoDetections > interlacedDetectionBaseline
    }

    /// VideoToolbox gave up mid-play: libvlc decodes in software for the rest
    /// of the input and no seek brings the hardware decoder back. Returns true
    /// when it reopened the input. See `VLCHardwareDecoderRecovery`.
    private func checkHardwareDecoder(stats: VLCMedia.Stats, eligible: Bool) -> Bool {
        // Statistics belong to the input that is playing; a reopen in flight
        // still shows the old one's.
        guard state == .playing, vlcReportedPlaying else { return false }
        let bridge = VLCLibraryLogBridge.shared
        let position = observedPlayerTime
        let event = hardwareDecoderRecovery.evaluate(
            bridgeFailures: bridge.hardwareVideoDecoderFailures,
            displayed: max(0, Int(stats.displayedPictures)),
            position: position,
            eligible: eligible,
            allowsReopen: currentSource?.stutterTranscode == nil
                || VLCStutterTranscodeFallback.allowsHardwareDecoderReopen(interlaced: isPlayingInterlacedVideo)
        )
        updateVideoDecoderDiagnostics()
        switch event {
        case .failed:
            let scheduled = hardwareDecoderRecovery.pendingReopenPosition
            vlcKitEngineLogger.error(
                "VLCKit VideoToolbox gave up at \(position, format: .fixed(precision: 1), privacy: .public)s, now decoding with \(bridge.currentVideoDecoderModule ?? "unknown", privacy: .public); \(scheduled.map { "reopening in place at \(Int($0)) s" } ?? "recovery budget spent, staying in software", privacy: .public)"
            )
            ErrorReporter.report(
                .decoderFailed,
                reason: .videoToolbox,
                engine: .vlcKit,
                count: hardwareDecoderRecovery.failures,
                position: position
            )
            return false
        case .reopen:
            vlcKitEngineLogger.notice(
                "VLCKit reopening in place at \(position, format: .fixed(precision: 1), privacy: .public)s to bring VideoToolbox back (\(self.hardwareDecoderRecovery.recoveries, privacy: .public)/\(VLCHardwareDecoderRecovery.maximumRecoveries, privacy: .public))"
            )
            recoverFromStall()
            return true
        case nil:
            return false
        }
    }

    /// Playback Info: which decoder libvlc runs now, and the device's thermal
    /// state (a software decoder on a throttled Apple TV is the choppy-picture
    /// suspect). Rows are added to the session's list, never create it.
    private func updateVideoDecoderDiagnostics() {
        guard !playbackDiagnostics.isEmpty else { return }
        let rows = [
            PlaybackEngineDiagnostic(
                label: "Video Decoder",
                value: VLCHardwareDecoderRecovery.decoderDescription(
                    module: VLCLibraryLogBridge.shared.currentVideoDecoderModule,
                    failures: hardwareDecoderRecovery.failures
                )
            ),
            PlaybackEngineDiagnostic(
                label: "Thermal State",
                value: Self.thermalStateDescription(ProcessInfo.processInfo.thermalState)
            ),
            PlaybackEngineDiagnostic(label: "Video Presentation", value: presentationDiagnosticValue),
        ]
        var updated = playbackDiagnostics
        for row in rows {
            if let index = updated.firstIndex(where: { $0.label == row.label }) {
                updated[index] = row
            } else {
                updated.append(row)
            }
        }
        if updated.map(\.value) != playbackDiagnostics.map(\.value)
            || updated.count != playbackDiagnostics.count {
            playbackDiagnostics = updated
        }
    }

    /// The engine's state for error reports: see `AnalyticsPlaybackDiagnostics`.
    var errorReportingDiagnostics: AnalyticsPlaybackDiagnostics {
        let bridge = VLCLibraryLogBridge.shared
        let displayed = mediaPlayer.media?.statistics.displayedPictures ?? 0
        let scan: String? = if bridge.interlacedVideoDetections > interlacedDetectionBaseline {
            "interlaced"
        } else if displayed > 0 {
            "progressive"
        } else {
            nil
        }
        return AnalyticsPlaybackDiagnostics(
            decoder: bridge.currentVideoDecoderModule,
            hardwareDecoderFailures: hardwareDecoderRecovery.failures,
            thermalState: ProcessInfo.processInfo.thermalState,
            surface: openedRawVideoOutput.map { $0 ? "metal" : "native" },
            scan: scan,
            frameRate: currentVideoQuality?.frameRate,
            secondsSinceOpen: itemOpenedAt.map { Date().timeIntervalSince($0) },
            lostFramesLastMinute: lostFrameWindow.lostInWindow
        )
    }

    private static func thermalStateDescription(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    fileprivate func updateTime(timeMs: Int32, lengthMs: Int32) {
        refreshVideoQualityIfDue()
        let updatedTime = max(0, TimeInterval(timeMs) / 1000.0)
        if lengthMs > 0 {
            duration = TimeInterval(lengthMs) / 1000.0
            inputHasLength = true
        } else if !inputHasLength, duration <= 0, let expected = emulatedSeekDuration {
            // libvlc cannot measure this input (MPEG-TS over HTTP): the
            // server's duration stands in.
            duration = expected
        }
        if timeMs > 0, !inputHasReportedTime {
            inputHasReportedTime = true
            if let target = deferredPositionSeekTarget {
                deferredPositionSeekTarget = nil
                applySeek(to: target)
            }
        }
        advancePositionSeekEmulation(observed: updatedTime)

        if !isAwaitingStartSeek, shouldAcceptUpdatedTime(updatedTime) {
            if vlcReportedPlaying, pendingSeekTarget == nil, updatedTime > currentTime {
                steadyPlaybackTicks += 1
                let requiredTicks = isInitialAudioWarmup ? 4 : 1
                if needsSettleAudioRevive, audioRevivePhase == .inactive,
                   steadyPlaybackTicks >= requiredTicks {
                    // Time-progress revive hook. For the initial warmup this
                    // is the PRIMARY trigger and waits for ~1 s of confirmed
                    // rendering (4 advancing ticks at the 250 ms cadence —
                    // the empirically proven point where the cure reliably
                    // works; earlier triggers cured seeks but not starts).
                    // Ticks freeze during genuine refills, so the wait adapts
                    // to connection speed instead of racing it, and the
                    // latency hides behind the loading mask. For seek revives
                    // this is the fallback covering near/cached seeks that
                    // settle without a state transition. The arm is only
                    // consumed inside beginAudioRevive when the revive
                    // actually starts — a deferred attempt retries on the
                    // next tick.
                    beginAudioRevive(reason: "time-progress")
                }
            }
            currentTime = updatedTime
            watchTrueHDDecoding(at: updatedTime)
        }
        refreshTracksIfCountsChanged()
        reconcileSubtitleSelection()
        syncRendererPlaybackState()
    }

    /// libvlc 3 has no track-added/-removed delegate callbacks; poll the track
    /// counts on the (already throttled) time ticks and refresh on movement.
    private func refreshTracksIfCountsChanged() {
        let counts = (
            audio: mediaPlayer.numberOfAudioTracks,
            text: mediaPlayer.numberOfSubtitlesTracks
        )
        guard counts != lastObservedTrackCounts else { return }
        lastObservedTrackCounts = counts
        refreshTracks()
    }

    private var shouldTreatCurrentStopAsPlaybackEnded: Bool {
        let durationTolerance = max(1.0, min(5.0, duration * 0.01))
        let reachedDuration = duration > 0 && currentTime >= max(0, duration - durationTolerance)
        let reachedEndPosition = mediaPlayer.position >= 0.98
        return reachedDuration || reachedEndPosition
    }

    private func syncRendererPlaybackState() {
        renderingHost.updatePlaybackState(
            currentTimeMs: Int64(currentTime * 1000),
            durationMs: Int64(duration * 1000),
            isPlaying: state == .playing,
            isSeekable: duration > 0
        )
        #if os(iOS)
        enhancedPictureInPictureOutput?.updatePlaybackState(
            currentTime: currentTime,
            duration: duration,
            isPlaying: state == .playing
        )
        #endif
    }

    /// VLCKit 3.x exposes no live subtitle-scale setter (libvlc grew one only
    /// in 4.x), so a mid-session change is applied by reopening the media in
    /// place at the live position — the same mechanic stall recovery and the
    /// PiP support-mode swap already use. The reload only happens when it
    /// would actually be visible: with subtitles off, or with nothing loaded,
    /// the new size simply rides along on the next media.
    func applySubtitleFontSize(_ size: SubtitleFontSize) {
        guard subtitleFontSize != size else { return }
        subtitleFontSize = size
        guard state == .playing else { return }
        _ = reloadForSubtitleStylingIfNeeded()
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        guard subtitleStyle != style else { return }
        subtitleStyle = style
        guard state == .playing else { return }
        _ = reloadForSubtitleStylingIfNeeded()
    }

    var supportsAudioDelay: Bool { true }

    func setAudioDelay(milliseconds: Int) {
        audioDelayMilliseconds = milliseconds
        applyAudioDelayIfNeeded()
    }

    /// An input-level delay (not an audio-output restart), so it is safe to
    /// change while playing. Only written when it differs, because `.playing`
    /// fires again after every pause and buffering refill.
    private func applyAudioDelayIfNeeded() {
        guard mediaPlayer.media != nil else { return }
        let microseconds = audioDelayMilliseconds * 1000
        guard mediaPlayer.currentAudioPlaybackDelay != microseconds else { return }
        mediaPlayer.currentAudioPlaybackDelay = microseconds
        vlcKitEngineLogger.notice(
            "Audio delay set to \(self.audioDelayMilliseconds, privacy: .public) ms"
        )
    }

    /// libvlc delays every subtitle it renders itself, embedded, sidecar or
    /// bitmap; the controls only show it while a track is selected.
    var canDelaySelectedSubtitle: Bool { true }

    func setSubtitleDelay(milliseconds: Int) {
        subtitleDelayMilliseconds = milliseconds
        applySubtitleDelayIfNeeded()
    }

    /// The input's `spu-delay`: it keeps across subtitle track switches and
    /// sidecar slaves, but a new input (style reopen, recovery) starts at
    /// zero, so it is re-applied on every `.playing` like the audio delay.
    private func applySubtitleDelayIfNeeded() {
        guard mediaPlayer.media != nil else { return }
        let microseconds = subtitleDelayMilliseconds * 1000
        guard mediaPlayer.currentVideoSubTitleDelay != microseconds else { return }
        mediaPlayer.currentVideoSubTitleDelay = microseconds
        vlcKitEngineLogger.notice(
            "Subtitle delay set to \(self.subtitleDelayMilliseconds, privacy: .public) ms"
        )
    }

    func setSubtitlePlacement(_ placement: SubtitlePlacement?) {
        subtitlePlacement = placement
        applySubtitlePlacementIfNeeded()
    }

    /// Everything the current `sub-margin` depends on besides the placement.
    private struct SubtitlePlacementBasis: Equatable {
        var placement: SubtitlePlacement?
        var trackIndex: Int32
        var videoSize: CGSize
        var fillsContainer: Bool
    }

    /// Moves libvlc's cues to the session's placement (#111) through its live
    /// `sub-margin`: down towards the bottom of the view at rest (libvlc
    /// cannot leave the picture, so a letterboxed film's cues stop at its
    /// bottom edge), up above the controls or the Up Next poster. Cheap to
    /// call often: it only acts when something it depends on changed, which
    /// the time callbacks check (the video size is only known once playing).
    private func applySubtitlePlacementIfNeeded() {
        let basis = SubtitlePlacementBasis(
            placement: subtitlePlacement,
            trackIndex: mediaPlayer.currentVideoSubTitleIndex,
            videoSize: mediaPlayer.videoSize,
            fillsContainer: isVideoFillEnabled
        )
        guard basis != subtitlePlacementBasis else { return }
        subtitlePlacementBasis = basis
        // Zoom crops the picture to the view, so libvlc's picture is the view.
        let videoSize = basis.fillsContainer ? .zero : basis.videoSize
        var target = 0.0
        if let placement = basis.placement {
            let codec = subtitleCodec(atIndex: basis.trackIndex)
            if let codec, Self.libassSubtitleCodecs.contains(codec) {
                if placement.coveredHeight > 0 {
                    vlcKitEngineLogger.notice(
                        "VLCKit not moving subtitles: \(codec, privacy: .public) track is placed by libass"
                    )
                }
            } else {
                target = placement.vlcMargin(
                    videoSize: videoSize,
                    lowersAtRest: codec.map(Self.textSubtitleCodecs.contains) ?? false
                )
            }
            // Going back down the render surface has not changed, so the last
            // known height carries the move all the way back.
            subtitleRenderHeight = Self.subtitleRenderHeight(videoSize: videoSize, placement: placement)
        }
        subtitleLiftAnimator.animate(to: target) { [weak self] lift in
            guard let self else { return }
            DuskVLCTextRenderer.setSubtitleMargin(Int32((lift * subtitleRenderHeight).rounded()), on: mediaPlayer)
        }
    }

    /// Text subtitle codecs, as libvlc's fourcc or the sidecar's server codec.
    /// Only these move down at rest: image subtitles (PGS, VobSub, DVB) are
    /// placed by their authors, and an unknown codec stays where libvlc puts it.
    private static let textSubtitleCodecs: Set<String> = [
        "subt", "srt", "subrip", "tx3g", "mov_text", "wvtt", "webvtt", "vtt", "ttml", "text", "utf8",
    ]

    /// ASS/SSA, which libass draws as bitmaps already placed on the frame.
    /// `sub-margin` moves all of them alike, so a lift pushed typeset signs up
    /// into top-pinned lines (#84); libvlc cannot tell them apart from bottom
    /// dialogue, so those tracks are never moved.
    private static let libassSubtitleCodecs: Set<String> = ["ssa", "ass"]

    /// The lowercased codec of the SPU track at `index`: libvlc's fourcc for an
    /// embedded track, the server's codec for a sidecar.
    private func subtitleCodec(atIndex index: Int32) -> String? {
        guard index >= 0 else { return nil }
        let modelID = modelIDsByTrackID["spu/\(index)"]
        let codecs = [
            availableSubtitleTracks.first { $0.id == modelID }?.codec,
            externalSubtitleAttachments.first { $0.esIndex == Int(index) }?.codec,
        ]
        return codecs.compactMap { $0?.lowercased().nilIfEmpty }.first
    }

    /// `sub-margin` counts pixels of the surface subtitles are rendered on:
    /// libvlc draws them at the picture's on-screen size, or at the video's own
    /// when that is larger.
    private static func subtitleRenderHeight(videoSize: CGSize, placement: SubtitlePlacement) -> Double {
        let onScreen = placement.pictureHeight(videoSize: videoSize, fillsContainer: false) * placement.displayScale
        return Double(max(videoSize.height, onScreen))
    }

    /// Returns `true` when it reopened the media (which also resumes playback).
    @discardableResult
    private func reloadForSubtitleStylingIfNeeded() -> Bool {
        guard let loadedSubtitleStyle, loadedSubtitleStyle != currentSubtitleStyle else { return false }
        guard currentSource != nil, state == .playing || state == .paused else { return false }
        // Nothing is being drawn, so there is nothing to restyle; the next
        // media load picks the new size up anyway.
        guard selectedSubtitleTrackID != nil else { return false }
        vlcKitEngineLogger.notice(
            "VLCKit reopening media in place to apply subtitle style (size \(self.subtitleFontSize.rawValue, privacy: .public))"
        )
        recoverFromStall()
        return true
    }

    private var currentSubtitleStyle: VLCTextRendererStyle {
        VLCTextRendererStyle(caption: .current(for: subtitleStyle), size: subtitleFontSize)
    }

    private func applySubtitleStyling() {
        // Per-media `:freetype-…` options never reach the renderer: the vout
        // and its text renderer hang off the media player object, not the
        // input, so they do not inherit input-item options. The caption style
        // (system or Dusk's) is set as player-level variables instead (see
        // DuskVLCTextRenderer); the renderer reads them when the next input
        // attaches. Size goes through VLCKit 3.x's own private setter, the way
        // VLC for iOS calls it.
        let style = currentSubtitleStyle
        loadedSubtitleStyle = style
        let setter = Selector(("setTextRendererFontSize:"))
        if mediaPlayer.responds(to: setter) {
            mediaPlayer.perform(setter, with: NSNumber(value: style.relativeFontSize))
        } else {
            vlcKitEngineLogger.error("VLCKit has no setTextRendererFontSize:, subtitle size not applied")
        }
        var applied = DuskVLCTextRenderer.setString(style.font, forOption: "freetype-font", on: mediaPlayer)
        for (option, value) in style.integers {
            applied = DuskVLCTextRenderer.setInteger(Int64(value), forOption: option, on: mediaPlayer) && applied
        }
        for (option, value) in style.floats {
            applied = DuskVLCTextRenderer.setFloat(value, forOption: option, on: mediaPlayer) && applied
        }
        if !applied {
            vlcKitEngineLogger.error("VLCKit rejected part of the subtitle style")
        }
        vlcKitEngineLogger.notice(
            "VLCKit subtitle style font=\(style.font, privacy: .public) size=\(style.relativeFontSize, privacy: .public) \(style.integers.sorted { $0.key < $1.key }.map { "\($0.key.dropFirst(9))=\($0.value)" }.joined(separator: " "), privacy: .public)"
        )
    }

    private var audioRoute: (outputLatency: TimeInterval, isWireless: Bool) {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        let wirelessPorts: Set<AVAudioSession.Port> = [.airPlay, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        return (
            session.outputLatency,
            session.currentRoute.outputs.contains { wirelessPorts.contains($0.portType) }
        )
        #else
        return (0, false)
        #endif
    }

    /// The caching belongs to the open input, so a HomePod picked while a LAN
    /// file plays needs the media reopened in place once. Waits for steady
    /// playback: reopening resumes a paused session.
    func adaptBufferingToAudioRoute() {
        guard let currentSource, let appliedCachingMilliseconds,
              state == .playing, pendingSeekTarget == nil else { return }
        let route = audioRoute
        let needed = PlaybackBufferPolicy.vlcCachingMilliseconds(
            for: currentSource.locality,
            outputLatency: route.outputLatency,
            isWirelessRoute: route.isWireless
        )
        guard needed > appliedCachingMilliseconds else { return }
        vlcKitEngineLogger.notice(
            "VLCKit reopening in place for the audio route: caching \(appliedCachingMilliseconds, privacy: .public) → \(needed, privacy: .public) ms"
        )
        recoverFromStall()
    }

    private func applyNetworkBufferingOptions(to media: VLCMedia, locality: PlaybackSourceLocality) {
        // One tiered value feeds both option names; libvlc reads the one
        // matching the access module (file:// → file-caching, http(s) →
        // network-caching). The caching IS the audio start deferral after
        // open/seek — see PlaybackBufferPolicy.
        // The caching also has to cover the audio route's output latency, or
        // a HomePod/AirPlay route garbles LAN playback (see the policy).
        let (outputLatency, isWirelessRoute) = audioRoute
        let cachingMilliseconds = PlaybackBufferPolicy.vlcCachingMilliseconds(
            for: locality,
            outputLatency: outputLatency,
            isWirelessRoute: isWirelessRoute
        )
        appliedCachingMilliseconds = cachingMilliseconds
        media.addOption(":network-caching=\(cachingMilliseconds)")
        media.addOption(":file-caching=\(cachingMilliseconds)")
        media.addOption(":http-reconnect")
        #if DEBUG && !os(macOS)
        // `-DuskScreenshotMute 1` outside screenshot mode on iOS/tvOS, where
        // the player never sets a volume: no audio at all, so a simulator run
        // against a real server is silent on the host. Screenshot mode keeps
        // its audio tracks (the parity gate captures the audio picker).
        if ScreenshotMode.mutesPlayback, !ScreenshotMode.isActive { media.addOption(":no-audio") }
        #endif
        vlcKitEngineLogger.notice(
            "VLC caching \(cachingMilliseconds, privacy: .public) ms (locality \(String(describing: locality), privacy: .public), output latency \(Int(outputLatency * 1_000), privacy: .public) ms, wireless \(isWirelessRoute, privacy: .public))"
        )
    }

    private func applySeek(to position: TimeInterval) {
        // Exactly ONE seek command. Setting `position` and then `time` issued
        // two back-to-back input seeks — and every libvlc seek flushes the
        // decoders and the audio output, so each app seek doubled the churn
        // the output has to survive. libvlc's input core already emulates a
        // time-seek with a position-seek internally when a demuxer cannot
        // seek by time, so the position pre-seek bought nothing.
        if !inputHasLength, vlcReportedPlaying, let expected = emulatedSeekDuration {
            // libvlc cannot seek this input by time: seek by position.
            // See `VLCPositionSeekEmulation`.
            guard inputHasReportedTime else {
                deferredPositionSeekTarget = position
                return
            }
            if positionSeekEmulation?.target == position { return }
            let emulation = VLCPositionSeekEmulation(
                target: position, duration: expected, origin: observedPlayerTime
            )
            positionSeekEmulation = emulation
            vlcKitEngineLogger.notice(
                "VLCKit seeking by position \(emulation.fraction, format: .fixed(precision: 4), privacy: .public) for \(position, format: .fixed(precision: 1), privacy: .public)s of \(expected, format: .fixed(precision: 0), privacy: .public)s: the input has no length"
            )
            mediaPlayer.position = Float(emulation.fraction)
            return
        }
        let targetMs = Int(position * 1000.0)
        mediaPlayer.time = VLCTime(int: Int32(clamping: targetMs))
    }

    /// The server's duration, when it may stand in for a length libvlc does
    /// not report.
    private var emulatedSeekDuration: TimeInterval? {
        guard let source = currentSource, !source.isLiveStream,
              let expected = source.expectedDuration, expected > 0 else { return nil }
        return expected
    }

    private func resetPositionSeekEmulation() {
        inputHasLength = false
        inputHasReportedTime = false
        deferredPositionSeekTarget = nil
        positionSeekEmulation = nil
    }

    /// Checks where a position seek landed and corrects it once or twice
    /// when the bitrate made the fraction miss.
    private func advancePositionSeekEmulation(observed: TimeInterval) {
        guard var emulation = positionSeekEmulation else { return }
        guard pendingSeekTarget == emulation.target else {
            positionSeekEmulation = nil
            return
        }
        let elapsed = pendingSeekStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        switch emulation.observe(time: observed, elapsed: elapsed) {
        case .waiting:
            positionSeekEmulation = emulation
        case .landed:
            vlcKitEngineLogger.notice(
                "VLCKit position seek for \(emulation.target, format: .fixed(precision: 1), privacy: .public)s landed at \(observed, format: .fixed(precision: 1), privacy: .public)s after \(emulation.corrections, privacy: .public) correction(s)"
            )
            positionSeekEmulation = nil
            clearPendingSeek()
        case let .correct(fraction):
            positionSeekEmulation = emulation
            vlcKitEngineLogger.notice(
                "VLCKit position seek for \(emulation.target, format: .fixed(precision: 1), privacy: .public)s landed at \(observed, format: .fixed(precision: 1), privacy: .public)s; correcting to \(fraction, format: .fixed(precision: 4), privacy: .public)"
            )
            mediaPlayer.position = Float(fraction)
        }
    }

    private func scheduleSeekVerification(target: TimeInterval) {
        seekVerificationTask?.cancel()
        seekVerificationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.seekSettleDelay)
            } catch {
                return
            }

            guard let self, !Task.isCancelled else { return }

            if self.shouldRetrySeek(toward: target) {
                self.applySeek(to: target)
            }

            do {
                try await Task.sleep(for: Self.seekRetryDelay)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }

            if self.shouldRetrySeek(toward: target) {
                self.applySeek(to: target)
            }
        }
    }

    private func shouldRetrySeek(toward target: TimeInterval) -> Bool {
        guard let pendingSeekTarget else { return false }
        guard abs(pendingSeekTarget - target) <= Self.pendingSeekTolerance else { return false }
        // A buffering player has ACCEPTED the seek and is refilling — far
        // seeks over the network legitimately take longer than these retry
        // delays. Re-seeking now would flush the refill and hammer the audio
        // output with another restart cycle (this is what killed audio when
        // double-tap seeking "too far"). Only retry when playback is running
        // yet demonstrably still at the pre-seek position, i.e. the seek was
        // actually ignored.
        guard !isBuffering else { return false }
        return !hasReachedPendingSeekTarget(using: observedPlayerTime)
    }

    private func shouldAcceptUpdatedTime(_ updatedTime: TimeInterval) -> Bool {
        guard pendingSeekTarget != nil else { return true }

        // A position seek, or one waiting for the input's first time, keeps
        // the optimistic target until it lands (bounded like a refill).
        if positionSeekEmulation != nil || deferredPositionSeekTarget != nil {
            let elapsed = pendingSeekStartedAt.map { Date().timeIntervalSince($0) } ?? .greatestFiniteMagnitude
            if elapsed < Self.pendingSeekRefillHoldWindow { return false }
            positionSeekEmulation = nil
            deferredPositionSeekTarget = nil
        }

        if hasReachedPendingSeekTarget(using: updatedTime) {
            clearPendingSeek()
            return true
        }

        let elapsed = pendingSeekStartedAt.map { Date().timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        if elapsed < Self.pendingSeekStaleUpdateWindow {
            return false
        }

        // A buffering player has accepted the seek and is refilling: libvlc
        // keeps reporting the pre-seek time until the new position decodes, and
        // over a slow connection that outlasts the stale window by a lot.
        // Publishing that time would drag the play bar — and everything derived
        // from it, from the Skip Intro button to the Now Playing position —
        // back to where the viewer just left, then forward again when the
        // refill completes. Hold the optimistic target instead, bounded so a
        // seek that never lands cannot freeze the readout for good.
        if isBuffering, elapsed < Self.pendingSeekRefillHoldWindow {
            return false
        }

        clearPendingSeek()
        return true
    }

    private func hasReachedPendingSeekTarget(using updatedTime: TimeInterval) -> Bool {
        guard let pendingSeekTarget else { return true }
        return abs(updatedTime - pendingSeekTarget) <= Self.pendingSeekTolerance
    }

    private var observedPlayerTime: TimeInterval {
        max(0, TimeInterval(mediaPlayer.time.intValue) / 1000.0)
    }

    private func clearPendingSeek() {
        positionSeekEmulation = nil
        deferredPositionSeekTarget = nil
        pendingSeekTarget = nil
        pendingSeekStartedAt = nil
        seekVerificationTask?.cancel()
        seekVerificationTask = nil
    }

    private func vlcPlaybackErrorMessage() -> String {
        "Playback failed while opening the direct-play stream."
    }

    private func scheduleVideoOutputRefreshAfterResume() {
        #if os(iOS)
        videoRefreshTask?.cancel()
        videoRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }

            guard let self, self.state == .playing || self.mediaPlayer.isPlaying else { return }
            self.refreshVideoOutputAfterResume()
        }
        #endif
    }

    private func refreshVideoOutputAfterResume() {
        #if os(iOS)
        // Re-asserting the current video track nudges VLCKit to rebuild the
        // video output when audio has resumed but rendering is still stale.
        let current = mediaPlayer.currentVideoTrackIndex
        if current >= 0 {
            mediaPlayer.currentVideoTrackIndex = current
        }
        renderingHost.invalidatePlaybackState()
        #endif
    }

    private func recoveryStartPosition(for source: PlaybackSource) -> TimeInterval {
        // A renderer swap can arrive while a user seek is still in flight.
        if let pendingSeekTarget { return max(0, pendingSeekTarget) }
        let observed = observedPlayerTime
        let fallback = source.startPosition ?? 0
        return max(0, observed.isFinite && observed > 0 ? observed : max(currentTime, fallback))
    }

    private var needsVideoOutputReplacement: Bool {
        openedRawVideoOutput.map { $0 != (rawVideoOutput != nil) } ?? false
    }

    /// `VLCMediaPlayer.stop()` is libvlc's stop_async, which keeps the video
    /// output for reuse by the next input whatever its `:vout` option says: a
    /// raw → native swap would keep feeding the dropped vmem consumer (black
    /// picture, no subtitles) and native → raw would never reach the raw tap.
    /// Only the blocking stop destroys it. It stays off the main thread because
    /// closing the native output synchronizes with the main thread.
    private func replaceVideoOutput(source: PlaybackSource, attemptID: UUID) {
        ignoreNextStoppedEvent = true
        let togglesToNative = rawVideoOutput == nil
        nonisolated(unsafe) let player = mediaPlayer
        videoOutputReplacementTask?.cancel()
        videoOutputReplacementTask = Task { [weak self] in
            // A subtitle decoder holding a cue when the input closes waits up
            // to 6 s for an output that is already gone. Retire it first; the
            // reopen restores the selection from `requestedSubtitleIndex`.
            if player.currentVideoSubTitleIndex >= 0 {
                player.currentVideoSubTitleIndex = -1
                for _ in 0..<12 where player.currentVideoSubTitleIndex >= 0 {
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            await Task.detached { DuskVLCRawVideoOutput.destroyVideoOutput(of: player) }.value
            self?.retiringRawVideoOutput?.detach()
            self?.retiringRawVideoOutput = nil
            // The native output sizes itself from the drawable when it opens;
            // SwiftUI installs that view a beat after the generation bump.
            if togglesToNative {
                self?.attachRenderingHostForNativeOutput()
                for _ in 0..<60 {
                    guard !Task.isCancelled, let self else { return }
                    let view = self.renderingHost.playerView
                    if view.window != nil, !view.bounds.isEmpty { break }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.openedRawVideoOutput = self.rawVideoOutput != nil
            self.finishValidatedLoad(source: source, attemptID: attemptID)
        }
    }

    private func attachRenderingHostForNativeOutput() {
        renderingHost.attach(to: mediaPlayer, engine: self)
    }

    private func finishValidatedLoad(source: PlaybackSource, attemptID: UUID) {
        guard currentAttemptContext?.attemptID == attemptID else { return }

        if needsVideoOutputReplacement {
            replaceVideoOutput(source: source, attemptID: attemptID)
            return
        }
        openedRawVideoOutput = rawVideoOutput != nil

        let media = VLCMedia(url: source.url)
        // A previous input may have registered raw callbacks on this player.
        // Select output per input; callbacks remain safely registered but are
        // never invoked by the native renderer.
        media.addOption(rawVideoOutput == nil ? ":vout=vout_ios2" : ":vout=vmem")

        #if os(tvOS)
        // "Original" (AOUT_VAR_CHAN_UNSET) in libvlc 3.x is 0. Every other value
        // forces a downmix before the AudioUnit sees the channel layout.
        // Set once before output opens, never poke the live audio output.
        media.addOption(":stereo-mode=0")
        #endif

        applySubtitleStyling()
        applyNetworkBufferingOptions(to: media, locality: source.locality)
        // An in-place reopen restores what was playing; a fresh load uses the
        // automatic preselect computed from Plex metadata.
        let reopenAudioTrackPosition = reopenAudioTrackPosition
        self.reopenAudioTrackPosition = nil
        if let audioTrackPosition = reopenAudioTrackPosition ?? source.preferredAudioTrackPosition {
            // Open directly on the automatically preferred audio track
            // (position among the audio ESes, computed from Plex metadata).
            // This avoids the post-start ES switch whose audio-output restart
            // could land in the fragile startup window and mute playback.
            media.addOption(":audio-track=\(audioTrackPosition)")
            vlcKitEngineLogger.notice(
                "Playback attempt \(source.context.attemptLabel, privacy: .public) preselecting audio track position \(audioTrackPosition, privacy: .public) via media option"
            )
        }
        configureAudioOutputPolicy(reason: "before-play")
        mediaPlayer.media = media
        if let rawVideoOutput {
            _ = rawVideoOutput.attach(to: mediaPlayer)
        }
        mediaPlayer.play()
        if let start = pendingStartPosition, start > 0 {
            // Apply the resume position NOW, while the input is still
            // opening: play() creates the player input synchronously, so the
            // seek is queued on the input thread and processed before the
            // decoders start rendering — before the audio output even
            // exists. The old approach seeked on the first .playing state,
            // which flushed the audio output right as it was brought up and
            // could latch it silent until a manual pause/resume. The
            // .playing handler keeps a fallback for the rare case where this
            // early seek is dropped (e.g. the demuxer refused to seek while
            // opening). Note: NOT the `:start-time` media option — that
            // shifts libvlc's whole reported timeline (duration shrinks,
            // seeks become relative), which would corrupt Plex progress
            // reporting.
            seekLocally(to: start)
        }
        if let coordinatedItemIdentifier {
            transitionToCoordinatedItem(
                coordinatedItemIdentifier,
                proposedRate: source.shouldAutoPlay ? 1 : 0
            )
        }
        isAwaitingStartSeek = false
        loadValidationTask = nil
    }

    private func failLoad(
        _ error: PlaybackError,
        cause: AnalyticsErrorCause? = nil,
        attemptID: UUID,
        message: String
    ) {
        guard currentAttemptContext?.attemptID == attemptID else { return }

        if let currentAttemptContext {
            vlcKitEngineLogger.error(
                "Playback attempt \(currentAttemptContext.attemptLabel, privacy: .public) \(message, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
        var report = AnalyticsErrorReport(.playbackEngineFailed, reason: .loadFailed, playbackError: error, cause: cause)
        report.media.engine = AnalyticsErrorSanitizer.engine(.vlcKit)
        ErrorReporter.report(report)

        self.error = error
        state = .error
        isBuffering = false
        loadValidationTask = nil
    }

    /// Buffering events fire continuously on network streams, so only real
    /// transitions are logged — at notice level, because debug-level OSLog
    /// is memory-only and invisible in Console captures/sysdiagnoses, which
    /// blinded on-device debugging of the silent-audio failures.
    @ObservationIgnored private var lastLoggedVLCState: VLCMediaPlayerState?

    private func logStateChange(_ vlcState: VLCMediaPlayerState) {
        guard vlcState != lastLoggedVLCState else { return }
        lastLoggedVLCState = vlcState
        let attemptLabel = currentAttemptContext?.attemptLabel ?? "unknown"
        vlcKitEngineLogger.notice(
            "Playback attempt \(attemptLabel, privacy: .public) VLCKit state=\(String(describing: vlcState), privacy: .public) currentTime=\(self.currentTime, privacy: .public) duration=\(self.duration, privacy: .public) buffering=\(self.isBuffering, privacy: .public)"
        )
    }

    private struct VLCTrackInfo {
        let index: Int
        let name: String
        let codecFourCC: UInt32?
        let channels: Int
        let language: String?
    }

    private func refreshTracks() {
        let audioInfos = vlcTrackInfos(
            indexes: mediaPlayer.audioTrackIndexes,
            names: mediaPlayer.audioTrackNames,
            informationType: VLCMediaTracksInformationTypeAudio
        )
        latestAudioTrackInfosByIndex = Dictionary(
            audioInfos.map { ($0.index, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        availableAudioTracks = audioInfos.map { info in
            AudioTrack(
                id: modelID(forTrackID: "audio/\(info.index)"),
                displayTitle: info.name,
                language: info.language,
                languageCode: normalizedLanguageCode(from: info.language),
                codec: info.codecFourCC.map(Self.fourCCDisplayString),
                channels: info.channels.nonZeroValue,
                channelLayout: nil,
                isDecodable: Self.canDecodeAudioCodec(info.codecFourCC ?? 0)
                    && modelID(forTrackID: "audio/\(info.index)") != failedAudioDecoderTrackID
            )
        }
        let currentAudioIndex = Int(mediaPlayer.currentAudioTrackIndex)
        selectedAudioTrackID = currentAudioIndex >= 0
            ? modelID(forTrackID: "audio/\(currentAudioIndex)")
            : nil
        configureAudioOutputPolicy(reason: "tracks-refreshed")

        let subtitleInfos = vlcTrackInfos(
            indexes: mediaPlayer.videoSubTitlesIndexes,
            names: mediaPlayer.videoSubTitlesNames,
            informationType: VLCMediaTracksInformationTypeText
        )
        // Mounted sidecars are reported with the URL they were opened from, so
        // the view model can label them with the Plex stream's metadata instead
        // of libvlc's file name.
        let externalURLsByESIndex = resolveExternalSubtitleAttachments(for: subtitleInfos)
        availableSubtitleTracks = subtitleInfos.map { info in
            let externalURL = externalURLsByESIndex[info.index]
            return SubtitleTrack(
                id: modelID(forTrackID: "spu/\(info.index)"),
                displayTitle: info.name,
                language: info.language,
                languageCode: normalizedLanguageCode(from: info.language),
                codec: info.codecFourCC.map(Self.fourCCDisplayString),
                isForced: false,
                isHearingImpaired: false,
                isExternal: externalURL != nil,
                externalURL: externalURL
            )
        }
        // Covers the re-add after an in-place media reopen: the queue is only
        // pumped once the reopened input is playing and its own tracks are known.
        pumpExternalSubtitleAttachments()
        reconcileSubtitleSelection()
    }

    /// Track lists on VLCKit 3.x are parallel index/name arrays (including a
    /// "Disable" pseudo-track at index -1, filtered out here). Codec, channel,
    /// and language metadata lives in `VLCMedia.tracksInformation`, matched by
    /// elementary-stream id.
    private func vlcTrackInfos(
        indexes: [Any],
        names: [Any],
        informationType: String
    ) -> [VLCTrackInfo] {
        let metadataByID = mediaTrackMetadata(ofType: informationType)
        return zip(indexes, names).compactMap { rawIndex, rawName in
            guard let index = (rawIndex as? NSNumber)?.intValue, index >= 0 else { return nil }
            let metadata = metadataByID[index]
            let arrayName = (rawName as? String).flatMap { $0.isEmpty ? nil : $0 }
            let name = arrayName
                ?? metadata?.description.flatMap { $0.isEmpty ? nil : $0 }
                ?? metadata?.language
                ?? "Track \(index)"
            return VLCTrackInfo(
                index: index,
                name: name,
                codecFourCC: metadata?.codecFourCC,
                channels: metadata?.channels ?? 0,
                language: metadata?.language
            )
        }
    }

    private struct VLCTrackMetadata {
        let codecFourCC: UInt32?
        let channels: Int
        let language: String?
        let description: String?
    }

    private func mediaTrackMetadata(ofType type: String) -> [Int: VLCTrackMetadata] {
        guard let tracks = mediaPlayer.media?.tracksInformation as? [[String: Any]] else {
            return [:]
        }

        var result: [Int: VLCTrackMetadata] = [:]
        for track in tracks {
            guard (track[VLCMediaTracksInformationType] as? String) == type,
                  let id = (track[VLCMediaTracksInformationId] as? NSNumber)?.intValue else {
                continue
            }
            result[id] = VLCTrackMetadata(
                codecFourCC: (track[VLCMediaTracksInformationCodec] as? NSNumber)?.uint32Value,
                channels: (track[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue ?? 0,
                language: track[VLCMediaTracksInformationLanguage] as? String,
                description: track[VLCMediaTracksInformationDescription] as? String
            )
        }
        return result
    }

    /// Renders a VLC_FOURCC value ("trhd", "ac-3", …) for display.
    private static func fourCCDisplayString(_ value: UInt32) -> String {
        let bytes = [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
        let characters = bytes.map { byte in
            (32...126).contains(byte) ? String(UnicodeScalar(byte)) : " "
        }
        return characters.joined().trimmingCharacters(in: .whitespaces)
    }

    /// Dolby TrueHD/MLP fourccs. Stock VideoLAN builds disable ffmpeg's
    /// TrueHD/MLP decoders on iOS/tvOS (Dolby licensing; "Codec `trhd' is not
    /// supported"). Dusk's own build re-enables them
    /// (`VLCKitBuildInfo.decodesTrueHD`); only a stock framework still marks
    /// these tracks undecodable, so automatic selection skips them and a pick
    /// reroutes through a server transcode (see `PlayerViewModel.selectAudio`).
    ///
    /// libvlc 3.x tags TrueHD as `trhd`; `mlpa` is the retired 4.x alpha's
    /// fourcc. Missing `trhd` after the 3.x migration let TrueHD pass as
    /// decodable on the stock build, so TrueHD Atmos remuxes played silent.
    private static let trueHDAudioFourCCs: Set<UInt32> = [
        fourCC("t", "r", "h", "d"), // TrueHD (libvlc 3.x)
        fourCC("m", "l", "p", "a"), // TrueHD (libvlc 4.x)
        fourCC("m", "l", "p", " "), // MLP
    ]

    private static func canDecodeAudioCodec(_ codec: UInt32) -> Bool {
        VLCKitBuildInfo.decodesTrueHD || !trueHDAudioFourCCs.contains(codec)
    }

    private struct TrueHDDecodeWatch {
        let trackID: Int
        let startTime: TimeInterval
        let decodedAudio: Int32
        let decodedVideo: Int32
    }

    /// The TrueHD/MLP decoder is Dusk's addition, not part of VideoLAN's
    /// tested builds. If it fails to open on a stream, libvlc keeps the ES
    /// selected without a decoder and plays silent; its only trace is the
    /// error "Codec `trhd' (…) is not supported.", which
    /// `VLCLibraryLogBridge` counts. A TrueHD/MLP track selected after such an
    /// error during this load is reported in `failedAudioDecoderTrackID` and
    /// marked undecodable; the view model then reroutes it through the Plex
    /// audio-conversion fallback.
    ///
    /// Missing audio blocks alone never mark a track: libvlc's decoded-audio
    /// counter cannot tell a broken decoder from a track whose packets start
    /// late or pause, and ffmpeg's own decode errors never reach the libvlc
    /// log (VLC 3 installs no av_log callback). A TrueHD track whose counter
    /// stays flat for 10 s of steady playback while video decodes is only
    /// logged, once per track, as evidence for a device report.
    private func watchTrueHDDecoding(at time: TimeInterval) {
        guard VLCKitBuildInfo.decodesTrueHD,
              failedAudioDecoderTrackID == nil,
              let trackID = selectedAudioTrackID,
              let index = vlcTrackIndex(forModelID: trackID),
              let fourCC = latestAudioTrackInfosByIndex[index]?.codecFourCC,
              Self.trueHDAudioFourCCs.contains(fourCC) else {
            trueHDDecodeWatch = nil
            return
        }

        if VLCLibraryLogBridge.shared.trueHDDecoderFailures > trueHDDecoderFailureBaseline {
            failedAudioDecoderTrackID = trackID
            trueHDDecodeWatch = nil
            availableAudioTracks = availableAudioTracks.map { track in
                var track = track
                if track.id == trackID {
                    track.isDecodable = false
                }
                return track
            }
            vlcKitEngineLogger.error(
                "libvlc could not open the TrueHD decoder for track \(trackID, privacy: .public); handing it to the Plex fallback"
            )
            ErrorReporter.report(.decoderFailed, reason: .trueHD, engine: .vlcKit)
            return
        }

        guard state == .playing,
              pendingSeekTarget == nil,
              steadyPlaybackTicks >= 4,
              trackID != verifiedTrueHDTrackID,
              let media = mediaPlayer.media else {
            trueHDDecodeWatch = nil
            return
        }

        let stats = media.statistics
        guard let watch = trueHDDecodeWatch, watch.trackID == trackID, time >= watch.startTime else {
            trueHDDecodeWatch = TrueHDDecodeWatch(
                trackID: trackID,
                startTime: time,
                decodedAudio: stats.decodedAudio,
                decodedVideo: stats.decodedVideo
            )
            return
        }
        guard time - watch.startTime >= 10 else { return }

        trueHDDecodeWatch = nil
        verifiedTrueHDTrackID = trackID
        if stats.decodedAudio == watch.decodedAudio, stats.decodedVideo > watch.decodedVideo {
            vlcKitEngineLogger.warning(
                "TrueHD track \(trackID, privacy: .public) decoded no audio for 10 s while video decoded (\(watch.decodedVideo, privacy: .public)→\(stats.decodedVideo, privacy: .public)); no decoder error was reported, so it stays on VLCKit"
            )
        }
    }

    /// Packs characters the way libvlc's VLC_FOURCC macro does (little endian),
    /// matching the raw `VLCMediaTrack.codec` value.
    private static func fourCC(
        _ a: Character, _ b: Character, _ c: Character, _ d: Character
    ) -> UInt32 {
        UInt32(a.asciiValue ?? 0)
            | UInt32(b.asciiValue ?? 0) << 8
            | UInt32(c.asciiValue ?? 0) << 16
            | UInt32(d.asciiValue ?? 0) << 24
    }

    private func normalizedLanguageCode(from language: String?) -> String? {
        guard let language, !language.isEmpty else { return nil }
        return language.lowercased()
    }

    private func configureAudioOutputPolicy(reason: String = "initial") {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let outputs = route.outputs
        let selectedInfo = selectedAudioTrackInfo()
        let selectedTrackLabel = selectedInfo?.name ?? "Unknown"
        let selectedChannels = selectedInfo?.channels.nonZeroValue
        let outputChannelCount = max(
            Int(session.outputNumberOfChannels),
            outputs.compactMap { $0.channels?.count }.max() ?? 0
        )
        let maximumOutputChannelCount = max(Int(session.maximumOutputNumberOfChannels), outputChannelCount)
        // What the session should be opened for: the engine's own track info
        // once it exists, otherwise the Plex-derived count carried on the
        // source. The fallback is the whole point — at "before-play", which is
        // the only call that can still influence libvlc, the track list is
        // empty by construction (`loadSource` just cleared it).
        let sourceChannels: Int? = currentSource.flatMap { $0.preferredAudioChannelCount }
        let expectedChannels = selectedChannels ?? sourceChannels?.nonZeroValue
        #if os(tvOS)
        // tvOS drives true multichannel output to the connected receiver over
        // HDMI/eARC, and the only moment that matters is BEFORE libvlc brings
        // its audio output up. libvlc 3's `avas_setPreferredNumberOfChannels`
        // reads the route's `maximumOutputNumberOfChannels` exactly once during
        // `Start()`; if that reads 2 it pins `fmt->i_physical_channels` to
        // stereo and folds 5.1/7.1 down in libvlc's own channel mixer for the
        // rest of the session (an unnormalized `L + 0.7071*(C + Ls)` fold with
        // no headroom, which buries dialogue and clips loud scenes).
        //
        // The opt-in is therefore UNCONDITIONAL: it is a capability
        // declaration ("this app can play multichannel"), not a statement
        // about the current track. Do NOT make it conditional on the selected
        // track again — that is exactly how the VLCKit 4 -> 3.7.3 migration
        // regressed 5.1/7.1, because `selectedAudioTrackInfo()` is nil until
        // `tracks-refreshed`, long after libvlc committed to stereo.
        // Dusk's VLCKit build (vlc-patches/0101) also opts in inside libvlc
        // and mixes 7.1 down to a 5.1 route; this app-side opt-in keeps a
        // stock framework working too.
        let wantsMultichannelOutput = true
        let signatureChannels = expectedChannels ?? 0
        #else
        // iOS/iPadOS: the output route is effectively stereo — built-in speaker,
        // wired, or Bluetooth/AirPods. Deliberately do NOT drive preferred
        // output channel counts or multichannel session content here. Each of
        // those restarts VLCKit's audio output, and Bluetooth routes
        // renegotiate spatial/rendering capabilities constantly, which churned
        // the output and stuttered the sound in and out (worst on AirPods).
        // Let VLCKit downmix to the active route on its own; the rare
        // multichannel-capable iOS route (AirPlay / USB to a receiver) is
        // handled by that same downmix path. Surround is owned by the system
        // audio session here, not forced by us.
        let wantsMultichannelOutput = false
        // Pinned to 0 so the idempotency guard below keeps its original iOS
        // behaviour: re-apply on an audio-track change and nothing else.
        let signatureChannels = 0
        #endif

        // Idempotency guard. Bluetooth routes — AirPods especially — emit a
        // stream of route/spatial/rendering notifications during playback, and
        // every one of them used to re-poke the live VLCMediaPlayer audio output
        // (passthrough, equalizer, mix mode) and re-assert multichannel support.
        // Each re-poke tears down and rebuilds VLCKit's audio output, so the
        // sound cut in and out for a few seconds at a time — only on headphones,
        // because the built-in speaker has no spatial audio to churn. Re-apply
        // the player/session audio settings ONLY when the resolved configuration
        // actually changes; otherwise this is a no-op and the audio keeps playing.
        let signature = [
            selectedAudioTrackID.map(String.init) ?? "auto",
            String(signatureChannels),
            String(wantsMultichannelOutput),
        ].joined(separator: "|")

        if signature != lastAppliedAudioConfigSignature {
            #if os(tvOS)
            do {
                try session.setSupportsMultichannelContent(wantsMultichannelOutput)
            } catch {
                vlcKitEngineLogger.debug(
                    "Failed to set multichannel audio session content support \(wantsMultichannelOutput, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }

            // Re-read the ceiling AFTER the opt-in. tvOS reports a stereo-only
            // maximum while the session is declared stereo-only, so measuring
            // first would permanently justify never asking for surround.
            let openedMaximumChannelCount = max(
                Int(session.maximumOutputNumberOfChannels),
                maximumOutputChannelCount
            )
            let desiredPreferredChannels: Int? = {
                // Unknown layout: leave the route exactly as it is. libvlc
                // raises the count itself once it knows the stream, and the
                // opt-in above is what makes that attempt succeed.
                guard let expectedChannels else { return nil }
                // Known stereo: hand the route back to a plain stereo layout
                // rather than leaving the previous title's 5.1 request
                // standing (libvlc only resets a request it made itself).
                guard expectedChannels > 2, openedMaximumChannelCount > 2 else { return 2 }
                return min(expectedChannels, openedMaximumChannelCount)
            }()
            if let desiredPreferredChannels,
               session.preferredOutputNumberOfChannels != desiredPreferredChannels {
                do {
                    try session.setPreferredOutputNumberOfChannels(desiredPreferredChannels)
                } catch {
                    vlcKitEngineLogger.debug(
                        "Failed to set preferred output channel count \(desiredPreferredChannels, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
            #endif

            if mediaPlayer.audio?.passthrough != false {
                mediaPlayer.audio?.passthrough = false
            }
            if mediaPlayer.equalizer != nil {
                mediaPlayer.equalizer = nil
            }
            lastAppliedAudioConfigSignature = signature
        } else {
            vlcKitEngineLogger.debug(
                "Skipped redundant VLC audio policy reason=\(reason, privacy: .public) signature=\(signature, privacy: .public)"
            )
            return
        }

        let routeSummary = outputs.map { output in
            let channelCount = output.channels?.count ?? 0
            if #available(iOS 15.0, tvOS 15.0, *) {
                return "\(output.portType.rawValue){channels=\(channelCount), spatial=\(output.isSpatialAudioEnabled)}"
            } else {
                return "\(output.portType.rawValue){channels=\(channelCount)}"
            }
        }.joined(separator: ", ")

        playbackDiagnostics = [
            PlaybackEngineDiagnostic(
                label: "VLCKit Build",
                value: Self.vendoredVLCKitAudit.detail
            ),
            PlaybackEngineDiagnostic(
                label: "VLC Audio Module",
                value: "audiounit (libvlc 3 default)"
            ),
            PlaybackEngineDiagnostic(
                label: "VLC Caching",
                value: currentSource.map {
                    "\(appliedCachingMilliseconds ?? PlaybackBufferPolicy.vlcCachingMilliseconds(for: $0.locality)) ms (\(String(describing: $0.locality)))"
                } ?? "Unknown"
            ),
            PlaybackEngineDiagnostic(
                label: "VLC Audio Track",
                value: "\(selectedTrackLabel) / \(selectedChannels.map { "\($0)ch" } ?? "unknown channels")"
            ),
            PlaybackEngineDiagnostic(
                label: "VLC Audio Output",
                value: "passthrough=\(self.mediaPlayer.audio?.passthrough == true ? "On" : "Off")"
            ),
            PlaybackEngineDiagnostic(
                label: "Audio Route",
                value: routeSummary.isEmpty ? "Unknown" : routeSummary
            ),
            PlaybackEngineDiagnostic(
                label: "Output Channels",
                // `expected` is the layout the source should render; `current`
                // is what the route actually opened. expected>2 with current=2
                // means libvlc is folding the mix down in software.
                value: "expected=\(expectedChannels.map(String.init) ?? "unknown"), current=\(outputChannelCount), preferred=\(session.preferredOutputNumberOfChannels), max=\(maximumOutputChannelCount)"
            ),
        ]

        vlcKitEngineLogger.notice(
            "Applied VLC audio policy reason=\(reason, privacy: .public) selectedTrack=\(selectedTrackLabel, privacy: .public) selectedChannels=\(selectedChannels ?? 0, privacy: .public) expectedChannels=\(expectedChannels ?? 0, privacy: .public) sourceChannels=\(sourceChannels ?? 0, privacy: .public) passthrough=false outputChannels=\(outputChannelCount, privacy: .public) preferredOutputChannels=\(session.preferredOutputNumberOfChannels, privacy: .public) maxOutputChannels=\(maximumOutputChannelCount, privacy: .public) route=[\(routeSummary, privacy: .public)]"
        )
        #endif
    }

    private func selectedAudioTrackInfo() -> VLCTrackInfo? {
        if let selectedAudioTrackID,
           let index = vlcTrackIndex(forModelID: selectedAudioTrackID),
           let info = latestAudioTrackInfosByIndex[index] {
            return info
        }

        let currentIndex = Int(mediaPlayer.currentAudioTrackIndex)
        return latestAudioTrackInfosByIndex[currentIndex]
            ?? latestAudioTrackInfosByIndex.values.min(by: { $0.index < $1.index })
    }

    /// Returns a stable, unique model Int for an engine-local track key
    /// ("audio/<index>" / "spu/<index>"), minting one on first sight.
    /// `trackIDsByModelID` maps back so selection targets the exact VLCKit
    /// track. Reset per media load.
    private func modelID(forTrackID trackID: String) -> Int {
        if let existing = modelIDsByTrackID[trackID] {
            return existing
        }
        let id = nextTrackModelID
        nextTrackModelID += 1
        modelIDsByTrackID[trackID] = id
        trackIDsByModelID[id] = trackID
        return id
    }

    // MARK: - Audio revive

    /// True while the initial warmup must keep the user-facing state at
    /// `.loading`: the arm is pending or the revive is mid-flight.
    private var isAudioWarmupMasking: Bool {
        isInitialAudioWarmup && (needsSettleAudioRevive || audioRevivePhase != .inactive)
    }

    /// Arms the one-shot settle revive (see `needsSettleAudioRevive`) after an
    /// audio-output disturbance: media open, stall recovery, or a seek.
    /// `initialBringUp` additionally masks the warmup as `.loading` until the
    /// revive completes (loads only — mid-playback seek revives stay
    /// invisible via the `.paused` suppression instead).
    /// iOS/iPadOS only: the silent-render latches live in libvlc's iOS
    /// AudioUnit/AVAudioSession interplay; the tvOS HDMI route has shown no
    /// such failures and a pause blip there would be more visible.
    /// DORMANT by default on the stable 3.x line — see `isAudioReviveEnabled`.
    private func armSettleAudioRevive(initialBringUp: Bool = false) {
        #if os(iOS)
        guard Self.isAudioReviveEnabled else { return }
        needsSettleAudioRevive = true
        if initialBringUp {
            isInitialAudioWarmup = true
        }
        #endif
    }

    /// Gap between the CONFIRMED pause and the resume for seek revives.
    /// Sequencing correctness does not depend on it (the resume is only
    /// issued after libvlc reported the pause); 100 ms is confirmed on
    /// device to cure seek-induced silence. Overridable without a new build
    /// via the `vlcAudioReviveGapMs` user default (clamped 40–1000).
    private static var audioReviveGapMilliseconds: Int {
        let stored = UserDefaults.standard.integer(forKey: "vlcAudioReviveGapMs")
        guard stored > 0 else { return 100 }
        return min(max(stored, 40), 1_000)
    }

    /// Gap for the initial-warmup revive. 1.2 s (together with the ~1 s
    /// rendering-progress trigger) is the configuration confirmed on device
    /// to cure the silent start 100% of the time; shorter holds traded cure
    /// reliability for latency that the loading mask hides anyway.
    /// Overridable via the `vlcAudioWarmupReviveGapMs` user default
    /// (clamped 100–3000).
    private static var audioWarmupReviveGapMilliseconds: Int {
        let stored = UserDefaults.standard.integer(forKey: "vlcAudioWarmupReviveGapMs")
        guard stored > 0 else { return 1_200 }
        return min(max(stored, 100), 3_000)
    }

    /// Starts the closed-loop revive — the automated manual "pause, then
    /// play" cure. Issues the pause and enters `.awaitingPauseConfirmation`;
    /// the rest of the sequence is driven by libvlc's own state events (see
    /// `handleStateChange`), so no step can race the player's control queue.
    /// Consumes the arm ONLY when the revive actually starts; a deferred
    /// (rate-limited) attempt leaves it armed for the next trigger.
    @discardableResult
    private func beginAudioRevive(reason: String) -> Bool {
        guard audioRevivePhase == .inactive, vlcReportedPlaying else { return false }
        if let lastAudioReviveAt, Date().timeIntervalSince(lastAudioReviveAt) < 1.5 {
            return false
        }
        lastAudioReviveAt = Date()
        needsSettleAudioRevive = false
        audioRevivePhase = .awaitingPauseConfirmation
        audioReviveResumeAttempts = 0
        steadyPlaybackTicks = 0

        let attemptLabel = currentAttemptContext?.attemptLabel ?? "unknown"
        vlcKitEngineLogger.notice(
            "Playback attempt \(attemptLabel, privacy: .public) VLCKit audio revive pausing (\(reason, privacy: .public))"
        )

        mediaPlayer.pause()

        // Failsafe only: if libvlc never confirms the pause (e.g. pausing is
        // not possible in the current input state), fall through to the
        // resume leg — issuing play() is safe and idempotent in every
        // ordering, and a late-confirming pause is then handled by the
        // resume-confirmation enforcer.
        audioReviveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }

            guard let self, !Task.isCancelled,
                  self.audioRevivePhase == .awaitingPauseConfirmation else { return }
            vlcKitEngineLogger.warning(
                "VLCKit audio revive pause was never confirmed; resuming anyway"
            )
            self.scheduleAudioReviveResume()
        }
        return true
    }

    /// Entered when libvlc CONFIRMED the revive pause (or the pause-timeout
    /// failsafe fired). Waits the configured gap, then issues the resume and
    /// waits for the `.playing` confirmation.
    private func scheduleAudioReviveResume() {
        audioReviveTask?.cancel()
        audioRevivePhase = .awaitingResumeConfirmation

        let gapMilliseconds = isInitialAudioWarmup
            ? Self.audioWarmupReviveGapMilliseconds
            : Self.audioReviveGapMilliseconds
        audioReviveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(gapMilliseconds))
            } catch {
                return
            }

            guard let self, !Task.isCancelled,
                  self.audioRevivePhase == .awaitingResumeConfirmation else { return }
            vlcKitEngineLogger.notice("VLCKit audio revive resuming")
            self.mediaPlayer.play()
            // Manual resumes also refresh the video output shortly after
            // play (see play()); keep the replica exact.
            self.scheduleVideoOutputRefreshAfterResume()
            self.armAudioReviveResumeFailsafe()
        }
    }

    /// Failsafe only: if no `.playing` confirmation arrives after the resume
    /// was issued, either the transition was eventless (pause/play coalesced
    /// with no state change — complete using the raw playing flag) or the
    /// play was swallowed (retry, bounded). Every expiry action is safe in
    /// every ordering.
    private func armAudioReviveResumeFailsafe() {
        audioReviveTask?.cancel()
        audioReviveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }

            guard let self, !Task.isCancelled,
                  self.audioRevivePhase == .awaitingResumeConfirmation else { return }

            if self.vlcReportedPlaying {
                // No transition event because playback never visibly left
                // playing — the cure ran; finish up.
                self.completeAudioRevive()
                self.state = .playing
            } else if self.audioReviveResumeAttempts < 3 {
                self.audioReviveResumeAttempts += 1
                vlcKitEngineLogger.warning(
                    "VLCKit audio revive resume unconfirmed; retrying play (attempt \(self.audioReviveResumeAttempts, privacy: .public))"
                )
                self.mediaPlayer.play()
                self.armAudioReviveResumeFailsafe()
            } else {
                vlcKitEngineLogger.error(
                    "VLCKit audio revive gave up waiting for resume confirmation; surfacing the paused state"
                )
                self.audioRevivePhase = .inactive
                self.isInitialAudioWarmup = false
                self.state = .paused
            }
        }
    }

    /// A `.paused` event surfaced AFTER the resume was issued: a late pause
    /// confirmation raced the resume. Re-play, bounded — the user cannot be
    /// the source (user pauses go through `pause()`, which tears the revive
    /// down first), so re-playing never overrides intent.
    private func enforceAudioReviveResume() {
        guard audioReviveResumeAttempts < 3 else {
            vlcKitEngineLogger.error(
                "VLCKit audio revive could not hold playback resumed; surfacing the paused state"
            )
            audioReviveTask?.cancel()
            audioRevivePhase = .inactive
            isInitialAudioWarmup = false
            state = .paused
            return
        }
        audioReviveResumeAttempts += 1
        vlcKitEngineLogger.notice(
            "VLCKit audio revive re-playing after a late pause confirmation (attempt \(self.audioReviveResumeAttempts, privacy: .public))"
        )
        mediaPlayer.play()
        armAudioReviveResumeFailsafe()
    }

    /// The `.playing` confirmation after the resume: the cure completed.
    /// Ends the warmup mask; the caller (the `.playing` case) sets the
    /// user-facing state.
    private func completeAudioRevive() {
        audioReviveTask?.cancel()
        audioReviveTask = nil
        audioRevivePhase = .inactive
        audioReviveResumeAttempts = 0
        isInitialAudioWarmup = false
        vlcKitEngineLogger.notice("VLCKit audio revive complete")
    }

    /// Tears down an in-flight revive without consuming the arm — used when
    /// the user pauses, so their intent always wins over the machinery.
    private func cancelAudioReviveSequence() {
        audioReviveTask?.cancel()
        audioReviveTask = nil
        audioRevivePhase = .inactive
        audioReviveResumeAttempts = 0
        isInitialAudioWarmup = false
    }

    private func cancelAudioRevive() {
        cancelAudioReviveSequence()
        audioInterruptionWatchdogTask?.cancel()
        audioInterruptionWatchdogTask = nil
        needsSettleAudioRevive = false
        lastAudioReviveAt = nil
    }

    /// An interruption "began" without a matching "ended" leaves libvlc's
    /// AudioUnit render callback latched silent forever while the core keeps
    /// reporting success (the vendored patch 0015 revives only on "ended",
    /// which iOS omits entirely for some Bluetooth handoffs). The app cannot
    /// detect the silence, but it CAN see the unmatched notification: if no
    /// "ended" arrives shortly and the engine is still nominally playing —
    /// meaning nothing paused us, so the user expects sound — run the revive.
    private func handleAudioSessionInterruption(typeValue: UInt?) {
        #if os(iOS) || os(tvOS)
        guard let typeValue,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            vlcKitEngineLogger.notice(
                "VLCKit observed audio session interruption BEGAN (state=\(String(describing: self.state), privacy: .public))"
            )
            guard Self.isAudioReviveEnabled else { return }
            audioInterruptionWatchdogTask?.cancel()
            audioInterruptionWatchdogTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(2500))
                } catch {
                    return
                }

                guard let self, !Task.isCancelled else { return }
                self.audioInterruptionWatchdogTask = nil
                guard self.vlcReportedPlaying else { return }
                self.beginAudioRevive(reason: "interruption-without-ended")
            }

        case .ended:
            // The vendored libvlc revives its output on every interruption
            // end itself; the watchdog is only for the never-ended case.
            vlcKitEngineLogger.notice(
                "VLCKit observed audio session interruption ENDED (state=\(String(describing: self.state), privacy: .public))"
            )
            audioInterruptionWatchdogTask?.cancel()
            audioInterruptionWatchdogTask = nil

        @unknown default:
            break
        }
        #endif
    }

    private func registerAudioSessionObserversIfNeeded() {
        #if os(iOS) || os(tvOS)
        // Observe only genuine output-route changes (plugging in headphones,
        // switching to AirPlay, etc.). Deliberately NOT the spatial-playback /
        // rendering-capability / rendering-mode notifications: AirPods emit those
        // continuously while spatial audio negotiates, and reacting to them by
        // reconfiguring the VLCMediaPlayer audio output is exactly what made the
        // sound stutter in and out on headphones. Our mix-mode/channel decision
        // depends on the route, which routeChange already covers, and the policy
        // is idempotent so a route change that resolves to the same config is a
        // no-op anyway.
        let observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.configureAudioOutputPolicy(reason: "routeChange")
            }
        }
        audioSessionObservers.append(observer)

        let interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioSessionInterruption(typeValue: typeValue)
            }
        }
        audioSessionObservers.append(interruptionObserver)
        #endif
    }
}

private struct VLCCoordinatedPlaybackSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

// AVDelegatingPlaybackCoordinator turns VLCKit into a first-class coordinated
// player. Delegate callbacks can arrive outside the main actor; all libvlc work
// is therefore brought back to the engine's main-actor boundary.
extension VLCKitEngine: AVPlaybackCoordinatorPlaybackControlDelegate {
    nonisolated func playbackCoordinator(
        _ coordinator: AVDelegatingPlaybackCoordinator,
        didIssue playCommand: AVDelegatingPlaybackCoordinatorPlayCommand,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        let completion = VLCCoordinatedPlaybackSendableBox(value: completionHandler)
        let expectedIdentifier = playCommand.expectedCurrentItemIdentifier
        let requestedTime = CMTimeGetSeconds(playCommand.itemTime)
        let requestedHostTime = playCommand.hostClockTime
        let requestedRate = playCommand.rate

        Task { @MainActor [weak self] in
            guard let self,
                  self.coordinatedItemIdentifier == expectedIdentifier else {
                completion.value()
                return
            }
            let commandGeneration = UUID()
            self.coordinatedCommandGeneration = commandGeneration

            let currentHostTime = CMClockGetTime(CMClockGetHostTimeClock())
            let secondsUntilStart = CMTimeGetSeconds(
                CMTimeSubtract(requestedHostTime, currentHostTime)
            )

            if requestedTime.isFinite {
                let target = secondsUntilStart < 0
                    ? requestedTime + (-secondsUntilStart * Double(requestedRate))
                    : requestedTime
                self.seekLocally(to: target)
            }

            // The custom player has accepted the timing command. When the host
            // start lies in the future, keep the actual libvlc start scheduled
            // against that same host clock after telling AVFoundation we're ready.
            completion.value()
            if secondsUntilStart > 0 {
                do {
                    try await Task.sleep(for: .seconds(secondsUntilStart))
                } catch {
                    return
                }
                guard self.coordinatedItemIdentifier == expectedIdentifier else { return }
                guard self.coordinatedCommandGeneration == commandGeneration else { return }
            }

            self.mediaPlayer.rate = max(requestedRate, 0.1)
            self.playLocally(reseekPausedAudio: false)
        }
    }

    nonisolated func playbackCoordinator(
        _ coordinator: AVDelegatingPlaybackCoordinator,
        didIssue pauseCommand: AVDelegatingPlaybackCoordinatorPauseCommand,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        let completion = VLCCoordinatedPlaybackSendableBox(value: completionHandler)
        let expectedIdentifier = pauseCommand.expectedCurrentItemIdentifier
        Task { @MainActor [weak self] in
            guard let self,
                  self.coordinatedItemIdentifier == expectedIdentifier else {
                completion.value()
                return
            }
            self.coordinatedCommandGeneration = UUID()
            self.pauseLocally()
            completion.value()
        }
    }

    nonisolated func playbackCoordinator(
        _ coordinator: AVDelegatingPlaybackCoordinator,
        didIssue seekCommand: AVDelegatingPlaybackCoordinatorSeekCommand,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        let completion = VLCCoordinatedPlaybackSendableBox(value: completionHandler)
        let expectedIdentifier = seekCommand.expectedCurrentItemIdentifier
        let requestedTime = CMTimeGetSeconds(seekCommand.itemTime)
        Task { @MainActor [weak self] in
            guard let self,
                  self.coordinatedItemIdentifier == expectedIdentifier else {
                completion.value()
                return
            }
            self.coordinatedCommandGeneration = UUID()
            self.pauseLocally()
            if requestedTime.isFinite {
                self.seekLocally(to: requestedTime)
            }
            // A later play command resumes the group after every participant
            // reports that its seek has been accepted.
            completion.value()
        }
    }

    nonisolated func playbackCoordinator(
        _ coordinator: AVDelegatingPlaybackCoordinator,
        didIssue bufferingCommand: AVDelegatingPlaybackCoordinatorBufferingCommand,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        // Dusk has already opened the media before it joins a group. libvlc has
        // no separate paused preroll API, so the currently loaded input is the
        // best readiness signal available.
        completionHandler()
    }
}

extension VLCKitEngine: VLCMediaPlayerDelegate {
    // VLCKit 3.x delivers delegate events as notifications and has no
    // per-track callbacks; track-list changes surface through the .esAdded
    // state and the count poll in `refreshTracksIfCountsChanged`.
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        let newState = mediaPlayer.state
        Task { @MainActor [weak self] in
            self?.handleStateChange(newState)
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let timeMs = mediaPlayer.time.intValue
        let lengthMs = mediaPlayer.media?.length.intValue ?? 0
        Task { @MainActor [weak self] in
            self?.updateTime(timeMs: timeMs, lengthMs: lengthMs)
        }
    }
}

#if os(macOS)
private struct VLCPlayerRepresentable: NSViewRepresentable {
    let playerView: NSView

    func makeNSView(context: Context) -> NSView {
        playerView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#else
private struct VLCPlayerRepresentable: UIViewRepresentable {
    let playerView: UIView

    func makeUIView(context: Context) -> UIView {
        playerView
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

#if os(iOS)
/// Hosts the sample-buffer PiP display view (occluded behind the Metal view).
private struct VLCEnhancedPiPDisplayRepresentable: UIViewRepresentable {
    let displayView: VLCKitEnhancedPiPDisplayView

    func makeUIView(context: Context) -> VLCKitEnhancedPiPDisplayView {
        displayView
    }

    func updateUIView(_ uiView: VLCKitEnhancedPiPDisplayView, context: Context) {}
}

extension VLCKitEngine: VLCKitEnhancedPictureInPicturePlaybackDelegate {
    var enhancedPiPIsPlaying: Bool { state == .playing }
    var enhancedPiPCurrentTime: TimeInterval { currentTime }
    var enhancedPiPDuration: TimeInterval { duration }

    func enhancedPiPSetPlaying(_ playing: Bool) {
        if playing {
            play()
        } else {
            pause()
        }
    }

    func enhancedPiPSkip(by seconds: TimeInterval, completion: @escaping () -> Void) {
        seek(to: currentTime + seconds)
        completion()
    }
}
#endif

private extension Int {
    var nonZeroValue: Int? {
        self == 0 ? nil : self
    }
}
#endif
