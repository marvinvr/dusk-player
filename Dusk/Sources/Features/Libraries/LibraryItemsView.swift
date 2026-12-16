import SwiftUI

struct LibraryItemsView: View {
    @State private var viewModel: LibraryItemsViewModel
    private let media: MediaService
    private let horizontalPadding: CGFloat = DuskPosterMetrics.gridHorizontalPadding
    private let gridSpacing: CGFloat = DuskPosterMetrics.gridSpacing
    private let gridRowSpacing: CGFloat = DuskPosterMetrics.gridRowSpacing
    private let minimumColumnCount = 2
    private let controlCornerRadius: CGFloat = 18

    @FocusState private var focusedItemID: MediaItemID?
    /// The latest A–Z jump; a newer one (scrubbing) supersedes it.
    @State private var jumpTask: Task<Void, Never>?
    @State private var isJumping = false
    @State private var showsFilters = false
    #if os(macOS)
    /// A narrow window: Genre and Sort go icon-only in the toolbar, so they
    /// don't collapse into the overflow menu.
    @State private var macUsesCompactToolbar = false
    #endif
    @State private var scrollPosition = ScrollPosition()
    @State private var prependAnchor = PrependAnchor()

    /// Plain storage for the scroll offset at the moment rows are prepended;
    /// not observed, so scrolling does not re-render the screen.
    private final class PrependAnchor {
        var offset: CGFloat = 0
        var isPending = false
        /// A scroll set mid-fling loses to the momentum, so rows are only
        /// inserted once the scroll view is not decelerating.
        var isDecelerating = false
        var settlesAt = Date.distantPast
    }
    #if os(tvOS)
    /// Shows the A–Z strip while focus races through the grid.
    @State private var revealsLetterIndex = false
    @State private var recentFocusMoves: [Date] = []
    /// The grid card that had focus last; still set while the strip has it.
    @State private var lastFocusedItemID: MediaItemID?
    @State private var letterIndexHideTask: Task<Void, Never>?
    #endif

    init(
        library: Library,
        media: MediaService,
        collection: MediaCollection? = nil,
        initialGenre: LibraryGenreOption? = nil
    ) {
        _viewModel = State(initialValue: LibraryItemsViewModel(
            library: library,
            media: media,
            collection: collection,
            initialGenre: initialGenre
        ))
        self.media = media
    }

    /// Video libraries browse in 16:9 clip cards; movie/show grids keep the
    /// standard 2:3 posters.
    private var preferredPosterWidth: CGFloat {
        viewModel.isVideoLibrary ? DuskPosterMetrics.videoGridPreferredWidth : DuskPosterMetrics.gridPreferredWidth
    }

    private var gridImageAspectRatio: CGFloat {
        viewModel.isVideoLibrary ? 16.0 / 9.0 : 2.0 / 3.0
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if showsFolderList {
                #if !os(tvOS)
                LibraryFolderList(library: viewModel.library, folder: nil, media: media) {
                    #if !os(macOS)
                    browseControls
                    #endif
                }
                #endif
            } else if viewModel.isLoading && viewModel.items.isEmpty && !keepsPageWhileLoading {
                FeatureLoadingView()
            } else if let error = viewModel.error, viewModel.items.isEmpty, !viewModel.showsBrowseControls {
                FeatureErrorView(message: error) {
                    Task { await viewModel.loadItems() }
                }
            } else {
                libraryContent
            }
        }
        #if os(macOS)
        .macUILibraryPageTitle(viewModel.navigationTitle)
        #else
        .duskNavigationTitle(viewModel.navigationTitle)
        #endif
        .duskNavigationBarTitleDisplayModeLarge()
        #if os(tvOS)
        // A tvOS sheet is a small centred card; the filter lists need the room.
        .fullScreenCover(isPresented: $showsFilters) {
            LibraryFiltersSheet(viewModel: viewModel) { showsFilters = false }
                .background(Color.duskBackground.ignoresSafeArea())
        }
        #elseif os(macOS)
        // Genre, Filters and Sort are standard toolbar menus on the Mac; the
        // Filters popover replaces the sheet.
        .toolbar {
            if viewModel.showsBrowseControls {
                ToolbarItemGroup(placement: .primaryAction) {
                    macBrowseToolbarItems
                }
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 900
        } action: { isCompact in
            macUsesCompactToolbar = isCompact
        }
        #else
        .sheet(isPresented: $showsFilters) {
            LibraryFiltersSheet(viewModel: viewModel) { showsFilters = false }
        }
        #endif
        .task {
            await viewModel.loadItems()
        }
    }

