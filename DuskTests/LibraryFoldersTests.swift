import Foundation
import Testing
@testable import Dusk

/// The Folders view of a library (#104): both providers' listings, paging,
/// the remembered choice, and playing a folder in its own order.
@Suite("Library folders", .serialized)
@MainActor
struct LibraryFoldersTests {
    // MARK: Plex

    /// Shapes of plex-demo (PMS 1.43.5) `/library/sections/{id}/folder`.
    private static let plexMixedPage = """
        {"MediaContainer":{"size":5,"totalSize":9,"offset":4,"Metadata":[
          {"key":"/library/sections/7/folder?parent=66243","title":"2026 News & More"},
          {"key":"/library/sections/7/folder","title":"No token"},
          {"ratingKey":"12","title":"No key or type, so not an item"},
          {"ratingKey":"10","key":"/library/metadata/10","type":"movie","subtype":"clip","title":"2026-12-12 Evening News","duration":1200000,"viewOffset":300000},
          {"ratingKey":"11","key":"/library/metadata/11","type":"episode","title":"Pilot","index":1,"parentIndex":2,"grandparentTitle":"Show","duration":1200000,"viewCount":1}
        ]}}
        """

    private func plexCatalog(_ body: String) -> (PlexCatalog, PlexSubtitleSearchRequestTests.RecordingTransport) {
        let transport = PlexSubtitleSearchRequestTests.RecordingTransport()
        transport.response = Data(body.utf8)
        return (PlexCatalog(serverID: "machine", transport: transport), transport)
    }

