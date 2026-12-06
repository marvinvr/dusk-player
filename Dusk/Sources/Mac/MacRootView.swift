#if os(macOS)
import SwiftUI

/// The Mac's main window once the Plex session is ready: the counterpart of
/// `MainTabView`, as a sidebar shell instead of a tab bar.
///
/// - A `NavigationSplitView` whose sidebar lists Home, the content
///   destinations `MainTabView` derives (library types, Live TV, Playlists, in
///   the user's library order and visibility from `UserPreferences`) and
///   Downloads, under a sidebar search field (Music/TV style): typing shows
///   the Search destination in the detail area. Settings is the Settings
///   scene (⌘,), not a destination.
/// - Back/forward live in the toolbar's navigation area (and Go › Back ⌘[ /
///   Forward ⌘]); the stacks' own back button is hidden
///   (`macShellBackButtonHidden()`), so there is one pair, like the TV app.
/// - One `NavigationStack(path:)` per destination, the same shared root views
///   and `AppNavigationRoute` destinations iOS uses. Paths live in
///   `MacShellRouter`, which the menu bar drives (`MacCommands`).
/// - The player (`MacPlayerView`) covers the whole window, sidebar and toolbar
///   included, while `PlaybackCoordinator.showPlayer` is true; it runs the iOS
///   cover's `onDismiss` teardown itself when it unmounts.
struct MacRootView: View {
    @Environment(MediaService.self) var media
    @Environment(PlaybackCoordinator.self) var playback
    @Environment(DownloadManager.self) var downloadManager
    @Environment(UserPreferences.self) private var preferences
    @Environment(IPTVService.self) private var iptvService
    @Environment(MacShellRouter.self) var router
    @Environment(ServerConnectionCoordinator.self) private var connections
    @Environment(LaunchSplashState.self) private var launchSplash
    @Environment(\.scenePhase) private var scenePhase
    @State private var librariesViewModel: LibrariesViewModel?
    @State private var liveTVViewModel: LiveTVViewModel?
    @State var addToPlaylist = AddToPlaylistPresenter()
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @FocusState private var isSearchFieldFocused: Bool
    #if DEBUG
    @State private var isScreenshotUserPickerPresented = MacScreenshotUserPicker.isRequested
    #endif

