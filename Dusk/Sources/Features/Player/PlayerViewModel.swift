import Foundation
import SwiftUI

struct PlayerSeekFeedbackPresentation: Equatable {
    enum Direction: Equatable {
        case backward
        case forward

        var symbolName: String {
            switch self {
            case .backward:
                return "gobackward"
            case .forward:
                return "goforward"
            }
        }
    }

    let direction: Direction
    let seconds: Int
    let trigger: Int
}

/// Manages player UI state: syncs from the engine via timer, handles overlay
/// visibility, scrubbing, and forwards control actions to the engine.
@MainActor @Observable
final class PlayerViewModel {
    var state: PlaybackState = .idle
    /// The position the play bar shows. Follows the engine, except while a
    /// resume point or a seek target is being held (`positionHold`).
    var currentTime: TimeInterval = 0
    /// The engine's own position as of the last sync, never held.
    @ObservationIgnored var enginePosition: TimeInterval = 0
    @ObservationIgnored var positionHold = PlaybackPositionHold()
    var duration: TimeInterval = 0
    /// The server's duration for the item, shown until the engine has
    /// measured its own. Display only: seeking still waits for the engine.
    var expectedDuration: TimeInterval?
    var seekableRange: ClosedRange<TimeInterval>?
    var isBuffering = false
    var hasStartedPlayback = false
    var playbackError: PlaybackError?
    var videoEnhancementStatus: VideoEnhancementStatus = .disabled
    var subtitleTracks: [SubtitleTrack] = []
    var audioTracks: [AudioTrack] = []
    var selectedSubtitleTrackID: Int?
    var selectedAudioTrackID: Int?
    /// Mirrors `UserPreferences.subtitleFontSize` so the in-player picker can
    /// observe it. Changing it there writes straight back to preferences.
    var subtitleFontSize: SubtitleFontSize = .default
    var showControls = true {
        didSet {
            if showControls, !oldValue { restoreDismissedIntroForHUD() }
        }
    }
    var aspectFillEnabled = false
    var showSubtitlePicker = false
    var showSubtitleSizePicker = false
    /// The Mac's Subtitle Delay sheet (iOS/tvOS fold it into the Subtitles UI).
    var showSubtitleDelay = false
    var showSubtitleSearch = false
    var showAudioPicker = false
    var showQualityPicker = false
    var showPlaybackInfo = false
    var isControlsInteractionHeld = false
    var isScrubbing = false
    var scrubPosition: TimeInterval = 0
    var seekFeedback: PlayerSeekFeedbackPresentation?
    /// Moves per tick for the iOS skip button. tvOS sweeps from the clock instead.
    var autoSkipCountdownProgress: Double?
    var autoSkipCountdownClock: UpNextCountdownClock?
    var isSpeedBoostActive = false
    /// Viewer-chosen playback speed. Separate from the transient press-and-hold
    /// 2× boost, which overrides it while held and restores it on release.
    /// Reset per session, because the engine is rebuilt with the session.
    var playbackRate: Float = 1
    #if os(tvOS)
    /// tvOS routes every HUD reveal through `PlayerTVHUDController`. Set while
    /// the controller performs an action that must not raise the HUD — a
    /// Skip Intro activation from the hidden state.
    @ObservationIgnored var suppressControlsReveal = false
    #endif

    /// Explicit viewer input only; engine callbacks and automatic policy never report activity.
    var userInteractionHandler: (@MainActor () -> Void)?

