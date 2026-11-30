import Foundation

/// What a provider's HLS output needs from Dusk (docs/jellyfin/04-architecture.md
/// §12.3). `RemuxHLSLoader` runs its init-segment patches and variant filter
/// only when these ask for them.
struct PlaybackTraits: Sendable, Hashable {
    /// Plex: the 13-byte `dec3` box loses the Atmos signalling.
    let remuxNeedsAtmosSignalingPatch: Bool
    /// Plex: the remux carries no `dvcC`/`dvvC` boxes.
    let remuxNeedsDolbyVisionBoxes: Bool
    /// Jellyfin: the master playlist also lists a tone-mapped variant.
    let remuxNeedsVariantFilter: Bool
    /// Jellyfin marks an item played from the stopped report.
    let serverAppliesWatchedThreshold: Bool
    /// Jellyfin remembers the reported tracks as the item's choice.
    let persistsTrackChoiceFromReports: Bool
    /// Jellyfin: one ffmpeg job per transcode path, started at whichever
    /// segment is asked for. The init segment starts it at 0, and a request
    /// for an earlier or a far segment, or from another User-Agent (part of
    /// the path), kills and restarts it. Remux requests then share the
    /// player's User-Agent and a resumed start primes its first segment
    /// (`HLSStartOffset`).
    var remuxTranscodeFollowsSegmentRequests = false
}
