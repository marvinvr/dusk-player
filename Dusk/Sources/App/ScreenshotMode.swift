#if DEBUG
import OSLog
import SwiftUI

/// DEBUG-only demo mode for the App Store screenshots (see
/// `docs/screenshots.md`).
///
/// Everything is driven by launch arguments, which land in UserDefaults'
/// argument domain (`-DuskScreenshotMode YES`, `-DuskScreenshotScreen detail`…)
/// and are never persisted. When the mode is on, the app signs in with a fake
/// account token and sends every plex.tv request to a local mock server, which
/// in turn advertises the account's demo Plex Media Servers. Nothing here exists in Release builds.
enum ScreenshotMode {
    private enum Key {
        static let mode = "DuskScreenshotMode"
        static let plexTV = "DuskScreenshotPlexTV"
        static let jellyfin = "DuskScreenshotJellyfin"
        static let jellyfinBesidePlex = "DuskScreenshotJellyfinBesidePlex"
        static let jellyfinServerName = "DuskScreenshotJellyfinServerName"
        static let jellyfinUserName = "DuskScreenshotJellyfinUserName"
        static let settingsCategory = "DuskScreenshotSettingsCategory"
        static let screen = "DuskScreenshotScreen"
        static let item = "DuskScreenshotItem"
        static let itemType = "DuskScreenshotItemType"
        static let library = "DuskScreenshotLibrary"
        static let search = "DuskScreenshotSearch"
        static let playOffset = "DuskScreenshotPlayOffset"
        static let keepHUD = "DuskScreenshotKeepHUD"
        static let downloads = "DuskScreenshotDownloads"
        static let seedDownloads = "DuskScreenshotSeedDownloads"
        static let seerr = "DuskScreenshotSeerr"
        static let seerrSeason = "DuskScreenshotSeerrSeason"
        static let upNext = "DuskScreenshotUpNext"
        static let playerSheet = "DuskScreenshotPlayerSheet"
        static let heroIndex = "DuskScreenshotHeroIndex"
        static let heroRotation = "DuskScreenshotHeroRotation"
        static let photoAlbum = "DuskScreenshotPhotoAlbum"
        static let photoViewer = "DuskScreenshotPhotoViewer"
        static let photoSlideshow = "DuskScreenshotPhotoSlideshow"
        static let trakt = "DuskScreenshotTrakt"
        static let traktSignIn = "DuskScreenshotTraktSignIn"
        static let mute = "DuskScreenshotMute"
        static let hdrDisplay = "DuskScreenshotHDRDisplay"
        static let iptvPlaylist = "DuskScreenshotIPTVPlaylist"
        static let iptvGuide = "DuskScreenshotIPTVGuide"
        static let iptvName = "DuskScreenshotIPTVName"
        static let iptvHeaderValue = "DuskScreenshotIPTVHeaderValue"
        static let iptvServer = "DuskScreenshotIPTVServer"
        static let iptvUsername = "DuskScreenshotIPTVUsername"
        static let iptvPassword = "DuskScreenshotIPTVPassword"
        static let iptvChannel = "DuskScreenshotIPTVChannel"
        static let iptvCatchUpHoursAgo = "DuskScreenshotIPTVCatchUpHoursAgo"
        static let guideMoves = "DuskScreenshotGuideMoves"
        static let guideOffset = "DuskScreenshotGuideOffsetMinutes"
        static let guideRow = "DuskScreenshotGuideRow"
        static let recommendationDay = "DuskScreenshotRecommendationDay"
        static let accounts = "DuskScreenshotAccounts"
    }

    private static var defaults: UserDefaults { .standard }

    static let isActive = UserDefaults.standard.bool(forKey: Key.mode)

    /// The mixed-roster rig (`scripts/parity/roster.py`): `-DuskScreenshotPlexTV`
    /// and/or `-DuskScreenshotAccounts` *without* `-DuskScreenshotMode`. The
    /// app runs on its real stores and Keychain (nothing signs in in memory),
    /// with plex.tv sent to the mock, the recommendation day pinned and
    /// `-DuskScreenshotScreen` routed. Every other screenshot option needs
    /// screenshot mode.
    static let isRosterRig = !isActive && (
        UserDefaults.standard.string(forKey: Key.plexTV)?.nilIfEmpty != nil
            || UserDefaults.standard.string(forKey: Key.accounts)?.nilIfEmpty != nil
    )

    /// Screenshot mode or the roster rig: `-DuskScreenshotScreen` is routed.
    static var routesScreens: Bool { isActive || isRosterRig }

    /// `-DuskScreenshotSignedOut YES` (without screenshot mode): start on the
    /// sign-in screen without reading a stored sign-in, for UI captures.
    static let startsSignedOut = UserDefaults.standard.bool(forKey: "DuskScreenshotSignedOut")