    /// iOS and the Mac swap the grid for a system list. tvOS keeps this page's
    /// scroll view and only swaps the rows under the chips: the focused Sort
    /// chip has to outlive the choice made in its menu, or the focus falls to
    /// the tab bar.
    private var showsFolderList: Bool {
        #if os(tvOS)
        false
        #else
        viewModel.showsFolders
        #endif
    }

    private var keepsPageWhileLoading: Bool {
        #if os(tvOS)
        viewModel.hasShownFolders
        #else
        false
        #endif
    }

    private var libraryContent: some View {
        GeometryReader { geometry in
            let layout = AdaptivePosterGridLayout.make(
                containerWidth: geometry.size.width - letterIndexGutter,
                horizontalPadding: horizontalPadding,
                gridSpacing: gridSpacing,
                preferredPosterWidth: preferredPosterWidth,
                minimumColumnCount: minimumColumnCount
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    #if os(tvOS)
                    TVSettingsPageTitle(viewModel.navigationTitle, leadingInset: horizontalPadding)
                        .tvLibraryPageTitleSpacing()
                    #endif

                    if viewModel.showsBrowseControls, showsInlineBrowseControls {
                        browseControls
                            #if os(tvOS)
                            // A focused chip's lift and glow draw over the
                            // first poster row, not under it.
                            .zIndex(1)
                            #endif
                    }

                    #if os(tvOS)
                    if viewModel.showsFolders {
                        LibraryFolderTVRows(library: viewModel.library, folder: nil, media: media)
                            .padding(.top, 14)
                    } else {
                        gridContent(layout)
                    }
                    #else
                    gridContent(layout)
                    #endif
                }
            }
            .scrollIndicators(.hidden)
            .scrollPosition($scrollPosition)
            // After a jump, the rows before the window load while they are
            // still 1.5 screens away, not once the top is hit mid-fling.
            .onScrollGeometryChange(for: CGPoint.self) { geometry in
                CGPoint(x: geometry.containerSize.height, y: geometry.contentOffset.y)
            } action: { _, geometry in
                prependAnchor.offset = geometry.y
                if geometry.y < geometry.x * 1.5 { loadEarlierItems() }
            }
            .onScrollPhaseChange { _, phase in
                prependAnchor.isDecelerating = phase == .decelerating || phase == .animating
            }
            // A page prepended above the window: move down by exactly what
            // was inserted, so the titles on screen stay put.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                guard prependAnchor.isPending, new > old else { return }
                prependAnchor.isPending = false
                prependAnchor.offset += new - old
                // The next offset report or two can still be the old one.
                prependAnchor.settlesAt = .now + 0.4
                scrollPosition.scrollTo(y: prependAnchor.offset)
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
            #if !os(macOS)
            // An iOS table-index idea; the Mac scrolls with the pointer.
            .overlay(alignment: .trailing) {
                if let index = viewModel.letterIndex, !viewModel.items.isEmpty, !viewModel.showsFolders {
                    letterIndexBar(index)
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func gridContent(_ layout: AdaptivePosterGridLayout) -> some View {
        if viewModel.hasEarlierItems, !viewModel.items.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        }

        if viewModel.isLoading, viewModel.items.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else if let error = viewModel.error, viewModel.items.isEmpty {
            FeatureErrorView(message: error) {
                Task { await viewModel.reloadItems() }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 40)
        } else if viewModel.items.isEmpty {
            emptyView
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 40)
        } else {
            posterGrid(layout)
            .padding(.horizontal, horizontalPadding)
            .padding(.trailing, letterIndexGutter)
            .padding(.top, gridTopPadding)
            .padding(.bottom, 32)
        }

        if viewModel.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
        }
    }

