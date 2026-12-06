import SwiftUI
#if os(iOS)
#if canImport(UIKit)
import UIKit
#endif
#endif

struct SearchView: View {
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            SearchRootContent()
                .duskAppNavigationDestinations()
        }
    }
}

/// The search screen without its own `NavigationStack`, usable both as the
/// tvOS Search tab root and as an iPhone/iPad toolbar destination.
struct SearchRootContent: View {
    @Environment(MediaService.self) private var media
    @Environment(SeerrService.self) private var seerrService
    @State private var viewModel: SearchViewModel?
    @State private var isSearchPresented = false
    #if os(macOS)
    /// The query comes from the sidebar search field (`MacShellRouter`).
    @Environment(MacShellRouter.self) private var macRouter: MacShellRouter?
    #endif
    #if os(tvOS)
    @State private var resultsIdentity = 0
    @State private var isReturningToKeyboard = false
    #endif

    /// Same words as the empty state's title.
    /// Seerr results join in when it's set up, but the words stay the
    /// accounts' ("Search Plex", "Search Plex and Jellyfin").
    private var searchPrompt: String { Self.prompt(products: media.accountProducts) }

    static func prompt(products: AccountProducts) -> String {
        products.joined.map { "Search \($0)" } ?? "Search"
    }

    /// One product names it; several are "your libraries".
    static func noResultsMessage(products: AccountProducts, query: String, includesSeerr: Bool) -> String {
        let libraries = products.sole ?? "your libraries"
        return includesSeerr
            ? "Nothing in \(libraries) or Seerr matches “\(query)”."
            : "Nothing in \(libraries) matches “\(query)”."
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if let viewModel {
                searchContent(viewModel)
            }
        }
        .duskNavigationTitle("Search")
        .duskNavigationBarTitleDisplayModeLarge()
        .onAppear {
            if viewModel == nil {
                viewModel = SearchViewModel(
                    media: media,
                    seerrService: seerrService
                )
                #if DEBUG && os(macOS)
                if let query = ScreenshotMode.searchQuery, let macRouter, macRouter.searchQuery.isEmpty {
                    macRouter.searchQuery = query
                }
                #elseif DEBUG
                if let query = ScreenshotMode.searchQuery, let viewModel {
                    viewModel.query = query
                    viewModel.searchDebounced()
                    ScreenshotMode.presentSearchField($isSearchPresented)
                    return
                }
                #endif
                #if os(iOS)
                // Opened from a magnifier button to type: start with the
                // field active, once the push has settled.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    isSearchPresented = true
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private func searchContent(_ vm: SearchViewModel) -> some View {
        platformResults(vm)
            .onChange(of: vm.query) {
                vm.searchDebounced()
            }
            // A server connecting or dropping changes what "search" even means,
            // so the current query is run again against the new set.
            .task(id: media.serverContentRevision) {
                guard vm.hasSearched else { return }
                vm.searchDebounced()
            }
    }

    /// Picks the result layout that feels native to each platform:
    /// - tvOS and iPad (regular width) render the same poster carousels the Home
    ///   screen uses for hubs.
    /// - iPhone (compact width) renders a poster grid, matching the library grid
    ///   and how media apps present search on a narrow screen.
    @ViewBuilder
    private func platformResults(_ vm: SearchViewModel) -> some View {
        @Bindable var vm = vm

        #if os(tvOS)
        carouselResults(vm)
            // Back from the results edits the query again, like Apple's own
            // apps; the shell's root Back handler lets this press through.
            // SwiftUI cannot focus the tvOS search keyboard directly, so the
            // focused card is rebuilt with nothing focusable in the results,
            // and the search controller hands focus to its keyboard.
            .disabled(isReturningToKeyboard)
            .id(resultsIdentity)
            .onExitCommand {
                isReturningToKeyboard = true
                resultsIdentity += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    isReturningToKeyboard = false
                }
            }
            .searchable(text: $vm.query, prompt: searchPrompt)
        #elseif os(macOS)
        // A wrapping poster grid per result section, as in Music and TV on
        // the Mac (shelves clipped cards mid-poster). The field is the
        // sidebar's search field (`MacRootView`).
        gridResults(vm)
            .onChange(of: macRouter?.searchQuery ?? "", initial: true) { _, query in
                vm.query = query
            }
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            carouselResults(vm)
                .searchable(
                    text: $vm.query,
                    isPresented: $isSearchPresented,
                    // A compact field in the toolbar, not a full-width drawer.
                    placement: .toolbar,
                    prompt: searchPrompt
                )
                // iPad shows no Cancel for an active toolbar search: keep Back
                // and the tab bar on screen so the search is never a dead end.
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            gridResults(vm)
                .searchable(text: $vm.query, isPresented: $isSearchPresented, prompt: searchPrompt)
        }
        #endif
    }
}