    @Test func plexRootAndSubfolderRequests() async throws {
        let (catalog, transport) = plexCatalog(#"{"MediaContainer":{"size":0,"totalSize":0}}"#)
        _ = try await catalog.folderPage(libraryID: "7", folderID: nil, start: 0, size: 100)
        _ = try await catalog.folderPage(libraryID: "7", folderID: "66243", start: 100, size: 100)
        #expect(transport.calls == [
            .init(method: "GET", path: "/library/sections/7/folder", query: [
                URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
                URLQueryItem(name: "X-Plex-Container-Size", value: "100"),
            ], timeout: nil, serverID: "machine"),
            .init(method: "GET", path: "/library/sections/7/folder", query: [
                URLQueryItem(name: "X-Plex-Container-Start", value: "100"),
                URLQueryItem(name: "X-Plex-Container-Size", value: "100"),
                URLQueryItem(name: "parent", value: "66243"),
            ], timeout: nil, serverID: "machine"),
        ])
    }

    @Test func plexFoldersAndFilesKeepTheServersOrderAndWatchState() async throws {
        let (catalog, _) = plexCatalog(Self.plexMixedPage)
        let page = try await catalog.folderPage(libraryID: "7", folderID: nil, start: 4, size: 5)

        #expect(page.entries.map(\.id) == [
            .folder("66243"),
            .item(MediaItemID(serverID: "machine", itemID: "10")),
            .item(MediaItemID(serverID: "machine", itemID: "11")),
        ])
        guard case .folder(let folder) = page.entries[0] else { Issue.record("no folder"); return }
        #expect(folder == LibraryFolder(id: "66243", title: "2026 News & More"))
        let clip = try #require(page.entries[1].item)
        #expect(clip.isClip)
        #expect(clip.resumeOffsetMs == 300_000)
        #expect(clip.posterProgress == 0.25)
        #expect(!clip.isWatched)
        let episode = try #require(page.entries[2].item)
        #expect(episode.type == .episode)
        #expect(episode.isWatched)

        // The two rows Dusk cannot show still move the next page on.
        #expect(page.rowCount == 5)
        #expect(page.nextStart == 9)
        #expect(!page.hasMore)
    }

    @Test func plexPageWithoutATotalContinuesWhileFull() {
        func page(_ count: Int, total: Int? = nil) -> LibraryFolderPage {
            LibraryFolderPage(entries: [], rowCount: count, totalSize: total, start: 0, requestedSize: 100)
        }
        #expect(page(100).hasMore)
        #expect(!page(40).hasMore)
        #expect(!page(100, total: 100).hasMore)
        #expect(page(40, total: 520).hasMore)
        // An empty page ends the list whatever the total claims.
        #expect(!page(0, total: 520).hasMore)
    }

    @Test func librariesThatOfferFolders() {
        let plex = PlexCatalog(serverID: "s", transport: nil)
        #expect(LibraryKind.allCases.filter { plex.offersFolders(for: $0) } == [.movie, .show, .video])
        #expect(!plex.offersFolders(for: nil))
        #expect(LibraryKind.allCases.filter { JellyfinFolders.isOffered(for: $0) } == [.video])
        #expect(!JellyfinFolders.isOffered(for: nil))
    }

    // MARK: Jellyfin

    private static let jellyfinServerID = "99d23e4060434e129f9ae072bf97d30d"

    @Test func jellyfinListsDirectChildrenFoldersFirst() {
        func sent(_ folderID: String?, start: Int) -> [String: String] {
            let query = JellyfinFolders.query(libraryID: "lib", folderID: folderID, start: start, size: 100)
            return Dictionary(query.queryItems.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        }
        let root = sent(nil, start: 0)
        #expect(root["parentId"] == "lib")
        #expect(root["recursive"] == "false")
        #expect(root["includeItemTypes"] == nil)
        #expect(root["excludeItemTypes"] == "Photo")
        #expect(root["sortBy"] == "IsFolder,SortName")
        #expect(root["sortOrder"] == "Ascending,Ascending")
        #expect(root["startIndex"] == "0")
        #expect(root["limit"] == "100")
        #expect(root["enableTotalRecordCount"] == "true")
        #expect(root["fields"]?.contains("ChildCount") == true)

        let nested = sent("folder", start: 100)
        #expect(nested["parentId"] == "folder")
        #expect(nested["recursive"] == "false")
        #expect(nested["startIndex"] == "100")
    }

    @Test func jellyfinFoldersAndFiles() throws {
        func entry(_ json: String) throws -> LibraryFolderEntry? {
            let dto = try JellyfinJSON.decode(JellyfinItemDTO.self, from: Data(json.utf8))
            return JellyfinFolders.entry(dto, serverID: Self.jellyfinServerID, libraryID: "lib")
        }
        let folder = try entry(#"{"Id":"58455F87-E1E4-9503-04F3-6F9460038BB3","Name":"YouTube","Type":"Folder","IsFolder":true,"ChildCount":12,"UserData":{"UnplayedItemCount":3,"Played":false}}"#)
        guard case .folder(let value)? = folder else { Issue.record("no folder"); return }
        #expect(value == LibraryFolder(id: "58455f87e1e4950304f36f9460038bb3", title: "YouTube", childCount: 12))

        // A directory with a loose picture in it.
        let album = try entry(#"{"Id":"a84083d13066de65687918cd5992577f","Name":"Trip","Type":"PhotoAlbum","IsFolder":true}"#)
        guard case .folder? = album else { Issue.record("no folder"); return }

        let resumed = try #require(try entry(#"{"Id":"2dcede876f3e9868ef5664e64b8f26e5","Name":"Clip","Type":"Video","MediaType":"Video","IsFolder":false,"RunTimeTicks":600000000,"UserData":{"PlaybackPositionTicks":150000000,"PlayCount":1,"Played":false}}"#)?.item)
        #expect(resumed.isClip)
        #expect(resumed.posterProgress == 0.25)
        #expect(!resumed.isWatched)
        #expect(resumed.libraryID == "lib")

        let watched = try #require(try entry(#"{"Id":"2dcede876f3e9868ef5664e64b8f26e6","Name":"Clip 2","Type":"Video","IsFolder":false,"UserData":{"PlaybackPositionTicks":0,"PlayCount":1,"Played":true}}"#)?.item)
        #expect(watched.isWatched)

        #expect(try entry(#"{"Id":"2dcede876f3e9868ef5664e64b8f26e7","Name":"Song","Type":"Audio","IsFolder":false}"#) == nil)
    }

    // MARK: Remembered choice

    @Test func rememberedPerServerAndLibrary() throws {
        let suiteName = "LibraryFoldersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LibraryFoldersStore(defaults: defaults)

        store.setEnabled(true, forLibraryID: "server-a|1")
        #expect(LibraryFoldersStore(defaults: defaults).isEnabled(forLibraryID: "server-a|1"))
        #expect(!store.isEnabled(forLibraryID: "server-b|1"))
        #expect(!store.isEnabled(forLibraryID: "server-a|2"))
        store.setEnabled(false, forLibraryID: "server-a|1")
        #expect(defaults.object(forKey: "libraryFolders.server-a|1") == nil)
    }

    // MARK: View models

    private func makeService(_ fake: FakeMediaServerProvider) -> MediaService {
        MediaService(
            urlProtocolClasses: [FakeNetworkRecorder.self],
            serverRegistry: ServerRegistry(records: [
                fake.descriptor.id: ServerRecord(kind: fake.descriptor.kind, accountID: nil, name: fake.descriptor.name),
            ]),
            additionalProviderFactories: [FakeProviderFactory(provider: fake)]
        )
    }

    private func tearDown(_ service: MediaService, serverID: String) {
        ServerPool.forget(serverID: serverID)
        service.session.invalidateAndCancel()
        service.slowQuerySession.invalidateAndCancel()
        service.probeSession.invalidateAndCancel()
        service.bootstrapSession.invalidateAndCancel()
    }

    private func library(serverID: String, kind: String) -> Library {
        Library(
            serverID: serverID, key: "lib", title: "Recordings", type: kind,
            subtype: kind == "movie" ? "clip" : nil, agent: nil, scanner: nil, language: nil, uuid: nil,
            updatedAt: nil, createdAt: nil, scannedAt: nil, thumb: nil, art: nil, composite: nil, visibility: .included
        )
    }

    @Test func sortMenuSwitchesBetweenFoldersAndGrid() async throws {
        let serverID = "fake-\(UUID().uuidString)"
        let suiteName = "LibraryFoldersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fake = FakeMediaServerProvider(serverID: serverID)
        fake.libraryItems["lib"] = [FakeMedia.item(serverID: serverID, itemID: "1", type: .clip, title: "Clip")]
        let service = makeService(fake)
        defer { tearDown(service, serverID: serverID) }
        let library = library(serverID: serverID, kind: "movie")
        let store = LibraryFoldersStore(defaults: defaults)
        func model(_ library: Library, genre: LibraryGenreOption? = nil) -> LibraryItemsViewModel {
            LibraryItemsViewModel(
                library: library, media: service, initialGenre: genre,
                unwatchedFilterStore: LibraryUnwatchedFilterStore(defaults: defaults),
                sortStore: LibrarySortStore(defaults: defaults),
                foldersStore: store
            )
        }

        let first = model(library)
        #expect(first.offersFolders)
        #expect(!first.showsFolders)
        first.selectFolders()
        #expect(first.showsFolders)

        // The next visit opens in Folders, without loading the grid, and its
        // sort control is there to leave again.
        let second = model(library)
        #expect(second.showsFolders)
        await second.loadItems()
        #expect(second.items.isEmpty)
        #expect(second.showsBrowseControls)

        // Picking the sort the grid already has leaves Folders too.
        await second.selectSort(second.selectedSort)
        #expect(!second.showsFolders)
        #expect(second.items.map(\.itemID) == ["1"])
        #expect(!model(library).showsFolders)

        // Never in a genre's grid, nor where the provider has no folders.
        store.setEnabled(true, forLibraryID: library.id)
        #expect(!model(library, genre: LibraryGenreOption(title: "News", value: "1")).showsFolders)
        let shows = self.library(serverID: serverID, kind: "show")
        #expect(!model(shows).offersFolders)
        #expect(!model(shows).showsFolders)
    }

    @Test func folderPagesAndRefreshInPlace() async throws {
        let serverID = "fake-\(UUID().uuidString)"
        let fake = FakeMediaServerProvider(serverID: serverID)
        func clip(_ index: Int, watched: Bool = false) -> LibraryFolderEntry {
            .item(FakeMedia.item(serverID: serverID, itemID: "\(index)", type: .clip, title: "Clip \(index)", playCount: watched ? 1 : nil))
        }
        fake.folderEntries["f"] = [.folder(LibraryFolder(id: "sub", title: "Sub"))] + (1...6).map { clip($0) }
        let service = makeService(fake)
        defer { tearDown(service, serverID: serverID) }
        let model = LibraryFolderViewModel(
            library: library(serverID: serverID, kind: "movie"),
            folder: LibraryFolder(id: "f", title: "News"), media: service, pageSize: 4
        )

        await model.load()
        #expect(model.entries.count == 4)
        #expect(model.hasMore)
        #expect(model.hasFiles)
        // Not before the end of the page comes near.
        await model.loadMoreIfNeeded(currentEntry: model.entries[0])
        #expect(model.entries.count == 4)
        await model.loadMoreIfNeeded(currentEntry: model.entries[3])
        #expect(model.entries.count == 7)
        #expect(!model.hasMore)

        // Coming back reads every listed row again, in one request.
        fake.folderEntries["f"]?[6] = clip(6, watched: true)
        await model.load()
        #expect(model.entries.count == 7)
        #expect(model.entries.last?.item?.isWatched == true)
        #expect(fake.calls.filter { $0.hasPrefix("folderPage") } == ["folderPage(f,0,4)", "folderPage(f,4,4)", "folderPage(f,0,7)"])

        await model.setWatched(true, for: try #require(model.entries[1].item))
        #expect(fake.watchedWrites == [.init(item: MediaItemID(serverID: serverID, itemID: "1"), watched: true)])
        #expect(model.entries.count == 7)
        #expect(model.playThrough?.title == "News")
        #expect(model.playThrough?.items.map(\.itemID) == ["1", "2", "3", "4", "5", "6"])
    }

    // MARK: Play-through

    /// File order that is not the show's: what plays next is the next file.
    @Test func episodesPlayInFolderOrderOnlyInsideAFolder() throws {
        func episode(_ id: String, _ index: Int) -> MediaItem {
            FakeMedia.item(serverID: "s", itemID: id, type: .episode, title: id, index: index, parentIndex: 1)
        }
        let files = [
            episode("a", 7),
            FakeMedia.item(serverID: "s", itemID: "show", type: .show, title: "Show"),
            episode("b", 2),
            FakeMedia.item(serverID: "s", itemID: "film", type: .movie, title: "Film"),
            episode("c", 5),
        ]
        let folder = try #require(PlaybackListContext(title: "Recordings", plexItems: files, isFolder: true))
        #expect(folder.items.map(\.itemID) == ["a", "b", "film", "c"])
        let queue = try #require(folder.queue(startingAt: files[2].id))
        #expect(queue.previous()?.item.itemID == "a")
        #expect(queue.next()?.item.itemID == "film")
        #expect(folder.folderQueue(startingAt: files[0].id)?.next()?.item.itemID == "b")
        #expect(AppNavigationRoute.destination(for: files[0], in: folder) == .episodeInList(id: files[0].id, list: folder))
        #expect(AppNavigationRoute.destination(for: files[3], in: folder) == .movieInList(id: files[3].id, list: folder))

        // Any other list leaves episodes to their show, and Play from Start
        // to the one item.
        #expect(PlaybackListContext(title: "Row", plexItems: files) == nil)
        let films = [files[3], FakeMedia.item(serverID: "s", itemID: "film2", type: .movie, title: "Film 2"), files[0]]
        let row = try #require(PlaybackListContext(title: "Row", plexItems: films))
        #expect(row.items.map(\.itemID) == ["film", "film2"])
        #expect(AppNavigationRoute.destination(for: files[0], in: row) == .media(type: .episode, id: files[0].id))
        #expect(row.queue(startingAt: films[0].id) != nil)
        #expect(row.folderQueue(startingAt: films[0].id) == nil)
    }
}
