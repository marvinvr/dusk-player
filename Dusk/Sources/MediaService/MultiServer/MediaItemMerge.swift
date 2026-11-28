import Foundation

/// One merged row: the items to show plus every copy of every piece of content
/// that went into it.
///
/// `alternates` is what playback needs later — the same movie on three servers
/// gives three `MediaItemID`s, in server-priority order — and is handed to
/// `ContentAlternatesIndex` by the caller that owns the service.
struct MergedPlexItems: Sendable {
    let items: [MediaItem]
    let alternates: [ContentKey: [MediaItemID]]

    static let empty = MergedPlexItems(items: [], alternates: [:])
}

/// Collapses the same row fetched from several servers into one.
///
/// Every function here takes `lists` in **server-priority order** and is a pure
/// function of them, so the same servers always produce the same row: that is
/// what keeps a progressively rendered screen from reshuffling itself as more
/// servers answer.
///
/// Strong identities (a Plex GUID or external id) also collapse copies from
/// libraries on one server — the same show filed under "Kids TV" and "TV" is
/// one entry on Home. Weak (title/numbering) identities on one server keep
/// their own rows: a guess is not enough to hide a library's item.
enum MediaItemMerge {
    /// Movie additions form one timeline across libraries/servers. Interleaving
    /// puts an old library's newest movie ahead of another library's newer ones.
    /// Keep Plex's single-source order and TV's episode/season grouping intact.
    static func hubItems(_ lists: [[MediaItem]], for hub: HomeRow) -> MergedPlexItems {
        let isRecentlyAdded = hub.hubIdentifier?.lowercased().contains(".recentlyadded.") == true
            || hub.title.lowercased().contains("recently added")
        guard lists.count > 1, hub.type == "movie", isRecentlyAdded else {
            return interleave(lists)
        }

        // Explicit offsets preserve source priority and Plex's order for ties
        // (including missing dates). Never substitute update or release dates.
        let sorted = lists.flatMap { $0 }.enumerated().sorted { lhs, rhs in
            let leftDate = lhs.element.addedAt ?? Int.min
            let rightDate = rhs.element.addedAt ?? Int.min
            return leftDate == rightDate ? lhs.offset < rhs.offset : leftDate > rightDate
        }
        let merged = interleave([sorted.map(\.element)])
        return MergedPlexItems(items: merged.items, alternates: alternates(in: lists))
    }

    /// Deduplicates by content key and visits the servers round-robin, so a row
    /// leads with the highest-priority server's newest item but still shows what
    /// the others have without scrolling to the end.
    static func interleave(_ lists: [[MediaItem]]) -> MergedPlexItems {
        let keys = contentKeys(in: lists)
        let alternates = alternates(in: lists)
        var merged: [MediaItem] = []
        merged.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        var placed: [ContentKey: [Int]] = [:]
        var cursors = [Int](repeating: 0, count: lists.count)
        var didAdvance = true

        while didAdvance {
            didAdvance = false
            for index in lists.indices {
                let list = lists[index]
                guard cursors[index] < list.count else { continue }
                let item = list[cursors[index]]
                cursors[index] += 1
                didAdvance = true
                // A copy that lost the dedupe is consumed rather than skipped:
                // it already contributed its id to `alternates`, and leaving the
                // cursor on it would stall this server's turn.
                let key = keys[item.id] ?? item.contentKey
                let existing = placed[key, default: []].first { offset in
                    let other = merged[offset]
                    return other.id == item.id || other.serverID != item.serverID || key.isStrong
                        || (!item.movieContentKeys.isEmpty && !other.movieContentKeys.isEmpty)
                }
                if let existing {
                    let other = merged[existing]
                    if !item.movieContentKeys.isEmpty {
                        if isMoreAdvanced(item, than: other) { merged[existing] = item }
                    } else if other.id != item.id, other.serverID == item.serverID,
                              isMoreRecentlyWatched(item, than: other) {
                        // Same episode/show in two libraries of one server: keep
                        // the copy the user actually watched last. Across servers
                        // the priority server's copy keeps the slot, as before.
                        merged[existing] = item
                    }
                } else {
                    placed[key, default: []].append(merged.count)
                    merged.append(item)
                }
            }
        }

        return MergedPlexItems(items: merged, alternates: alternates)
    }

    /// Every rating key of a strong identity, including copies in other
    /// libraries of the same server.
    static func alternates(in lists: [[MediaItem]]) -> [ContentKey: [MediaItemID]] {
        var alternates: [ContentKey: [MediaItemID]] = [:]
        let keys = contentKeys(in: lists)

        for list in lists {
            for item in list {
                let key = keys[item.id] ?? item.contentKey
                guard key.isStrong else { continue }
                var known = alternates[key] ?? []
                guard !known.contains(item.id) else { continue }
                known.append(item.id)
                alternates[key] = known
            }
        }

        return alternates
    }