    // MARK: - A–Z Jump

    /// iOS keeps the last column's titles clear of the index; the tvOS strip
    /// sits in the screen's trailing margin instead.
    private var letterIndexGutter: CGFloat {
        #if os(tvOS) || os(macOS)
        0
        #else
        viewModel.letterIndex == nil ? 0 : (DuskPosterMetrics.isPad ? 24 : 12)
        #endif
    }

    @ViewBuilder
    private func letterIndexBar(_ index: LibraryLetterIndex) -> some View {
        #if os(tvOS)
        LibraryLetterIndexBar(
            index: index,
            currentEntry: lastFocusedItem.flatMap(viewModel.letterEntry(for:)),
            isRevealed: revealsLetterIndex,
            onSelect: { jump(to: $0) }
        )
        // Into the trailing margin, clear of the last column's posters.
        .padding(.trailing, -56)
        .onChange(of: focusedItemID) { _, id in
            guard let id else { return }
            lastFocusedItemID = id
            noteFocusMove()
        }
        #else
        LibraryLetterIndexBar(index: index) { jump(to: $0) }
            // iPad: 8 pt off the edge in a 24 pt lane.
            .padding(.trailing, DuskPosterMetrics.isPad ? 8 : 2)
        #endif
    }

    private func jump(to entry: LibraryLetterIndex.Entry) {
        jumpTask?.cancel()
        isJumping = true
        jumpTask = Task {
            defer { if !Task.isCancelled { isJumping = false } }
            guard let target = await viewModel.jump(to: entry), !Task.isCancelled else { return }
            // One layout pass for a freshly loaded window before scrolling.
            await Task.yield()
            scrollPosition.scrollTo(id: target.id, anchor: .top)
            // A lazy grid scrolls to a row it has not laid out by estimate,
            // and rows differ in height (two-line titles); once the target is
            // on screen a second pass lands it exactly.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            scrollPosition.scrollTo(id: target.id, anchor: .top)
            #if os(tvOS)
            focusedItemID = target.id
            #endif
        }
    }

    private func loadEarlierItems() {
        guard viewModel.hasEarlierItems, !isJumping, !viewModel.isLoadingEarlier,
              !prependAnchor.isPending, Date.now >= prependAnchor.settlesAt else { return }
        Task {
            await viewModel.loadEarlierItems {
                while prependAnchor.isDecelerating, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            } willPrepend: {
                prependAnchor.isPending = true
            }
        }
    }

    #if os(tvOS)
    private var lastFocusedItem: MediaItem? {
        guard let lastFocusedItemID else { return nil }
        return viewModel.items.first { $0.id == lastFocusedItemID }
    }

