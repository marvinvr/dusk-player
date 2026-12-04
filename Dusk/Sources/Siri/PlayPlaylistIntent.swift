import AppIntents
import Foundation

// The Shortcuts action "Play Playlist": a playlist picker and a Shuffle toggle.
// See docs/siri.md.

/// A video playlist on one of the user's servers.
///
/// Saved shortcuts store this type's name and its `id`, so neither may change.
struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist")
    static let defaultQuery = PlaylistEntityQuery()

    /// `MediaItemID.storageKey`: server and rating key.
    let id: String
    let title: String
    let serverName: String?

    var displayRepresentation: DisplayRepresentation {
        guard let serverName else { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(serverName)")
    }

    init(id: String, title: String, serverName: String?) {
        self.id = id
        self.title = title
        self.serverName = serverName
    }

    init(_ entry: SiriPlaylistEntry) {
        self.init(id: entry.id.storageKey, title: entry.title, serverName: entry.serverName)
    }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @Dependency private var siri: SiriPlaybackService

    /// A playlist Dusk no longer lists still resolves, so the shortcut runs
    /// and says what is wrong instead of asking for a playlist again.
    @MainActor
    func entities(for identifiers: [PlaylistEntity.ID]) async throws -> [PlaylistEntity] {
        let entries = siri.playlists()
        return identifiers.compactMap { identifier in
            guard let id = MediaItemID(storageKey: identifier) else { return nil }
            return entries.first { $0.id == id }.map(PlaylistEntity.init)
                ?? PlaylistEntity(id: identifier, title: "Playlist", serverName: nil)
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        SiriPlaylistCatalog.entries(siri.playlists(), matching: string).map(PlaylistEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] {
        siri.playlists().map(PlaylistEntity.init)
    }
}

/// Plays a playlist from its first item, in order or shuffled.
struct PlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription(
        "Plays a video playlist from the beginning, in order or shuffled."
    )
    #if os(tvOS)
    static let supportedModes: IntentModes = .foreground(.immediate)
    #else
    static let openAppWhenRun = true
    #endif

    @Parameter(title: "Playlist", requestValueDialog: "Which playlist would you like to play?")
    var playlist: PlaylistEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    @Dependency private var siri: SiriPlaybackService

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") {
            \.$shuffle
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let id = MediaItemID(storageKey: playlist.id) else {
            return .result(dialog: "I couldn’t find that playlist.")
        }
        let reply = await siri.playPlaylist(id: id, title: playlist.title, shuffled: shuffle)
        return .result(dialog: "\(reply)")
    }
}