    /// Fake account token. The mock server accepts any token.
    static let accountToken = "dusk-screenshot-demo-token"

    /// Replacement for `https://plex.tv`, e.g. `http://127.0.0.1:47400`.
    static var plexTVBase: String? {
        guard isActive || isRosterRig else { return nil }
        return defaults.string(forKey: Key.plexTV)?.nilIfEmpty
    }

    /// `-DuskScreenshotJellyfin <url>`: start signed in to the Jellyfin mock
    /// (`scripts/jellyfin/mock_jellyfin.py`) at that address instead of the
    /// Plex mock. The user, server and token are fixed; the mock maps them.
    static var jellyfinBaseURL: URL? {
        guard isActive else { return nil }
        return defaults.string(forKey: Key.jellyfin)?.nilIfEmpty.flatMap(URL.init(string:))
    }

    /// `-DuskScreenshotJellyfinBesidePlex YES` (with `-DuskScreenshotJellyfin`):
    /// the Plex demo account stays signed in and the Jellyfin user joins it as
    /// a second account, both in memory, for screens that show a mixed roster
    /// (Settings accounts, Server Priority).
    static var keepsPlexBesideJellyfin: Bool {
        guard isActive, jellyfinBaseURL != nil else { return false }
        return defaults.bool(forKey: Key.jellyfinBesidePlex)
    }

    /// `-DuskScreenshotJellyfinServerName` / `-DuskScreenshotJellyfinUserName`:
    /// the names the in-memory Jellyfin account shows (default "Jellyfin" and
    /// "Demo"), as a real sign-in would have stored them.
    static var jellyfinServerName: String {
        defaults.string(forKey: Key.jellyfinServerName)?.nilIfEmpty ?? "Jellyfin"
    }

    static var jellyfinUserName: String {
        defaults.string(forKey: Key.jellyfinUserName)?.nilIfEmpty ?? "Demo"
    }

    /// `-DuskScreenshotSettingsCategory <SettingsIOSCategory raw value>`: the
    /// iPad Settings sidebar starts on that category (e.g. `libraries` for
    /// Server Priority) instead of Playback.
    static var settingsCategory: String? {
        guard isActive else { return nil }
        return defaults.string(forKey: Key.settingsCategory)?.nilIfEmpty
    }

    /// Must match `SERVER_PLACEHOLDER` / `USER_PLACEHOLDER` in the mock.
    static let jellyfinServerID = "feedfacefeedfacefeedfacefeedface"
    static let jellyfinUserID = "5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e"

    /// Replacement for `https://discover.provider.plex.tv` (the Watchlist):
    /// the mock's `/discover` prefix.
    static var discoverBase: String? {
        plexTVBase.map { "\($0)/discover" }
    }

    static var searchQuery: String? {
        guard isActive, screen == .search else { return nil }
        return defaults.string(forKey: Key.search)?.nilIfEmpty
    }

    /// `-DuskScreenshotMute 1`: the engines play muted, so simulator playback
    /// runs never make a sound on the host Mac (string check: launch-arg
    /// bools are unreliable). Also honoured outside screenshot mode, for
    /// `DebugPlaybackLink` runs against a real server.
    static var mutesPlayback: Bool {
        guard let value = defaults.string(forKey: Key.mute) else { return false }
        return ["1", "yes", "true"].contains(value.lowercased())
    }

    /// `-DuskScreenshotHDRDisplay 1`: the remux ladder treats the display as
    /// HDR-capable, so G6 reaches the Atmos / HDR / Dolby Vision remux
    /// decisions on a simulator, whose display AVPlayer reports as SDR.
    /// Also honoured outside screenshot mode, like `mutesPlayback`.
    static var forcesHDRDisplay: Bool {
        guard let value = defaults.string(forKey: Key.hdrDisplay) else { return false }
        return ["1", "yes", "true"].contains(value.lowercased())
    }

