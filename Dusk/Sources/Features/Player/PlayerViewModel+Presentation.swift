import Foundation
import SwiftUI

extension PlayerViewModel {
    /// Fallback credits estimate tunables (see `estimatedCreditsMarker`). Sized
    /// so a ~22 min sitcom episode gets the poster ~50 s before the end and an
    /// hour-long drama ~2 min; earlier than that it lands mid-scene (customer
    /// feedback: ~2 min on a sitcom felt far too early).
    static let estimatedCreditsLeadFraction = 0.04
    static let estimatedCreditsMinLeadMs: Double = 45_000
    static let estimatedCreditsMaxLeadMs: Double = 120_000

    var displayPosition: TimeInterval {
        isScrubbing ? scrubPosition : currentTime
    }

    var isLiveTV: Bool {
        liveTVContext != nil
    }

    /// What the play bar spans. A live session shows the scheduled program the
    /// playhead sits in (mapped onto the engine clock) rather than the HLS
    /// window, whose bounds slide on every playlist reload — seeking stays
    /// clamped to what the session can actually reach, see
    /// `clampedSeekPosition`.
    var timelineRange: ClosedRange<TimeInterval> {
        if let liveTimeline {
            return liveTimeline.positionRange
        }
        if let seekableRange {
            return seekableRange
        }
        return 0...max(displayDuration, 0)
    }

    /// The duration the play bar spans and counts down: the engine's, or the
    /// server's until the engine has measured it (a slow load shows the resume
    /// point on a full-length bar instead of an empty one).
    var displayDuration: TimeInterval {
        duration > 0 ? duration : max(expectedDuration ?? 0, 0)
    }

    /// Fractions of the play bar the tuned session can still be rewound into,
    /// ending at the live edge. Nil until a live session is under way.
    var liveReachableTrackRange: ClosedRange<Double>? {
        guard let liveTimeline, let seekableRange else { return nil }
        let start = timelineProgress(for: seekableRange.lowerBound)
        let end = timelineProgress(for: liveTimeline.livePosition)
        guard end > start else { return nil }
        return start...end
    }

    var timelineProgress: Double {
        timelineProgress(for: displayPosition)
    }