    /// Five focus moves within a second is a held-down remote or a fast
    /// swipe: reveal the strip, and hide it again once the grid settles.
    private func noteFocusMove() {
        let now = Date()
        recentFocusMoves = recentFocusMoves.filter { now.timeIntervalSince($0) < 1 } + [now]
        guard recentFocusMoves.count >= 5 else { return }
        revealsLetterIndex = true
        letterIndexHideTask?.cancel()
        letterIndexHideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            revealsLetterIndex = false
        }
    }
    #endif

    /// The Mac shows the browse controls in the window toolbar instead.
    private var showsInlineBrowseControls: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    private var gridTopPadding: CGFloat {
        #if os(macOS)
        20
        #else
        // iPhone: the chip row already pads 4 below; start the grid close
        // under it so more of it is above the fold. iPad: 20 pt from the
        // chips to the posters.
        UIDevice.current.userInterfaceIdiom == .phone ? 12 : (DuskPosterMetrics.isPad ? 16 : 32)
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private var macBrowseToolbarItems: some View {
        if viewModel.isLoading && !viewModel.items.isEmpty {
            ProgressView()
                .controlSize(.small)
        }

        // The server can neither filter nor sort a folder.
        if viewModel.availableGenres.count > 1, !viewModel.showsFolders {
            Menu {
                Picker("Genre", selection: Binding(
                    get: { viewModel.selectedGenre },
                    set: { genre in Task { await viewModel.selectGenre(genre) } }
                )) {
                    ForEach(viewModel.availableGenres) { genre in
                        Text(genre.title).tag(genre)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                macToolbarMenuLabel(viewModel.selectedGenre.title, systemImage: "theatermasks")
            }
            .help("Genre: \(viewModel.selectedGenre.title)")
            .id("genre|\(viewModel.selectedGenre.title)|\(macUsesCompactToolbar)")
        }

        if !viewModel.showsFolders {
            Button {
                showsFilters.toggle()
            } label: {
                // A plain glyph in the glass button (no circle in a circle);
                // with filters on it takes the system accent, like Mail's.
                let count = viewModel.filterState.activeCount
                Label(count > 0 ? "Filters (\(count))" : "Filters", systemImage: "line.3.horizontal.decrease")
                    .foregroundStyle(count > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            }
            .help(viewModel.filterState.activeCount > 0 ? "Filters (\(viewModel.filterState.activeCount) on)" : "Filters")
            .popover(isPresented: $showsFilters, arrowEdge: .bottom) {
                LibraryFiltersPopover(viewModel: viewModel)
            }
        }

        Menu {
            LibrarySortMenuPickers(
                fields: viewModel.availableSortFields,
                selected: viewModel.showsFolders ? nil : viewModel.selectedSort,
                folders: foldersMenuRow
            ) { sort in
                guard let sort else { return }
                Task { await viewModel.selectSort(sort) }
            }
        } label: {
            macToolbarMenuLabel(sortControlTitle, systemImage: viewModel.showsFolders ? "folder" : "arrow.up.arrow.down")
        }
        .help(viewModel.showsFolders ? "Folders" : "Sort: \(sortControlTitle)")
        .id("sort|\(sortControlTitle)|\(macUsesCompactToolbar)")
    }

    /// The current value as the menu's title, or only an icon in a narrow
    /// window. One `Label` in both modes (only its style changes), sized to
    /// its whole title, and identified by what it shows: the toolbar measures
    /// a hosted item once, so without a new identity a wider title (a long
    /// genre, or the window growing out of the compact mode) stayed squeezed
    /// into the old width ("All…", "Ti…").
    private func macToolbarMenuLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(MacToolbarMenuLabelStyle(iconOnly: macUsesCompactToolbar))
            .accessibilityLabel(title)
            .fixedSize()
            .id("\(title)|\(macUsesCompactToolbar)")
    }
    #endif

    private var browseControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: browseControlSpacing) {
                // The server can neither filter nor sort a folder.
                if !viewModel.showsFolders {
                    #if os(iOS)
                    // First on iPhone, where the row scrolls: it switches what the
                    // screen lists rather than filtering it. tvOS keeps links after
                    // the filters, where every chip is on screen anyway.
                    if viewModel.hasCollections {
                        collectionsLink
                    }
                    #endif

                    if viewModel.availableGenres.count > 1 {
                        genreMenu
                    }

                    unwatchedToggle

                    if !viewModel.availableFilterFields.isEmpty || !viewModel.filterState.isEmpty {
                        filtersChip
                    }

                    if !viewModel.filterState.isEmpty {
                        clearFiltersChip
                    }
                }

                sortMenu

                #if os(tvOS)
                if viewModel.hasCollections, !viewModel.showsFolders {
                    collectionsLink
                }
                #endif

                if viewModel.isLoading && !viewModel.items.isEmpty {
                    ProgressView()
                        .padding(.leading, 6)
                }
            }
            .padding(.horizontal, horizontalPadding)
            #if os(tvOS)
            // Room for the focus lift, so the focused chip neither overlaps
            // its neighbours nor gets cut off at the row's edges (#43).
            .padding(.vertical, 18)
            #else
            .padding(.top, 8)
            .padding(.bottom, 4)
            #endif
        }
        #if os(tvOS)
        // The scroll view's bounds would otherwise slice the focused chip's
        // scale and glow into hard lines above and below the row.
        .scrollClipDisabled()
        // So Up from any poster in the first row can reach a chip, not only
        // from the poster that happens to sit under one.
        .focusSection()
        #endif
    }

    /// The tvOS focus effect grows a chip by about a quarter, so chips there
    /// need a gap the lift cannot cover (a long genre name included).
    private var browseControlSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        10
        #endif
    }

    private var collectionsLink: some View {
        browseChipLink(
            .libraryCollections(viewModel.library),
            title: "Collections",
            systemImage: "square.stack"
        )
    }

    private func browseChipLink(
        _ route: AppNavigationRoute,
        title: String,
        systemImage: String
    ) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(DuskFont.glyphMedium(ios: .headline))
                    .browseChipGlyphBox()
                    .browseChipForeground(Color.duskTextSecondary, tv: .secondary)

                Text(title)
                    .font(DuskFont.buttonLabel(ios: .subheadline.weight(.medium)))
                    .browseChipForeground(Color.duskTextPrimary)
                    .lineLimit(1)
            }
            .browseChipPill(cornerRadius: controlCornerRadius)
        }
        .browseChipButtonStyle(isOn: false)
    }

    private var genreMenu: some View {
        Menu {
            Section("Genre") {
                ForEach(viewModel.availableGenres) { genre in
                    Button {
                        Task { await viewModel.selectGenre(genre) }
                    } label: {
                        if genre == viewModel.selectedGenre {
                            Label(genre.title, systemImage: "checkmark")
                        } else {
                            Text(genre.title)
                        }
                    }
                }
            }
        } label: {
            browseControlLabel(
                value: viewModel.selectedGenre.title,
                systemImage: "line.3.horizontal.decrease.circle",
                isActive: viewModel.selectedGenre != .all
            )
        }
        .browseChipButtonStyle(isOn: viewModel.selectedGenre != .all)
    }

    private var foldersMenuRow: LibraryFoldersMenuRow? {
        guard viewModel.offersFolders else { return nil }
        return LibraryFoldersMenuRow(isOn: viewModel.showsFolders) { viewModel.selectFolders() }
    }

    private var sortControlTitle: String {
        viewModel.showsFolders ? "Folders" : viewModel.selectedSort.title
    }

    private var sortMenu: some View {
        let isOn = viewModel.showsFolders || viewModel.selectedSort != viewModel.defaultSortOption
        return Menu {
            LibrarySortMenuSections(
                fields: viewModel.availableSortFields,
                selected: viewModel.showsFolders ? nil : viewModel.selectedSort,
                folders: foldersMenuRow
            ) { sort in
                guard let sort else { return }
                Task { await viewModel.selectSort(sort) }
            }
        } label: {
            browseControlLabel(
                value: sortControlTitle,
                systemImage: viewModel.showsFolders ? "folder" : "arrow.up.arrow.down.circle",
                isActive: isOn
            )
        }
        .browseChipButtonStyle(isOn: isOn)
    }

    /// Opens the Filters sheet. With filters on it shows the "on" look of
    /// the Unwatched chip and counts them.
    private var filtersChip: some View {
        let count = viewModel.filterState.activeCount
        let isOn = count > 0
        return Button {
            showsFilters = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(DuskFont.glyphMedium(ios: .headline))
                    .browseChipGlyphBox()
                    .browseChipForeground(isOn ? Color.duskBackground : Color.duskTextSecondary, tv: isOn ? .primary : .secondary)

                Text(isOn ? "Filters · \(count)" : "Filters")
                    .font(DuskFont.buttonLabel(ios: .subheadline.weight(.medium)).monospacedDigit())
                    .browseChipForeground(isOn ? Color.duskBackground : Color.duskTextPrimary)
                    .lineLimit(1)
            }
            .browseChipPill(
                cornerRadius: controlCornerRadius,
                fill: isOn ? Color.duskTextPrimary : Color.duskSurface,
                stroke: isOn ? Color.clear : Color.duskTextSecondary.opacity(0.18)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Filters")
            .accessibilityValue(isOn ? "\(count) on" : "")
        }
        .browseChipButtonStyle(isOn: isOn)
    }

    /// One tap back to the whole library (genre aside, which has its own menu).
    private var clearFiltersChip: some View {
        Button {
            Task { await viewModel.resetFilters() }
        } label: {
            #if os(tvOS)
            Image(systemName: "xmark")
                .font(DuskFont.glyphSmall(ios: .subheadline.weight(.semibold)))
                .foregroundStyle(.secondary)
            #else
            Image(systemName: "xmark")
                .font(DuskFont.glyphSmall(ios: .subheadline.weight(.semibold)))
                .foregroundStyle(Color.duskTextSecondary)
                .frame(minWidth: 20, minHeight: 20)
                .padding(10)
                .background(Circle().fill(Color.duskSurface))
                .overlay { Circle().stroke(Color.duskTextSecondary.opacity(0.18), lineWidth: 1) }
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .tint(nil)
        #endif
        .accessibilityLabel("Clear Filters")
    }

    /// A filter chip rather than a menu: one tap (one click on tvOS) flips it.
    /// On iOS it inverts to a `TextPrimary` fill with a filled checkmark, the
    /// STYLE.md selected treatment. tvOS keeps that solid fill for focus, so
    /// there an active chip sits on a lighter glass platter instead (see
    /// `browseChipButtonStyle`).
    private var unwatchedToggle: some View {
        let isOn = viewModel.showsUnwatchedOnly

        return Button {
            Task { await viewModel.setShowsUnwatchedOnly(!isOn) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(DuskFont.glyphMedium(ios: .headline))
                    .browseChipGlyphBox()
                    .browseChipForeground(isOn ? Color.duskBackground : Color.duskTextSecondary, tv: isOn ? .primary : .secondary)

                Text("Unwatched")
                    .font(DuskFont.buttonLabel(ios: .subheadline.weight(.medium)))
                    .browseChipForeground(isOn ? Color.duskBackground : Color.duskTextPrimary)
                    .lineLimit(1)
            }
            .browseChipPill(
                cornerRadius: controlCornerRadius,
                fill: isOn ? Color.duskTextPrimary : Color.duskSurface,
                stroke: isOn ? Color.clear : Color.duskTextSecondary.opacity(0.18)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Unwatched only")
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
        .browseChipButtonStyle(isOn: isOn)
        .animation(.snappy(duration: 0.2), value: isOn)
    }

    private func browseControlLabel(
        value: String,
        systemImage: String,
        isActive: Bool
    ) -> some View {
        BrowseChipMenuLabel(
            value: value,
            systemImage: systemImage,
            isActive: isActive,
            accessibilityTitle: systemImage == "line.3.horizontal.decrease.circle" ? "Genre" : "Sort",
            cornerRadius: controlCornerRadius
        )
    }

    private func posterGrid(_ layout: AdaptivePosterGridLayout) -> some View {
        viewModel.gridColumnCount = layout.columns.count
        return MediaItemPosterGrid(
            items: viewModel.items,
            layout: layout,
            rowSpacing: gridRowSpacing,
            imageAspectRatio: gridImageAspectRatio,
            posterURL: { item, width, height in
                viewModel.posterURL(for: item, width: width, height: height)
            },
            subtitle: { viewModel.subtitle(for: $0) },
            progress: { viewModel.progress(for: $0) },
            onItemAppear: { item in
                Task { await viewModel.loadMoreIfNeeded(currentItem: item) }
            },
            // A Videos library or folder plays through, in the grid's order.
            playThroughTitle: viewModel.library.libraryType == .video ? viewModel.navigationTitle : nil,
            focusedItemID: $focusedItemID,
            isScrollTargetLayout: true
        ) { item in
            MediaItemContextMenuContent(
                item: item,
                onMarkWatched: {
                    Task { await viewModel.setWatched(true, for: item) }
                },
                onMarkUnwatched: {
                    Task { await viewModel.setWatched(false, for: item) }
                }
            )
        }
    }

    private var emptyView: some View {
        FeatureEmptyStateView(
            systemImage: viewModel.emptyStateSystemImage,
            title: viewModel.emptyStateTitle,
            message: viewModel.emptyStateMessage
        )
    }
}

#if os(macOS)
/// A toolbar menu's label: the current value's title, or its icon alone in a
/// narrow window.
private struct MacToolbarMenuLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            configuration.title
        }
    }
}
#endif