    /// Merges alternate tables, retaining copy identity and source ordering.
    static func combine(
        _ lhs: [ContentKey: [MediaItemID]],
        _ rhs: [ContentKey: [MediaItemID]]
    ) -> [ContentKey: [MediaItemID]] {
        var combined = lhs
        for (key, ids) in rhs {
            var known = combined[key] ?? []
            for id in ids where !known.contains(id)
                && (key.isStrong || !known.contains(where: { $0.serverID == id.serverID })) {
                known.append(id)
            }
            combined[key] = known
        }
        return combined
    }

    /// Resolve overlapping movie aliases transitively, so a Plex GUID on one
    /// item and an IMDb-only legacy item can identify the same movie.
    ///
    /// Copies from a server whose provider has no native id
    /// (`ContentIdentityRegistry`) are first re-keyed onto the native key of a
    /// copy that shares one of their strong ids (`canonicalPrimaryKeys`), so
    /// a Jellyfin show or episode meets its Plex copy. Nothing else is
    /// re-keyed: with Plex alone this is exactly the old grouping.
    static func contentKeys(in lists: [[MediaItem]]) -> [MediaItemID: ContentKey] {
        let items = lists.flatMap { $0 }
        let primaries = canonicalPrimaryKeys(for: items)
        func primary(of item: MediaItem) -> ContentKey { primaries[item.id] ?? item.contentKey }
        var parents: [ContentKey: ContentKey] = [:]
        func root(_ key: ContentKey) -> ContentKey {
            var value = key
            while let parent = parents[value], parent != value { value = parent }
            return value
        }
        for item in items {
            let primary = root(primary(of: item))
            for alias in item.movieContentKeys {
                let other = root(alias)
                if other != primary { parents[other] = primary }
            }
        }
        return Dictionary(items.map { ($0.id, root(primary(of: $0))) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// docs/jellyfin/04-architecture.md §6.2: an alias → native-key index from
    /// the copies whose provider has native ids, then every copy of a provider
    /// without them whose primary key is not native looks its strong keys up
    /// in it. Only those copies get an entry; an empty result when every
    /// server has native ids (any Plex-only pool).
    static func canonicalPrimaryKeys(for items: [MediaItem]) -> [MediaItemID: ContentKey] {
        let foreign = ContentIdentityRegistry.serversWithoutNativeIDs
        guard !foreign.isEmpty,
              items.contains(where: { $0.serverID.map(foreign.contains) == true }) else { return [:] }

        var index: [ContentKey: ContentKey] = [:]
        for item in items where !isForeign(item, foreign) {
            let primary = item.contentKey
            guard case .native = primary else { continue }
            for alias in item.contentAliases.sorted(by: aliasOrder) where index[alias] == nil {
                index[alias] = primary
            }
        }
        guard !index.isEmpty else { return [:] }

        var keys: [MediaItemID: ContentKey] = [:]
        for item in items where isForeign(item, foreign) {
            let primary = item.contentKey
            if case .native = primary { continue }
            let candidates = [primary] + item.contentAliases.sorted(by: aliasOrder)
            if let native = candidates.lazy.compactMap({ index[$0] }).first {
                keys[item.id] = native
            }
        }
        return keys
    }

    private static func isForeign(_ item: MediaItem, _ foreign: Set<String>) -> Bool {
        item.serverID.map(foreign.contains) == true
    }

    /// A fixed order for a copy's aliases (tmdb, imdb, tvdb, then the rest),
    /// so the same lists always re-key the same way.
    private static func aliasOrder(_ lhs: ContentKey, _ rhs: ContentKey) -> Bool {
        func rank(_ key: ContentKey) -> (Int, String) {
            switch key {
            case let .native(id): (0, id)
            case let .external(provider, namespace, id):
                (1 + (ContentKey.externalProviders.firstIndex(of: provider) ?? ContentKey.externalProviders.count),
                 "\(namespace)|\(id)")
            case let .heuristic(value): (9, value)
            case let .instance(id): (10, id.storageKey)
            }
        }
        return rank(lhs) < rank(rhs)
    }

    static func isMoreAdvanced(_ item: MediaItem, than other: MediaItem) -> Bool {
        let watched = (item.playCount ?? 0) > 0
        let otherWatched = (other.playCount ?? 0) > 0
        if watched != otherWatched { return watched }
        let progress = Double(item.resumeOffsetMs ?? 0) / Double(max(item.duration ?? 1, 1))
        let otherProgress = Double(other.resumeOffsetMs ?? 0) / Double(max(other.duration ?? 1, 1))
        return progress > otherProgress
    }

    /// Most recently played first, then furthest along.
    static func isMoreRecentlyWatched(_ item: MediaItem, than other: MediaItem) -> Bool {
        let lastPlayedAt = item.lastPlayedAt ?? 0
        let otherLastViewedAt = other.lastPlayedAt ?? 0
        if lastPlayedAt != otherLastViewedAt { return lastPlayedAt > otherLastViewedAt }
        return (item.resumeOffsetMs ?? 0) > (other.resumeOffsetMs ?? 0)
    }
}
