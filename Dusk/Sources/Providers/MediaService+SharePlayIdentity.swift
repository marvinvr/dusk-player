import Foundation

extension MediaService {
    /// The coordinated-playback item identifier of a SharePlay activity
    /// (docs/jellyfin/04-architecture.md §12.7): every participant's engine
    /// is configured with it, and AVFoundation only syncs participants whose
    /// identifiers match. Plex items keep the `plex://` form older builds
    /// send; other providers' items use `dusk://<server>/<item>`.
    ///
    /// Each participant resolves the provider from its own registry. The
    /// server is one it has connected by then (`prepareForSharePlay` plays it
    /// first), so both sides agree.
    func sharePlayItemIdentifier(for activity: DuskWatchTogetherActivity) -> String {
        switch providers.kind(for: activity.serverIdentifier, registry: serverRegistry) {
        case .plex:
            activity.playbackItemIdentifier
        case .jellyfin:
            "dusk://\(activity.serverIdentifier)/\(activity.itemID)"
        }
    }
}