    /// `-DuskScreenshotIPTVPlaylist <m3u url>` (plus optional `…IPTVGuide`,
    /// `…IPTVName`, `…IPTVHeaderValue`) seeds one IPTV source when the
    /// profile has none, so a run starts with channels in Live TV.
    /// `-DuskScreenshotIPTVServer <url> -DuskScreenshotIPTVUsername <u>
    /// -DuskScreenshotIPTVPassword <p>` seeds a server login instead.
    static var seededIPTVSource: (source: IPTVSource, headerValue: String?, password: String?)? {
        guard isActive else { return nil }
        if let server = defaults.string(forKey: Key.iptvServer).flatMap(IPTVServerLogin.serverURL(from:)),
           let username = defaults.string(forKey: Key.iptvUsername)?.nilIfEmpty {
            let source = IPTVSource(
                name: defaults.string(forKey: Key.iptvName)?.nilIfEmpty ?? "IPTV",
                playlistURL: server,
                serverUsername: username
            )
            return (source, nil, defaults.string(forKey: Key.iptvPassword))
        }
        guard let playlist = defaults.string(forKey: Key.iptvPlaylist).flatMap(M3UParser.httpURL) else { return nil }
        let headerValue = defaults.string(forKey: Key.iptvHeaderValue)?.nilIfEmpty
        let source = IPTVSource(
            name: defaults.string(forKey: Key.iptvName)?.nilIfEmpty ?? "IPTV",
            playlistURL: playlist,
            guideURL: defaults.string(forKey: Key.iptvGuide).flatMap(M3UParser.httpURL),
            headerName: headerValue == nil ? nil : IPTVSource.defaultHeaderName
        )
        return (source, headerValue, nil)
    }

    /// `-DuskScreenshotIPTVCheckLogin YES`: the source editor checks its
    /// server login as soon as it opens (and never saves), so the login
    /// error shows in a capture.
    static var checksIPTVLoginOnAppear: Bool {
        isActive && ["1", "yes", "true"].contains(defaults.string(forKey: "DuskScreenshotIPTVCheckLogin")?.lowercased() ?? "")
    }

    /// `-DuskScreenshotIPTVChannel <n>`: with `-DuskScreenshotScreen
    /// iptvPlayer`, plays the n-th channel of the first IPTV source.
    static var iptvChannelIndex: Int {
        defaults.integer(forKey: Key.iptvChannel)
    }

    /// `-DuskScreenshotIPTVCatchUpHoursAgo <h>`: with `iptvPlayer`, plays
    /// back (catch-up) the programme that was on `h` hours ago instead of
    /// the channel live.
    static var iptvCatchUpHoursAgo: Int? {
        guard isActive, defaults.object(forKey: Key.iptvCatchUpHoursAgo) != nil else { return nil }
        return defaults.integer(forKey: Key.iptvCatchUpHoursAgo)
    }

