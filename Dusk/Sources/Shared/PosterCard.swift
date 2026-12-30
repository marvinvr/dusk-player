import SwiftUI

struct PosterArtwork: View {
    static let cornerRadius: CGFloat = 16

    let imageURL: URL?
    var fallbackImageURL: URL? = nil
    var progress: Double?
    var width: CGFloat = 130
    var imageAspectRatio: CGFloat = 2.0 / 3.0
    var cornerRadius: CGFloat = Self.cornerRadius
    var showsPlayOverlay: Bool = false
    var availabilityBadge: String? = nil
    var isDimmed: Bool = false
    /// The image is an unwatched episode's own still; see `spoilerBlur`.
    var isUnwatchedEpisodeImage: Bool = false
    /// Written on the placeholder once there is no artwork at all (no URL, or
    /// every URL failed), so a card is never just an empty square. Not shown
    /// while an image is still loading.
    var placeholderTitle: String? = nil
    /// The checkmark badge in the top-trailing corner (`WatchedBadge`); nil
    /// shows none. See `MediaItem.posterWatchBadge`.
    var watchBadge: PosterWatchBadge? = nil

    @Environment(\.blursUnwatchedEpisodes) private var blursUnwatchedEpisodes
    #if os(macOS)
    /// The Mac shows the play glyph only under the pointer, like the TV app.
    @Environment(\.macUIIsHovered) private var isHovered
    #endif

    private var artworkShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        DuskAsyncImage(url: imageURL, fallbackURL: fallbackImageURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            case .failure:
                missingArtworkPlaceholder
            case .empty:
                if imageURL == nil, fallbackImageURL == nil {
                    missingArtworkPlaceholder
                } else {
                    placeholder
                }
            }
        }
        .frame(width: width, height: imageHeight)
        .spoilerBlur(isUnwatchedEpisodeImage)
        .overlay {
            if isDimmed {
                Color.black.opacity(0.42)
            }
        }
        #if os(macOS)
        .overlay {
            if showsPlayOverlay {
                Color.black.opacity(isHovered ? 0.18 : 0)
                    .animation(.easeOut(duration: 0.16), value: isHovered)
            }
        }
        #endif
        .overlay {
            // A blurred still carries the spoiler glyph in the same spot.
            if showsPlayOverlay, showsPlayGlyph, !(blursUnwatchedEpisodes && isUnwatchedEpisodeImage) {
                Image(systemName: "play.fill")
                    .font(.system(size: playOverlaySymbolSize, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(playOverlayPadding)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let watchBadge, availabilityBadge?.isEmpty ?? true {
                WatchedBadge(state: watchBadge, isOnPoster: !isHorizontalArtwork)
                    .padding(WatchedBadge.inset)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let availabilityBadge, !availabilityBadge.isEmpty {
                Text(availabilityBadge)
                    .font(DuskFont.badge(ios: .caption2.weight(.bold)))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, availabilityBadgeHorizontalPadding)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let progress, progress > 0 {
                progressBar(progress: progress)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }
        }
        .clipShape(artworkShape)
        #if !os(tvOS)
        // The clip only hides the part of a filled image that overflows the
        // frame. Without this, landscape art in a 2:3 poster also took the
        // taps on the cards beside it.
        .contentShape(Rectangle())
        #endif
        #if os(macOS)
        .macUIHoverLift(cornerRadius: cornerRadius)
        #endif
    }

    private var isHorizontalArtwork: Bool {
        imageAspectRatio > 1
    }

    private var showsPlayGlyph: Bool {
        #if os(macOS)
        isHovered
        #else
        true
        #endif
    }

    /// The badge text shrinks to `DuskFont.badge` on tvOS, so the pill needs
    /// relatively more horizontal padding there to stay a pill rather than a
    /// tight box around two words.
    private var availabilityBadgeHorizontalPadding: CGFloat {
        #if os(tvOS)
        9
        #else
        7
        #endif
    }

    private var playOverlaySymbolSize: CGFloat {
        #if os(tvOS)
        isHorizontalArtwork ? 34 : 28
        #elseif os(macOS)
        18
        #else
        25
        #endif
    }

    private var playOverlayPadding: CGFloat {
        #if os(tvOS)
        isHorizontalArtwork ? 16 : 14
        #elseif os(macOS)
        12
        #else
        14
        #endif
    }

    private var placeholder: some View {
        artworkShape
            .fill(Color.duskSurface)
            .overlay {
                Image(systemName: isHorizontalArtwork ? "play.rectangle" : "film")
                    .font(DuskFont.glyphLarge(ios: .title2))
                    .foregroundStyle(Color.duskTextSecondary)
            }
    }

    /// The plain placeholder, with the title when the caller gave one.
    @ViewBuilder
    private var missingArtworkPlaceholder: some View {
        if let placeholderTitle = placeholderTitle?.nilIfEmpty {
            artworkShape
                .fill(Color.duskSurface)
                .overlay {
                    VStack(spacing: missingArtworkSpacing) {
                        Image(systemName: isHorizontalArtwork ? "play.rectangle" : "film")
                            .font(DuskFont.glyphLarge(ios: .title2))
                        Text(placeholderTitle)
                            .font(missingArtworkTitleFont)
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Color.duskTextSecondary)
                    .padding(missingArtworkPadding)
                }
                .accessibilityHidden(true)
        } else {
            placeholder
        }
    }

    private var missingArtworkTitleFont: Font {
        #if os(tvOS)
        .system(size: 24, weight: .semibold)
        #else
        .footnote.weight(.semibold)
        #endif
    }

    private var missingArtworkSpacing: CGFloat {
        #if os(tvOS)
        14
        #else
        8
        #endif
    }

    private var missingArtworkPadding: CGFloat {
        #if os(tvOS)
        20
        #else
        10
        #endif
    }

    private var imageHeight: CGFloat {
        guard imageAspectRatio > 0 else { return width * 1.5 }
        return width / imageAspectRatio
    }

    /// Resume progress in the neutral TV-app look: white on a dark track.
    private func progressBar(progress: Double) -> some View {
        let clampedProgress = max(0, min(progress, 1.0))
        let height = DuskPosterMetrics.posterProgressBarHeight

        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.black.opacity(0.42))
                .frame(height: height)
            GeometryReader { geo in
                Capsule()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: geo.size.width * clampedProgress, height: height, alignment: .leading)
            }
        }
        .frame(height: height)
        .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
    }
}

