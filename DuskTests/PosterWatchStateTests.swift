import Foundation
import Testing
@testable import Dusk

/// What a poster card in a hub row or grid shows from the item's own Plex
/// watch state: the progress bar from `resumeOffsetMs`, the checkmark from
/// `playCount` (or every episode watched for shows and seasons).
@Suite("Poster watch state")
struct PosterWatchStateTests {
    private func item(_ fields: [String: Any]) throws -> MediaItem {
        var json: [String: Any] = ["ratingKey": "1", "key": "/library/metadata/1", "title": "Item"]
        json.merge(fields) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = "server"
        return try decoder.decode(MediaItem.self, from: data)
    }

    @Test("A partly watched clip gets a bar and no checkmark")
    func partlyWatchedClip() throws {
        let clip = try item(["type": "movie", "subtype": "clip", "duration": 600_000, "viewOffset": 150_000])
        #expect(clip.posterProgress == 0.25)
        #expect(!clip.posterIsWatched)
    }

    @Test("Watched movies, episodes and clips get the checkmark")
    func watchedLeaves() throws {
        for type in ["movie", "episode", "clip"] {
            let watched = try item(["type": type, "duration": 600_000, "viewCount": 1])
            #expect(watched.posterIsWatched, "\(type)")
            #expect(watched.posterProgress == nil, "\(type)")
        }
        #expect(!(try item(["type": "movie", "duration": 600_000])).posterIsWatched)
    }

    @Test("Shows and seasons only when every episode is watched")
    func showsAndSeasons() throws {
        #expect(try item(["type": "show", "leafCount": 6, "viewedLeafCount": 6]).posterIsWatched)
        #expect(!(try item(["type": "season", "leafCount": 6, "viewedLeafCount": 2])).posterIsWatched)
        #expect(!(try item(["type": "show", "leafCount": 0, "viewedLeafCount": 0])).posterIsWatched)
        #expect(!(try item(["type": "collection", "viewCount": 3])).posterIsWatched)
    }

    @Test("isWatched uses leaf counts for shows and seasons, viewCount for episodes (#88)")
    func isWatchedByType() throws {
        for type in ["show", "season"] {
            // A container's playCount is a play count: one episode played is not "watched".
            #expect(!(try item(["type": type, "viewCount": 1, "leafCount": 10, "viewedLeafCount": 1])).isWatched, "\(type)")
            #expect(try item(["type": type, "viewCount": 10, "leafCount": 10, "viewedLeafCount": 10]).isWatched, "\(type)")
            #expect(!(try item(["type": type, "viewCount": 2])).isWatched, "\(type)")
            #expect(!(try item(["type": type, "leafCount": 0, "viewedLeafCount": 0])).isWatched, "\(type)")
        }
        #expect(try item(["type": "episode", "viewCount": 1]).isWatched)
        #expect(!(try item(["type": "episode", "viewOffset": 60_000])).isWatched)
        #expect(!(try item(["type": "episode", "leafCount": 1, "viewedLeafCount": 1])).isWatched)
        #expect(try item(["type": "movie", "viewCount": 3]).isWatched)
    }

    @Test("Badge: full, partial or none, by type")
    func badgeRule() throws {
        for type in ["show", "season"] {
            let full = try item(["type": type, "leafCount": 10, "viewedLeafCount": 10])
            #expect(full.posterWatchBadge == .watched, "\(type)")
            let partial = try item(["type": type, "viewCount": 3, "leafCount": 10, "viewedLeafCount": 3])
            #expect(partial.posterWatchBadge == .partlyWatched(episodes: 3, of: 10), "\(type)")
            #expect(try item(["type": type, "leafCount": 10, "viewedLeafCount": 0]).posterWatchBadge == nil, "\(type)")
            // No counts from the server: nothing to claim.
            #expect(try item(["type": type, "viewCount": 3]).posterWatchBadge == nil, "\(type)")
            #expect(try item(["type": type, "leafCount": 10]).posterWatchBadge == nil, "\(type)")
            #expect(try item(["type": type, "leafCount": 0, "viewedLeafCount": 0]).posterWatchBadge == nil, "\(type)")
        }
        #expect(try item(["type": "movie", "viewCount": 1]).posterWatchBadge == .watched)
        #expect(try item(["type": "episode", "duration": 600_000, "viewOffset": 150_000]).posterWatchBadge == nil)
        #expect(try item(["type": "collection", "viewCount": 3]).posterWatchBadge == nil)
    }

