import SwiftUI

/// Every media route carries a `MediaItemID`, not a bare rating key: rating keys
/// are per-server counters that collide across servers, so a route without the
/// server would open whatever item happens to share that key on the primary
/// one. Navigating from an item therefore always opens it on *its* server.
enum AppNavigationRoute: Hashable {
    case search
    case library(Library)
    case libraryGenre(library: Library, genre: LibraryGenreOption)
    case libraryCollection(library: Library, collection: MediaCollection)
    /// A movie or TV library's Plex collections. A collection itself opens
    /// as `.media(type: .collection, id:)`.
    case libraryCollections(Library)
    case libraryRecommendations(Library)
    /// A folder of a library, by its place on the server's disk. The root is
    /// `.library` itself, in its Folders view.
    case libraryFolder(library: Library, folder: LibraryFolder)
    case photoAlbum(PhotoAlbumRoute)
    case hub(HomeRow)
    /// A Plex playlist, on its own server.
    case playlist(id: MediaItemID)
    case media(type: MediaKind, id: MediaItemID)
    case downloadedMedia(type: MediaKind, id: MediaItemID)
    case video(id: MediaItemID)
    /// A video, movie or (in a server folder) episode opened from a list it
    /// plays through (`PlaybackListContext`): its Play continues with the
    /// following items.
    case videoInList(id: MediaItemID, list: PlaybackListContext)
    case movieInList(id: MediaItemID, list: PlaybackListContext)
    case episodeInList(id: MediaItemID, list: PlaybackListContext)
    case downloadedVideo(id: MediaItemID)
    /// Person tag ids are per-server too, so the route carries the server the
    /// credit was read from; nil falls back to the primary server.
    case person(PersonReference, serverID: String?)
    case seerrMedia(type: SeerrMediaType, id: Int)
    case seerrSeason(tvID: Int, seasonNumber: Int)
    /// A Plex Watchlist title on none of the connected servers (one that is
    /// opens as `.media`). See `WatchlistItemDetailView`.
    case watchlistItem(WatchlistEntry)
    /// Library Order, reached from the library tabs.
    case libraryOrder
    #if DEBUG
    /// Screenshot mode only (`ScreenshotMode`): Settings › Server Priority is
    /// otherwise reached through a plain NavigationLink.
    case screenshotServerPriority
    /// Screenshot mode only: Server Priority › Connection Diagnostics.
    case screenshotConnectionDiagnostics
    /// Screenshot mode only: Settings › Libraries › Hidden Libraries.
    case screenshotHiddenLibraries
    /// Screenshot mode only: Settings › Trakt.
    case screenshotTrakt
    /// Screenshot mode only: Settings › Live TV › IPTV Sources.
    case screenshotIPTVSources
    /// Screenshot mode only: Add IPTV Source (Server Login), or the editor
    /// of the first source.
    case screenshotIPTVSourceEditor(editsFirst: Bool)
    #endif

    static func destination(for item: MediaItem) -> Self {
        if let person = PersonReference(item: item) {
            return .person(person, serverID: item.serverID)
        }

        // Clips report `type == "movie"` with `subtype == "clip"`, so they must
        // never fall through to the movie detail flow.
        if item.isClip {
            return .video(id: item.id)
        }

        return .media(type: item.type, id: item.id)
    }

    /// Pages headed by `DetailHeroSection`.
    var isDetailPage: Bool {
        switch self {
        case .playlist, .media, .downloadedMedia, .video, .videoInList, .movieInList, .episodeInList,
             .downloadedVideo,
             .seerrMedia, .seerrSeason, .watchlistItem:
            true
        default:
            false
        }
    }
}

#if os(iOS)
/// iPhone Duo's inner display is regular width, which gave detail pages the
/// iPad two-column hero. At 669pt that column sat high on the darkened
/// backdrop, so its metadata read dark-on-dark, and its synopsis column was
/// too narrow. There the detail pages take the iPhone layout instead (centred
/// hero over the bottom fade, synopsis below it), as on the cover display.
/// Every other device keeps its own size class.
private struct DuoInnerDisplayDetailLayout: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let isDetailPage: Bool

    func body(content: Content) -> some View {
        let usesPhoneLayout = isDetailPage && sizeClass == .regular && DuskDuoDisplay.isInner
        content
            .environment(\.horizontalSizeClass, usesPhoneLayout ? .compact : sizeClass)
    }
}
#endif