// MARK: - Watched badge

/// What `WatchedBadge` says about an item: watched, or, for a show or season,
/// how many of its episodes are.
enum PosterWatchBadge: Hashable, Sendable {
    case watched
    case partlyWatched(episodes: Int, of: Int)

    /// A show or season's badge from the server's episode counts. Nil when
    /// nothing is watched or a count is missing.
    init?(watchedEpisodes: Int?, totalEpisodes: Int?) {
        guard let watchedEpisodes, let totalEpisodes, totalEpisodes > 0, watchedEpisodes > 0 else { return nil }
        self = watchedEpisodes >= totalEpisodes
            ? .watched
            : .partlyWatched(episodes: watchedEpisodes, of: totalEpisodes)
    }

    /// Watched share of the episodes, 0...1; nil once fully watched.
    var share: Double? {
        switch self {
        case .watched: nil
        case .partlyWatched(let episodes, let total): Double(episodes) / Double(total)
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .watched: "Watched"
        case .partlyWatched(let episodes, let total): "\(episodes) of \(total) episodes watched"
        }
    }
}

/// The watched mark on a poster or still: a white checkmark on a dark glass
/// disc, inset from the top-trailing corner. Dark glass with a hairline rim
/// and a soft shadow keeps it legible on bright and dark art alike; no colour,
/// per STYLE.md. A partly watched show or season adds a white arc along the
/// rim, clockwise from the top, as long as its watched share.
struct WatchedBadge: View {
    var state: PosterWatchBadge = .watched
    /// On a 2:3 poster rather than a 16:9 still. tvOS posters are narrower
    /// than its episode stills, so they take a smaller badge.
    var isOnPoster = false

    private var diameter: CGFloat {
        #if os(tvOS)
        isOnPoster ? 40 : 52
        #elseif os(macOS)
        24
        #else
        26
        #endif
    }

