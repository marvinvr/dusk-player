import Foundation

/// Library folder pages for `JellyfinCatalog.folderPage` (issue #104,
/// docs/jellyfin/04-architecture.md §9): the direct children of a library or
/// folder, folders first.
///
/// - Only Videos (`homevideos`) libraries offer the view: in movie and TV
///   libraries the server has already turned the directories into titles.
/// - `recursive=false` is sent explicitly, as for photo albums: a type filter
///   with a library as the parent otherwise walks the whole tree.
/// - Photos lying next to the videos are left out by the server, so the total
///   and the offsets match the rows. A directory with loose photos in it
///   comes as a `PhotoAlbum`, so folders are told by `IsFolder`, not by type.
struct JellyfinFolders {
    static func isOffered(for kind: LibraryKind?) -> Bool {
        kind == .video
    }

    static func query(libraryID: String, folderID: String?, start: Int, size: Int) -> JellyfinItemQuery {
        var request = JellyfinItemQuery()
        request.parentID = folderID ?? libraryID
        request.recursive = false
        request.excludeItemTypes = [.photo]
        request.fields = JellyfinBrowseVocabulary.listFields
        request.sortBy = [.isFolder, .sortName]
        request.sortOrders = [.ascending, .ascending]
        request.startIndex = start
        request.limit = size
        request.enableTotalRecordCount = true
        return request
    }

    @MainActor
    static func page(
        libraryID: String,
        folderID: String?,
        start: Int,
        size: Int,
        serverID: String,
        client: JellyfinClient
    ) async throws -> LibraryFolderPage {
        let request = query(libraryID: libraryID, folderID: folderID, start: start, size: size)
        let result = try await client.send(JellyfinAPI.items(request))
        return LibraryFolderPage(
            entries: result.items.compactMap { entry($0, serverID: serverID, libraryID: libraryID) },
            rowCount: result.items.count,
            totalSize: result.totalRecordCount,
            start: start,
            requestedSize: size
        )
    }

    static func entry(_ dto: JellyfinItemDTO, serverID: String, libraryID: String) -> LibraryFolderEntry? {
        if dto.isFolder == true {
            return .folder(LibraryFolder(
                id: JellyfinID.normalized(dto.id),
                title: dto.name ?? "",
                childCount: dto.childCount
            ))
        }
        let item = JellyfinItemMapper.map(dto, serverID: serverID, libraryID: libraryID)
        return item.type == .unknown ? nil : .item(item)
    }
}
