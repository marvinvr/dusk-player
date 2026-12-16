import Foundation

/// One folder of a library (the library's root when `folder` is nil): paged
/// subfolders and files in the server's fixed order.
@MainActor
@Observable
final class LibraryFolderViewModel {
    private let media: MediaService
    let library: Library
    let folder: LibraryFolder?

    private(set) var entries: [LibraryFolderEntry] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?
    private(set) var hasMore = false

    private let pageSize: Int
    /// Server offset of the next page. Counts rows the server sent, which can
    /// be more than `entries` holds.
    private var nextStart = 0
    private(set) var hasLoaded = false
    private var generation = 0

    init(library: Library, folder: LibraryFolder?, media: MediaService, pageSize: Int = 100) {
        self.library = library
        self.folder = folder
        self.media = media
        self.pageSize = pageSize
    }

    var title: String { folder?.title ?? library.title }

    /// The folder's files are listed beside its subfolders, or alone.
    var hasFiles: Bool {
        entries.contains { $0.item != nil }
    }

    /// The loaded files in the folder's order, episodes included.
    var playThrough: PlaybackListContext? {
        PlaybackListContext(title: title, plexItems: entries.compactMap(\.item), isFolder: true)
    }

    /// The first page, or fresh watch state for the rows already listed when
    /// the page comes back on screen.
    func load() async {
        if hasLoaded {
            await refresh()
        } else {
            await reload()
        }
    }

    func reload() async {
        generation += 1
        let current = generation
        isLoading = true
        isLoadingMore = false
        error = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await media.libraryFolderPage(in: library, folder: folder, start: 0, size: pageSize)
            guard current == generation else { return }
            show(page)
        } catch {
            // Leaving the page cancels its load; coming back starts it again.
            guard current == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// Reads the listed rows again in one request and swaps them in place, so
    /// neither the scroll position nor the focus moves. Keeps what is listed
    /// when the server does not answer.
    func refresh() async {
        guard hasLoaded, !isLoading else { return }
        generation += 1
        let current = generation
        isLoadingMore = false
        guard let page = try? await media.libraryFolderPage(
            in: library, folder: folder, start: 0, size: max(nextStart, pageSize)
        ), current == generation else { return }
        show(page)
    }

    func loadMoreIfNeeded(currentEntry entry: LibraryFolderEntry) async {
        guard hasMore, !isLoadingMore, !isLoading,
              entries.suffix(pageSize / 2).contains(where: { $0.id == entry.id }) else { return }
        let current = generation
        isLoadingMore = true
        defer { if current == generation { isLoadingMore = false } }
        guard let page = try? await media.libraryFolderPage(
            in: library, folder: folder, start: nextStart, size: pageSize
        ), current == generation else { return }
        append(page)
    }

    func setWatched(_ watched: Bool, for item: MediaItem) async {
        try? await media.setWatchedAcrossServers(
            watched,
            id: MediaItemID(serverID: item.serverID ?? library.serverID, itemID: item.itemID)
        )
        // Also after a failed write: the row then shows what the server has.
        await refresh()
    }

    private func show(_ page: LibraryFolderPage) {
        hasLoaded = true
        error = nil
        entries = []
        append(page)
    }

    private func append(_ page: LibraryFolderPage) {
        var listed = Set(entries.map(\.id))
        entries += page.entries.filter { listed.insert($0.id).inserted }
        nextStart = page.nextStart
        hasMore = page.hasMore
    }
}
