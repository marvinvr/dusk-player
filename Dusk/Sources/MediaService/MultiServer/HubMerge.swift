import Foundation

/// Merged hub rows plus the alternates found while merging them.
struct MergedPlexHubs: Sendable {
    let hubs: [HomeRow]
    let alternates: [ContentKey: [MediaItemID]]

    static let empty = MergedPlexHubs(hubs: [], alternates: [:])
}

/// Collapses "Recently Added Movies" on three servers into one row.
///
/// The hard part is deciding that two rows *are* the same row. Plex names a
/// per-library hub `"<type>.<name>.<sectionID>"`, and the section id is a
/// per-server counter, so the mapper strips the suffix into `HomeRow.mergeKey`
/// (`PlexHubMapper`) — but that also makes every movie library on one server
/// look like the same row, which is why the library itself is part of the key
/// and why two rows from the same server never merge in `.home` mode.
/// Everything else (row order, which library a row belongs to) is left to
/// `HomeHubArrangement`, which runs on the merged rows.
enum HubMerge {
    /// What "the same row" means for this merge.
    enum Mode {
        /// `GET /hubs`, one list per server. A row only merges with the *same
        /// library on another server* — same row kind, same library type, same
        /// library title — and never with another row of the same server, which
        /// would silently drop a whole library's rows off Home.
        case home
        /// `GET /hubs/sections/{id}`, one list per library. A type tab exists to
        /// show every library of that type as one screen, so rows of the same
        /// kind *and title* merge across libraries whether or not they share a
        /// server. The title is part of it because Plex names some rows after
        /// their library ("Recently Added in Anime TV"): such a row stays its
        /// library's own, next to its siblings from the other libraries in
        /// library order (#89). "Recently Released Movies" reads the same in
        /// every library and still merges.
        case libraryType
    }

    /// - Parameter lists: one entry per connected server (`.home`) or per
    ///   library (`.libraryType`), in priority order.
    static func merge(_ lists: [[HomeRow]], mode: Mode = .home) -> MergedPlexHubs {
        var groups: [[HomeRow]] = []
        var identities: [String] = []
        var kinds: [String] = []
        var groupsByKey: [String: [Int]] = [:]
        let typeWide = mode == .home ? typeWideRecentlyAddedKeys(in: lists) : [:]
        var foldedGroups = Set<Int>()

        for list in lists {
            for hub in list {
                let folded = foldedKey(for: hub, typeWide: typeWide)
                let kind = folded ?? mergeKey(for: hub, mode: mode)
                let key = folded == nil && mode == .libraryType
                    ? "\(kind)|title:\(normalized(hub.title))"
                    : kind
                let existing = groupsByKey[key] ?? []
                if let index = existing.first(where: { folded != nil || canMerge(hub, into: groups[$0], mode: mode) }) {
                    groups[index].append(hub)
                    if folded != nil { foldedGroups.insert(index) }
                    continue
                }
                if folded != nil { foldedGroups.insert(groups.count) }
                groups.append([hub])
                // Rows that could not join an existing group of the same key are
                // still separate rows, so their identity has to differ too.
                identities.append(existing.isEmpty ? key : "\(key)#\(existing.count)")
                kinds.append(kind)
                groupsByKey[key] = existing + [groups.count - 1]
            }
        }

        var merged: [HomeRow] = []
        var alternates: [ContentKey: [MediaItemID]] = [:]

        for index in rowOrder(kinds: kinds, mode: mode) {
            let group = groups[index]
            // A folded group is the type-wide row with other providers'
            // library rows in it: it keeps the type-wide row's title and place.
            let typeWideRow = foldedGroups.contains(index) ? group.first(where: isTypeWideRecentlyAdded) : nil
            guard let representative = typeWideRow ?? group.first else { continue }
            let mergedItems = MediaItemMerge.hubItems(group.map(\.items), for: representative)
            alternates = MediaItemMerge.combine(alternates, mergedItems.alternates)
            merged.append(
                representative.merged(
                    items: mergedItems.items,
                    sources: group.flatMap(\.sources),
                    identity: identities[index]
                )
            )
        }

        return MergedPlexHubs(hubs: merged, alternates: alternates)
    }