struct SearchToolbarLink: View {
    var body: some View {
        NavigationLink(value: AppNavigationRoute.search) {
            Image(systemName: "magnifyingglass")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.primary)
        }
        .tint(Color.primary)
        .accessibilityLabel("Search")
    }
}

// MARK: - Shared Results

private extension SearchRootContent {
    /// Seerr results join the search (signed in for this profile).
    var searchesSeerr: Bool { seerrService.isAvailableForCurrentContext }

    func trimmedQuery(_ vm: SearchViewModel) -> String {
        vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Wraps the populated results with the shared loading / error / empty states
    /// so every platform reports state the same way.
    @ViewBuilder
    func searchResults<Content: View>(
        _ vm: SearchViewModel,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let availability = media.pool.availability

        if vm.results.isEmpty, !availability.isReady {
            // Nothing can be searched yet, and the reason is the servers.
            ServerAvailabilityStateView(availability: availability)
        } else if vm.isSearching && vm.results.isEmpty {
            FeatureLoadingView()
        } else if let error = vm.error, vm.results.isEmpty {
            FeatureErrorView(message: error) {
                vm.searchDebounced()
            }
        } else if vm.hasSearched && vm.results.isEmpty {
            FeatureEmptyStateView(
                systemImage: "film.stack",
                title: "No Results",
                message: Self.noResultsMessage(
                    products: media.accountProducts,
                    query: trimmedQuery(vm),
                    includesSeerr: searchesSeerr
                )
            )
        } else if vm.results.isEmpty {
            FeatureEmptyStateView(
                systemImage: "magnifyingglass",
                title: searchPrompt,
                message: searchesSeerr
                    ? "Find movies, shows, episodes, and people, or request new ones."
                    : "Find movies, shows, episodes, and people."
            )
        } else {
            content()
        }
    }

    /// Poster carousels, one per Plex search hub. Used by tvOS and iPad. Plex
    /// `/hubs/search` caps each type at 10 items, so a group maps onto a single
    /// focusable carousel row.
    @ViewBuilder
    func carouselResults(_ vm: SearchViewModel) -> some View {
        searchResults(vm) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DuskPosterMetrics.isPad ? 30 : DuskPosterMetrics.pageSectionSpacing) {
                    ServerOutageNote(
                        offlineServerNames: media.pool.availability.offlineServerNames
                    )
                    .padding(.horizontal, DuskPosterMetrics.carouselHorizontalPadding)

                    ForEach(vm.results) { group in
                        let isVideoGroup = group.isAllClips
                        let width = isVideoGroup
                            ? DuskPosterMetrics.videoCarouselWidth
                            : DuskPosterMetrics.carouselPosterWidth
                        let aspectRatio = isVideoGroup ? 16.0 / 9.0 : 2.0 / 3.0

                        MediaCarousel(title: group.title) {
                            ForEach(group.items) { item in
                                PosterNavigationCard(
                                    route: item.route,
                                    imageURL: vm.imageURL(
                                        for: item,
                                        width: Int(width * 2),
                                        height: Int(width / aspectRatio * 2)
                                    ),
                                    fallbackImageURL: vm.fallbackImageURL(for: item, width: Int(width * 2)),
                                    title: item.title,
                                    subtitle: item.subtitle,
                                    progress: item.progress,
                                    width: width,
                                    imageAspectRatio: aspectRatio,
                                    availabilityBadge: vm.availabilityBadge(for: item),
                                    isWatched: item.isWatched,
                                    showsWatchedBadge: item.showsWatchedBadge,
                                    playbackItem: item.plexItem,
                                    artworkPlaceholderTitle: item.title
                                ) {
                                    if case .plex(let plexItem) = item {
                                        AddToPlaylistMenuButton(target: AddToPlaylistTarget(item: plexItem))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.top, DuskPosterMetrics.pageSectionSpacing)
                .padding(.bottom, DuskPosterMetrics.pageBottomPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(tvOS)
                .focusSection()
                #endif
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
            .scrollIndicators(.hidden)
        }
    }
}

// MARK: - iPhone and Mac Grid Results

#if os(iOS) || os(macOS)
private extension SearchRootContent {
    /// Poster grid, one titled section per search hub. Used on iPhone, where a
    /// grid reads more naturally than carousels on a narrow screen and matches
    /// the library grid, and on the Mac (the library grid's metrics).
    @ViewBuilder
    func gridResults(_ vm: SearchViewModel) -> some View {
        searchResults(vm) {
            GeometryReader { geometry in
                let layout = AdaptivePosterGridLayout.make(
                    containerWidth: geometry.size.width,
                    horizontalPadding: DuskPosterMetrics.gridHorizontalPadding,
                    gridSpacing: DuskPosterMetrics.gridSpacing,
                    preferredPosterWidth: DuskPosterMetrics.gridPreferredWidth,
                    minimumColumnCount: 3
                )
                // All-clip groups use the wider 16:9 video layout that matches
                // the video library grid (~2 columns on iPhone).
                let videoLayout = AdaptivePosterGridLayout.make(
                    containerWidth: geometry.size.width,
                    horizontalPadding: DuskPosterMetrics.gridHorizontalPadding,
                    gridSpacing: DuskPosterMetrics.gridSpacing,
                    preferredPosterWidth: DuskPosterMetrics.videoGridPreferredWidth,
                    minimumColumnCount: 2
                )

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ServerOutageNote(
                            offlineServerNames: media.pool.availability.offlineServerNames
                        )
                        .padding(.horizontal, DuskPosterMetrics.gridHorizontalPadding)

                        ForEach(vm.results) { group in
                            let isVideoGroup = group.isAllClips

                            VStack(alignment: .leading, spacing: 12) {
                                Text(group.title)
                                    .font(.title3.bold())
                                    .foregroundStyle(Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                let activeLayout = isVideoGroup ? videoLayout : layout
                                let aspectRatio = isVideoGroup ? 16.0 / 9.0 : 2.0 / 3.0

                                LazyVGrid(
                                    columns: activeLayout.columns,
                                    alignment: .leading,
                                    spacing: DuskPosterMetrics.gridRowSpacing
                                ) {
                                    ForEach(group.items) { item in
                                        PosterNavigationCard(
                                            route: item.route,
                                            imageURL: vm.imageURL(
                                                for: item,
                                                width: Int(activeLayout.posterWidth * 2),
                                                height: Int(activeLayout.posterWidth / aspectRatio * 2)
                                            ),
                                            fallbackImageURL: vm.fallbackImageURL(
                                                for: item,
                                                width: Int(activeLayout.posterWidth * 2)
                                            ),
                                            title: item.title,
                                            subtitle: item.subtitle,
                                            progress: item.progress,
                                            width: activeLayout.posterWidth,
                                            imageAspectRatio: aspectRatio,
                                            availabilityBadge: vm.availabilityBadge(for: item),
                                            isWatched: item.isWatched,
                                            showsWatchedBadge: item.showsWatchedBadge,
                                            playbackItem: item.plexItem,
                                            artworkPlaceholderTitle: item.title
                                        ) {
                                            if case .plex(let plexItem) = item {
                                                AddToPlaylistMenuButton(target: AddToPlaylistTarget(item: plexItem))
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, DuskPosterMetrics.gridHorizontalPadding)
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}
#endif