    let engine: any PlaybackEngine
    /// The engine's rendering view. Refreshed from `sync()` when the engine
    /// reports a new `playerViewGeneration` (VLCKit swaps its rendering
    /// surface when entering Picture in Picture support mode mid-session).
    var engineView: AnyView
    @ObservationIgnored var lastPlayerViewGeneration = 0
    let markers: [Marker]
    /// Refreshed by the coordinator as the tuned channel's schedule rolls over,
    /// so the play bar and header follow the actual programming.
    var liveTVContext: LivePlaybackContext?
    /// A past IPTV programme played back: names the session in the header.
    var iptvCatchUp: IPTVCatchUpPlayback?
    /// Wall-clock view of the live session, rebuilt on every `sync()`. Nil for
    /// everything except Live TV, and until the engine reports a position.
    var liveTimeline: LiveTimelineSnapshot?
    @ObservationIgnored var liveEdgeClock = LiveEdgeClock()
    var hasLoadedSource = false
    var sourcePart: MediaPart?
    var preferredAudioLanguage: String?
    var subtitlePolicy = SubtitleSelectionPolicy(
        mode: .off, subtitleLanguage: nil, audioLanguage: nil, forcedSubtitlesEnabled: true
    )
    var autoSkipIntroMode: AutoSkipIntroMode = .alwaysExceptFirstEpisode
    var isFirstEpisodeInSeason = false
    var autoSkipCountdownMarkerID: String?
    /// Intro marker whose countdown finished while auto-skip was off. The chip
    /// stays hidden until the playhead leaves the marker; seeking back in
    /// shows it again. Never seeks.
    var countdownDismissedMarkerID: String?
    var autoSkipHandler: (@MainActor (Marker) -> Void)?
    /// Markers this episode has already skipped once, seeded from the
    /// coordinator so the record survives a rebuilt player (quality switch,
    /// Picture in Picture restore). A marker in here never arms another
    /// auto-skip countdown: seeking back into the intro shows the button again,
    /// but the jump forward is the viewer's to make.
    @ObservationIgnored var spentAutoSkipMarkerIDs: Set<String> = []
    /// Reports a newly spent auto-skip back to the coordinator, which owns the
    /// per-episode record.
    var autoSkipSpentHandler: (@MainActor (String) -> Void)?
    /// Fires when the reached credits marker changes (nil when leaving the
    /// credits, e.g. a seek back before the marker). The player forwards it to
    /// the coordinator, which resolves the next episode and shows/hides the
    /// bottom-right Up Next poster.
    var upNextPosterHandler: (@MainActor (Marker?) -> Void)?
    @ObservationIgnored var lastNotifiedCreditsMarkerID: String?
    /// Counts the seeks this player asked the engine for: the viewer's skips
    /// and scrubs, marker skips. Once the poster is up, only one of these (or
    /// a jump far before the credits) takes it down again (#92).
    @ObservationIgnored var requestedSeekCount = 0
    /// `requestedSeekCount` when the current credits marker was reported.
    @ObservationIgnored var requestedSeekCountAtCreditsReached = 0
    /// The reached credits marker when it gets a Skip Credits chip instead of
    /// the poster: nothing plays after this item, or Up Next During Credits is
    /// off while Auto-Skip Credits would have advanced through the card.
    var creditsMarkerWithoutUpNextID: String?
    /// Ends the session for a skip that runs off the end of the item, so it
    /// does not depend on how each engine treats a seek to the very end.
    var skipToEndHandler: (@MainActor () -> Void)?
    var hasConfiguredAutomaticTrackSelection = false
    var hasAppliedAutomaticAudioSelection = false
    /// Retained across onAppear/configuration of this same player. Global
    /// defaults are startup policy; they must never undo a picker action.
    var userSelectedAudioTrack: AudioTrack?
    var hasAppliedAutomaticSubtitleSelection = false
    /// Sidecar subtitles mount a beat after the container's own tracks, so the
    /// one-shot automatic choice is re-evaluated exactly once after an external
    /// track appears — and never after the viewer has chosen for themselves.
    var hasReappliedAutomaticSubtitleSelectionForExternalTracks = false
    var hasUserSelectedSubtitleTrack = false
    /// Builds the token-bearing URL for a Plex sidecar subtitle stream. Set by
    /// `PlayerView` from the coordinator's `MediaService`; nil in previews, where
    /// external streams then simply stay out of the picker.
    @ObservationIgnored var externalSubtitleURLProvider: (@MainActor (MediaStream) -> URL?)?
    /// Asks the coordinator to restart this session on VLCKit so a Plex sidecar
    /// can be mounted. Fired when the viewer picks an external subtitle in an
    /// AVPlayer session, which cannot attach one to a live item.
    var externalSubtitleRestartHandler: (@MainActor (String) -> Void)?
    /// Plex subtitle stream id to select as soon as it is mounted: carried
    /// across the AVPlayer → VLCKit restart and set after a subtitle download.
    var pendingExternalSubtitleStreamID: String?
    /// External Plex streams already handed to the engine this session.
    @ObservationIgnored var attachedExternalSubtitleStreamIDs: Set<String> = []
    /// The part's sidecar subtitle streams paired with their resolved URLs.
    /// Cached because the track lists are rebuilt on every sync tick and
    /// building a stream URL is not free.
    @ObservationIgnored var externalSubtitleStreams: [(stream: MediaStream, url: URL)] = []
    /// Sidecars Plex overwrote in place this session (same stream id and URL),
    /// with how often. The count goes into the URL so the engine fetches the
    /// new file instead of reusing the slave it already mounted.
    @ObservationIgnored var externalSubtitleURLRevisions: [String: Int] = [:]
    /// URLs of the slaves those replacements superseded; their engine tracks
    /// are hidden from the picker.
    @ObservationIgnored var supersededExternalSubtitleURLs: Set<URL> = []
    /// One-shot guard for the undecodable-audio transcode fallback. Not reset
    /// by `configureAutomaticTrackSelection` so a re-presented player (e.g.
    /// returning from PiP) cannot restart the session a second time.
    var hasRequestedUndecodableAudioFallback = false
    /// Asks the coordinator to restart playback as a server transcode pinned
    /// to the given audio stream (nil = the part's default audio stream).
    /// Fired when the user picks a track the engine cannot decode locally, or
    /// when a file has no locally decodable audio at all — sound must come
    /// from the server transcoder instead of a dead local decoder.
    var transcodeAudioFallbackHandler: (@MainActor (AudioTrack?) -> Void)?
    /// AirPlay track pickers represent original Plex streams even though the
    /// AVPlayer HLS item contains only the server-rendered selection. Changes
    /// therefore rebuild the Plex stream instead of selecting an engine track.
    var usesServerTrackSelection = false
    /// A Dolby Atmos remux delivers the server-selected text subtitle as an
    /// HLS subtitle rendition the local engine still has to switch on.
    @ObservationIgnored var pendingServerSubtitleRenditionSelection = false
    /// Plex streams the viewer explicitly chose before an engine swap (Atmos
    /// remux → direct play). They replace the automatic picks once.
    @ObservationIgnored var explicitTrackSelection: ExplicitTrackSelection?
    var serverSelectedAudioStreamID: String?
    var serverSelectedSubtitleStreamID: String?
    var userTrackSelectionHandler: (@MainActor (StreamKind, String?) -> Void)?
    var plexTrackSelectionHandler: (@MainActor (String?, String?) -> Void)?
    var pendingPlaybackState: PlaybackState?
    var pendingPlaybackStateExpiration: Date?
    var playbackSnapshotHandler: (@MainActor (PlaybackState, TimeInterval, TimeInterval) -> Void)?
    /// Reports only the debounced mid-play buffering signal. PlaybackCoordinator
    /// combines it with startup/fallback into the single player loading state.
    var bufferingPresentationHandler: (@MainActor (Bool) -> Void)?
    var bufferingStartedAt: Date?
    var stalledPlaybackStartedAt: Date?
    var lastProgressAt = Date()
    var lastProgressPosition: TimeInterval = 0
    var stallRecoveryAttempts = 0
    var lastStallRecoveryAt: Date?
    @ObservationIgnored nonisolated(unsafe) var syncTimer: Timer?
    @ObservationIgnored nonisolated(unsafe) var controlsAutoHideTask: Task<Void, Never>?
    @ObservationIgnored var controlsAutoHideDeadline: Date?
    @ObservationIgnored var controlsInteractionHoldCount = 0
    @ObservationIgnored nonisolated(unsafe) var seekFeedbackTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) var autoSkipCountdownTask: Task<Void, Never>?
    /// Preferences store used to persist the per-orientation zoom-to-fill
    /// choice. Set from `configureAutomaticTrackSelection` on appear.
    @ObservationIgnored var userPreferences: UserPreferences?
    /// Current player orientation (nil until the first layout pass). Portrait
    /// and landscape each remember their own zoom-to-fill setting.
    @ObservationIgnored var isLandscapeVideoOrientation: Bool?

    init(
        engine: any PlaybackEngine,
        markers: [Marker] = [],
        liveTVContext: LivePlaybackContext? = nil
    ) {
        self.engine = engine
        self.engineView = engine.makePlayerView()
        self.lastPlayerViewGeneration = engine.playerViewGeneration
        self.markers = markers.sorted { $0.startTimeOffset < $1.startTimeOffset }
        self.liveTVContext = liveTVContext
        // No `startSync()` here: the player views build this model inside
        // `State(initialValue:)`, which SwiftUI evaluates on every re-init of
        // the view and then throws away. Each throwaway copy lived on with the
        // current view value, and a copy that syncs runs its own stall
        // recovery on the shared engine, so on a slow link two recoveries
        // fired back to back and the second reopened the item at 0:00. The
        // view that keeps the model starts it on appear.
    }

    deinit {
        syncTimer?.invalidate()
        controlsAutoHideTask?.cancel()
        seekFeedbackTask?.cancel()
        autoSkipCountdownTask?.cancel()
    }

    func cleanup() {
        syncTimer?.invalidate()
        controlsAutoHideTask?.cancel()
        seekFeedbackTask?.cancel()
        autoSkipCountdownTask?.cancel()
        syncTimer = nil
        controlsAutoHideTask = nil
        controlsAutoHideDeadline = nil
        controlsInteractionHoldCount = 0
        isControlsInteractionHeld = false
        seekFeedbackTask = nil
        autoSkipCountdownTask = nil
        showQualityPicker = false
        bufferingPresentationHandler?(false)
        bufferingStartedAt = nil
        stalledPlaybackStartedAt = nil
        endSpeedBoost()
        // Pause (not stop) so the coordinator can read final position
        // for timeline reporting before tearing down the engine. While a PiP
        // window is showing, the cover is dismissed but playback must keep
        // running in the floating window, so leave the engine alone.
        if !engine.isPictureInPictureActive {
            engine.pause()
        }
    }

    func configureAutomaticTrackSelection(
        preferences: UserPreferences,
        part: MediaPart?,
        mediaDetails: MediaDetails? = nil,
        usesServerTrackSelection: Bool = false,
        rendersServerSubtitleTrack: Bool = false,
        selectedAudioStreamID: String? = nil,
        selectedSubtitleStreamID: String? = nil,
        pendingExternalSubtitleStreamID: String? = nil,
        explicitTrackSelection: ExplicitTrackSelection? = nil,
        spentAutoSkipMarkerIDs: Set<String> = []
    ) {
        userPreferences = preferences
        // Apply the saved zoom-to-fill choice now that preferences are known.
        // Safe to call in any order relative to the first layout pass: it
        // no-ops until an orientation is also known.
        applyPersistedAspectFill()
        sourcePart = part
        self.usesServerTrackSelection = usesServerTrackSelection
        serverSelectedAudioStreamID = userSelectedAudioTrack.map { String($0.id) } ?? selectedAudioStreamID
        serverSelectedSubtitleStreamID = selectedSubtitleStreamID
        pendingServerSubtitleRenditionSelection = usesServerTrackSelection
            && rendersServerSubtitleTrack
            && selectedSubtitleStreamID != nil
        self.explicitTrackSelection = usesServerTrackSelection ? nil : explicitTrackSelection
        preferredAudioLanguage = Self.normalizedLanguageCode(preferences.defaultAudioLanguage)
        subtitlePolicy = SubtitleSelectionPolicy(preferences: preferences)
        subtitleFontSize = preferences.subtitleFontSize
        autoSkipIntroMode = preferences.autoSkipIntroMode
        isFirstEpisodeInSeason = mediaDetails?.type == .episode && mediaDetails?.index == 1
        self.spentAutoSkipMarkerIDs = spentAutoSkipMarkerIDs
        hasConfiguredAutomaticTrackSelection = true
        hasAppliedAutomaticAudioSelection = userSelectedAudioTrack != nil
        hasAppliedAutomaticSubtitleSelection = false
        hasReappliedAutomaticSubtitleSelectionForExternalTracks = false
        hasUserSelectedSubtitleTrack = false
        // A Plex sidecar picked before an engine swap (or downloaded mid-item)
        // is selected as soon as the new engine has mounted it.
        self.pendingExternalSubtitleStreamID = pendingExternalSubtitleStreamID
        attachedExternalSubtitleStreamIDs = []
        externalSubtitleURLRevisions = [:]
        supersededExternalSubtitleURLs = []
        rebuildExternalSubtitleStreamIndex()
        syncTrackLists()
        applyAutomaticTrackSelectionIfNeeded()
        updateAutoSkipState()
    }

    func startPlaybackIfNeeded(source: PlaybackSource) {
        guard !hasLoadedSource else { return }
        hasLoadedSource = true
        // Returning from a PiP window re-presents the player over the same live
        // engine; loading again would restart playback from the top. Only load
        // a fresh engine that has not begun playing yet.
        guard engine.state == .idle else { return }
        engine.load(source: source)
    }

    /// Puts the play bar where this session will be before the first sync: on
    /// the resume point for an engine that has not loaded yet (held until
    /// playback really is there), on the engine's position for a live one
    /// (returning from Picture in Picture).
    func primeTimeline(for source: PlaybackSource) {
        guard !source.isLiveStream else { return }
        expectedDuration = source.expectedDuration
        enginePosition = engine.currentTime
        if engine.state == .idle {
            let start = max(0, source.startPosition ?? 0)
            currentTime = start
            if start > 0 {
                positionHold.hold(start, origin: 0, now: Date())
            }
        } else {
            currentTime = enginePosition
            duration = engine.duration
        }
    }
}