    /// Group indices in the order the rows show. Home keeps first-seen order
    /// (`HomeHubArrangement` places rows afterwards); a type tab puts rows of
    /// the same kind that stayed apart by title — each library's "Recently
    /// Added in …" — together where the first of them is, in library order.
    private static func rowOrder(kinds: [String], mode: Mode) -> [Int] {
        guard mode == .libraryType else { return Array(kinds.indices) }
        var order: [String] = []
        var indicesByKind: [String: [Int]] = [:]
        for (index, kind) in kinds.enumerated() {
            if indicesByKind[kind] == nil { order.append(kind) }
            indicesByKind[kind, default: []].append(index)
        }
        return order.flatMap { indicesByKind[$0] ?? [] }
    }

    // MARK: - Type-wide Recently Added (mixed providers)

    /// A Plex user a server is shared with gets one Recently Added row per
    /// library type ("Recently Added Movies"), while a provider without native
    /// ids (Jellyfin) sends one row per library. With both in the pool, the
    /// same film would sit in two rows. Such a provider's library rows fold
    /// into another server's type-wide row of the same type (04 §11, J-13).
    /// Rows of servers with native ids never fold, so a Plex-only pool merges
    /// exactly as before.
    private static func typeWideRecentlyAddedKeys(in lists: [[HomeRow]]) -> [LibraryKind: (key: String, serverID: String?)] {
        var keys: [LibraryKind: (key: String, serverID: String?)] = [:]
        guard !ContentIdentityRegistry.serversWithoutNativeIDs.isEmpty else { return keys }
        for hub in lists.joined() where hub.kind == .recentlyAdded {
            guard let kind = typeWideKind(of: hub), keys[kind] == nil else { continue }
            keys[kind] = (mergeKey(for: hub, mode: .home), hub.serverID)
        }
        return keys
    }

    /// The library kind a type-wide Recently Added row covers: the kind its
    /// scope names, or for a row Plex sends as `mixed` ("Recently Added TV",
    /// global) its type's.
    private static func typeWideKind(of hub: HomeRow) -> LibraryKind? {
        switch hub.libraryScope {
        case let .unresolved(kind): kind
        case .global: libraryKind(ofRowType: hub.type)
        case .section: nil
        }
    }

    private static func foldedKey(
        for hub: HomeRow,
        typeWide: [LibraryKind: (key: String, serverID: String?)]
    ) -> String? {
        guard !typeWide.isEmpty, hub.kind == .recentlyAdded, case .section = hub.libraryScope,
              !ContentIdentityRegistry.hasNativeIDs(hub.serverID),
              let kind = libraryKind(ofRowType: hub.type),
              let target = typeWide[kind], target.serverID != hub.serverID else { return nil }
        return target.key
    }

    /// The library kind a library row's Plex hub `type` stands for.
    private static func libraryKind(ofRowType type: String?) -> LibraryKind? {
        switch type {
        case "movie": .movie
        case "show", "season", "episode", "mixed": .show
        case "clip": .video
        default: nil
        }
    }

    private static func isTypeWideRecentlyAdded(_ hub: HomeRow) -> Bool {
        hub.kind == .recentlyAdded && typeWideKind(of: hub) != nil
    }

