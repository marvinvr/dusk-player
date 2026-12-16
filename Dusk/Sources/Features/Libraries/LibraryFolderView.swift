import SwiftUI

/// A library folder as a page of its own, titled with the folder's name. The
/// library's root is `LibraryItemsView` in its Folders view.
struct LibraryFolderView: View {
    let library: Library
    let folder: LibraryFolder
    let media: MediaService

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TVSettingsPageTitle(folder.title, leadingInset: LibraryFolderRowMetrics.margin)
                    .tvLibraryPageTitleSpacing()
                LibraryFolderTVRows(library: library, folder: folder, media: media)
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .duskTVOSPageBackground()
        #else
        LibraryFolderList(library: library, folder: folder, media: media)
            #if os(macOS)
            .macUILibraryPageTitle(folder.title)
            #else
            .duskNavigationTitle(folder.title)
            #endif
            .duskNavigationBarTitleDisplayModeLarge()
        #endif
    }
}

#if os(tvOS)
/// The rows of one folder, for a page that has its own scroll view and
/// title. A tvOS `List` drew no focus here, so the rows carry the focus band
/// of Dusk's settings rows.
struct LibraryFolderTVRows: View {
    @Environment(PlaybackCoordinator.self) private var playback
    @State private var viewModel: LibraryFolderViewModel

    init(library: Library, folder: LibraryFolder?, media: MediaService) {
        _viewModel = State(initialValue: LibraryFolderViewModel(library: library, folder: folder, media: media))
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            if viewModel.entries.isEmpty {
                LibraryFolderStateView(viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                let playThrough = viewModel.playThrough
                let hasFiles = viewModel.hasFiles
                ForEach(viewModel.entries) { entry in
                    LibraryFolderTVRow(
                        route: entry.route(in: viewModel.library, playThrough: playThrough),
                        item: entry.item
                    ) {
                        LibraryFolderRowLabel(entry: entry, besideFiles: hasFiles)
                    }
                    .contextMenu {
                        LibraryFolderRowMenu(entry: entry, viewModel: viewModel, playThrough: playThrough)
                    }
                    .onAppear {
                        Task { await viewModel.loadMoreIfNeeded(currentEntry: entry) }
                    }
                }
                if viewModel.isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                }
            }
        }
        .padding(.horizontal, LibraryFolderRowMetrics.margin)
        .padding(.bottom, 60)
        .modifier(LibraryFolderLoading(viewModel: viewModel))
    }
}

private struct LibraryFolderTVRow<Label: View>: View {
    let route: AppNavigationRoute
    let item: MediaItem?
    @ViewBuilder let label: Label
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationLink(value: route) {
            label
                .padding(.vertical, 8)
        }
        .duskSuppressTVOSButtonChrome()
        .focused($isFocused)
        .tvQuickPlay(route: route, item: item)
        .background {
            // The band of `tvSettingsRowFocusHighlight`.
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.duskTextPrimary.opacity(isFocused ? 0.28 : 0))
                .padding(.horizontal, -TVSettingsMetrics.rowBandOutset)
        }
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}
#else
/// The rows of one folder as a plain system list. `header` scrolls with the
/// rows (the library root's Folders chip on iOS).
struct LibraryFolderList<Header: View>: View {
    @State private var viewModel: LibraryFolderViewModel
    private let header: Header
    #if os(macOS)
    @Environment(MacShellRouter.self) private var router
    @State private var selection: LibraryFolderEntry.ID?
    #endif

