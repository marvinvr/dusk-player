import Foundation

/// Which items of a playlist its Download button queues, and what the button
/// shows. A playlist downloads as its separate movies, episodes and videos;
/// no record ties them to the playlist, so the button's state is read from the
/// items' own records.
enum PlaylistDownloadPlanner {
    struct Item: Equatable, Sendable {
        let id: MediaItemID
        let type: MediaKind
        let isClip: Bool
        /// Whether the item's server lets the user start a download.
        let canStartDownload: Bool
        /// The item's existing download record, if any.
        let status: DownloadStatus?

        var isDownloadableKind: Bool {
            isClip || type == .movie || type == .episode || type == .clip
        }
    }

    /// Items the button speaks for: playable kinds that can be downloaded or
    /// already have a record on the device.
    static func downloadable(_ items: [Item]) -> [Item] {
        deduplicated(items.filter { $0.isDownloadableKind && ($0.canStartDownload || $0.status != nil) })
    }

    /// Items a tap queues: new (or cancelled) items, plus paused and failed
    /// ones, which queueing resumes. Queued, running and finished downloads
    /// are skipped, as is anything the server will not let the user download.
    static func toQueue(_ items: [Item]) -> [Item] {
        deduplicated(items.filter { item in
            guard item.isDownloadableKind, item.canStartDownload else { return false }
            guard let status = item.status else { return true }
            return status == .cancelled || status.canResume
        })
    }

    /// A playlist may list the same item more than once.
    private static func deduplicated(_ items: [Item]) -> [Item] {
        var seen = Set<MediaItemID>()
        return items.filter { seen.insert($0.id).inserted }
    }
}

/// What the playlist Download button shows (`DownloadManager.playlistDownloadState`).
struct PlaylistDownloadState: Equatable, Sendable {
    /// False hides the button: nothing in the playlist can be downloaded.
    let hasDownloadableItems: Bool
    /// What a tap would queue; empty once everything is queued or saved.
    let itemsToQueue: [MediaItemID]
    /// Aggregate of the items' existing records.
    let status: DownloadStatus?
    let progress: Double
    let isDeleting: Bool
}
