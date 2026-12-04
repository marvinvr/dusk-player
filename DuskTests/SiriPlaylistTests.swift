import Foundation
import Testing
@testable import Dusk

@MainActor
@Suite("Siri playlists")
struct SiriPlaylistTests {
    private func playlist(_ key: String, _ title: String, server: String = "a") -> Playlist {
        Playlist(serverID: server, itemID: key, title: title)
    }

    private func entry(_ key: String, _ title: String, server: String = "a") -> SiriPlaylistEntry {
        SiriPlaylistEntry(id: MediaItemID(serverID: server, itemID: key), title: title, serverName: server)
    }

    private func merge(_ stored: [SiriPlaylistEntry], _ live: [String: [Playlist]]) -> [SiriPlaylistEntry] {
        SiriPlaylistCatalog.merge(stored: stored, live: live, serverName: { $0 })
    }

    // MARK: Picker

    @Test func storedPlaylistsAreOfferedBeforeAnyServerAnswers() {
        let stored = [entry("1", "Mix")]
        #expect(merge(stored, [:]) == stored)
    }

    @Test func anAnsweringServerReplacesOnlyItsOwnPlaylists() {
        let stored = [entry("1", "Deleted"), entry("2", "Old Name"), entry("3", "Elsewhere", server: "b")]
        let merged = merge(stored, ["a": [playlist("2", "New Name"), playlist("4", "Added")]])
        #expect(merged == [entry("4", "Added"), entry("3", "Elsewhere", server: "b"), entry("2", "New Name")])
        #expect(merge(stored, ["a": []]) == [entry("3", "Elsewhere", server: "b")])
    }

    @Test func searchPutsTheExactNameFirst() {
        let entries = [entry("1", "Kids Mix"), entry("2", "Mix"), entry("3", "Movies")]
        let found = SiriPlaylistCatalog.entries(entries, matching: " mix ")
        #expect(found.map(\.title) == ["Mix", "Kids Mix"])
    }

    // MARK: Queue

    private func entries(_ keys: ClosedRange<Int>) throws -> [PlaylistEntry] {
        // The first one is watched: the action starts there all the same.
        let json = keys.map { #"{"playlistItemID":\#($0),"ratingKey":"\#($0)","key":"/library/metadata/\#($0)","type":"movie","title":"\#($0)","viewCount":\#($0 == 1 ? 1 : 0)}"# }
        return try JSONDecoder().decode([PlexPlaylistEntryDTO].self, from: Data("[\(json.joined(separator: ","))]".utf8))
            .map { PlexUserContentMapper.playlistEntry($0, serverID: "a") }
    }

    @Test func playsEveryItemInOrderFromTheFirst() throws {
        let queue = try #require(PlaylistActions(media: MediaService())
            .queue(for: playlist("9", "Mix"), entries: entries(1...5), shuffled: false))
        #expect(queue.current?.itemID == "1")
        #expect(queue.items.map(\.itemID) == ["1", "2", "3", "4", "5"])
    }

    @Test func shufflePlaysEveryItemOnce() throws {
        let queue = try #require(PlaylistActions(media: MediaService())
            .queue(for: playlist("9", "Mix"), entries: entries(1...5), shuffled: true))
        #expect(queue.isShuffled)
        #expect(queue.position == 0)
        #expect(Set(queue.items.map(\.itemID)) == ["1", "2", "3", "4", "5"])
    }
}