    init(
        library: Library,
        folder: LibraryFolder?,
        media: MediaService,
        @ViewBuilder header: () -> Header
    ) {
        _viewModel = State(initialValue: LibraryFolderViewModel(library: library, folder: folder, media: media))
        self.header = header()
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()
            list
        }
        .modifier(LibraryFolderLoading(viewModel: viewModel))
    }

    #if os(macOS)
    /// As in Downloads: a click selects, a double-click or Return opens.
    @ViewBuilder
    private var list: some View {
        if viewModel.entries.isEmpty {
            LibraryFolderStateView(viewModel: viewModel)
        } else {
            let playThrough = viewModel.playThrough
            let hasFiles = viewModel.hasFiles
            List(selection: $selection) {
                ForEach(viewModel.entries) { entry in
                    LibraryFolderRowLabel(entry: entry, besideFiles: hasFiles)
                        .tag(entry.id)
                        .onAppear {
                            Task { await viewModel.loadMoreIfNeeded(currentEntry: entry) }
                        }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: LibraryFolderEntry.ID.self) { ids in
                if let entry = entry(in: ids) {
                    LibraryFolderRowMenu(entry: entry, viewModel: viewModel, playThrough: playThrough) {
                        router.push(entry.route(in: viewModel.library, playThrough: playThrough))
                    }
                }
            } primaryAction: { ids in
                if let entry = entry(in: ids) {
                    router.push(entry.route(in: viewModel.library, playThrough: playThrough))
                }
            }
        }
    }

    private func entry(in ids: Set<LibraryFolderEntry.ID>) -> LibraryFolderEntry? {
        viewModel.entries.first { ids.contains($0.id) }
    }
    #else
    private var list: some View {
        List {
            if Header.self != EmptyView.self {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if viewModel.entries.isEmpty {
                LibraryFolderStateView(viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                let playThrough = viewModel.playThrough
                let hasFiles = viewModel.hasFiles
                ForEach(viewModel.entries) { entry in
                    NavigationLink(value: entry.route(in: viewModel.library, playThrough: playThrough)) {
                        LibraryFolderRowLabel(entry: entry, besideFiles: hasFiles)
                    }
                    .contextMenu {
                        LibraryFolderRowMenu(entry: entry, viewModel: viewModel, playThrough: playThrough)
                    }
                    .listRowInsets(EdgeInsets(
                        top: 8,
                        leading: LibraryFolderRowMetrics.margin,
                        bottom: 8,
                        trailing: LibraryFolderRowMetrics.margin
                    ))
                    .listRowSeparator(entry.id == viewModel.entries.first?.id ? .hidden : .automatic, edges: .top)
                    .listRowBackground(Color.duskBackground)
                    .onAppear {
                        Task { await viewModel.loadMoreIfNeeded(currentEntry: entry) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
    #endif
}

extension LibraryFolderList where Header == EmptyView {
    init(library: Library, folder: LibraryFolder?, media: MediaService) {
        self.init(library: library, folder: folder, media: media) { EmptyView() }
    }
}
#endif

/// Loads the folder, and reads its rows again when the page comes back on
/// screen or the player closes, for the new progress and watched marks.
private struct LibraryFolderLoading: ViewModifier {
    @Environment(PlaybackCoordinator.self) private var playback
    let viewModel: LibraryFolderViewModel

    func body(content: Content) -> some View {
        content
            .task { await viewModel.load() }
            .onChange(of: playback.showPlayer) { _, isShowing in
                if !isShowing {
                    Task { await viewModel.refresh() }
                }
            }
    }
}

/// What stands in for the rows while there are none.
private struct LibraryFolderStateView: View {
    let viewModel: LibraryFolderViewModel

    var body: some View {
        if let error = viewModel.error {
            FeatureErrorView(message: error) {
                Task { await viewModel.reload() }
            }
        } else if viewModel.hasLoaded {
            FeatureEmptyStateView(systemImage: "folder", title: "This folder is empty")
        } else {
            FeatureLoadingView()
        }
    }
}

private struct LibraryFolderRowMenu: View {
    let entry: LibraryFolderEntry
    let viewModel: LibraryFolderViewModel
    let playThrough: PlaybackListContext?
    /// The Mac's rows select on a click, so their menu opens them too.
    var open: (() -> Void)? = nil

    var body: some View {
        if let open {
            Button("Open", systemImage: entry.item == nil ? "folder" : "info.circle", action: open)
        }
        if let item = entry.item {
            MediaItemContextMenuContent(
                item: item,
                onMarkWatched: { Task { await viewModel.setWatched(true, for: item) } },
                onMarkUnwatched: { Task { await viewModel.setWatched(false, for: item) } },
                playThrough: playThrough
            )
        }
    }
}

extension LibraryFolderEntry {
    func route(in library: Library, playThrough: PlaybackListContext?) -> AppNavigationRoute {
        switch self {
        case .folder(let folder): .libraryFolder(library: library, folder: folder)
        case .item(let item): .destination(for: item, in: playThrough)
        }
    }

    /// A folder's size where the server counts it; a file's numbering, date
    /// or year with its runtime.
    var rowSubtitle: String? {
        switch self {
        case .folder(let folder):
            return folder.childCount.map { $0 == 1 ? "1 item" : "\($0) items" }
        case .item(let item):
            // Its poster line already ends in the runtime.
            if item.isClip { return item.standardPosterSubtitle }
            return [item.standardPosterSubtitle, MediaTextFormatter.compactDuration(milliseconds: item.duration)]
                .compactMap { $0?.nilIfEmpty }
                .joined(separator: " · ")
                .nilIfEmpty
        }
    }
}

private enum LibraryFolderRowMetrics {
    /// The page margin the title, the chips and the grid share.
    static var margin: CGFloat { DuskPosterMetrics.gridHorizontalPadding }

    #if os(tvOS)
    static let thumbWidth: CGFloat = 213
    static let cornerRadius: CGFloat = 12
    static let spacing: CGFloat = 28
    static let glyphSize: CGFloat = 38
    static let glyphWidth: CGFloat = 50
    static let glyphBearing: CGFloat = 4
    static let glyphSpacing: CGFloat = 22
    static let folderHeight: CGFloat = 64
    #elseif os(macOS)
    static let thumbWidth: CGFloat = 80
    static let cornerRadius: CGFloat = 6
    static let spacing: CGFloat = 12
    static let glyphSize: CGFloat = 18
    static let glyphWidth: CGFloat = 24
    static let glyphBearing: CGFloat = 0
    static let glyphSpacing: CGFloat = 8
    static let folderHeight: CGFloat = 28
    #else
    static var thumbWidth: CGFloat { DuskPosterMetrics.isPad ? 128 : 104 }
    static let cornerRadius: CGFloat = 8
    static let spacing: CGFloat = 14
    static let glyphSize: CGFloat = 28
    static let glyphWidth: CGFloat = 36
    static let glyphBearing: CGFloat = 2
    static let glyphSpacing: CGFloat = 12
    static let folderHeight: CGFloat = 40
    #endif

    static var thumbHeight: CGFloat { (thumbWidth * 9 / 16).rounded() }
}

/// A folder or file row: icon or still, name, one secondary line, and a
/// checkmark once watched.
private struct LibraryFolderRowLabel: View {
    @Environment(MediaService.self) private var media

    let entry: LibraryFolderEntry
    /// The folder lists files too: a subfolder's icon then takes a still's
    /// slot, so the page keeps one text column.
    let besideFiles: Bool

    private var usesThumbnailSlot: Bool { entry.item != nil || besideFiles }

    var body: some View {
        HStack(spacing: usesThumbnailSlot ? LibraryFolderRowMetrics.spacing : LibraryFolderRowMetrics.glyphSpacing) {
            leading

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DuskFont.rowTitle(ios: .body))
                    .foregroundStyle(titleStyle)
                    .lineLimit(2)

                if let subtitle = entry.rowSubtitle {
                    Text(subtitle)
                        .font(DuskFont.metadata(ios: .subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if entry.item?.posterIsWatched == true {
                Image(systemName: "checkmark")
                    .font(DuskFont.glyphSmall(ios: .footnote.weight(.semibold)))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Watched")
            }

            #if os(tvOS)
            // iOS lists draw their own.
            Image(systemName: "chevron.right")
                .font(DuskFont.TV.glyphSmall.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            #endif
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch entry {
        case .folder(let folder): folder.title
        case .item(let item): item.title
        }
    }

    private var titleStyle: some ShapeStyle {
        #if os(macOS)
        // Lets a selected row invert its text, as system lists do.
        HierarchicalShapeStyle.primary
        #else
        Color.duskTextPrimary
        #endif
    }

    @ViewBuilder
    private var leading: some View {
        switch entry {
        case .item(let item):
            let width = Int(LibraryFolderRowMetrics.thumbWidth)
            let height = Int(LibraryFolderRowMetrics.thumbHeight)
            PosterArtwork(
                imageURL: item.landscapeImageURL(media: media, width: width, height: height),
                fallbackImageURL: item.posterImageURL(media: media, width: width, height: height),
                progress: item.posterProgress,
                width: LibraryFolderRowMetrics.thumbWidth,
                imageAspectRatio: 16.0 / 9.0,
                cornerRadius: LibraryFolderRowMetrics.cornerRadius,
                isUnwatchedEpisodeImage: item.landscapeImageIsUnwatchedEpisodeStill
            )
        case .folder where besideFiles:
            folderGlyph
                .frame(width: LibraryFolderRowMetrics.thumbWidth, height: LibraryFolderRowMetrics.thumbHeight)
                .background(
                    Color.duskSurface,
                    in: RoundedRectangle(cornerRadius: LibraryFolderRowMetrics.cornerRadius, style: .continuous)
                )
        case .folder:
            folderGlyph
                // The symbol's side bearing, so its ink starts at the margin.
                .offset(x: -LibraryFolderRowMetrics.glyphBearing)
                .frame(
                    width: LibraryFolderRowMetrics.glyphWidth,
                    height: LibraryFolderRowMetrics.folderHeight,
                    alignment: .leading
                )
        }
    }

    private var folderGlyph: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: LibraryFolderRowMetrics.glyphSize))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}
