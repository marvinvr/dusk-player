import Foundation

/// One playlist the Shortcuts picker offers.
struct SiriPlaylistEntry: Codable, Hashable, Sendable {
    let id: PlexItemID
    let title: String
    let serverName: String?
}

/// The playlists last seen on each server. Shortcuts asks for them while Dusk
/// is in the background, where a fresh launch connects no server, so they are
/// kept in UserDefaults. Cleared on sign-out and Plex Home switches, like
/// `SiriTitleCatalog`.
@MainActor
enum SiriPlaylistCatalog {
    private static let defaultsKey = "siriPlaylistCatalog"

    /// Brings the stored list up to date with what `PlaylistStore` holds.
    @discardableResult
    static func sync(with plexService: PlexService) -> [SiriPlaylistEntry] {
        let stored = UserDefaults.standard.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode([SiriPlaylistEntry].self, from: $0) } ?? []
        let entries = merge(
            stored: stored,
            live: plexService.playlists.playlistsByServer,
            serverName: plexService.pool.displayName(for:)
        )
        if entries != stored, let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        return entries
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// A server that has answered replaces its stored playlists; one that has
    /// not keeps them.
    static func merge(
        stored: [SiriPlaylistEntry],
        live: [String: [PlexPlaylist]],
        serverName: (String) -> String
    ) -> [SiriPlaylistEntry] {
        let kept = stored.filter { entry in
            entry.id.serverID.map { live[$0] == nil } ?? false
        }
        let current = live.flatMap { serverID, playlists in
            playlists.map { SiriPlaylistEntry(id: $0.id, title: $0.title, serverName: serverName(serverID)) }
        }
        return (kept + current).sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.id.storageKey < rhs.id.storageKey : order == .orderedAscending
        }
    }

    /// Playlists whose name contains `text`; one named exactly that comes first.
    static func entries(_ entries: [SiriPlaylistEntry], matching text: String) -> [SiriPlaylistEntry] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = entries.filter { $0.title.localizedStandardContains(text) }
        let isExact = { (entry: SiriPlaylistEntry) in
            entry.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return matches.filter(isExact) + matches.filter { !isExact($0) }
    }
}