    /// Room between the badge and the artwork's edges, so it sits inside
    /// the rounded corner rather than in it.
    static var inset: CGFloat {
        #if os(tvOS)
        14
        #else
        8
        #endif
    }

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: diameter * 0.44, weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: diameter, height: diameter)
            .background {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().fill(Color.black.opacity(0.42)))
                    .environment(\.colorScheme, .dark)
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            .overlay {
                if let share = state.share {
                    Circle()
                        .inset(by: arcInset + arcWidth / 2)
                        .trim(from: 0, to: Self.arcLength(share: share))
                        .stroke(Color.white, style: StrokeStyle(lineWidth: arcWidth, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            .accessibilityElement()
            .accessibilityLabel(state.accessibilityLabel)
    }

    private var arcWidth: CGFloat {
        diameter * 0.09
    }

    /// Keeps a dark edge outside the arc, so it doesn't run into white artwork.
    private var arcInset: CGFloat {
        diameter * 0.04
    }

    /// The drawn part of the rim. One episode of a long show still leaves a
    /// visible start, and one missing episode a visible gap.
    static func arcLength(share: Double) -> Double {
        min(max(share, 0.05), 0.93)
    }
}

// MARK: - Spoiler blur

extension EnvironmentValues {
    /// Settings › Appearance › Blur Unwatched Episodes, set once at the app
    /// root so shared artwork views need no `UserPreferences`.
    @Entry var blursUnwatchedEpisodes = false
}

extension MediaItem {
    /// A TV episode the user hasn't finished. In-progress counts, as in Plex's
    /// own Unwatched filter: the rest of the episode is still ahead.
    var isUnwatchedEpisode: Bool {
        type == .episode && !isWatched
    }

    /// Whether `preferredLandscape` is the unwatched episode's own still
    /// rather than inherited show art.
    var landscapeImageIsUnwatchedEpisodeStill: Bool {
        isUnwatchedEpisode && thumb != nil && preferredLandscape?.locator == thumb
    }
}

extension View {
    /// Blurs an unwatched episode's own image (the frame Plex grabbed, or the
    /// agent's still) when Blur Unwatched Episodes is on, with an `eye.slash`
    /// glyph over the middle. Apply it to the image's final frame, before any
    /// badges or progress bars, so only the artwork blurs. The radius follows
    /// the frame's short side, so a small card and a full hero end up equally
    /// unreadable.
    func spoilerBlur(_ isUnwatchedEpisodeImage: Bool, showsGlyph: Bool = true) -> some View {
        modifier(SpoilerBlurModifier(isUnwatchedEpisodeImage: isUnwatchedEpisodeImage, showsGlyph: showsGlyph))
    }
}

private struct SpoilerBlurModifier: ViewModifier {
    @Environment(\.blursUnwatchedEpisodes) private var blursUnwatchedEpisodes

    let isUnwatchedEpisodeImage: Bool
    let showsGlyph: Bool

    @State private var shortSide: CGFloat = 0

    func body(content: Content) -> some View {
        let isActive = blursUnwatchedEpisodes && isUnwatchedEpisodeImage

        // Radius 0 rather than a branch, so toggling never rebuilds the image
        // view and makes it reload.
        content
            .blur(radius: isActive ? blurRadius : 0, opaque: true)
            .overlay {
                if isActive, showsGlyph {
                    Image(systemName: "eye.slash")
                        .font(.system(size: glyphSize, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                min(proxy.size.width, proxy.size.height)
            } action: { newValue in
                shortSide = newValue
            }
    }

    private var blurRadius: CGFloat {
        min(max(shortSide * 0.12, 8), 64)
    }

    private var glyphSize: CGFloat {
        min(max(shortSide * 0.24, 16), 48)
    }
}

struct PosterCardText: View {
    let title: String
    var subtitle: String?
    var width: CGFloat = 130
    /// Episodes left in a partially watched season, drawn beside the subtitle
    /// at its size (`UnwatchedCountBadge`). Nil shows nothing.
    var unwatchedCount: Int? = nil
    #if os(macOS)
    @Environment(\.macUIPosterTitleLines) private var macTitleLines
    #endif

    var body: some View {
        #if os(macOS)
        // A grid reserves two title lines for every card, so each row's
        // titles start and its next row begins at the same height; the
        // subtitle stays right under a one-line title.
        if macTitleLines > 1 {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: DuskPosterMetrics.cardTextSpacing) {
                    Text(verbatim: "X\nX")
                        .font(DuskPosterMetrics.titleFont)
                        .lineLimit(macTitleLines)
                    Text(verbatim: "X")
                        .font(DuskPosterMetrics.subtitleFont)
                }
                .hidden()
                .accessibilityHidden(true)

                textStack
            }
        } else {
            textStack
        }
        #else
        textStack
        #endif
    }

    private var textStack: some View {
        VStack(alignment: .leading, spacing: DuskPosterMetrics.cardTextSpacing) {
            titleRow

            subtitleRow
        }
    }


    @ViewBuilder
    private var titleRow: some View {
        #if os(macOS)
        // Shelves one line; grids two, reserved, so a row's subtitles line up.
        Text(title)
            .font(DuskPosterMetrics.titleFont)
            .foregroundStyle(Color.primary)
            .lineLimit(macTitleLines)
            .help(title)
            .frame(width: width, alignment: .leading)
        #else
        Text(title)
            .font(DuskPosterMetrics.titleFont)
            .foregroundStyle(Color.primary)
            .lineLimit(2)
            .frame(width: width, alignment: .leading)
        #endif
    }

    @ViewBuilder
    private var subtitleRow: some View {
        let subtitle = subtitle?.nilIfEmpty
        if subtitle != nil || unwatchedCount != nil {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let subtitle {
                    Text(subtitle)
                        .lineLimit(1)
                }

                if let unwatchedCount {
                    UnwatchedCountBadge(count: unwatchedCount)
                        .fontWeight(.semibold)
                }
            }
            .font(DuskPosterMetrics.subtitleFont)
            .foregroundStyle(Color.primary.opacity(0.68))
            .frame(width: width, alignment: .leading)
        } else {
            Text(" ")
                .font(DuskPosterMetrics.subtitleFont)
                .hidden()
                .frame(width: width, alignment: .leading)
        }
    }
}

/// Reusable poster card with async image, title, and optional progress bar.
struct PosterCard: View {
    let imageURL: URL?
    var fallbackImageURL: URL? = nil
    let title: String
    var subtitle: String?
    /// 0...1 progress for partially watched items. Nil hides the bar.
    var progress: Double?
    var width: CGFloat = 130
    var imageAspectRatio: CGFloat = 2.0 / 3.0
    var showsPlayOverlay: Bool = false
    var availabilityBadge: String? = nil
    var isDimmed: Bool = false
    var isUnwatchedEpisodeImage: Bool = false
    var unwatchedCount: Int? = nil
    var artworkPlaceholderTitle: String? = nil
    /// See `PosterArtwork.watchBadge`.
    var watchBadge: PosterWatchBadge? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                placeholderTitle: artworkPlaceholderTitle,
                watchBadge: watchBadge
            )

            PosterCardText(
                title: title,
                subtitle: subtitle,
                width: width,
                unwatchedCount: unwatchedCount
            )
        }
        .frame(width: width, alignment: .topLeading)
    }
}

