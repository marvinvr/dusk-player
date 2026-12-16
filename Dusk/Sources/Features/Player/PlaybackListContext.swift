import Foundation

/// A list of videos on screen that playback should continue through: the
/// grid of a Videos library or folder, a video library's row, a collection.
/// Carried by the navigation route into the item's page so its Play starts a
/// `PlaybackQueue` at that item (`queue(startingAt:)`) and Up Next follows the
/// list's current order. Only movies and videos join; episodes keep their
/// show's own next-episode behaviour, except in a server folder.
struct PlaybackListContext: Hashable, Sendable {
    let title: String
    let items: [PlaybackQueueItem]
    /// The files of a folder on the server (`LibraryFolderView`). Its episodes
    /// join too: whoever browses by folder follows the files' order, not the
    /// show's metadata (#104).
    let isFolder: Bool

    init(title: String, items: [PlaybackQueueItem], isFolder: Bool = false) {
        self.title = title
        self.items = items
        self.isFolder = isFolder
    }

    /// The movies and videos of `items` (of a folder, the episodes too), in
    /// order; nil when there are fewer than two (nothing to continue to).
    init?(title: String, plexItems: [MediaItem], isFolder: Bool = false) {
        let items = plexItems
            .filter { Self.joins($0, isFolder: isFolder) }
            .map(PlaybackQueueItem.init(item:))
        guard items.count > 1 else { return nil }
        self.init(title: title, items: items, isFolder: isFolder)
    }

    private static func joins(_ item: MediaItem, isFolder: Bool) -> Bool {
        item.isClip || item.type == .movie || (isFolder && item.type == .episode)
    }

    func queue(startingAt id: MediaItemID) -> PlaybackQueue? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return PlaybackQueue.list(title: title, items: items, startIndex: index)
    }

    /// For Play from Start and Play Version: a folder keeps playing through
    /// after them too, the other lists play that one item.
    func folderQueue(startingAt id: MediaItemID) -> PlaybackQueue? {
        isFolder ? queue(startingAt: id) : nil
    }

    static func == (lhs: PlaybackListContext, rhs: PlaybackListContext) -> Bool {
        lhs.title == rhs.title && lhs.isFolder == rhs.isFolder && lhs.items.map(\.id) == rhs.items.map(\.id)
    }

    /// Cheap on purpose: a route is hashed on every navigation.
    func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(items.count)
        hasher.combine(items.first?.id)
    }
}

extension AppNavigationRoute {
    /// `destination(for:)`, except that an item that plays through `list`
    /// opens its page knowing the list, so playing it continues through the
    /// rest.
    static func destination(for item: MediaItem, in list: PlaybackListContext?) -> Self {
        guard let list, list.items.contains(where: { $0.id == item.id }) else {
            return destination(for: item)
        }
        if item.type == .episode {
            return .episodeInList(id: item.id, list: list)
        }
        return item.isClip ? .videoInList(id: item.id, list: list) : .movieInList(id: item.id, list: list)
    }
}