struct AppNavigationDestinationView: View {
    @Environment(MediaService.self) private var media
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(OfflinePlaybackSyncManager.self) private var offlinePlaybackSyncManager
    @Environment(SeerrService.self) private var seerrService

    let route: AppNavigationRoute

    var body: some View {
        #if os(iOS)
        destination
            .modifier(DuoInnerDisplayDetailLayout(isDetailPage: route.isDetailPage))
        #else
        destination
        #endif
    }

    @ViewBuilder
    private var destination: some View {
        switch route {
        case .search:
            SearchRootContent()
        case .library(let library):
            if library.libraryType == .photo {
                PhotoBrowserView(library: library, media: media)
            } else {
                LibraryItemsView(library: library, media: media)
            }
        case .photoAlbum(let album):
            PhotoBrowserView(library: album.library, album: album, media: media)
        case .libraryGenre(let library, let genre):
            LibraryItemsView(
                library: library,
                media: media,
                initialGenre: genre
            )
        case .libraryCollection(let library, let collection):
            LibraryCollectionItemsView(library: library, collection: collection)
        case .libraryCollections(let library):
            LibraryCollectionsView(library: library, media: media)
        case let .libraryFolder(library, folder):
            LibraryFolderView(library: library, folder: folder, media: media)
        case .libraryRecommendations(let library):
            LibraryRecommendationsView(
                library: library,
                media: media,
                navigationTitle: library.title
            )
        case .hub(let hub):
            HomeHubItemsView(hub: hub, media: media)
        case .playlist(let id):
            PlaylistDetailView(id: id, media: media)
        case let .media(type, id):
            MediaDetailDestinationView(
                type: type,
                id: id,
                media: media,
                seerrService: seerrService,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager
            )
        case let .downloadedMedia(type, id):
            MediaDetailDestinationView(
                type: type,
                id: id,
                media: media,
                seerrService: seerrService,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager,
                prefersOfflineAvailability: DownloadsFeature.isVisible
            )
        case let .video(id):
            VideoDetailView(
                id: id,
                media: media,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager
            )
        case let .videoInList(id, list):
            VideoDetailView(
                id: id,
                media: media,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager,
                playThrough: list
            )
        case let .movieInList(id, list):
            MovieDetailView(
                id: id,
                media: media,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager,
                playThrough: list
            )
        case let .episodeInList(id, list):
            MediaDetailDestinationView(
                type: .episode,
                id: id,
                media: media,
                seerrService: seerrService,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager,
                playThrough: list
            )
        case let .downloadedVideo(id):
            VideoDetailView(
                id: id,
                media: media,
                downloadManager: downloadManager,
                offlinePlaybackSyncManager: offlinePlaybackSyncManager
            )
        case let .person(person, serverID):
            ActorDetailView(person: person, serverID: serverID, media: media)
        case let .seerrMedia(type, id):
            SeerrMediaDetailView(mediaType: type, mediaID: id, service: seerrService)
        case let .seerrSeason(tvID, seasonNumber):
            SeerrSeasonDetailView(
                tvID: tvID,
                seasonNumber: seasonNumber,
                service: seerrService
            )
        case let .watchlistItem(entry):
            WatchlistItemDetailView(entry: entry, media: media)
        case .libraryOrder:
            LibraryOrderSettingsView()
        #if DEBUG
        case .screenshotServerPriority:
            ServerPrioritySettingsView()
        case .screenshotConnectionDiagnostics:
            ConnectionDiagnosticsView()
        case .screenshotHiddenLibraries:
            HiddenLibrariesSettingsView()
        case .screenshotTrakt:
            TraktSettingsView()
        case .screenshotIPTVSources:
            IPTVSourcesSettingsView()
        case .screenshotIPTVSourceEditor(let editsFirst):
            IPTVScreenshotSourceEditor(editsFirst: editsFirst)
        #endif
        }
    }
}

extension View {
    func duskAppNavigationDestinations() -> some View {
        navigationDestination(for: AppNavigationRoute.self) { route in
            AppNavigationDestinationView(route: route)
                .macShellBackButtonHidden()
        }
    }
}