    /// `-DuskScreenshotGuideMoves "down,down,right"`: remote presses the tvOS
    /// grid guide replays once it has loaded (focus starts on the first row).
    static var guideMoves: [String]? {
        guard isActive, let value = defaults.string(forKey: Key.guideMoves)?.nilIfEmpty else { return nil }
        return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// `-DuskScreenshotGuideOffsetMinutes 120`: the iOS grid guide opens
    /// scrolled that far forward in time.
    static var guideOffsetMinutes: Int? {
        guard isActive, defaults.object(forKey: Key.guideOffset) != nil else { return nil }
        return defaults.integer(forKey: Key.guideOffset)
    }

    /// `-DuskScreenshotGuideRow 6000`: the iOS grid guide scrolls down to
    /// that channel row a second after it opens, then 100 rows further a
    /// second later (checks the windowed rows follow a scroll).
    static var guideRow: Int? {
        guard isActive, defaults.object(forKey: Key.guideRow) != nil else { return nil }
        return defaults.integer(forKey: Key.guideRow)
    }

    /// Keeps the player HUD on screen instead of auto-hiding it.
    static var keepsPlayerHUD: Bool {
        isActive && defaults.bool(forKey: Key.keepHUD)
    }

    /// Base URL of a demo Seerr (`-DuskScreenshotSeerr http://127.0.0.1:47404`).
    /// `SeerrService` then acts as signed in to it without touching the Keychain.
    static var seerrBaseURL: URL? {
        guard isActive else { return nil }
        return defaults.string(forKey: Key.seerr)?.nilIfEmpty.flatMap(URL.init(string:))
    }

    /// Replacement for `https://api.trakt.tv` (`-DuskScreenshotTrakt
    /// http://127.0.0.1:47420`), a mock answering the device flow.
    static var traktAPIBase: URL? {
        guard isActive else { return nil }
        return defaults.string(forKey: Key.trakt)?.nilIfEmpty.flatMap(URL.init(string:))
    }

    /// `-DuskScreenshotTraktSignIn 1`: Settings › Trakt starts the device-code
    /// sign-in as soon as it opens (string check: launch-arg bools are unreliable).
    static var startsTraktSignIn: Bool {
        guard isActive, let value = defaults.string(forKey: Key.traktSignIn) else { return false }
        return ["1", "yes", "true"].contains(value.lowercased())
    }

    /// `-DuskScreenshotUpNext <seconds>`: a player shot of an episode raises the
    /// full-screen Up Next screen for the next one, and every Up Next countdown
    /// stops at that many seconds instead of starting the next episode.
    static var frozenUpNextSeconds: Int? {
        guard isActive, defaults.object(forKey: Key.upNext) != nil else { return nil }
        return max(defaults.integer(forKey: Key.upNext), 1)
    }

    /// The day Home and library recommendations seed their daily rotation
    /// with. Pinned in screenshot mode so the same rows load on every day;
    /// `-DuskScreenshotRecommendationDay yyyy-MM-dd` picks another.
    static var recommendationDay: String? {
        guard isActive || isRosterRig else { return nil }
        return defaults.string(forKey: Key.recommendationDay)?.nilIfEmpty ?? "2026-01-01"
    }

    /// `-DuskScreenshotHeroIndex <n>`: the iOS/iPadOS Home hero opens on that
    /// item instead of the first (rotation is off in screenshot mode).
    static var heroIndex: Int? {
        guard isActive, defaults.object(forKey: Key.heroIndex) != nil else { return nil }
        return max(defaults.integer(forKey: Key.heroIndex), 0)
    }

    /// `-DuskScreenshotHeroRotation <seconds>`: the Home hero auto-rotates
    /// in screenshot mode (it holds its page otherwise), at that interval.
    static var heroRotationSeconds: Double? {
        guard isActive, defaults.object(forKey: Key.heroRotation) != nil else { return nil }
        return max(defaults.double(forKey: Key.heroRotation), 0.5)
    }

    enum Screen: String {
        case home, movies, shows, photos, library, collections, detail, search, player, downloads, settings, serverPriority, hiddenLibraries, supporter, icons
        /// Settings › Server Priority › Connection Diagnostics.
        case connectionDiagnostics
        /// Settings › Trakt.
        case trakt
        /// Settings › Live TV › IPTV Sources; the Live TV tab; an IPTV
        /// channel playing (`-DuskScreenshotIPTVChannel`).
        case iptvSources, liveTV, iptvPlayer
        /// Add IPTV Source with Server Login picked; the editor of the first
        /// IPTV source.
        case iptvAddLogin, iptvEditSource
        /// The n-th channel (`-DuskScreenshotIPTVChannel`) of the server's
        /// Plex Live TV lineup, tuned and playing.
        case plexLivePlayer
        /// The Playlists tab; `playlist` opens `-DuskScreenshotItem <playlist
        /// itemID>`; `playlistPlay` plays it from item
        /// `-DuskScreenshotPlaylistStart <n>`; `addToPlaylist` opens the
        /// item's detail page with the Add to Playlist sheet over it.
        case playlists, playlist, playlistPlay, addToPlaylist
        /// `-DuskScreenshotSeerrSeason <tmdbID>:<season>`: that Seerr season
        /// page, pushed over the Plex show `-DuskScreenshotItem` when given.
        case seerrSeason
    }

    static var screen: Screen? {
        guard routesScreens else { return nil }
        return defaults.string(forKey: Key.screen).flatMap(Screen.init(rawValue:))
    }

    struct Destination {
        var tab: MainTabItem = .home
        var routes: [AppNavigationRoute] = []
        var playID: MediaItemID?
        var playOffsetMilliseconds: Int?
        var sheet: Sheet?
        var addToPlaylist: AddToPlaylistTarget?
        /// Play this playlist from `playlistStart`.
        var playlistID: MediaItemID?
        var playlistStart = 0
        /// Play this channel of the first IPTV source.
        var iptvChannelIndex: Int?
        /// Tune this channel of the Plex Live TV lineup.
        var plexLiveChannelIndex: Int?
    }

    enum Sheet: String, Identifiable {
        case supporter, icons
        var id: String { rawValue }
    }

    /// The sheet the screenshot run asked for, once the shell has routed.
    @MainActor static var pendingSheet: Sheet?

    @MainActor private static var hasRouted = false
    @MainActor private static var hasOpenedPhotoViewer = false

    /// `-DuskScreenshotPhotoViewer <n>`: the photo grid opens the viewer on
    /// its n-th photo or clip. Handed out once.
    /// `-DuskScreenshotPhotoSlideshow YES`: that viewer starts as a slideshow.
    static var startsPhotoSlideshow: Bool {
        isActive && defaults.bool(forKey: Key.photoSlideshow)
    }

    @MainActor
    /// With `-DuskScreenshotPhotoAlbum` only that album's grid opens it, not
    /// the library root underneath.
    static func consumePhotoViewerIndex(inAlbum: Bool) -> Int? {
        guard isActive, !hasOpenedPhotoViewer, defaults.object(forKey: Key.photoViewer) != nil,
              inAlbum == (defaults.string(forKey: Key.photoAlbum)?.nilIfEmpty != nil) else { return nil }
        hasOpenedPhotoViewer = true
        return max(defaults.integer(forKey: Key.photoViewer), 0)
    }

    /// Resolves the requested screen once the demo server is connected and its
    /// libraries are known. Returns nil until then, and after it has routed once.
    @MainActor
    static func consumeDestination(
        media: MediaService,
        libraries: [Library],
        downloadManager: DownloadManager
    ) async -> Destination? {
        guard routesScreens, !hasRouted, let screen,
              media.pool.primary != nil,
              !libraries.isEmpty else { return nil }

        // Photo sections only join the list once counted non-empty.
        if screen == .photos, !libraries.contains(where: { $0.libraryType == .photo }) { return nil }

        // The demo servers hand out globally unique rating keys, so an item is
        // found by asking each connected server for it.
        var item: MediaItemID?
        if [.playlist, .playlistPlay].contains(screen),
           let itemID = defaults.string(forKey: Key.item)?.nilIfEmpty,
           let primary = media.pool.primary?.serverID {
            // A playlist is not library metadata; the demo has one server.
            item = MediaItemID(serverID: primary, itemID: itemID)
        } else if let itemID = defaults.string(forKey: Key.item)?.nilIfEmpty {
            guard let serverID = await server(holding: itemID, media: media) else { return nil }
            item = MediaItemID(serverID: serverID, itemID: itemID)
        }
        hasRouted = true
        if isRosterRig {
            rigLogger.notice("roster: routed \(screen.rawValue, privacy: .public)")
        }

        await queueRequestedDownloads(media: media, downloadManager: downloadManager)
        await seedRequestedDownloads(media: media, downloadManager: downloadManager)

        let itemType = defaults.string(forKey: Key.itemType)
            .flatMap { MediaKind(rawValue: $0) } ?? .movie

        var destination = Destination()
        switch screen {
        case .home:
            break
        case .movies:
            destination.tab = .library(.movie)
        case .shows:
            destination.tab = .library(.show)
        case .photos:
            // `-DuskScreenshotPhotoAlbum <itemID>:<title>` opens that album
            // of the first photo library.
            destination.tab = .library(.photo)
            if let value = defaults.string(forKey: Key.photoAlbum)?.nilIfEmpty,
               let library = libraries.first(where: { $0.libraryType == .photo }) {
                let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
                destination.routes = [.photoAlbum(PhotoAlbumRoute(
                    library: library,
                    itemID: parts[0],
                    title: parts.count > 1 ? parts[1] : "Album"
                ))]
            }
        case .library:
            let type = itemType == .show ? LibraryKind.show : .movie
            destination.tab = .library(type)
            // `-DuskScreenshotLibrary <title>` picks one by name.
            let title = defaults.string(forKey: Key.library)?.nilIfEmpty
            if let library = libraries.first(where: { $0.libraryType == type && (title.map($0.title.localizedCaseInsensitiveContains) ?? true) }) {
                destination.routes = [.library(library)]
            }
        case .collections:
            // `-DuskScreenshotItemType show` for the TV library's.
            let type = itemType == .show ? LibraryKind.show : .movie
            destination.tab = .library(type)
            if let library = libraries.first(where: { $0.libraryType == type }) {
                destination.routes = [.libraryCollections(library)]
            }
        case .seerrSeason:
            if let item {
                destination.routes = [.media(type: .show, id: item)]
            }
            let parts = (defaults.string(forKey: Key.seerrSeason) ?? "").split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 {
                destination.routes.append(.seerrSeason(tvID: parts[0], seasonNumber: parts[1]))
            }
        case .detail:
            if let item {
                destination.routes = [.media(type: itemType, id: item)]
            }
        case .search:
            #if os(tvOS)
            destination.tab = .search
            #else
            destination.routes = [.search]
            #endif
        case .player:
            destination.playID = item
            destination.playOffsetMilliseconds = defaults.object(forKey: Key.playOffset) == nil
                ? nil
                : Int(defaults.double(forKey: Key.playOffset) * 1000)
        case .downloads:
            destination.tab = .downloads
        case .settings:
            destination.tab = .settings
        case .serverPriority:
            destination.tab = .settings
            destination.routes = [.screenshotServerPriority]
        case .connectionDiagnostics:
            destination.tab = .settings
            destination.routes = [.screenshotServerPriority, .screenshotConnectionDiagnostics]
        case .hiddenLibraries:
            destination.tab = .settings
            destination.routes = [.screenshotHiddenLibraries]
        case .trakt:
            destination.tab = .settings
            destination.routes = [.screenshotTrakt]
        case .iptvSources:
            destination.tab = .settings
            destination.routes = [.screenshotIPTVSources]
        case .iptvAddLogin:
            destination.tab = .settings
            destination.routes = [.screenshotIPTVSources, .screenshotIPTVSourceEditor(editsFirst: false)]
        case .iptvEditSource:
            destination.tab = .settings
            destination.routes = [.screenshotIPTVSources, .screenshotIPTVSourceEditor(editsFirst: true)]
        case .liveTV:
            destination.tab = .liveTV
        case .iptvPlayer:
            destination.tab = .liveTV
            destination.iptvChannelIndex = iptvChannelIndex
        case .plexLivePlayer:
            destination.tab = .liveTV
            destination.plexLiveChannelIndex = iptvChannelIndex
        case .supporter:
            destination.tab = .settings
            destination.sheet = .supporter
        case .icons:
            destination.tab = .settings
            destination.sheet = .icons
        case .playlists:
            destination.tab = .playlists
        case .playlist:
            destination.tab = .playlists
            if let item {
                destination.routes = [.playlist(id: item)]
            }
        case .playlistPlay:
            destination.tab = .playlists
            if let item {
                destination.routes = [.playlist(id: item)]
                destination.playlistID = item
                destination.playlistStart = defaults.integer(forKey: "DuskScreenshotPlaylistStart")
            }
        case .addToPlaylist:
            if let item {
                destination.routes = [.media(type: itemType, id: item)]
                let details = try? await media.getMediaDetails(itemID: item.itemID, serverID: item.serverID)
                destination.addToPlaylist = details.flatMap(AddToPlaylistTarget.init(details:))
                    ?? AddToPlaylistTarget(id: item, type: itemType, title: "Item")
            }
        }
        return destination
    }

    @MainActor
    private static func server(holding itemID: String, media: MediaService) async -> String? {
        for connection in media.pool.connections {
            if (try? await media.getMediaDetails(itemID: itemID, serverID: connection.serverID)) != nil {
                return connection.serverID
            }
        }
        return nil
    }

    /// `-DuskScreenshotDownloads movie:1001,episode:2011` queues real
    /// downloads from the demo server. `movie:1001@p720` asks for that
    /// conversion quality (`DownloadQuality` raw value) instead of Original.
    @MainActor
    private static func queueRequestedDownloads(media: MediaService, downloadManager: DownloadManager) async {
        let qualities = Dictionary(
            (defaults.string(forKey: Key.downloads) ?? "").split(separator: ",").compactMap { entry -> (String, DownloadQuality)? in
                let parts = entry.split(separator: "@").map(String.init)
                guard parts.count == 2, let quality = DownloadQuality(rawValue: parts[1]),
                      let itemID = parts[0].split(separator: ":").last else { return nil }
                return (String(itemID), quality)
            },
            uniquingKeysWith: { first, _ in first }
        )
        for (type, id) in await downloadEntries(Key.downloads, media: media) {
            guard downloadManager.record(for: id) == nil else { continue }
            await downloadManager.queueDownload(id: id, type: type, quality: qualities[id.itemID])
        }
    }

    /// `-DuskScreenshotSeedDownloads movie:1001,season:2010` records finished
    /// downloads (metadata and artwork from the demo server, a placeholder
    /// file), so the Downloads tab is full without waiting on URLSession.
    @MainActor
    private static func seedRequestedDownloads(media: MediaService, downloadManager: DownloadManager) async {
        for (type, id) in await downloadEntries(Key.seedDownloads, media: media) {
            await downloadManager.seedCompletedDownloadForScreenshot(id: id, type: type)
        }
    }

    @MainActor
    private static func downloadEntries(_ key: String, media: MediaService) async -> [(MediaKind, MediaItemID)] {
        guard let spec = defaults.string(forKey: key)?.nilIfEmpty else { return [] }
        var entries: [(MediaKind, MediaItemID)] = []
        for entry in spec.split(separator: ",") {
            let parts = entry.split(separator: "@")[0].split(separator: ":").map(String.init)
            guard parts.count == 2, let type = MediaKind(rawValue: parts[0]),
                  let serverID = await server(holding: parts[1], media: media) else { continue }
            entries.append((type, MediaItemID(serverID: serverID, itemID: parts[1])))
        }
        return entries
    }
}

#if os(tvOS)
extension ScreenshotMode {
    @MainActor private static var hasReplayedTVInputs = false

