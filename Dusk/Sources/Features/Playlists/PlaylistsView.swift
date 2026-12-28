import SwiftUI

/// The Playlists tab: the account's video playlists on every connected
/// server, as square cards with Plex's mosaic. Shown only while the account
/// has one (`MainTabView.dataDrivenTabTypes`).
struct PlaylistsView: View {
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            PlaylistsRootContent()
                .duskAppNavigationDestinations()
        }
    }
}

struct PlaylistsRootContent: View {
    @Environment(MediaService.self) private var media
    @Environment(PlaybackCoordinator.self) private var playback
    @State private var renaming: Playlist?
    @State private var renameText = ""
    @State private var deleting: Playlist?
    @State private var actionError: String?

    private let horizontalPadding: CGFloat = DuskPosterMetrics.gridHorizontalPadding

    #if os(macOS)
    private static let emptyMessage = "Right-click any movie or episode and choose Add to Playlist."
    #else
    private static let emptyMessage = "Long-press any movie or episode and choose Add to Playlist."
    #endif

    private var store: PlaylistStore { media.playlists }
    private var actions: PlaylistActions { PlaylistActions(media: media) }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if store.playlists.isEmpty {
                switch store.state {
                case .idle, .loading:
                    FeatureLoadingView()
                case .failed(let message):
                    FeatureErrorView(message: message) {
                        Task { await media.loadPlaylists(force: true) }
                    }
                case .loaded:
                    FeatureEmptyStateView(
                        systemImage: LibraryKind.playlists.systemImage,
                        title: "No playlists",
                        message: Self.emptyMessage
                    )
                    .padding(.horizontal, 24)
                }
            } else {
                grid
            }
        }
        .duskNavigationTitle("Playlists")
        .duskNavigationBarTitleDisplayModeLarge()
        .task {
            await media.loadPlaylists()
        }
        // `presenting:` hands the playlist to the button: dismissing the alert
        // clears `renaming`/`deleting` before the button's action runs.
        .alert("Rename Playlist", isPresented: renameBinding, presenting: renaming) { playlist in
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let title = renameText
                Task { await rename(playlist, to: title) }
            }
        }
        .confirmationDialog(
            deleting.map { "Delete “\($0.title)”?" } ?? "",
            isPresented: deleteBinding,
            titleVisibility: .visible,
            presenting: deleting
        ) { playlist in
            Button("Delete Playlist", role: .destructive) {
                Task { await delete(playlist) }
            }
        } message: { playlist in
            Text("This removes the playlist from \(media.serverProductName(for: playlist.serverID)) on every device. The movies and episodes in it stay in your library.")
        }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    private var grid: some View {
        GeometryReader { geometry in
            let layout = AdaptivePosterGridLayout.make(
                containerWidth: geometry.size.width,
                horizontalPadding: horizontalPadding,
                gridSpacing: DuskPosterMetrics.gridSpacing,
                preferredPosterWidth: DuskPosterMetrics.gridPreferredWidth * 1.3,
                minimumColumnCount: 2
            )

            ScrollView {
                LazyVGrid(columns: layout.columns, spacing: DuskPosterMetrics.gridRowSpacing) {
                    ForEach(store.playlists) { playlist in
                        card(playlist, width: layout.posterWidth)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
            .refreshable {
                await media.loadPlaylists(force: true)
            }
        }
    }

    private func card(_ playlist: Playlist, width: CGFloat) -> some View {
        let side = Int(width.rounded(.up))
        return PosterNavigationCard(
            route: .playlist(id: playlist.id),
            imageURL: media.imageURL(
                for: ArtworkRef(serverID: playlist.serverID, path: playlist.artworkPath),
                size: ImageSize(width: side, height: side)
            ),
            title: playlist.title,
            subtitle: subtitle(for: playlist),
            width: width,
            imageAspectRatio: 1
        ) {
            Button {
                Task { await play(playlist, shuffled: false) }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            Button {
                Task { await play(playlist, shuffled: true) }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            PinPlaylistToHomeButton(playlist: playlist)
            if !playlist.smart {
                Button {
                    renameText = playlist.title
                    renaming = playlist
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
            }
            Button(role: .destructive) {
                deleting = playlist
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    /// `12 items · 18 h`, `· Smart` for smart playlists, and the server's
    /// name only when playlists come from more than one server.
    private func subtitle(for playlist: Playlist) -> String? {
        var parts: [String] = []
        if let count = playlist.episodeCount {
            parts.append(count == 1 ? "1 item" : "\(count) items")
        }
        if let duration = MediaTextFormatter.compactDuration(milliseconds: playlist.duration) {
            parts.append(duration)
        }
        if playlist.smart {
            parts.append("Smart")
        }
        if store.spansMultipleServers, let serverID = playlist.serverID {
            parts.append(media.pool.displayName(for: serverID))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func play(_ playlist: Playlist, shuffled: Bool) async {
        do {
            guard let queue = try await actions.queue(for: playlist, shuffled: shuffled).queue else {
                actionError = "“\(playlist.title)” has nothing Dusk can play."
                return
            }
            await playback.playQueue(queue, fromStart: shuffled)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func rename(_ playlist: Playlist, to title: String) async {
        do {
            _ = try await actions.rename(playlist, to: title)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func delete(_ playlist: Playlist) async {
        do {
            try await actions.delete(playlist)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }
}