/// The unwatched-episode count of a partially watched season: the system's
/// numbered circle symbol, so it takes its font and colour from the text
/// beside it. Callers leave out `.imageScale(.small)`: the digit gets
/// illegible at that scale. The symbols stop at 50; longer seasons get the number in a matching capsule.
struct UnwatchedCountBadge: View {
    let count: Int

    var body: some View {
        Group {
            if (0...50).contains(count) {
                Image(systemName: "\(count).circle.fill")
            } else {
                Text(verbatim: "\(count)")
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.2)))
            }
        }
        .accessibilityLabel(count == 1 ? "1 unwatched episode" : "\(count) unwatched episodes")
    }
}

struct MediaItemContextMenuContent: View {
    let item: MediaItem
    var onMarkWatched: (() -> Void)?
    var onMarkUnwatched: (() -> Void)?
    var detailsRoute: AppNavigationRoute? = nil
    var detailsLabel: String = "View Details"
    /// Off where the item already is in a playlist (the playlist page).
    var showsAddToPlaylist = true
    /// The folder the Mac menu's Play continues through.
    var playThrough: PlaybackListContext? = nil

    var body: some View {
        #if os(macOS)
        MacItemContextMenu(
            item: item,
            onMarkWatched: onMarkWatched,
            onMarkUnwatched: onMarkUnwatched,
            detailsRoute: detailsRoute,
            detailsLabel: detailsLabel,
            showsAddToPlaylist: showsAddToPlaylist,
            playThrough: playThrough
        )
        #else
        iOSBody
        #endif
    }

