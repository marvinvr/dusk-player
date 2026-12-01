import Foundation
import Testing
@testable import Dusk

/// A type tab (TV Shows, Movies) merges the rows of every library of that type
/// (`HubMerge.Mode.libraryType`). A row Plex names after its library
/// ("Recently Added in Anime TV") must stay that library's own row (#89);
/// rows that read the same in every library still merge.
@Suite("Type tab hub merge")
struct LibraryTypeHubMergeTests {
    private func row(
        _ title: String,
        identifier: String,
        section: Int,
        server: String = "a",
        type: String = "episode",
        items: [String]
    ) throws -> HomeRow {
        let metadata: [[String: Any]] = items.map { id in
            ["ratingKey": id, "key": "/library/metadata/\(id)", "title": id,
             "type": type == "movie" ? "movie" : "episode", "guid": "plex://\(type)/\(id)",
             "librarySectionID": section]
        }
        // `/hubs/sections/{id}` puts the library only on the container, so the
        // rows carry no `librarySectionTitle` (plex-demo, 2026-12).
        let data = try JSONSerialization.data(withJSONObject: [
            "title": title,
            "type": type,
            "hubIdentifier": "\(identifier).\(section)",
            "key": "/hubs/sections/\(section)/\(identifier)",
            "size": items.count,
            "Metadata": metadata,
        ] as [String: Any])
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = server
        return try decoder.decode(HomeRow.self, from: data)
    }

    private func ids(_ row: HomeRow) -> [String] {
        row.items.map(\.itemID)
    }

    @Test("Rows named after their library stay per library, next to each other in library order")
    func libraryNamedRowsStayApart() throws {
        let anime = [
            try row("Recently Added in Anime TV", identifier: "tv.recentlyadded", section: 1, type: "mixed", items: ["a1", "a2"]),
            try row("Recently Released Episodes in Anime TV", identifier: "tv.recentlyaired", section: 1, items: ["a3"]),
            try row("Top Rated TV", identifier: "tv.toprated", section: 1, type: "show", items: ["a4"]),
        ]
        let shows = [
            try row("Recently Added in TV Shows", identifier: "tv.recentlyadded", section: 2, type: "mixed", items: ["s1"]),
            try row("Recently Released Episodes in TV Shows", identifier: "tv.recentlyaired", section: 2, items: ["s2"]),
            try row("Top Rated TV", identifier: "tv.toprated", section: 2, type: "show", items: ["s3"]),
        ]
        let hdr = [
            try row("Recently Added in TV Shows (HDR)", identifier: "tv.recentlyadded", section: 3, type: "mixed", items: ["h1"]),
        ]

        let merged = HubMerge.merge([anime, shows, hdr], mode: .libraryType).hubs

        #expect(merged.map(\.title) == [
            "Recently Added in Anime TV",
            "Recently Added in TV Shows",
            "Recently Added in TV Shows (HDR)",
            "Recently Released Episodes in Anime TV",
            "Recently Released Episodes in TV Shows",
            "Top Rated TV",
        ])
        #expect(merged.map(ids) == [["a1", "a2"], ["s1"], ["h1"], ["a3"], ["s2"], ["a4", "s3"]])
        #expect(merged[0].sources.map(\.hubIdentifier) == ["tv.recentlyadded.1"])
        #expect(merged[1].sources.map(\.hubIdentifier) == ["tv.recentlyadded.2"])
        #expect(merged[5].sources.count == 2)
        #expect(Set(merged.map(\.id)).count == merged.count)
    }

    @Test("A library called Movies does not split rows every library titles the same")
    func genericRowsStillMerge() throws {
        let movies = [
            try row("Recently Added in Movies", identifier: "movie.recentlyadded", section: 1, type: "movie", items: ["m1"]),
            try row("Recently Released Movies", identifier: "movie.recentlyreleased", section: 1, type: "movie", items: ["m2"]),
        ]
        let real = [
            try row("Recently Added in Real Movies", identifier: "movie.recentlyadded", section: 19, type: "movie", items: ["r1"]),
            try row("Recently Released Movies", identifier: "movie.recentlyreleased", section: 19, type: "movie", items: ["r2"]),
        ]

        let merged = HubMerge.merge([movies, real], mode: .libraryType).hubs

        #expect(merged.map(\.title) == [
            "Recently Added in Movies",
            "Recently Added in Real Movies",
            "Recently Released Movies",
        ])
        #expect(merged.map(ids) == [["m1"], ["r1"], ["m2", "r2"]])
    }

    @Test("Same-named libraries on two servers still share their row")
    func sameLibraryAcrossServersMerges() throws {
        let a = [try row("Recently Added in Anime TV", identifier: "tv.recentlyadded", section: 1, server: "a", type: "mixed", items: ["a1"])]
        let b = [try row("Recently Added in Anime TV", identifier: "tv.recentlyadded", section: 7, server: "b", type: "mixed", items: ["b1"])]

        let merged = HubMerge.merge([a, b], mode: .libraryType).hubs

        #expect(merged.count == 1)
        #expect(merged[0].sources.map(\.serverID) == ["a", "b"])
    }

    @Test("Jellyfin's per-library Recently Added rows stay per library too")
    func jellyfinRowsStayApart() throws {
        let items = try row("x", identifier: "tv.recentlyadded", section: 1, items: ["j1", "j2"]).items
        func jellyfin(_ row: JellyfinHomeRowSpec.Row, library: String, title: String, item: MediaItem) -> HomeRow {
            JellyfinHomeRowSpec(row: row, libraryKind: .show, libraryID: library)
                .homeRow(items: [item], libraryTitle: title, more: false, serverID: "jf")
        }
        let anime = [
            jellyfin(.recentlyAdded, library: "lib-a", title: "Anime TV", item: items[0]),
            jellyfin(.topRated, library: "lib-a", title: "Anime TV", item: items[0]),
        ]
        let shows = [
            jellyfin(.recentlyAdded, library: "lib-b", title: "TV Shows", item: items[1]),
            jellyfin(.topRated, library: "lib-b", title: "TV Shows", item: items[1]),
        ]

        let merged = HubMerge.merge([anime, shows], mode: .libraryType).hubs

        #expect(merged.map(\.title) == ["Recently Added in Anime TV", "Recently Added in TV Shows", "Top Rated TV"])
        #expect(merged.map { $0.items.count } == [1, 1, 2])
    }

    @Test("Home still merges by library, not by title")
    func homeModeUnchanged() throws {
        let a = [try row("Recently Added in Anime TV", identifier: "tv.recentlyadded", section: 1, server: "a", type: "mixed", items: ["a1"])]
        let b = [try row("Recently Added in TV Shows", identifier: "tv.recentlyadded", section: 2, server: "a", type: "mixed", items: ["s1"])]

        let merged = HubMerge.merge([a + b]).hubs

        #expect(merged.map(\.title) == ["Recently Added in Anime TV", "Recently Added in TV Shows"])
    }
}