    var body: some View {
        @Bindable var bindableAddToPlaylist = addToPlaylist
        @Bindable var bindableRouter = router

        ZStack {
            splitView
                // Mounted underneath so every stack keeps its place, but out of
                // reach of the keyboard and VoiceOver while the player is up.
                .disabled(playback.showPlayer)
                .accessibilityHidden(playback.showPlayer)

            if playback.showPlayer {
                MacPlayerView()
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        // Shared pages pick their iPad layout from a regular width class; a
        // Mac window is always that, whatever macOS reports by default.
        .environment(\.horizontalSizeClass, .regular)
        .animation(.easeInOut(duration: 0.2), value: playback.showPlayer)
        .toolbar(playback.showPlayer ? .hidden : .automatic, for: .windowToolbar)
        .environment(addToPlaylist)
        .duskPopUp(item: $bindableAddToPlaylist.target) { target in
            AddToPlaylistSheet(target: target, media: media)
        }
        .sheet(isPresented: homeUserPickerPresented) {
            HomeUserPickerView(
                profiles: media.profiles,
                rememberSelection: media.automaticHomeSignIn,
                onComplete: { router.isHomeUserPickerPresented = false },
                onCancel: { router.isHomeUserPickerPresented = false }
            )
            .frame(minWidth: 520, minHeight: 440)
        }
        #if DEBUG
        .sheet(isPresented: $isScreenshotUserPickerPresented) {
            HomeUserPickerView(
                profiles: MacScreenshotUserPicker.sampleProfiles,
                onComplete: { isScreenshotUserPickerPresented = false },
                onCancel: { isScreenshotUserPickerPresented = false }
            )
            .frame(minWidth: 520, minHeight: 440)
        }
        #endif
        .alert(signOutTitle, isPresented: $bindableRouter.isSignOutConfirmationPresented) {
            if media.accountRows.count > 1 {
                Button("Sign Out of Everything", role: .destructive) {
                    SettingsAccounts.signOutOfEverything(media, downloads: downloadManager)
                }
            } else {
                Button("Sign Out", role: .destructive) {
                    media.signOut()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let message = signOutMessage {
                Text(message)
            }
        }
        .onAppear {
            router.shellDidAppear(session: media.activeProfileID)
            router.updateDestinations(destinations)
        }
        .onDisappear {
            // Closing the window (or a profile switch) unmounts `MacPlayerView`
            // too, whose own `onDisappear` runs the iOS cover's `onDismiss`
            // teardown (`onPlayerDismissed`); it must not run twice.
            router.shellDidDisappear()
        }
        // No server reachable: open Downloads, as `MainTabView` does on iOS,
        // and let the splash go without waiting for Home.
        .onChange(of: connections.showsOfflineDownloads, initial: true) { _, isOffline in
            guard isOffline else { return }
            if router.selection != .downloads { router.activate(.downloads) }
            launchSplash.contentIsReady()
        }
        .onChange(of: destinations) { _, newDestinations in
            router.updateDestinations(newDestinations)
        }
        // Which destinations exist depends on the merged library list, so the
        // shell reloads it whenever the set of connected servers changes: it
        // mounts before the first server is connected.
        .task(id: media.serverContentRevision) {
            if librariesViewModel == nil {
                librariesViewModel = LibrariesViewModel(media: media)
            }
            await librariesViewModel?.loadLibraries()
        }
        // Live TV discovery on its own task, as in `MainTabView`.
        .task(id: media.serverContentRevision) {
            if liveTVViewModel == nil {
                liveTVViewModel = LiveTVViewModel(media: media, iptvService: iptvService)
            }
            iptvService.syncProfile()
            await liveTVViewModel?.discover()
        }
        // Playlists bring their destination in only when the account has one.
        .task(id: media.serverContentRevision) {
            await media.loadPlaylists()
        }
        // The shell remounts per Plex Home profile, so each profile's account
        // languages become the Audio & Subtitles defaults.
        .task {
            if let accountDefaults = await media.fetchAccountLanguageDefaults() {
                preferences.applyPlexAccountLanguageDefaults(accountDefaults)
            }
        }
        // Teaches Siri the recently watched and added titles; see `MainTabView`.
        .task(id: MacSiriCatalogRefreshTrigger(
            revision: media.serverContentRevision,
            isActive: scenePhase == .active,
            hiddenLibraryIDs: media.libraryOrder.hiddenSectionIdentities
        )) {
            guard scenePhase == .active else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await SiriTitleCatalog.shared.refreshIfNeeded(media: media)
        }
        .supporterPromptPresenter()
        #if DEBUG
        .task {
            MacScreenshotCapture.startIfRequested()
            await applyMacScreenshotDestination { librariesViewModel?.libraries ?? [] }
        }
        #endif
    }

    /// The menu's Sign Out: the one account, as before, or every account
    /// while there are several (docs/accounts/equal-accounts-plan.md §5).
    private var signOutTitle: String {
        media.accountRows.count > 1
            ? SettingsAccounts.signOutEverythingTitle
            : "Sign out of \(media.accountProductName)?"
    }

    private var signOutMessage: String? {
        media.accountRows.count > 1
            ? SettingsAccounts.signOutEverythingMessage(downloads: downloadManager)
            : nil
    }

    // MARK: - Split view

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSidebar(
                contentDestinations: contentDestinations,
                showsDownloads: showsDownloads,
                selection: sidebarSelection
            )
        } detail: {
            destinationRoot(for: router.selection)
                // A new identity per destination (and per ⌘R) so a switch
                // shows that destination's own stack and Refresh loads anew.
                .id(MacDestinationIdentity(
                    destination: router.selection,
                    reload: router.reloadRevision(for: router.selection)
                ))
                // One soft edge under the transparent toolbar on every page;
                // hero pages switch it off over their art
                // (`macHeroUnderToolbar()`). The toolbar background stays
                // automatic here and on pushed screens: on macOS 26 that
                // background is this edge effect, and hiding it let scrolled
                // content overprint the title.
                .scrollEdgeEffectStyle(.soft, for: .top)
                .toolbar {
                    // A root screen offers Forward once Back left a screen;
                    // pushed screens carry their own pair
                    // (`macShellBackButtonHidden()`).
                    if !router.canGoBack, router.canGoForward {
                        ToolbarItemGroup(placement: .navigation) {
                            MacShellBackForwardButtons()
                        }
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        // On the split view, not the detail root: pushed screens take their
        // environment from the column, not from their stack's position.
        .environment(\.macShellManagesBackNavigation, true)
        .searchable(text: searchQuery, placement: .sidebar, prompt: "Search")
        .searchFocused($isSearchFieldFocused)
        .onChange(of: router.isSearchFocusRequested, initial: true) { _, isRequested in
            guard isRequested else { return }
            router.isSearchFocusRequested = false
            columnVisibility = .all
            isSearchFieldFocused = true
        }
    }

    private var searchQuery: Binding<String> {
        Binding(
            get: { router.searchQuery },
            set: { router.searchQuery = $0 }
        )
    }

    private var sidebarSelection: Binding<MainTabItem> {
        Binding(
            get: { router.selection },
            set: { router.activate($0) }
        )
    }

    @ViewBuilder
    private func destinationRoot(for destination: MainTabItem) -> some View {
        switch destination {
        case .home:
            HomeView(
                path: router.pathBinding(for: .home),
                isSelected: router.selection == .home,
                liveTVViewModel: resolvedLiveTVViewModel
            )
        case .library(let libraryType):
            if let librariesViewModel {
                LibrariesView(
                    libraryType: libraryType,
                    viewModel: librariesViewModel,
                    path: router.pathBinding(for: destination)
                )
            } else {
                NavigationStack(path: router.pathBinding(for: destination)) {
                    ZStack {
                        Color.duskBackground.ignoresSafeArea()
                        FeatureLoadingView()
                    }
                }
            }
        case .liveTV:
            LiveTVView(viewModel: resolvedLiveTVViewModel, path: router.pathBinding(for: .liveTV))
        case .playlists:
            PlaylistsView(path: router.pathBinding(for: .playlists))
        case .downloads:
            DownloadsView(path: router.pathBinding(for: .downloads))
        case .search:
            SearchView(path: router.pathBinding(for: .search))
        case .settings, .more:
            // Never in the sidebar: Settings is its own scene on the Mac.
            EmptyView()
        }
    }

    // MARK: - Destinations

    /// Everything the sidebar lists, in order; the Go menu numbers these.
    private var destinations: [MainTabItem] {
        var items: [MainTabItem] = [.home] + contentDestinations
        if showsDownloads {
            items.append(.downloads)
        }
        return items
    }

    /// The same derivation as `MainTabView.desiredAvailableTabs`: the library
    /// types the servers offer plus the data-driven destinations, filtered and
    /// ordered by the user's library tab preferences.
    private var contentDestinations: [MainTabItem] {
        let availableLibraryTypes = librariesViewModel?.availableLibraryTypes ?? [.movie, .show]
        return preferences.visibleLibraryTabs(from: availableLibraryTypes + dataDrivenTypes).map { type in
            switch type {
            case .liveTV: MainTabItem.liveTV
            case .playlists: MainTabItem.playlists
            default: MainTabItem.library(type)
            }
        }
    }

    /// Destinations that exist only while a server offers them: Live TV with
    /// a DVR or IPTV source, Playlists once the account has a video playlist.
    private var dataDrivenTypes: [LibraryKind] {
        var types: [LibraryKind] = []
        if liveTVViewModel?.isAvailable == true {
            types.append(.liveTV)
        }
        if media.playlists.hasPlaylists {
            types.append(.playlists)
        }
        return types
    }

    /// Always listed (with its own empty state), like the TV app's
    /// Downloads, so the sidebar keeps its shape as downloads come and go.
    private var showsDownloads: Bool {
        DownloadsFeature.isVisible
    }

    private var resolvedLiveTVViewModel: LiveTVViewModel {
        if let liveTVViewModel {
            return liveTVViewModel
        }
        return LiveTVViewModel(media: media, iptvService: iptvService)
    }

    private var homeUserPickerPresented: Binding<Bool> {
        Binding(
            get: { router.isHomeUserPickerPresented && media.canSwitchProfiles },
            set: { router.isHomeUserPickerPresented = $0 }
        )
    }
}

private struct MacDestinationIdentity: Hashable {
    let destination: MainTabItem
    let reload: Int
}

private struct MacSiriCatalogRefreshTrigger: Equatable {
    let revision: ServerContentRevision
    let isActive: Bool
    let hiddenLibraryIDs: Set<String>
}
#endif
