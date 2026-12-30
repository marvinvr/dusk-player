import SwiftUI

extension View {
    /// Context-menu content: Mac menus drop item icons unless asked, and the
    /// TV/Music apps show them. No-op on iOS and tvOS.
    @ViewBuilder
    func duskMenuItemIcons() -> some View {
        #if os(macOS)
        labelStyle(.titleAndIcon)
        #else
        self
        #endif
    }
}

struct PosterNavigationCard<ContextMenuContent: View>: View {
    let route: AppNavigationRoute
    let imageURL: URL?
    /// Loaded when `imageURL` fails; see `MediaItem.fallbackPoster`.
    var fallbackImageURL: URL? = nil
    let title: String
    var subtitle: String?
    var progress: Double?
    var width: CGFloat = 130
    var imageAspectRatio: CGFloat = 2.0 / 3.0
    var showsPlayOverlay = false
    var availabilityBadge: String? = nil
    var isDimmed = false
    /// See `PosterCardText.unwatchedCount`.
    var unwatchedCount: Int? = nil
    /// The artwork is an unwatched episode's own still; see `spoilerBlur`.
    var isUnwatchedEpisodeImage = false
    /// See `PosterArtwork.watchBadge`.
    var watchBadge: PosterWatchBadge? = nil
    /// The item behind `route`, when known; see `tvQuickPlay(route:item:)`.
    var playbackItem: MediaItem? = nil
    /// See `PosterArtwork.placeholderTitle`.
    var artworkPlaceholderTitle: String? = nil
    @ViewBuilder let contextMenuContent: () -> ContextMenuContent
    #if os(tvOS)
    @FocusState private var isFocused: Bool
    #endif

