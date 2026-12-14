import Foundation
import Testing
@testable import Dusk

@Suite("Playlist download: which items a tap queues")
struct PlaylistDownloadPlannerTests {
    private func item(
        _ key: String,
        server: String = "srv",
        type: MediaKind = .movie,
        isClip: Bool = false,
        canDownload: Bool = true,
        status: DownloadStatus? = nil
    ) -> PlaylistDownloadPlanner.Item {
        .init(
            id: MediaItemID(serverID: server, itemID: key),
            type: type,
            isClip: isClip,
            canStartDownload: canDownload,
            status: status
        )
    }

    @Test func queuesMoviesEpisodesAndClips() {
        let items = [
            item("m"),
            item("e", type: .episode),
            item("c", isClip: true),
            item("t", type: .track),
            item("s", type: .show),
        ]
        #expect(PlaylistDownloadPlanner.toQueue(items).map(\.id.itemID) == ["m", "e", "c"])
    }

    @Test func skipsWhatIsAlreadyQueuedOrSaved() {
        let items = [
            item("done", status: .completed),
            item("queued", status: .queued),
            item("preparing", status: .preparing),
            item("running", status: .downloading),
            item("new"),
        ]
        #expect(PlaylistDownloadPlanner.toQueue(items).map(\.id.itemID) == ["new"])
    }

    @Test func requeuesCancelledAndResumesPausedOrFailed() {
        let items = [
            item("cancelled", status: .cancelled),
            item("paused", status: .paused),
            item("failed", status: .failed),
        ]
        #expect(PlaylistDownloadPlanner.toQueue(items).map(\.id.itemID) == ["cancelled", "paused", "failed"])
    }

    @Test func skipsServersThatRefuseDownloads() {
        let items = [item("a", server: "locked", canDownload: false), item("b")]
        #expect(PlaylistDownloadPlanner.toQueue(items).map(\.id.itemID) == ["b"])
    }

    @Test func repeatedEntriesQueueOnce() {
        let items = [item("a"), item("b"), item("a")]
        #expect(PlaylistDownloadPlanner.toQueue(items).map(\.id.itemID) == ["a", "b"])
    }

    @Test func sameKeyOnAnotherServerIsAnotherItem() {
        let items = [item("a", server: "one"), item("a", server: "two")]
        #expect(PlaylistDownloadPlanner.toQueue(items).count == 2)
    }

    @Test func buttonShowsForSavedItemsEvenWhenTheServerNowRefuses() {
        let saved = [item("a", canDownload: false, status: .completed)]
        #expect(PlaylistDownloadPlanner.downloadable(saved).count == 1)
        #expect(PlaylistDownloadPlanner.toQueue(saved).isEmpty)

        let nothing = [item("a", canDownload: false), item("t", type: .track)]
        #expect(PlaylistDownloadPlanner.downloadable(nothing).isEmpty)
    }
}