    /// `-DuskScreenshotTVInputs "wait:4000,select,down,right"` feeds the tvOS
    /// player HUD synthetic Siri Remote input once, as if pressed. Tokens:
    /// up/down/left/right, select, menu, tap, playpause, wait:<ms>,
    /// panel:<info|audio|subtitles|quality|speed|chapters>, pan:<points> (a
    /// slow swipe of that many points, which leaves the HUD scrubbing, or
    /// moves the selection when it is on the action row).
    @MainActor
    static func replayTVRemoteInputs(into controller: PlayerTVHUDController) {
        guard isActive, !hasReplayedTVInputs,
              let script = defaults.string(forKey: "DuskScreenshotTVInputs")?.nilIfEmpty else { return }
        hasReplayedTVInputs = true
        Task { @MainActor in
            for token in script.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts[0] {
                case "wait":
                    try? await Task.sleep(for: .milliseconds(Int(parts.count > 1 ? parts[1] : "500") ?? 500))
                    continue
                case "up", "down", "left", "right":
                    let arrow: PlayerTVArrow = switch parts[0] {
                    case "up": .up
                    case "down": .down
                    case "left": .left
                    default: .right
                    }
                    controller.handle(.arrowDown(arrow))
                    try? await Task.sleep(for: .milliseconds(60))
                    controller.handle(.arrowUp(arrow))
                case "select": controller.handle(.select)
                case "menu": controller.handle(.menu)
                case "tap": controller.handle(.touchTap)
                case "playpause": controller.handle(.playPause)
                case "panel":
                    controller.openPanel(parts.count > 1 ? PlayerTVPanelTab(rawValue: parts[1]) : nil)
                case "pan":
                    let distance = CGFloat(Double(parts.count > 1 ? parts[1] : "200") ?? 200)
                    controller.handle(.panBegan)
                    for step in 1...10 {
                        try? await Task.sleep(for: .milliseconds(30))
                        controller.handle(.panChanged(translationX: distance * CGFloat(step) / 10, velocityX: 0))
                    }
                    controller.handle(.panEnded)
                default:
                    continue
                }
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }
}
#endif

#if os(iOS)
extension ScreenshotMode {
    /// Search shots show the field as a user leaves it after typing: active,
    /// query in place, keyboard dismissed (results visible).
    @MainActor
    static func presentSearchField(_ isPresented: Binding<Bool>) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            isPresented.wrappedValue = true
            try? await Task.sleep(for: .milliseconds(1200))
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
            )
        }
    }
}
#else
extension ScreenshotMode {
    @MainActor
    static func presentSearchField(_ isPresented: Binding<Bool>) {}
}
#endif