    /// Folds Home rows that carry the same title into the first of them.
    ///
    /// `merge` keeps one row per library on purpose, but some Plex rows are
    /// generated per library under a title that does not name the library —
    /// the seasonal "Oh, the Horror!" row exists once for *every* movie library
    /// on every server — so an account with eleven movie libraries got eleven
    /// identical rows. Two rows with the same title are the same row to the
    /// user, whichever library or server they came from.
    ///
    /// The folded row stays where its first copy was (its representative
    /// library decides its block in `HomeHubArrangement`), merges the
    /// copies' items and keeps every copy as a source, so "Show All" still
    /// pages all of them. It holds no more items than its longest copy: one
    /// row, not eleven rows end to end. Recently Added Movies is sorted by
    /// addition date before this limit; other rows are interleaved.
    static func collapsingRepeatedTitles(_ hubs: [HomeRow]) -> MergedPlexHubs {
        var groups: [[HomeRow]] = []
        var groupIndexByTitle: [String: Int] = [:]

        for hub in hubs {
            let title = normalized(hub.title)
            guard !title.isEmpty else {
                groups.append([hub])
                continue
            }
            if let index = groupIndexByTitle[title] {
                groups[index].append(hub)
            } else {
                groupIndexByTitle[title] = groups.count
                groups.append([hub])
            }
        }

        guard groups.count < hubs.count else { return MergedPlexHubs(hubs: hubs, alternates: [:]) }

        var collapsed: [HomeRow] = []
        var alternates: [ContentKey: [MediaItemID]] = [:]

        for group in groups {
            guard let representative = group.first else { continue }
            guard group.count > 1 else {
                collapsed.append(representative)
                continue
            }

            let mergedItems = MediaItemMerge.hubItems(group.map(\.items), for: representative)
            alternates = MediaItemMerge.combine(alternates, mergedItems.alternates)
            let limit = group.map(\.items.count).max() ?? 0
            collapsed.append(
                representative.merged(
                    items: Array(mergedItems.items.prefix(limit)),
                    sources: group.flatMap(\.sources),
                    identity: "title:\(normalized(representative.title))"
                )
            )
        }

        return MergedPlexHubs(hubs: collapsed, alternates: alternates)
    }

    /// Identity of a row: the provider's `HomeRow.mergeKey` (for Plex the hub
    /// identifier without its per-server section suffix plus the row's type,
    /// or the title when a server sent no identifier) and — on Home — the
    /// library the row belongs to, because that suffix is the only thing that
    /// told two libraries of the same type apart.
    static func mergeKey(for hub: HomeRow, mode: Mode = .home) -> String {
        guard mode == .home else { return hub.mergeKey }
        return "\(hub.mergeKey)|\(libraryKey(for: hub))"
    }

    /// Which library a Home row belongs to, as something comparable across
    /// servers: its title. A row with no library (Continue Watching and friends)
    /// is global and merges on the identifier alone; a library row whose title
    /// the server did not send cannot be matched up safely, so it keeps its own
    /// server and section and simply never merges.
    private static func libraryKey(for hub: HomeRow) -> String {
        guard let sectionID = hub.resolvedLibrarySectionID else { return "global" }
        guard let title = hub.librarySectionTitle?.nilIfEmpty else {
            return "section:\(hub.serverID ?? "-")|\(sectionID)"
        }
        return "library:\(normalized(title))"
    }

    /// Two rows of the same server are two different rows on Home, whatever
    /// their identifiers say.
    private static func canMerge(_ hub: HomeRow, into group: [HomeRow], mode: Mode) -> Bool {
        guard mode == .home else { return true }
        return !group.contains { $0.serverID == hub.serverID }
    }

    private static func normalized(_ value: String) -> String {
        HomeRow.normalizedTitle(value)
    }
}

extension HomeRow {
    /// The server whose row stands in for a merged row: its own server, or the
    /// highest-priority contributing source. `HomeHubArrangement` uses it to
    /// find the library a merged row belongs to.
    var representativeServerID: String? {
        serverID ?? sources.first?.serverID
    }

    /// The `Library.id` this row belongs to, or nil for a global row such as
    /// Continue Watching. Section keys are per-server counters, so the server
    /// has to be part of it.
    var representativeLibraryID: String? {
        guard let sectionID = resolvedLibrarySectionID else { return nil }
        guard let serverID = representativeServerID else { return sectionID }
        return "\(serverID)|\(sectionID)"
    }

    /// True when at least one contributing server can page this row.
    var isPageable: Bool {
        sources.contains { $0.key?.nilIfEmpty != nil }
    }

    /// True when any contributing server says it has more than it sent.
    var hasMoreOnAnySource: Bool {
        sources.contains { $0.more == true }
    }

    /// How many items the row has in total across its servers. Deduplication
    /// means the merged row can hold fewer, never more.
    var totalSourceSize: Int {
        sources.reduce(0) { $0 + ($1.size ?? 0) }
    }

    /// True when the row holds more than the `visibleCount` items on screen.
    func hasMore(than visibleCount: Int) -> Bool {
        hasMoreOnAnySource || totalSourceSize > visibleCount
    }
}