    func timelineProgress(for position: TimeInterval) -> Double {
        let range = timelineRange
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((position - range.lowerBound) / span, 0), 1)
    }

    func timelinePosition(for progress: Double) -> TimeInterval {
        let range = timelineRange
        return range.lowerBound + (range.upperBound - range.lowerBound) * min(max(progress, 0), 1)
    }

    /// True while the viewer is watching the live edge. Measured against the
    /// projected live edge (see `LiveEdgeClock`) rather than the HLS seekable
    /// bound, which steps by a segment at a time and used to flip this — and
    /// the readout below — back and forth several times a minute.
    var isAtLiveEdge: Bool {
        // A live session that has not produced a snapshot yet is still starting
        // up, and playback always starts at the edge — reading it as "behind"
        // would offer a Go Live jump with nowhere to jump to.
        guard let liveTimeline else { return isLiveTV }
        return liveTimeline.isAtLiveEdge(atPosition: displayPosition)
    }

    var formattedLiveOffset: String {
        guard let liveTimeline else { return "LIVE" }
        let behind = liveTimeline.secondsBehindLive(atPosition: displayPosition)
        guard behind >= LiveTimelineSnapshot.liveEdgeTolerance else { return "LIVE" }

        let secondsBehind = Int(behind.rounded())
        let hours = secondsBehind / 3600
        let minutes = (secondsBehind % 3600) / 60
        let seconds = secondsBehind % 60
        return hours > 0
            ? String(format: "−%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "−%d:%02d", minutes, seconds)
    }

    /// The marker at the current position that gets a skip chip. Always the
    /// intro. Credits only when the Up Next poster does not cover them: an
    /// earlier credits marker (a post-credits scene follows it), or the last one
    /// when nothing comes next (a film, a show's last episode, a queue's end)
    /// or the card is off and Auto-Skip Credits needs the chip's countdown.
    var activeSkipMarker: Marker? {
        let positionMs = Int(displayPosition * 1000)
        let upNextCreditsMarkerID = upNextCreditsMarker?.id
        return markers.first { marker in
            let hasChip = marker.isIntro || (marker.isCredits && (
                marker.id != upNextCreditsMarkerID || marker.id == creditsMarkerWithoutUpNextID
            ))
            return hasChip &&
                marker.skipButtonTitle != nil &&
                marker.contains(positionMs: positionMs) &&
                marker.id != countdownDismissedMarkerID
        }
    }

    /// The credits marker the episode actually ends on. Plex can ship several
    /// (sorted by start): an earlier one must not advance past what follows it.
    private var upNextCreditsMarker: Marker? {
        markers.last(where: { $0.isCredits })
    }

    /// The structural landmarks Dusk actually has for an item. Plex exposes no
    /// chapter list through the endpoints this app uses, so intro and credits
    /// markers are it: they drive the Chapters tab, which stays hidden when this
    /// is empty.
    var chapterMarkers: [Marker] {
        markers.filter { $0.isIntro || $0.isCredits }
    }

    /// The credits marker once its start has been reached. Unlike
    /// `activeSkipMarker` it stays non-nil past the marker's end (through the
    /// rest of the episode), and only clears if the user seeks back before the
    /// credits start — matching the Up Next poster's "appears at the credits and
    /// stays until the episode ends" lifetime. Based on actual playback time so
    /// scrubbing previews don't flicker it.
    var reachedCreditsMarker: Marker? {
        guard duration > 0 else { return nil }
        let positionMs = Int(currentTime * 1000)

        // Prefer Plex's own credits marker whenever it exists.
        if let credits = upNextCreditsMarker {
            return positionMs >= credits.startTimeOffset ? credits : nil
        }

        // Plex shipped no credits marker for this item. Fall back to an estimated
        // one so the Up Next poster still appears in the home stretch — flagged
        // `isEstimated` so it can never auto-skip or auto-advance.
        guard let estimated = estimatedCreditsMarker,
              positionMs >= estimated.startTimeOffset else { return nil }
        return estimated
    }

    /// Past the start of Plex's own credits marker. The estimated fallback
    /// does not count: it is a guess, and this decides whether skipping to
    /// another episode marks the current one watched.
    var isPastCreditsMarker: Bool {
        guard let reachedCreditsMarker else { return false }
        return !reachedCreditsMarker.isEstimated
    }

    /// Synthesized credits marker for items Plex has no marker for. Spans
    /// `duration − clamp(4% of duration, 45 s, 2 min)` to the end. Never added
    /// to `markers`, so it can't surface a "Skip" button (which only intros do).
    var estimatedCreditsMarker: Marker? {
        guard duration > 0 else { return nil }
        let durationMs = duration * 1000
        let leadMs = min(
            max(durationMs * Self.estimatedCreditsLeadFraction, Self.estimatedCreditsMinLeadMs),
            Self.estimatedCreditsMaxLeadMs
        )
        let startMs = Int((durationMs - leadMs).rounded())
        return Marker(
            id: Marker.estimatedCreditsID,
            type: "credits",
            startTimeOffset: startMs,
            endTimeOffset: Int(durationMs.rounded()),
            isEstimated: true
        )
    }

    /// True until playback has genuinely started: covers the load itself and
    /// the VLCKit audio warmup, which masks the whole bring-up (including
    /// the pause→resume audio cure) as `.loading`. The player controls hide
    /// the center play/pause button while this holds, so the button never
    /// appears in a state it would immediately flip out of.
    var isAwaitingPlaybackStart: Bool {
        (state == .idle || state == .loading) && playbackError == nil
    }

    var selectedAudioTrack: AudioTrack? {
        audioTracks.first { $0.id == selectedAudioTrackID }
    }

    var selectedSubtitleTrack: SubtitleTrack? {
        subtitleTracks.first { $0.id == selectedSubtitleTrackID }
    }

    var formattedTime: String {
        formatTime(displayPosition)
    }

    var formattedDuration: String {
        formatTime(displayDuration)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