#if os(iOS)
extension ScreenshotMode {
    @MainActor private static var hasOpenedPlayerSheet = false

    /// `-DuskScreenshotPlayerSheet audio|subtitles` opens that player picker
    /// once the tracks are in, and leaves it open (nothing is selected).
    @MainActor
    static func openRequestedPlayerSheet(in viewModel: PlayerViewModel) {
        guard isActive, !hasOpenedPlayerSheet,
              let sheet = defaults.string(forKey: Key.playerSheet)?.nilIfEmpty else { return }
        let isSubtitles = sheet == "subtitles"
        guard isSubtitles ? !viewModel.subtitleTracks.isEmpty : viewModel.audioTracks.count > 1 else { return }
        hasOpenedPlayerSheet = true
        Task { @MainActor in
            // Lets the Plex metadata merge and automatic selection settle.
            try? await Task.sleep(for: .seconds(2))
            if isSubtitles {
                viewModel.showSubtitlePicker = true
            } else {
                viewModel.showAudioPicker = true
            }
        }
    }
}
#endif

/// Presents the Supporter page or the App Icon picker for a screenshot run.
struct ScreenshotSheetPresenter: ViewModifier {
    @State private var sheet: ScreenshotMode.Sheet?

    func body(content: Content) -> some View {
        content
            .task {
                guard ScreenshotMode.isActive else { return }
                for _ in 0..<240 {
                    if let pending = ScreenshotMode.pendingSheet {
                        // Let the tab switch settle before the sheet slides up.
                        try? await Task.sleep(for: .milliseconds(600))
                        sheet = pending
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            .duskPopUp(item: $sheet) { sheet in
                switch sheet {
                case .supporter:
                    #if os(tvOS)
                    // tvOS would scroll down to the first focusable purchase
                    // row; the capture wants the top of the page.
                    SupporterView(context: .settings)
                        .scrollDisabled(true)
                    #else
                    SupporterView(context: .settings)
                    #endif
                case .icons:
                    #if os(iOS)
                    AppIconPickerView()
                    #else
                    SupporterView(context: .settings)
                    #endif
                }
            }
    }
}
// MARK: - Mixed-roster rig (docs/accounts/equal-accounts-plan.md, EA-T1)

extension ScreenshotMode {
    /// One `-DuskScreenshotAccounts` entry: `jellyfin=<server url>`, or
    /// `plex` / `plex=<member>:<pin>` (plex.tv is `-DuskScreenshotPlexTV`;
    /// its mock hands each new PIN the next Plex account of the roster). A
    /// Plex account after the first picks that Plex Home member once, as
    /// Add Server does.
    struct RosterEntry: Equatable {
        enum Kind: String { case plex, jellyfin }
        let kind: Kind
        let url: URL?
        var member: String?
        var memberPIN: String?
    }

    /// `-DuskScreenshotAccounts "plex,jellyfin=http://127.0.0.1:47910"`, in
    /// roster order; nil when absent or malformed.
    static var rosterEntries: [RosterEntry]? {
        guard isRosterRig, let value = defaults.string(forKey: Key.accounts)?.nilIfEmpty else { return nil }
        return parseRoster(value)
    }

    static func parseRoster(_ value: String) -> [RosterEntry]? {
        var entries: [RosterEntry] = []
        for part in value.split(separator: ",") {
            let pieces = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard let first = pieces.first, let kind = RosterEntry.Kind(rawValue: String(first).lowercased()) else {
                return nil
            }
            let value = pieces.count > 1 ? String(pieces[1]) : nil
            switch kind {
            case .jellyfin:
                guard let url = value.flatMap(URL.init(string:)) else { return nil }
                entries.append(RosterEntry(kind: kind, url: url))
            case .plex:
                let member = value?.split(separator: ":", maxSplits: 1).map(String.init)
                entries.append(RosterEntry(kind: kind, url: nil, member: member?.first,
                                           memberPIN: member.flatMap { $0.count > 1 ? $0[1] : nil }))
            }
        }
        return entries.isEmpty ? nil : entries
    }

    private static let rigLogger = Logger(subsystem: "app.dusk", category: "RosterRig")

    /// Logs why the roster rig never routed, for roster.py's screen check.
    @MainActor
    static func logRoutingGaveUp(media: MediaService, libraries: [Library]) {
        guard isRosterRig, !hasRouted, let screen else { return }
        let primary = media.pool.primary != nil
        rigLogger.error("roster: never routed \(screen.rawValue, privacy: .public) (primary \(primary, privacy: .public), \(libraries.count, privacy: .public) libraries)")
    }

    @MainActor private static var hasSignedInRoster = false

    /// The roster rig's sign-in: on a launch with no stored account, signs in
    /// to every `-DuskScreenshotAccounts` entry in order, through the same
    /// flows and stores as the sign-in screens. With accounts stored it does
    /// nothing, so the launch is a real restore. Runs once per process.
    @MainActor
    static func signInRoster(media: MediaService) async {
        guard !hasSignedInRoster, let entries = rosterEntries else { return }
        hasSignedInRoster = true
        let stored = media.signedInAccounts.count
        guard stored == 0 else {
            rigLogger.notice("roster: \(stored, privacy: .public) stored account(s), restoring")
            return
        }
        for (index, entry) in entries.enumerated() {
            do {
                try await signIn(entry, isFirst: index == 0, media: media)
                rigLogger.notice("roster: signed in \(entry.kind.rawValue, privacy: .public) #\(index, privacy: .public)")
            } catch {
                rigLogger.error("roster: \(entry.kind.rawValue, privacy: .public) #\(index, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                return
            }
        }
    }

    private struct RigError: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor
    private static func signIn(_ entry: RosterEntry, isFirst: Bool, media: MediaService) async throws {
        switch entry.kind {
        case .jellyfin:
            guard let flow = media.jellyfinSignInFlow, let url = entry.url else {
                throw RigError(description: "no Jellyfin sign-in")
            }
            let server = try await flow.connect(to: url.absoluteString)
            let result = try await flow.signIn(to: server, username: "duskcompare", password: "")
            if isFirst {
                try await media.completeJellyfinSignIn(result)
            } else {
                try await media.linkJellyfinAccount(result)
            }
        case .plex:
            let flow = media.plexSignInFlow
            let pin = try await flow.generatePin()
            var approved: String?
            for _ in 0..<20 {
                approved = try await flow.checkPin(pin.id)
                if approved != nil { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            guard let token = approved else { throw RigError(description: "plex.tv PIN never approved") }
            if isFirst {
                // The signed-out sign-in screen's ending.
                media.completeSignIn(flow.storedAccount(), credential: token)
                return
            }
            // Add Server's ending: the one-time member pick, then the roster.
            guard let name = entry.member else {
                try await media.addAccount(try await flow.result(token: token))
                return
            }
            guard let member = try await flow.homeUsers(token: token).first(where: { $0.displayName == name }) else {
                throw RigError(description: "no Plex Home member \(name)")
            }
            let memberToken = try await flow.memberToken(for: member, pin: entry.memberPIN, token: token)
            try await media.addAccount(try await flow.result(token: token, member: member, memberToken: memberToken))
        }
    }
}
#endif