    var body: some View {
        #if os(tvOS)
        let artworkShape = RoundedRectangle(
            cornerRadius: PosterArtwork.cornerRadius,
            style: .continuous
        )

        VStack(alignment: .leading, spacing: DuskPosterMetrics.systemCardTextSpacing) {
            NavigationLink(value: route) {
                PosterArtwork(
                    imageURL: imageURL,
                    fallbackImageURL: fallbackImageURL,
                    progress: progress,
                    width: width,
                    imageAspectRatio: imageAspectRatio,
                    showsPlayOverlay: showsPlayOverlay,
                    availabilityBadge: availabilityBadge,
                    isDimmed: isDimmed,
                    placeholderTitle: artworkPlaceholderTitle,
                    watchBadge: watchBadge
                )
                .contentShape(.contextMenuPreview, artworkShape)
            }
            .duskTVOSSystemPosterButton()
            .focused($isFocused)
            .carouselLeadingFocusTarget()
            .tvQuickPlay(route: route, item: playbackItem)
            .contextMenu {
                contextMenuContent()
            }

            PosterCardText(
                title: title,
                subtitle: subtitle,
                width: width,
                unwatchedCount: unwatchedCount
            )
        }
        .frame(width: width, alignment: .topLeading)
        .zIndex(isFocused ? 1 : 0)
        #else
        NavigationLink(value: route) {
            PosterCard(
                imageURL: imageURL,
                fallbackImageURL: fallbackImageURL,
                title: title,
                subtitle: subtitle,
                progress: progress,
                width: width,
                imageAspectRatio: imageAspectRatio,
                showsPlayOverlay: showsPlayOverlay,
                availabilityBadge: availabilityBadge,
                isDimmed: isDimmed,
                isUnwatchedEpisodeImage: isUnwatchedEpisodeImage,
                unwatchedCount: unwatchedCount,
                artworkPlaceholderTitle: artworkPlaceholderTitle,
                watchBadge: watchBadge
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .macUIHoverSource()
        #else
        .duskSuppressTVOSButtonChrome()
        .contentShape(
            .contextMenuPreview,
            PosterArtworkPreviewShape(width: width, imageAspectRatio: imageAspectRatio)
        )
        #endif
        .contextMenu {
            contextMenuContent()
                .duskMenuItemIcons()
        }
        #endif
    }
}

extension PosterNavigationCard where ContextMenuContent == EmptyView {
    init(
        route: AppNavigationRoute,
        imageURL: URL?,
        title: String,
        subtitle: String? = nil,
        progress: Double? = nil,
        width: CGFloat = 130,
        imageAspectRatio: CGFloat = 2.0 / 3.0,
        showsPlayOverlay: Bool = false,
        availabilityBadge: String? = nil,
        isDimmed: Bool = false
    ) {
        self.route = route
        self.imageURL = imageURL
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.width = width
        self.imageAspectRatio = imageAspectRatio
        self.showsPlayOverlay = showsPlayOverlay
        self.availabilityBadge = availabilityBadge
        self.isDimmed = isDimmed
        self.contextMenuContent = { EmptyView() }
    }
}

struct PosterActionCard<ContextMenuContent: View>: View {
    let action: () -> Void
    let imageURL: URL?
    /// Loaded when `imageURL` fails; see `MediaItem.fallbackPoster`.
    var fallbackImageURL: URL? = nil
    let title: String
    var subtitle: String?
    var progress: Double?
    var width: CGFloat = 130
    var imageAspectRatio: CGFloat = 2.0 / 3.0
    var showsPlayOverlay = false
    var availabilityBadge: String? = nil
    var isDimmed = false
    var isUnwatchedEpisodeImage = false
    /// See `PosterArtwork.watchBadge`.
    var watchBadge: PosterWatchBadge? = nil
    @ViewBuilder let contextMenuContent: () -> ContextMenuContent
    #if os(tvOS)
    @FocusState private var isFocused: Bool
    #endif

    var body: some View {
        #if os(tvOS)
        let artworkShape = RoundedRectangle(
            cornerRadius: PosterArtwork.cornerRadius,
            style: .continuous
        )

        VStack(alignment: .leading, spacing: DuskPosterMetrics.systemCardTextSpacing) {
            Button(action: action) {
                PosterArtwork(
                    imageURL: imageURL,
                    fallbackImageURL: fallbackImageURL,
                    progress: progress,
                    width: width,
                    imageAspectRatio: imageAspectRatio,
                    showsPlayOverlay: showsPlayOverlay,
                    availabilityBadge: availabilityBadge,
                    isDimmed: isDimmed,
                    isUnwatchedEpisodeImage: isUnwatchedEpisodeImage,
                    watchBadge: watchBadge
                )
                .contentShape(.contextMenuPreview, artworkShape)
            }
            .duskTVOSSystemPosterButton()
            .focused($isFocused)
            .carouselLeadingFocusTarget()
            .tvQuickPlay(action: action)
            .contextMenu {
                contextMenuContent()
            }

            PosterCardText(
                title: title,
                subtitle: subtitle,
                width: width
            )
        }
        .frame(width: width, alignment: .topLeading)
        .zIndex(isFocused ? 1 : 0)
        #else
        Button(action: action) {
            PosterCard(
                imageURL: imageURL,
                fallbackImageURL: fallbackImageURL,
                title: title,
                subtitle: subtitle,
                progress: progress,
                width: width,
                imageAspectRatio: imageAspectRatio,
                showsPlayOverlay: showsPlayOverlay,
                availabilityBadge: availabilityBadge,
                isDimmed: isDimmed,
                isUnwatchedEpisodeImage: isUnwatchedEpisodeImage,
                watchBadge: watchBadge
            )
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .macUIHoverSource()
        #else
        .duskSuppressTVOSButtonChrome()
        .contentShape(
            .contextMenuPreview,
            PosterArtworkPreviewShape(width: width, imageAspectRatio: imageAspectRatio)
        )
        #endif
        .contextMenu {
            contextMenuContent()
                .duskMenuItemIcons()
        }
        #endif
    }
}

extension PosterActionCard where ContextMenuContent == EmptyView {
    init(
        action: @escaping () -> Void,
        imageURL: URL?,
        title: String,
        subtitle: String? = nil,
        progress: Double? = nil,
        width: CGFloat = 130,
        imageAspectRatio: CGFloat = 2.0 / 3.0,
        showsPlayOverlay: Bool = false,
        availabilityBadge: String? = nil,
        isDimmed: Bool = false
    ) {
        self.action = action
        self.imageURL = imageURL
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.width = width
        self.imageAspectRatio = imageAspectRatio
        self.showsPlayOverlay = showsPlayOverlay
        self.availabilityBadge = availabilityBadge
        self.isDimmed = isDimmed
        self.contextMenuContent = { EmptyView() }
    }
}

/// The long-press lift of an iOS poster card: just the artwork, rounded like
/// it, as tvOS does. The card's full shape also lifts the title lines below
/// it as a loose cut-out over the dimmed screen.
struct PosterArtworkPreviewShape: Shape {
    let width: CGFloat
    let imageAspectRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let artwork = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: min(width, rect.width),
            height: min(imageAspectRatio > 0 ? width / imageAspectRatio : width * 1.5, rect.height)
        )
        return RoundedRectangle(cornerRadius: PosterArtwork.cornerRadius, style: .continuous)
            .path(in: artwork)
    }
}