    @ViewBuilder
    private var iOSBody: some View {
        if item.canMarkWatchedFromContextMenu, let onMarkWatched {
            Button(action: onMarkWatched) {
                Label("Mark Watched", systemImage: "eye")
            }
        }

        if item.canMarkUnwatchedFromContextMenu, let onMarkUnwatched {
            Button(action: onMarkUnwatched) {
                Label("Mark Unwatched", systemImage: "eye.slash")
            }
        }

        if let detailsRoute {
            NavigationLink(value: detailsRoute) {
                Label(detailsLabel, systemImage: "info.circle")
            }
        }

        if let seasonRoute = item.contextMenuSeasonRoute {
            NavigationLink(value: seasonRoute) {
                Label("Go to Season", systemImage: "rectangle.stack")
            }
        }

        if let showRoute = item.contextMenuShowRoute {
            NavigationLink(value: showRoute) {
                Label("Go to Show", systemImage: "tv.fill")
            }
        }

        if showsAddToPlaylist {
            AddToPlaylistMenuButton(target: AddToPlaylistTarget(item: item))
        }

        WatchlistMenuButton(item: item)
    }
}

extension MediaItem {
    var canMarkWatchedFromContextMenu: Bool {
        switch type {
        case .movie, .episode, .clip:
            return !isWatched
        case .show, .season:
            if let episodeCount, episodeCount > 0, let watchedEpisodeCount {
                return watchedEpisodeCount < episodeCount
            }
            return !isWatched
        default:
            return false
        }
    }

    /// Continue Watching still lists a title the user has finished before once
    /// they start it again. `playCount` then hides Mark Watched on poster
    /// menus, but this row is the in-progress copy, and marking it watched is
    /// the scrobble that takes it off the row.
    /// A movie, episode or video with a resume position (a rewatch too): its
    /// menu offers "Play from Start" beside the tap that resumes.
    var canPlayFromStartFromContextMenu: Bool {
        switch type {
        case .movie, .episode, .clip:
            return isPartiallyWatched
        default:
            return false
        }
    }

    var canMarkWatchedFromContinueWatchingMenu: Bool {
        if canMarkWatchedFromContextMenu { return true }
        switch type {
        case .movie, .episode, .clip:
            return isPartiallyWatched
        default:
            return false
        }
    }

    var canMarkUnwatchedFromContextMenu: Bool {
        switch type {
        case .movie, .episode, .clip:
            return isWatched || isPartiallyWatched
        case .show:
            if let watchedEpisodeCount {
                return watchedEpisodeCount > 0
            }
            return isWatched || isPartiallyWatched
        case .season:
            if let watchedEpisodeCount, watchedEpisodeCount > 0 {
                return true
            }
            return isWatched || isPartiallyWatched || canMarkWatchedFromContextMenu
        default:
            return false
        }
    }

    /// A relative of this item — its season or its show — always lives on the
    /// same server, so the route inherits this item's `serverID`.
    private func relativeID(_ itemID: String) -> MediaItemID {
        MediaItemID(serverID: serverID, itemID: itemID)
    }

    // tvOS has one page per show that every episode/season/show route opens, so
    // the item's own details entry already lands there; separate season and show
    // entries would just open the same page again.
    var contextMenuSeasonRoute: AppNavigationRoute? {
        #if os(tvOS)
        return nil
        #else
        guard type == .episode, let parentID else { return nil }
        return .media(type: .season, id: relativeID(parentID))
        #endif
    }

    var contextMenuShowRoute: AppNavigationRoute? {
        #if os(tvOS)
        return nil
        #else
        switch type {
        case .episode:
            guard let grandparentID else { return nil }
            return .media(type: .show, id: relativeID(grandparentID))
        case .season:
            guard let parentID else { return nil }
            return .media(type: .show, id: relativeID(parentID))
        default:
            return nil
        }
        #endif
    }
}
