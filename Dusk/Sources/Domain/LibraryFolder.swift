import Foundation

/// A directory of a library, by its place on the server's disk (issue #104).
struct LibraryFolder: Hashable, Sendable, Identifiable {
    /// The provider's own token for "the children of this folder". Opaque
    /// outside the provider that made it.
    let id: String
    let title: String
    /// What the folder directly holds, where the server says (Jellyfin).
    var childCount: Int? = nil
}

/// One row of a folder listing.
enum LibraryFolderEntry: Identifiable, Sendable {
    case folder(LibraryFolder)
    case item(MediaItem)

    enum ID: Hashable, Sendable {
        case folder(String)
        case item(MediaItemID)
    }

    var id: ID {
        switch self {
        case .folder(let folder): .folder(folder.id)
        case .item(let item): .item(item.id)
        }
    }

    var item: MediaItem? {
        if case .item(let item) = self { item } else { nil }
    }
}

/// One page of a folder listing, in the server's order.
struct LibraryFolderPage: Sendable {
    let entries: [LibraryFolderEntry]
    /// How many rows the server sent. Rows Dusk cannot show are left out of
    /// `entries` but still count towards the next page's offset.
    let rowCount: Int
    let totalSize: Int?
    let start: Int
    let requestedSize: Int

    var nextStart: Int { start + rowCount }

    var hasMore: Bool {
        guard rowCount > 0 else { return false }
        if let totalSize { return nextStart < totalSize }
        return rowCount >= requestedSize
    }
}