    @Test("Badge share, arc length and label")
    func badgeShare() throws {
        let partial = try #require(PosterWatchBadge(watchedEpisodes: 3, totalEpisodes: 10))
        #expect(partial.share == 0.3)
        #expect(partial.accessibilityLabel == "3 of 10 episodes watched")
        // More watched than counted still reads as watched.
        let full = try #require(PosterWatchBadge(watchedEpisodes: 11, totalEpisodes: 10))
        #expect(full == .watched)
        #expect(full.share == nil)
        #expect(full.accessibilityLabel == "Watched")

        #expect(WatchedBadge.arcLength(share: 0.3) == 0.3)
        // The first of many episodes shows, and the last one missing leaves a gap.
        #expect(WatchedBadge.arcLength(share: 1.0 / 200) == 0.05)
        #expect(WatchedBadge.arcLength(share: 199.0 / 200) == 0.93)
    }

    @Test("One more watched episode makes a different item")
    func equalityFollowsCounts() throws {
        let before = try item(["type": "show", "leafCount": 10, "viewedLeafCount": 3])
        let after = try item(["type": "show", "leafCount": 10, "viewedLeafCount": 4])
        #expect(before != after)
        #expect(before == (try item(["type": "show", "leafCount": 10, "viewedLeafCount": 3])))
    }
}

/// Continue Watching hero and compact-row menus (`HomeItemContextMenu`).
@Suite("Continue Watching context menu")
@MainActor
struct ContinueWatchingMenuTests {
    private func item(_ fields: [String: Any]) throws -> MediaItem {
        var json: [String: Any] = ["ratingKey": "1", "key": "/library/metadata/1", "title": "Item"]
        json.merge(fields) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = "server"
        return try decoder.decode(MediaItem.self, from: data)
    }

    private func menuTitles(for item: MediaItem) -> [String] {
        HomeItemContextMenu(
            item: item,
            detailsLabel: "Movie Details",
            onMarkWatched: {},
            onMarkUnwatched: {},
            onSelectRoute: { _ in },
            onRemoveFromContinueWatching: {}
        )
        .actions(playlistPresenter: nil, playback: PlaybackCoordinator(media: MediaService()))
        .map(\.title)
    }

    @Test("A rewatch in progress offers Mark Watched beside Mark Unwatched")
    func rewatchInProgress() throws {
        let movie = try item([
            "type": "movie",
            "duration": 8_520_000,
            "viewCount": 1,
            "viewOffset": 4_260_000,
        ])
        #expect(!movie.canMarkWatchedFromContextMenu)
        #expect(movie.canMarkWatchedFromContinueWatchingMenu)
        #expect(movie.canMarkUnwatchedFromContextMenu)

        let titles = menuTitles(for: movie)
        #expect(titles.first == "Play from Start")
        #expect(titles.dropFirst().first == "Mark Watched")
        #expect(titles.contains("Mark Unwatched"))
        #expect(titles.contains("Remove from Continue Watching"))

        let episode = try item([
            "type": "episode",
            "duration": 2_400_000,
            "viewCount": 2,
            "viewOffset": 600_000,
        ])
        #expect(menuTitles(for: episode).contains("Mark Watched"))
    }

    @Test("A first viewing and an unwatched next episode already offer Mark Watched")
    func firstViewingAndNextUp() throws {
        let inProgress = try item(["type": "movie", "duration": 6_000_000, "viewOffset": 1_000_000])
        #expect(inProgress.canMarkWatchedFromContextMenu)
        #expect(menuTitles(for: inProgress).contains("Mark Watched"))

        #expect(menuTitles(for: inProgress).first == "Play from Start")

        let nextUp = try item(["type": "episode", "duration": 2_400_000])
        #expect(!menuTitles(for: nextUp).contains("Play from Start"))
        #expect(nextUp.canMarkWatchedFromContinueWatchingMenu)
        #expect(menuTitles(for: nextUp).contains("Mark Watched"))
        #expect(!menuTitles(for: nextUp).contains("Mark Unwatched"))
    }

    @Test("A fully watched item with no progress stays off the poster rule")
    func fullyWatched() throws {
        let watched = try item(["type": "movie", "duration": 6_000_000, "viewCount": 1])
        #expect(!watched.canMarkWatchedFromContextMenu)
        #expect(!watched.canMarkWatchedFromContinueWatchingMenu)
        #expect(!menuTitles(for: watched).contains("Mark Watched"))
        #expect(!menuTitles(for: watched).contains("Play from Start"))
        #expect(menuTitles(for: watched).contains("Mark Unwatched"))
    }
}
