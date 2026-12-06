import SwiftUI

// MARK: - Detail Hero Section

@MainActor
func usesFullWidthDetailActionButtons(for sizeClass: UserInterfaceSizeClass?) -> Bool {
    #if os(iOS)
    sizeClass == .compact && UIDevice.current.userInterfaceIdiom == .phone
    #else
    false
    #endif
}

var detailHeroActionSpacing: CGFloat {
    #if os(tvOS)
    22
    #elseif os(macOS)
    8
    #else
    12
    #endif
}

/// Minimum height of a detail-hero action label. tvOS sits a touch lower than iOS
/// because its label is the 27pt `buttonLabel` token rather than a 38pt semantic
/// style; iOS keeps the value it has always had.
var detailHeroActionLabelMinHeight: CGFloat {
    #if os(tvOS)
    30
    #else
    34
    #endif
}

#if os(tvOS)
/// Contained width for the left-aligned tvOS primary action, so "Play" / "Resume"
/// doesn't hug its own label. Scaled down with the label type.
let detailHeroTVActionLabelMinWidth: CGFloat = 220
#endif

/// Horizontal alignment of the stacked primary + secondary hero actions: the
/// iOS secondary row centres under the full-width primary; the Mac's hugging
/// primary and its secondary row share a leading edge.
var detailHeroActionStackAlignment: HorizontalAlignment {
    #if os(macOS)
    .leading
    #else
    .center
    #endif
}

/// Gap above each detail-page section below the hero.
var detailSectionSpacing: CGFloat {
    #if os(macOS)
    MacUILayout.sectionSpacing
    #else
    40
    #endif
}

/// The airier tvOS hero shared by the movie and series pages (Infuse-like
/// rhythm). Gaps are between layout boxes; the comments give the resulting
/// ink-to-ink distance on screen, which is what the design was measured in.
enum DetailHeroTVLayout {
    /// Logo → episode title (ink 49). The logo sits on the bottom of its
    /// 124pt slot, so a wide, short logo keeps the same gap.
    static let logoToTitle: CGFloat = 40
    /// Logo → first metadata line on pages without a title line (ink 49).
    static let logoToMetadata: CGFloat = 42
    /// Episode title → metadata line (ink 53).
    static let titleToMetadata: CGFloat = 38
    /// Metadata → summary (ink 35).
    static let metadataToSummary: CGFloat = 26
    /// Summary → action row (ink 44 under a full 3-line summary).
    static let summaryToActions: CGFloat = 44
    /// Space above the logo; the hero is bottom-anchored, so this only
    /// matters when the block nearly fills the hero.
    static let topPadding: CGFloat = 24
    /// Summary lines and width in the hero.
    static let summaryLineLimit = 3
    static let summaryMaxWidth: CGFloat = 820
    static let summaryLineSpacing: CGFloat = 3
    /// Episode title 31 → 36, its metadata line 25 → 29 (Infuse ~36 / ~29).
    static let episodeTitleFont = Font.system(size: 36, weight: .semibold)
    static let episodeMetadataFont = Font.system(size: 29, weight: .medium)
    /// Extra hero height over the old compact heights, so the taller block
    /// keeps its logo below the tab bar and the rows start lower.
    static let seriesExtraHeroHeight: CGFloat = 100
    static let movieExtraHeroHeight: CGFloat = 100
}

/// Height of a detail hero without the top inset. The Mac sizes the hero to
/// `MacUILayout.detailHeroHeightFraction` of the window (with a floor for the
/// title block), so the first section title always shows.
func detailHeroBaseHeight(containerHeight: CGFloat, topInset: CGFloat) -> CGFloat {
    #if os(macOS)
    let windowHeight = containerHeight + topInset
    return max(windowHeight * MacUILayout.detailHeroHeightFraction, 400) - topInset
    #else
    // iPad: a taller hero, the first section ~88 % down a 13" landscape screen.
    DuskPosterMetrics.isPad
        ? min(max(containerHeight * 0.84, 520), 900)
        : min(max(containerHeight * 0.72, 520), 760)
    #endif
}

extension View {
    /// Pulls the detail page's scroll content up under the top safe area so the
    /// hero backdrop runs under the bar. On the Mac the scroll view itself
    /// ignores the top safe area (`macHeroUnderToolbar()`), so nothing moves.
    @ViewBuilder
    func detailHeroPullsUnderTopInset(_ topInset: CGFloat) -> some View {
        #if os(macOS)
        self
        #else
        self.padding(.top, -topInset)
        #endif
    }

    /// Room under the last section of a Mac detail page, so the page never
    /// ends flush with the window's bottom edge. No-op on iOS and tvOS.
    @ViewBuilder
    func detailMacPageBottomInset() -> some View {
        #if os(macOS)
        self.padding(.bottom, 48)
        #else
        self
        #endif
    }

    /// The window title of a detail page (Window menu, Mission Control). The
    /// visible title is hidden over the hero by `macHeroUnderToolbar()`.
    /// No-op on iOS and tvOS, whose detail pages carry no bar title.
    @ViewBuilder
    func detailMacWindowTitle(_ title: String?) -> some View {
        #if os(macOS)
        self.navigationTitle(title ?? "")
        #else
        self
        #endif
    }
}

/// Horizontal alignment for the detail hero's text/action blocks. iPhone centers
/// the whole hero (no poster); iPad and tvOS stay leading-aligned.
@MainActor
func detailHeroContentAlignment(for sizeClass: UserInterfaceSizeClass?) -> HorizontalAlignment {
    usesFullWidthDetailActionButtons(for: sizeClass) ? .center : .leading
}

/// Text alignment counterpart to `detailHeroContentAlignment(for:)`.
@MainActor
func detailHeroTextAlignment(for sizeClass: UserInterfaceSizeClass?) -> TextAlignment {
    usesFullWidthDetailActionButtons(for: sizeClass) ? .center : .leading
}

/// Whether the synopsis should render as its own section below the hero. The iPad
/// (regular) hero shows the description in its right column, so it is suppressed
/// below there; iPhone and tvOS keep the separate section.
@MainActor
func detailShowsSynopsisBelowHero(for sizeClass: UserInterfaceSizeClass?) -> Bool {
    #if os(tvOS)
    true
    #else
    sizeClass != .regular
    #endif
}

struct OfflineMetadataBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(DuskFont.glyphSmall(ios: .caption.weight(.semibold)))
                .foregroundStyle(Color.duskTextSecondary)

            Text(message)
                .font(DuskFont.caption(ios: .caption.weight(.medium)))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.duskSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// The show-title header shown in the season and episode detail heroes: the
/// show's clear-logo art (centered) when Plex provides it, falling back to the
/// show name, and wrapped in a link to the show so it doubles as navigation.
/// tvOS keeps the plain text — the image treatment is iOS-only.
struct DetailHeroShowTitleLink: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String
    let logoURL: URL?
    let showRoute: AppNavigationRoute?

    // This is the show logo in its subordinate *supertitle* role (above a
    // season/episode text title), so it stays intentionally smaller than the
    // hero's main title artwork (`DetailHeroSection.titleArtworkHeight`).
    private var logoHeight: CGFloat {
        #if os(macOS)
        52
        #else
        sizeClass == .regular ? 68 : 60
        #endif
    }

    var body: some View {
        #if os(tvOS)
        titleText
        #else
        if let showRoute {
            NavigationLink(value: showRoute) {
                content
            }
            .buttonStyle(.plain)
            .duskSuppressTVOSButtonChrome()
        } else {
            content
        }
        #endif
    }

    // Centered on iPhone (the hero is a single centered column); leading on iPad,
    // where the artwork heads the left column of the two-column hero and is capped
    // to the same width as the Play button beneath it.
    #if !os(tvOS)
    private var contentAlignment: Alignment {
        sizeClass == .regular ? .leading : .center
    }

    @ViewBuilder
    private var content: some View {
        if let logoURL {
            DuskAsyncImage(url: logoURL) { phase in
                switch phase {
                case let .success(image):
                    let art = image
                        .resizable()
                        .scaledToFit()
                    #if os(macOS)
                    // A supertitle over the season/episode title: small and
                    // height-bound, whatever the logo's aspect ratio.
                    art.frame(maxWidth: 240, maxHeight: 52, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    #else
                    if sizeClass == .regular {
                        // iPad: fill the column width so it matches the Play button.
                        art.frame(width: detailHeroRegularPrimaryWidth, alignment: contentAlignment)
                    } else {
                        art
                            .frame(maxHeight: logoHeight)
                            .frame(maxWidth: .infinity, alignment: contentAlignment)
                    }
                    #endif
                case .empty:
                    Color.clear
                        .frame(height: logoHeight)
                case .failure:
                    alignedTitleText
                }
            }
        } else {
            alignedTitleText
        }
    }

    private var alignedTitleText: some View {
        titleText
            .frame(maxWidth: .infinity, alignment: contentAlignment)
    }
    #endif

    private var titleText: some View {
        Text(title)
            .font(DuskFont.metadata(ios: .subheadline.weight(.medium)))
            .foregroundStyle(Color.primary.opacity(0.78))
    }
}

/// Pins the iPad hero's right-column synopsis to the top of the Play button in
/// the left column, so anything above the synopsis (a season/episode title and
/// marker) sits above the button rather than level with the metadata.
private extension VerticalAlignment {
    enum HeroDescriptionTop: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[.top]
        }
    }

    static let heroDescriptionTop = VerticalAlignment(HeroDescriptionTop.self)
}

#if os(iOS)
/// The navigation bar over a detail hero: its Back button is dark glass while
/// the hero's artwork is under it, and follows the page once the page scrolls
/// past the artwork. Forced dark all the way, it was a grey disc with a white
/// chevron over a light page.
struct DetailHeroToolbarScheme: ViewModifier {
    /// The top part of the hero that stays dark artwork; below it the hero
    /// fades into the page.
    static let artworkFraction: CGFloat = 0.7
    /// A navigation bar's height under the top safe area.
    private static let barHeight: CGFloat = 44

    let artworkHeight: CGFloat
    let topInset: CGFloat
    @State private var isUnderBar = true

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { [artworkHeight, topInset] proxy in
                proxy.frame(in: .global).minY + artworkHeight > topInset + Self.barHeight
            } action: { isUnderBar in
                self.isUnderBar = isUnderBar
            }
            .toolbarColorScheme(isUnderBar ? .dark : nil, for: .navigationBar)
    }
}
#endif

struct DetailHeroSection<Supertitle: View, Subtitle: View, Actions: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The page's scheme (the hero itself is always dark): Light mode needs
    /// a longer dark run-out below the actions before the fade.
    @Environment(\.colorScheme) private var pageColorScheme

    let backdropURL: URL?
    /// The backdrop is an unwatched episode's own still; see `spoilerBlur`.
    var blursBackdrop = false
    let titleArtworkURL: URL?
    let title: String
    var descriptionText: String? = nil
    /// Hide Spoilers: the description blurs until revealed.
    var blursDescription = false
    let topInset: CGFloat
    let containerWidth: CGFloat
    var backgroundLeadingInset: CGFloat = 0
    var heroBaseHeight: CGFloat = 380
    var keepsPreviousBackdropWhileLoading = false
    var titleLineLimit: Int = 2
    /// Optional small view shown directly under the title (e.g. an episode's
    /// season·episode marker). Kept as `AnyView` so callers can opt in without
    /// adding another generic parameter to every hero.
    var titleAccessory: AnyView? = nil
    /// iPad: a text title (no clear-logo) that is the page's own name, like a
    /// playlist's, heads the left column above the metadata instead of the
    /// right column a season/episode title uses.
    var leadsWithTextTitle = false
    /// tvOS: the airier `DetailHeroTVLayout` rhythm (movie and series pages)
    /// instead of the compact 8/16 stack. Ignored on other platforms.
    var usesAiryTVLayout = false
    @ViewBuilder var supertitle: Supertitle
    @ViewBuilder var subtitle: Subtitle
    @ViewBuilder var actions: Actions

    init(
        backdropURL: URL?,
        blursBackdrop: Bool = false,
        titleArtworkURL: URL? = nil,
        title: String,
        descriptionText: String? = nil,
        blursDescription: Bool = false,
        topInset: CGFloat,
        containerWidth: CGFloat,
        backgroundLeadingInset: CGFloat = 0,
        heroBaseHeight: CGFloat = 380,
        keepsPreviousBackdropWhileLoading: Bool = false,
        titleLineLimit: Int = 2,
        titleAccessory: AnyView? = nil,
        leadsWithTextTitle: Bool = false,
        usesAiryTVLayout: Bool = false,
        @ViewBuilder supertitle: () -> Supertitle,
        @ViewBuilder subtitle: () -> Subtitle,
        @ViewBuilder actions: () -> Actions
    ) {
        self.backdropURL = backdropURL
        self.blursBackdrop = blursBackdrop
        self.titleArtworkURL = titleArtworkURL
        self.title = title
        self.descriptionText = descriptionText
        self.blursDescription = blursDescription
        self.topInset = topInset
        self.containerWidth = containerWidth
        self.backgroundLeadingInset = backgroundLeadingInset
        self.heroBaseHeight = heroBaseHeight
        self.keepsPreviousBackdropWhileLoading = keepsPreviousBackdropWhileLoading
        self.titleLineLimit = titleLineLimit
        self.titleAccessory = titleAccessory
        self.leadsWithTextTitle = leadsWithTextTitle
        self.usesAiryTVLayout = usesAiryTVLayout
        self.supertitle = supertitle()
        self.subtitle = subtitle()
        self.actions = actions()
    }

    private var heroHeight: CGFloat { heroBaseHeight + topInset }

    var body: some View {
        let horizontalPadding: CGFloat = {
            #if os(tvOS)
            DuskPosterMetrics.detailHorizontalPadding
            #elseif os(macOS)
            MacUILayout.contentInset
            #else
            DuskPosterMetrics.detailHorizontalPadding
            #endif
        }()
        let contentTopPadding: CGFloat = {
            #if os(tvOS)
            topInset + (usesAiryTVLayout ? DetailHeroTVLayout.topPadding : 80)
            #elseif os(macOS)
            topInset + 20
            #else
            topInset + 64
            #endif
        }()
        let contentBottomPadding: CGFloat = {
            #if os(tvOS)
            40
            #elseif os(macOS)
            macBottomPadding
            #else
            // Sit the title block lower so it reads over the background fade
            // rather than the busier middle of the artwork — easier to read,
            // especially the dark text in Light mode. iPad: the first section
            // sits 40 pt under the actions.
            DuskPosterMetrics.isPad ? 0 : 14
            #endif
        }()
        let titleArtworkHeight: CGFloat = {
            // Match the home cinematic hero's title-logo size so the clear-logo
            // reads at the same scale on detail pages as in the home carousel
            // (HomeCinematicHeroLayout.titleLogoMaxHeight: 124 tvOS / 108 iOS).
            #if os(tvOS)
            124
            #else
            108
            #endif
        }()

        let backdrop = ZStack {
            DetailHeroBackdrop(
                imageURL: backdropURL,
                height: heroHeight,
                imageAlignment: Self.backdropAlignment,
                imageTopInset: Self.backdropTopInset,
                keepsPreviousImageWhileLoading: keepsPreviousBackdropWhileLoading,
                blursImage: blursBackdrop
            )

            DetailHeroScrim(isCentered: usesFullWidthDetailActionButtons(for: sizeClass))
        }
        .frame(width: containerWidth, height: heroHeight, alignment: .leading)
        // The art holds full strength to the last stretch and melts into the
        // page there (a mask, so the page fill is the only colour at the seam).
        .mask { detailHeroMeltMask(fadeStart: max(0, 1 - Self.meltHeight / max(heroHeight, 1))) }

        let content = heroContent(titleArtworkHeight: titleArtworkHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, contentBottomPadding)
            .padding(.top, contentTopPadding)

        #if os(tvOS)
        ZStack(alignment: .bottomLeading) {
            lightPageBackdrop(backdrop)
                .offset(x: -backgroundLeadingInset)
                .allowsHitTesting(false)
            content
                .padding(.bottom, lightRunOut)
                .environment(\.colorScheme, .dark)
        }
        .frame(height: heroHeight + lightRunOut)
        .frame(maxWidth: .infinity)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #elseif os(macOS)
        // Always a dark context, in Light mode too: the title block reads over
        // a dark scrim and the hero only fades into the page below it.
        content
            .environment(\.colorScheme, .dark)
            .frame(height: macHeroHeight)
            .frame(maxWidth: .infinity)
            .background(alignment: .leading) { macBackdrop }
            // The first section's top spacing overlaps the hero's last
            // (near-page-colour) stretch, so hero → section stays tight.
            .padding(.bottom, -Self.macSectionOverlap)
        #else
        // A background, not a ZStack sibling: running under the side insets
        // (iPhone landscape, iPhone Duo's vertical bar) makes the backdrop
        // wider than the page, and as a sibling it widened the hero and pushed
        // the centered iPhone column off the safe area's center.
        content
            .padding(.bottom, lightRunOut)
            .environment(\.colorScheme, .dark)
            .frame(height: heroHeight + lightRunOut)
            .frame(maxWidth: .infinity)
            .background(alignment: .leading) {
                lightPageBackdrop(backdrop)
                    .offset(x: -backgroundLeadingInset)
                    .allowsHitTesting(false)
            }
            .modifier(DetailHeroToolbarScheme(
                artworkHeight: isLightPage
                    ? heroHeight + lightRunOut - Self.lightFadeHeight
                    : heroHeight * DetailHeroToolbarScheme.artworkFraction,
                topInset: topInset
            ))
        #endif
    }

    /// tvOS: the art hangs from its top edge, `backdropTopInset` below the
    /// hero's top, so faces near the top of the art land below the floating
    /// tab bar (a 16:9 backdrop sits 236 pt lower than centred) and a dark
    /// band sits behind the tab bar. The crop comes off the bottom, under the
    /// melt.
    private static var backdropAlignment: Alignment {
        #if os(tvOS)
        .top
        #else
        .center
        #endif
    }

    private static var backdropTopInset: CGFloat {
        #if os(tvOS)
        85
        #else
        0
        #endif
    }

    /// The hero's last stretch, where the art melts into the page. Everything
    /// above it is art at full strength under `DetailHeroScrim`.
    private static var meltHeight: CGFloat {
        #if os(tvOS)
        170
        #else
        100
        #endif
    }

    #if !os(macOS)
    // The hero is a dark context in both appearances (white text, white
    // clear-logos). In Light mode its dark area runs on `lightRunOut` below the
    // title block, then a short, steep fade melts it into the light page, so
    // the text never sits on the light wash.
    private var isLightPage: Bool { pageColorScheme == .light }

    private var lightRunOut: CGFloat { isLightPage ? Self.lightDarkRunOut : 0 }

    private static var lightDarkRunOut: CGFloat {
        #if os(tvOS)
        64
        #else
        40
        #endif
    }

    private static var lightFadeHeight: CGFloat {
        #if os(tvOS)
        80
        #else
        56
        #endif
    }

    /// Dark mode: the backdrop as it is. Light mode: the backdrop in its dark
    /// scheme on the dark page colour, faded out over its last stretch.
    @ViewBuilder
    private func lightPageBackdrop(_ backdrop: some View) -> some View {
        if isLightPage {
            let height = heroHeight + lightRunOut
            let fadeStart = max(0, 1 - Self.lightFadeHeight / max(height, 1))
            let fadeSpan = 1 - fadeStart
            ZStack(alignment: .top) {
                Color.duskBackground
                backdrop
            }
            .environment(\.colorScheme, .dark)
            .frame(width: containerWidth, height: height, alignment: .top)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: fadeStart),
                        .init(color: .black.opacity(0.72), location: fadeStart + fadeSpan * 0.25),
                        .init(color: .black.opacity(0.32), location: fadeStart + fadeSpan * 0.55),
                        .init(color: .black.opacity(0.08), location: fadeStart + fadeSpan * 0.82),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        } else {
            backdrop
        }
    }
    #endif

    @ViewBuilder
    private func heroContent(titleArtworkHeight: CGFloat) -> some View {
        #if os(tvOS)
        tvOSHeroContent(titleArtworkHeight: titleArtworkHeight)
        #elseif os(macOS)
        macHeroContent
        #else
        if sizeClass == .regular {
            twoColumnHeroContent(titleArtworkHeight: titleArtworkHeight)
        } else {
            centeredHeroContent(titleArtworkHeight: titleArtworkHeight)
        }
        #endif
    }

    #if os(tvOS)
    // tvOS now drops the poster too: a left-aligned column (title, metadata) over
    // the backdrop with a single action row beneath it.
    @ViewBuilder
    private func tvOSHeroContent(titleArtworkHeight: CGFloat) -> some View {
        if usesAiryTVLayout {
            // Logo, title, metadata, summary and actions each get their own
            // gap (the subtitle view brings its own metadata → summary gap).
            VStack(alignment: .leading, spacing: 0) {
                supertitle
                titleView(height: titleArtworkHeight, alignment: .bottomLeading)
                    .frame(maxWidth: 640, alignment: .leading)
                if let titleAccessory {
                    titleAccessory
                        .padding(.top, DetailHeroTVLayout.logoToTitle)
                    subtitle
                        .padding(.top, DetailHeroTVLayout.titleToMetadata)
                } else {
                    subtitle
                        .padding(.top, DetailHeroTVLayout.logoToMetadata)
                }
                actions
                    .padding(.top, DetailHeroTVLayout.summaryToActions)
            }
            // Never squeezed: a block taller than the hero grows upward (the
            // hero is bottom-anchored) instead of cutting the summary short.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            compactTVOSHeroContent(titleArtworkHeight: titleArtworkHeight)
        }
    }

    @ViewBuilder
    private func compactTVOSHeroContent(titleArtworkHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                supertitle
                titleView(height: titleArtworkHeight, alignment: .leading)
                    .frame(maxWidth: 640, alignment: .leading)
                if let titleAccessory { titleAccessory }
                subtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
    }
    #else
    // iPhone: one centered column over the backdrop, no poster. The logo, title
    // and metadata are a single tightly-spaced text group; the actions sit a
    // step further down as their own group (same grouping tvOS uses).
    @ViewBuilder
    private func centeredHeroContent(titleArtworkHeight: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 16) {
            VStack(alignment: .center, spacing: 8) {
                supertitle
                titleView(height: titleArtworkHeight, alignment: .center)
                if let titleAccessory { titleAccessory }
                subtitle
            }

            actions
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .multilineTextAlignment(.center)
    }

    // iPad: a two-column hero. The name artwork leads the top of the column at the
    // same width as the Play button. Below it the left column holds the metadata
    // then the Play button + secondary actions; the right column holds the synopsis
    // (for season/episode, preceded by the title + marker). The synopsis lines up
    // with the top of the Play button, so the title/marker sit above the button.
    //
    // Show/movie heroes use the clear-logo as their title (so it leads the left
    // column); season/episode heroes have a text title, so they lead with the show
    // logo and put the title + marker at the head of the right column.
    @ViewBuilder
    private func twoColumnHeroContent(titleArtworkHeight: CGFloat) -> some View {
        let columnWidth = detailHeroRegularPrimaryWidth

        if leadsWithTextTitle, titleArtworkURL == nil {
            // The synopsis starts level with the Play button, like the
            // season/episode branch, so a short one stays near the title.
            HStack(alignment: .heroDescriptionTop, spacing: detailHeroColumnGutter) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        titleView(height: titleArtworkHeight, alignment: .leading)
                        subtitle
                    }
                    actions
                        .alignmentGuide(.heroDescriptionTop) { $0[.top] }
                }
                .frame(width: columnWidth, alignment: .leading)

                descriptionColumn
                    .alignmentGuide(.heroDescriptionTop) { $0[.top] }
            }
        } else if titleArtworkURL != nil {
            // Show / Movie: the clear-logo is the title and leads the left column;
            // the synopsis sits on the right, level with the metadata under it.
            VStack(alignment: .leading, spacing: 18) {
                titleView(height: titleArtworkHeight, alignment: .leading, width: columnWidth)

                HStack(alignment: .top, spacing: detailHeroColumnGutter) {
                    VStack(alignment: .leading, spacing: 16) {
                        subtitle
                        actions
                    }
                    .frame(width: columnWidth, alignment: .leading)

                    descriptionColumn
                }
            }
        } else {
            // Season / Episode: the show logo leads; the title + marker head the
            // right column, and the synopsis below them lines up with the top of
            // the Play button so it doesn't drop too low.
            VStack(alignment: .leading, spacing: 18) {
                supertitle

                HStack(alignment: .heroDescriptionTop, spacing: detailHeroColumnGutter) {
                    VStack(alignment: .leading, spacing: 16) {
                        subtitle
                        actions
                            .alignmentGuide(.heroDescriptionTop) { $0[.top] }
                    }
                    .frame(width: columnWidth, alignment: .leading)

                    VStack(alignment: .leading, spacing: 8) {
                        titleView(height: titleArtworkHeight, alignment: .leading)
                        if let titleAccessory { titleAccessory }
                        descriptionColumn
                            .alignmentGuide(.heroDescriptionTop) { $0[.top] }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var descriptionColumn: some View {
        if let descriptionText, !descriptionText.isEmpty {
            #if os(macOS)
            // Readable line length, three lines, the rest behind "More".
            ExpandableSummaryText(
                text: descriptionText,
                title: title,
                collapsedLineLimit: 3,
                font: macIsWide ? .title3 : .body,
                lineSpacing: 2,
                foregroundStyle: Color.primary.opacity(0.82),
                allowsExpansion: false,
                hidesSpoiler: blursDescription
            )
            .frame(maxWidth: MacUILayout.readableTextWidth * (macIsWide ? 1.2 : 1), alignment: .leading)
            #else
            ExpandableSummaryText(
                text: descriptionText,
                title: title,
                collapsedLineLimit: 8,
                allowsExpansion: false,
                hidesSpoiler: blursDescription
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
    }
    #endif

    #if os(macOS)
    /// Gap between the bottom of the title block and the hero's bottom edge;
    /// most of it is the fade into the page, so the text block stays on the
    /// dark scrim.
    ///
    /// Dark mode: the fade melts into an already-dark page, so it may start
    /// above the actions. Light mode: the dark area runs on
    /// `macLightDarkRunOut` below the last button row, then a short, steep
    /// fade straight into the page colour (no long mid-grey band).
    private var macBottomPadding: CGFloat {
        macIsLightPage ? Self.macLightDarkRunOut + Self.macLightFadeHeight : 40
    }
    private static var macLightDarkRunOut: CGFloat { 40 }
    private static var macLightFadeHeight: CGFloat { 64 }
    private static var macSectionOverlap: CGFloat { 12 }

    private var macIsLightPage: Bool { pageColorScheme == .light }

    /// Light mode adds the run-out + fade below the regular hero height, so
    /// the text block keeps its room.
    private var macHeroHeight: CGFloat {
        heroHeight + (macIsLightPage ? Self.macLightDarkRunOut + Self.macLightFadeHeight - 40 : 0)
    }

    /// The last stretch of the hero, where the artwork fades into the page.
    private var macFadeHeight: CGFloat { macIsLightPage ? Self.macLightFadeHeight : 100 }

    /// Very wide windows (2000pt displays) step the hero's type and controls
    /// up one size so the text block doesn't shrink against the backdrop.
    private var macIsWide: Bool { containerWidth >= 1600 }

    /// Width of the metadata + actions column; the synopsis sits to its right.
    private var macLeadingColumnWidth: CGFloat { macIsWide ? 360 : 300 }

    /// Title artwork stays a fraction of the hero, so a small window still
    /// shows the actions above the fold.
    private var macLogoHeight: CGFloat {
        min(macIsWide ? 180 : 140, max(heroHeight * 0.18, 64))
    }

    /// One layout for every detail page: the title block (show logo
    /// supertitle, title art or text, season·episode marker), then metadata and
    /// actions on the left with the synopsis to their right at a readable
    /// width. Bottom-aligned over the backdrop.
    private var macHeroContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                supertitle
                titleView(height: macLogoHeight, alignment: .leading)
                    .frame(maxWidth: macIsWide ? 460 : 360, alignment: .leading)
                if let titleAccessory { titleAccessory }
            }

            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 16) {
                    subtitle
                    actions
                        .environment(\.detailHeroMacControlSize, .extraLarge)
                }
                .frame(width: macLeadingColumnWidth, alignment: .leading)

                descriptionColumn
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var macBackdrop: some View {
        let height = macHeroHeight
        let fadeStart = max(0, 1 - macFadeHeight / max(height, 1))
        let fadeSpan = 1 - fadeStart
        return ZStack {
            DetailHeroBackdrop(
                imageURL: backdropURL,
                height: height,
                keepsPreviousImageWhileLoading: keepsPreviousBackdropWhileLoading,
                blursImage: blursBackdrop
            )
            DetailHeroScrim(holdsDarkFrom: macIsLightPage ? fadeStart : nil)
        }
        .environment(\.colorScheme, .dark)
        .frame(width: containerWidth, height: height, alignment: .leading)
        // Fade the dark hero into the page background with a mask (the page
        // fill is the only colour at the seam), only below the text block.
        // Light mode: short and steep, so dark meets the page without a long
        // mid-grey band. Dark mode: the longer eased ramp.
        .mask {
            if macIsLightPage {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: fadeStart),
                        .init(color: .black.opacity(0.72), location: fadeStart + fadeSpan * 0.25),
                        .init(color: .black.opacity(0.32), location: fadeStart + fadeSpan * 0.55),
                        .init(color: .black.opacity(0.08), location: fadeStart + fadeSpan * 0.82),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                detailHeroMeltMask(fadeStart: fadeStart)
            }
        }
        .offset(x: -backgroundLeadingInset)
        .allowsHitTesting(false)
    }
    #endif

    // `width` (iPad) sizes the artwork to a fixed width so it fills to the Play
    // button's width; without it the logo is height-bound and centered/leading.
    @ViewBuilder
    private func titleView(height: CGFloat, alignment: Alignment, width: CGFloat? = nil) -> some View {
        if let titleArtworkURL {
            DuskAsyncImage(url: titleArtworkURL) { phase in
                switch phase {
                case let .success(image):
                    let art = image
                        .resizable()
                        .scaledToFit()
                        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
                    if let width {
                        art.frame(width: width, alignment: alignment)
                    } else {
                        art.frame(maxWidth: .infinity, maxHeight: height, alignment: alignment)
                    }
                case .empty:
                    if let width {
                        Color.clear.frame(width: width, height: height)
                    } else {
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: alignment)
                    }
                case .failure:
                    titleFallback(alignment: alignment)
                }
            }
        } else {
            titleFallback(alignment: alignment)
        }
    }

    private func titleFallback(alignment: Alignment) -> some View {
        Text(title)
            #if os(macOS)
            .font(.largeTitle.bold())
            #else
            .font(DuskFont.heroTitle(ios: .title2.bold()))
            #endif
            // Soft near-black/near-white instead of pure `Color.primary` so the
            // title reads as a gentler grey, not harsh black, in Light mode.
            .foregroundStyle(Color.duskTextPrimary)
            .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .lineLimit(titleLineLimit)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: alignment)
            .layoutPriority(1)
    }
}

#if os(macOS)
/// The Mac movie/episode pages' "Information" section, laid out like the TV
/// app's: a grid of labelled cells (Video, Audio, Subtitles, File), each a
/// small semibold label above secondary values.
struct DetailMacMediaSection: View {
    let media: MediaVersion?

    private struct Cell: Identifiable {
        let label: String
        let lines: [String]
        var id: String { label }
    }

    var body: some View {
        let cells = media.map(Self.cells(for:)) ?? []
        if !cells.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Information")
                    .font(DuskFont.sectionHeader(ios: .headline))
                    .foregroundStyle(Color.primary)
                // One row when every cell fits, otherwise a balanced two
                // columns: never a lone cell on a second row (3 + 1).
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 32) {
                        ForEach(cells) { cell in
                            cellView(cell)
                                .frame(minWidth: 180, maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    Grid(alignment: .topLeading, horizontalSpacing: 32, verticalSpacing: 20) {
                        ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { index in
                            GridRow {
                                cellView(cells[index])
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                if index + 1 < cells.count {
                                    cellView(cells[index + 1])
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                } else {
                                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                }
                            }
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
    }

    private func cellView(_ cell: Cell) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(cell.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
            Text(cell.lines.joined(separator: "\n"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private static func cells(for media: MediaVersion) -> [Cell] {
        let part = media.firstAvailablePart
        let streams = part?.streams ?? []
        var cells: [Cell] = []

        let video = streams.first { $0.kind == .video }
        let videoLines = [
            resolutionLine(media: media, stream: video),
            [media.videoCodec.map(videoCodec), video?.frameRate.map(frameRate)]
                .compactMap { $0 }.joined(separator: " · "),
            video.flatMap(dynamicRange),
        ].compactMap { $0 }.filter { !$0.isEmpty }
        if !videoLines.isEmpty { cells.append(Cell(label: "Video", lines: videoLines)) }

        let audio = streams.filter { $0.kind == .audio }.map(trackTitle)
        let audioLines = audio.isEmpty
            ? [[media.audioCodec.map(audioCodec), media.audioChannels.map(channels)].compactMap { $0 }.joined(separator: " ")]
            : audio
        if let lines = capped(audioLines.filter { !$0.isEmpty }) {
            cells.append(Cell(label: "Audio", lines: lines))
        }

        if let lines = capped(streams.filter { $0.kind == .subtitle }.map(trackTitle)) {
            cells.append(Cell(label: "Subtitles", lines: lines))
        }

        let fileLines = [
            (part?.container ?? media.container).map { $0.uppercased() },
            part?.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            media.bitrate.map(bitrate),
        ].compactMap { $0 }
        if !fileLines.isEmpty { cells.append(Cell(label: "File", lines: fileLines)) }

        return cells
    }

    /// At most four tracks, then "and N more".
    private static func capped(_ lines: [String]) -> [String]? {
        guard !lines.isEmpty else { return nil }
        guard lines.count > 4 else { return lines }
        return Array(lines.prefix(3)) + ["and \(lines.count - 3) more"]
    }

    private static func trackTitle(_ stream: MediaStream) -> String {
        stream.displayTitle ?? stream.language ?? stream.codec?.uppercased() ?? "Unknown"
    }

    private static func resolutionLine(media: MediaVersion, stream: MediaStream?) -> String? {
        let name = media.videoResolution.map(resolution)
        let width = stream?.width ?? media.width
        let height = stream?.height ?? media.height
        let size = width.flatMap { w in height.map { "\(w)×\($0)" } }
        switch (name, size) {
        case let (name?, size?): return "\(name) (\(size))"
        case let (name?, nil): return name
        case let (nil, size?): return size
        default: return nil
        }
    }

    private static func frameRate(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        return rounded.formatted(.number.precision(.fractionLength(0...3))) + " fps"
    }

    private static func dynamicRange(_ stream: MediaStream) -> String? {
        if stream.dolbyVision?.present == true { return "Dolby Vision" }
        switch stream.colorTransfer?.lowercased() {
        case "smpte2084": return "HDR10"
        case "arib-std-b67": return "HLG"
        default: return nil
        }
    }

    private static func bitrate(_ kbps: Int) -> String {
        kbps >= 1000
            ? (Double(kbps) / 1000).formatted(.number.precision(.fractionLength(1))) + " Mbps"
            : "\(kbps) kbps"
    }

    private static func resolution(_ value: String) -> String {
        let lower = value.lowercased()
        if lower == "4k" { return "4K" }
        if lower == "sd" { return "SD" }
        if Int(lower) != nil { return lower + "p" }
        return value.uppercased()
    }

    private static func videoCodec(_ value: String) -> String {
        switch value.lowercased() {
        case "h264", "avc", "avc1": "H.264"
        case "hevc", "h265", "hvc1", "hev1": "HEVC"
        case "mpeg2video", "mpeg2": "MPEG-2"
        case "mpeg4": "MPEG-4"
        case "vc1": "VC-1"
        case "vp9": "VP9"
        case let codec where StreamResolver.isAV1Codec(codec.uppercased()): "AV1"
        default: value.uppercased()
        }
    }

    private static func audioCodec(_ value: String) -> String {
        switch value.lowercased() {
        case "aac": "AAC"
        case "ac3": "AC-3"
        case "eac3": "E-AC-3"
        case "truehd": "TrueHD"
        case "dca", "dts": "DTS"
        case "flac": "FLAC"
        case "mp3": "MP3"
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        case "pcm": "PCM"
        default: value.uppercased()
        }
    }

    private static func channels(_ count: Int) -> String {
        switch count {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 7: "6.1"
        case 8: "7.1"
        default: "\(count) ch"
        }
    }
}

#endif

/// The detail hero's black scrim, laid out like Infuse's: the artwork stays
/// bright wherever there is no text and darkens only behind the title block.
/// A light band under the bars at the top; on left-aligned heroes (tvOS, iPad,
/// Mac) a leading wash and a bottom-leading pool behind the title column; and
/// a band across the bottom behind the full-width text (the iPad/Mac synopsis
/// column, iPhone's centered column). Black only, so the hero reads the same
/// in Light and Dark mode. The melt into the page is the hero's bottom mask
/// (`detailHeroMeltMask`), so the art runs at full strength almost to the
/// hero's bottom edge.
struct DetailHeroScrim: View {
    /// iPhone's centered column: no leading wash or pool, a taller bottom band.
    var isCentered = false
    /// Mac Light mode: where its short, steep fade starts. The bottom stays
    /// dark through it, so the mask takes dark straight to the light page.
    var holdsDarkFrom: CGFloat?

    var body: some View {
        ZStack {
            LinearGradient(
                stops: Self.blackStops([(Metrics.topAlpha, 0), (0, Metrics.topEnd)]),
                startPoint: .top,
                endPoint: .bottom
            )
            if !isCentered {
                LinearGradient(
                    stops: Self.blackStops(Metrics.leadingWash),
                    startPoint: .leading,
                    endPoint: .trailing
                )
                EllipticalGradient(
                    stops: Self.blackStops([(Metrics.poolAlpha, 0), (Metrics.poolAlpha * 0.6, 0.45), (0, 1)]),
                    center: .bottomLeading,
                    startRadiusFraction: 0,
                    endRadiusFraction: Metrics.poolRadius
                )
            }
            LinearGradient(
                stops: Self.blackStops(bottomBand),
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
    }

    private var bottomBand: [(Double, CGFloat)] {
        if let fadeStart = holdsDarkFrom {
            return [(0, max(0, fadeStart - 0.6)), (0.55, max(0, fadeStart - 0.2)), (0.8, fadeStart), (0.8, 1)]
        }
        return isCentered ? Metrics.centeredBottomBand : Metrics.bottomBand
    }

    private static func blackStops(_ stops: [(Double, CGFloat)]) -> [Gradient.Stop] {
        stops.map { .init(color: .black.opacity($0.0), location: $0.1) }
    }

    /// Per-platform tuning: (opacity, location) pairs, locations as fractions
    /// of the hero's width (leading wash) or height (everything else). Tuned on
    /// Knives Out / Ted Lasso against Infuse's detail pages.
    private enum Metrics {
        #if os(tvOS)
        // The title column ends near 48% of the width: a wide wash behind it,
        // the right half stays clear.
        static let topAlpha = 0.28
        static let topEnd: CGFloat = 0.16
        static let leadingWash: [(Double, CGFloat)] = [(0.84, 0), (0.74, 0.24), (0.52, 0.40), (0.20, 0.56), (0, 0.72)]
        static let poolAlpha = 0.5
        static let poolRadius: CGFloat = 0.8
        static let bottomBand: [(Double, CGFloat)] = [(0, 0.45), (0.28, 0.78), (0.5, 1)]
        #elseif os(macOS)
        static let topAlpha = 0.35
        static let topEnd: CGFloat = 0.22
        static let leadingWash: [(Double, CGFloat)] = [(0.78, 0), (0.48, 0.34), (0.12, 0.68), (0, 1)]
        static let poolAlpha = 0.5
        static let poolRadius: CGFloat = 0.75
        static let bottomBand: [(Double, CGFloat)] = [(0, 0.35), (0.35, 0.58), (0.6, 0.75), (0.66, 1)]
        #else
        // iPad: the synopsis column runs to the right edge, so the bottom
        // band carries most of the text's contrast.
        static let topAlpha = 0.30
        static let topEnd: CGFloat = 0.14
        static let leadingWash: [(Double, CGFloat)] = [(0.72, 0), (0.52, 0.25), (0.20, 0.46), (0, 0.66)]
        static let poolAlpha = 0.45
        static let poolRadius: CGFloat = 0.7
        static let bottomBand: [(Double, CGFloat)] = [(0, 0.40), (0.30, 0.60), (0.52, 0.74), (0.60, 0.86), (0.62, 1)]
        #endif
        /// iPhone: bright above the logo, dark from the metadata down.
        static let centeredBottomBand: [(Double, CGFloat)] = [(0, 0.30), (0.22, 0.48), (0.50, 0.60), (0.64, 0.70), (0.70, 0.82), (0.72, 1)]
    }
}

/// The detail hero's melt into the page: full strength down to `fadeStart`
/// (a fraction of the hero's height), then an eased ramp that reaches, and
/// holds, zero alpha just above the bottom edge, so the page fill is the only
/// colour at the seam (see `duskHeroBackdropBottomFade()` for why tvOS needs
/// that).
func detailHeroMeltMask(fadeStart: CGFloat) -> LinearGradient {
    let span = 1 - fadeStart
    return LinearGradient(
        stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: fadeStart),
            .init(color: .black.opacity(0.9), location: fadeStart + span * 0.2),
            .init(color: .black.opacity(0.62), location: fadeStart + span * 0.45),
            .init(color: .black.opacity(0.28), location: fadeStart + span * 0.7),
            .init(color: .black.opacity(0.07), location: fadeStart + span * 0.88),
            .init(color: .clear, location: fadeStart + span * 0.96),
            .init(color: .clear, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

extension DetailHeroSection where Supertitle == EmptyView {
    init(
        backdropURL: URL?,
        blursBackdrop: Bool = false,
        titleArtworkURL: URL? = nil,
        title: String,
        descriptionText: String? = nil,
        blursDescription: Bool = false,
        topInset: CGFloat,
        containerWidth: CGFloat,
        backgroundLeadingInset: CGFloat = 0,
        heroBaseHeight: CGFloat = 380,
        keepsPreviousBackdropWhileLoading: Bool = false,
        titleLineLimit: Int = 2,
        titleAccessory: AnyView? = nil,
        leadsWithTextTitle: Bool = false,
        usesAiryTVLayout: Bool = false,
        @ViewBuilder subtitle: () -> Subtitle,
        @ViewBuilder actions: () -> Actions
    ) {
        self.backdropURL = backdropURL
        self.blursBackdrop = blursBackdrop
        self.titleArtworkURL = titleArtworkURL
        self.title = title
        self.descriptionText = descriptionText
        self.blursDescription = blursDescription
        self.topInset = topInset
        self.containerWidth = containerWidth
        self.backgroundLeadingInset = backgroundLeadingInset
        self.heroBaseHeight = heroBaseHeight
        self.keepsPreviousBackdropWhileLoading = keepsPreviousBackdropWhileLoading
        self.titleLineLimit = titleLineLimit
        self.titleAccessory = titleAccessory
        self.leadsWithTextTitle = leadsWithTextTitle
        self.usesAiryTVLayout = usesAiryTVLayout
        self.supertitle = EmptyView()
        self.subtitle = subtitle()
        self.actions = actions()
    }
}

struct MovieCopyVersionMenu: View {
    let versions: [MoviePlaybackVersion]
    let onSelect: (MoviePlaybackVersion) -> Void

    var body: some View {
        // One copy leaves nothing to choose; Play already plays it.
        if versions.count > 1 {
            PlayVersionMenu(options: versions.map { version in
                PlayVersionOption(title: version.label, detail: version.detail) { onSelect(version) }
            })
        }
    }
}

struct PlayVersionContextMenu: View {
    let versions: [MediaVersion]
    let onSelectVersion: (MediaVersion) -> Void

    var body: some View {
        if !playableVersions.isEmpty {
            PlayVersionMenu(options: playableVersions.map { version in
                PlayVersionOption(
                    title: MediaTextFormatter.playbackVersionTitle(version),
                    detail: MediaTextFormatter.playbackVersionDetail(version)
                ) { onSelectVersion(version) }
            })
        }
    }

    private var playableVersions: [MediaVersion] {
        versions.filter { !$0.parts.isEmpty }
    }
}

/// The "Play Version" context-menu entry. iOS/macOS: a submenu whose items
/// carry the details as the native secondary line. tvOS menus drop a second
/// line, so there the entry opens the version list as a pop-up instead.
private struct PlayVersionMenu: View {
    let options: [PlayVersionOption]
    #if os(tvOS)
    @Environment(PlayVersionPresenter.self) private var presenter: PlayVersionPresenter?
    #endif

    var body: some View {
        #if os(tvOS)
        if let presenter {
            Button {
                presenter.target = PlayVersionPickerTarget(options: options)
            } label: {
                Label("Play Version…", systemImage: "play.square")
            }
        } else {
            menu
        }
        #else
        menu
        #endif
    }

    private var menu: some View {
        Menu {
            ForEach(options) { option in
                Button(action: option.action) {
                    Text(option.title)
                    #if !os(tvOS)
                    if let detail = option.detail { Text(detail) }
                    #endif
                }
            }
        } label: {
            Label("Play Version", systemImage: "play.square")
        }
    }
}

struct PlayVersionOption: Identifiable {
    let id = UUID()
    let title: String
    let detail: String?
    let action: () -> Void
}

#if os(tvOS)
struct PlayVersionPickerTarget: Identifiable {
    let id = UUID()
    let options: [PlayVersionOption]
}

/// Owned by `MainTabView`; detail context menus hand it the versions.
@MainActor
@Observable
final class PlayVersionPresenter {
    var target: PlayVersionPickerTarget?
    /// The picked version starts once the pop-up is gone, so the player
    /// cover never races its dismissal.
    var pendingAction: (() -> Void)?

    func runPendingAction() {
        let action = pendingAction
        pendingAction = nil
        action?()
    }
}

/// tvOS version list: one settings row per version, title + small details.
struct PlayVersionPickerView: View {
    let target: PlayVersionPickerTarget
    let presenter: PlayVersionPresenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                    Text("Play Version")
                        .font(DuskFont.TV.pageTitle)
                        .foregroundStyle(Color.duskTextPrimary)
                        .padding(.leading, TVSettingsMetrics.contentInset)

                    TVSettingsSection {
                        ForEach(Array(target.options.enumerated()), id: \.element.id) { index, option in
                            if index > 0 {
                                Rectangle()
                                    .fill(Color.duskTextSecondary.opacity(0.16))
                                    .frame(height: 1)
                            }
                            TVSettingsActionRow(title: option.title, subtitle: option.detail) {
                                presenter.pendingAction = option.action
                                dismiss()
                            }
                        }
                    }
                }
                .frame(maxWidth: 980, alignment: .leading)
                .padding(.horizontal, 60)
                .padding(.vertical, 64)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollIndicators(.hidden)
        }
    }
}
#endif

extension View {
    /// Presents the "Download Subtitles" (OpenSubtitles via Plex) flow the way
    /// each platform expects: a detented sheet on iOS/iPadOS, a full-screen
    /// cover on tvOS where sheets and context menus are awkward.
    func detailSubtitleSearchPresentation(
        isPresented: Binding<Bool>,
        viewModel: @escaping () -> SubtitleSearchViewModel
    ) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented) {
            SubtitleSearchView(viewModel: viewModel()) { isPresented.wrappedValue = false }
        }
        #elseif os(macOS)
        sheet(isPresented: isPresented) {
            SubtitleSearchView(viewModel: viewModel()) { isPresented.wrappedValue = false }
                .macUISheetSize(idealHeight: 620)
        }
        #else
        sheet(isPresented: isPresented) {
            SubtitleSearchView(viewModel: viewModel()) { isPresented.wrappedValue = false }
        }
        #endif
    }
}

/// Icon-only secondary action label for detail heroes. Pairs with
/// `detailHeroNativeSecondaryButtonStyle()` to make a compact glass icon button
/// (a capsule pill on iOS, a circle on tvOS) without crowding the row with text.
///
/// On tvOS the button stays a circle when focused (only the system focus
/// effect), so the row never shifts; `title` is the Mac tooltip and should
/// match the call site's `.accessibilityLabel`.
struct DetailHeroSecondaryIconLabel: View {
    let systemImage: String
    var title: String? = nil

    #if os(macOS)
    @Environment(\.detailHeroMacControlSize) private var macControlSize
    #endif

    var body: some View {
        #if os(tvOS)
        icon
            .frame(width: iconMinHeight, height: iconMinHeight)
            // The capsule glass pads ~12pt more horizontally than vertically;
            // give that back so the button is a true circle, focused or not.
            .padding(.horizontal, -Self.tvCircleInset)
            .contentShape(Capsule())
        #elseif os(macOS)
        // A fixed square glyph box, so every secondary (buttons and the Rate
        // menu) is the same circle under `.buttonBorderShape(.circle)`.
        let isLarge = macControlSize == .extraLarge
        Image(systemName: systemImage)
            .font(.system(size: isLarge ? 15 : 13, weight: .semibold))
            .frame(
                width: detailHeroMacSecondaryGlyphBox + (isLarge ? 4 : 0),
                height: detailHeroMacSecondaryGlyphBox + (isLarge ? 4 : 0)
            )
            // Full contrast, active window or not, like the download button.
            .foregroundStyle(Color.primary)
            .contentShape(Circle())
            .help(title ?? "")
        #else
        icon
            .frame(minWidth: iconMinWidth, maxWidth: stretches ? .infinity : nil, minHeight: iconMinHeight)
            .contentShape(Capsule())
        #endif
    }

    #if os(iOS)
    @Environment(\.detailHeroStretchesSecondaryButtons) private var stretches
    #else
    private var stretches: Bool { false }
    #endif

    private var icon: some View {
        Image(systemName: systemImage)
            .font(DuskFont.buttonLabel(ios: .subheadline.weight(.semibold)))
            // Slimmer than tall on iOS, where the secondaries sit in a capsule
            // row; tvOS pins it to a square in `body`.
            .frame(minWidth: iconMinWidth, minHeight: iconMinHeight)
    }

    #if os(tvOS)
    /// Horizontal minus vertical content inset of the tvOS `.glass` capsule
    /// button, measured from simulator screenshots (30pt vs 18pt).
    private static let tvCircleInset: CGFloat = 12
    #endif

    private var iconMinWidth: CGFloat {
        #if os(tvOS)
        // Kept equal to `iconMinHeight` — the unfocused tvOS button is a circle
        // and goes oval the moment these diverge.
        iconMinHeight
        #else
        24
        #endif
    }

    private var iconMinHeight: CGFloat {
        #if os(tvOS)
        30
        #else
        32
        #endif
    }
}

#if os(macOS)
/// Side of the square glyph box in a Mac hero secondary button; with the
/// `.large` glass circle's padding the button is ~32pt across.
let detailHeroMacSecondaryGlyphBox: CGFloat = 18

extension EnvironmentValues {
    /// Control size of the Mac detail hero's buttons: `.large`, one step up
    /// in very wide windows (`DetailHeroSection`).
    @Entry var detailHeroMacControlSize: ControlSize = .large
}

/// Applies `detailHeroMacControlSize` to a hero button.
private struct DetailHeroMacControlSizing: ViewModifier {
    @Environment(\.detailHeroMacControlSize) private var size

    func body(content: Content) -> some View {
        content.controlSize(size)
    }
}
#endif

struct DetailHeroPrimaryActionButtonLabel: View {
    let title: String
    let systemImage: String
    var fillsWidth: Bool = false
    /// tvOS stacked hero: the shorter title ("Resume") used when `title`
    /// ("Resume from 1h 12m") does not fit the width the stack gives it.
    var compactTitle: String? = nil

    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.detailHeroMacControlSize) private var macControlSize
    #endif

    var body: some View {
        #if os(macOS)
        // Extra-large on detail heroes, one width for every title. On the white
        // prominent platter the label is black; in an inactive window the
        // platter loses its fill, so the label goes back to `primary` (white
        // in the hero's dark context) and stays legible.
        Label(title, systemImage: systemImage)
            .font((macControlSize == .extraLarge ? Font.title3 : .body).weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            // One width on every title (Play, Resume from 1h 12m): the
            // width of six secondary circles (6 x 42 + 5 x 8).
            .frame(minWidth: macControlSize == .extraLarge ? 256 : nil)
            .foregroundStyle(controlActiveState == .inactive ? Color.primary : Color.black)
        #else
        labelContent
        .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: detailHeroActionLabelMinHeight)
        #if os(tvOS)
        // tvOS is left-aligned, so an inline primary gets a contained width (space
        // to its right) rather than hugging the short "Play" / "Resume" label; a
        // stacked one (`fillsWidth`) takes the width of the icon row beneath it.
        // No label color: the system glass flips it between light (unfocused) and
        // dark (focused, on the white platter) by itself.
        .frame(minWidth: fillsWidth ? nil : detailHeroTVActionLabelMinWidth)
        #else
        // The iOS primary fills with a translucent-`primary` prominent glass, so
        // the label uses the inverse color to stay legible on it.
        .foregroundStyle(Color.duskPrimaryActionLabel)
        #endif
        .contentShape(Capsule())
        #endif
    }
}

#if !os(macOS)
extension DetailHeroPrimaryActionButtonLabel {
    @ViewBuilder
    private var labelContent: some View {
        #if os(tvOS)
        if fillsWidth {
            // Never truncated: the stacked hero measures the smallest row and
            // widens the stack to fit it (`DetailHeroTVActionStack`).
            if let compactTitle, compactTitle != title {
                ViewThatFits(in: .horizontal) {
                    labelRow(title).fixedSize(horizontal: true, vertical: false)
                    labelRow(compactTitle).fixedSize(horizontal: true, vertical: false)
                }
            } else {
                labelRow(title).fixedSize(horizontal: true, vertical: false)
            }
        } else {
            labelRow(title)
        }
        #else
        labelRow(title)
        #endif
    }

    private func labelRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(DuskFont.buttonLabel(ios: .headline.weight(.semibold)))

            Text(text)
                .font(DuskFont.buttonLabel(ios: .headline))
                .lineLimit(1)
        }
    }
}
#endif

struct DetailHeroStatusActionLabel: View {
    let title: String
    let systemImage: String
    var fillsWidth: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(DuskFont.buttonLabel(ios: .headline.weight(.semibold)))

            Text(title)
                .font(DuskFont.buttonLabel(ios: .headline))
                .lineLimit(1)
        }
        .foregroundStyle(Color.duskTextPrimary)
        .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: detailHeroActionLabelMinHeight)
        #if os(tvOS)
        .frame(minWidth: detailHeroTVActionLabelMinWidth)
        #endif
        .padding(.horizontal, 20)
        .padding(.vertical, 5)
        .background(Color.duskSurface.opacity(0.86), in: Capsule())
        .overlay {
            Capsule()
                .stroke(Color.duskTextSecondary.opacity(0.18), lineWidth: 1)
        }
    }
}

extension View {
    @ViewBuilder
    func detailHeroNativePrimaryButtonStyle() -> some View {
        #if os(tvOS)
        // Plain system glass, like the TV app: a dark platter that lifts to white
        // with a dark label on focus. No tint: any explicit colour (even
        // `.primary`) recolours the label too and goes white-on-white on focus.
        self
            .buttonStyle(.glass)
            .controlSize(.regular)
            .buttonBorderShape(.capsule)
        #elseif os(iOS)
        // Prominent glass tinted with a *translucent* `primary`: a contrasting lean
        // (dark in Light mode, light in Dark) that still reads as liquid glass rather
        // than a solid black/white fill. `.regular` height keeps it compact.
        if #available(iOS 26.0, *) {
            self
                .buttonStyle(.glassProminent)
                .controlSize(.regular)
                .buttonBorderShape(.capsule)
                .tint(Color.duskPrimaryButtonTint)
        } else {
            self
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .buttonBorderShape(.capsule)
                .tint(Color.primary)
        }
        #elseif os(macOS)
        // The TV app's white Play platter over the (always dark) hero, at the
        // Mac's large control size, hugging its label.
        self
            .buttonStyle(.glassProminent)
            .modifier(DetailHeroMacControlSizing())
            .buttonBorderShape(.capsule)
            .tint(.white)
        #else
        self
        #endif
    }

    @ViewBuilder
    func detailHeroNativeSecondaryButtonStyle() -> some View {
        #if os(tvOS)
        // tvOS secondaries are icon-only and sit beside the primary. A capsule
        // around the square icon label reads as a circle, and stretches into a
        // pill when the focused label reveals its title. No tint, same as the
        // primary.
        self
            .buttonStyle(.glass)
            .controlSize(.regular)
            .buttonBorderShape(.capsule)
        #elseif os(iOS)
        if #available(iOS 26.0, *) {
            self
                .buttonStyle(.glass)
                .controlSize(.regular)
                .buttonBorderShape(.capsule)
                .tint(Color.primary)
        } else {
            self
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .buttonBorderShape(.capsule)
                .tint(Color.primary)
        }
        #elseif os(macOS)
        // One shape for every secondary: an untinted glass circle around the
        // fixed glyph box of `DetailHeroSecondaryIconLabel`. The Rate menu
        // renders as the same button (no indicator).
        self
            .buttonStyle(.glass)
            .modifier(DetailHeroMacControlSizing())
            .buttonBorderShape(.circle)
            .menuStyle(.button)
            .menuIndicator(.hidden)
        #else
        self
        #endif
    }

    /// Sizes and aligns the stacked iOS detail hero action block so the primary
    /// button and the secondary row underneath share a single width. iPhone
    /// makes the block as wide as the wider of 80% of the text column and the
    /// secondary row's natural width, centered, and stretches the secondary
    /// buttons to fill it, so both rows share both edges. iPad/regular uses a
    /// capped width, leading aligned in the hero text column. No-op on tvOS,
    /// which keeps its inline row.
    @ViewBuilder
    func detailHeroActionStackFrame(isCompactPhone: Bool) -> some View {
        #if os(iOS)
        if isCompactPhone {
            DetailHeroCompactActionStackLayout(minimumFraction: detailHeroCompactActionWidthFraction) {
                self
                    .environment(\.detailHeroStretchesSecondaryButtons, true)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            self
                .frame(maxWidth: detailHeroRegularPrimaryWidth, alignment: .leading)
        }
        #elseif os(macOS)
        // The primary hugs its label; the stack sits leading in the hero column.
        self
            .fixedSize(horizontal: true, vertical: false)
        #else
        self
        #endif
    }
}

/// Minimum fraction of the hero text column the iPhone action block spans
/// (80% of the 370 pt column on a 402 pt phone ≈ 296 pt, 74% of the screen).
/// A secondary row wider than that keeps its natural width instead.
let detailHeroCompactActionWidthFraction: CGFloat = 0.8

/// Gap between the secondary hero buttons. iPhone packs them 8 apart so the
/// stretched row reads as one block with Play; the Play → row gap stays
/// `detailHeroActionSpacing`.
func detailHeroSecondaryRowSpacing(isCompactPhone: Bool) -> CGFloat {
    isCompactPhone ? 8 : detailHeroActionSpacing
}

extension EnvironmentValues {
    /// Set by the iPhone hero action block: secondary icon buttons widen to
    /// share the row instead of hugging their glyph.
    @Entry var detailHeroStretchesSecondaryButtons: Bool = false
}

#if os(iOS)
/// The iPhone hero action block's width: the wider of `minimumFraction` of the
/// proposed column and the block's natural width (the secondary row at its
/// smallest), never wider than the column. The block is then proposed exactly
/// that width, so Play and the stretched secondaries fill it.
private struct DetailHeroCompactActionStackLayout: Layout {
    var minimumFraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let stack = subviews.first else { return .zero }
        let width = blockWidth(proposal: proposal, stack: stack)
        let height = stack.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY),
            anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }

    private func blockWidth(proposal: ProposedViewSize, stack: LayoutSubview) -> CGFloat {
        let natural = stack.sizeThatFits(.unspecified).width
        guard let available = proposal.width, available.isFinite else { return natural }
        return min(available, max(available * minimumFraction, natural))
    }
}
#endif

/// Shared width on iPad/regular for the primary action button and the title
/// artwork, so the logo reads at roughly the same width as the Play button
/// beneath it rather than filling the whole column.
/// iPad: as wide as the 6-button secondary row (6 × 48 + 5 × 12 = 348), so
/// Play, the logo and the icons share both edges.
var detailHeroRegularPrimaryWidth: CGFloat { DuskPosterMetrics.isPad ? 348 : 260 }

/// Gap between the regular-width hero's action column and the synopsis.
var detailHeroColumnGutter: CGFloat { DuskPosterMetrics.isPad ? 24 : 36 }

// MARK: - Actor Credit Card

struct ActorCreditCard: View {
    let person: PersonReference
    /// The server this credit was read from; the person's page and avatar both
    /// have to be fetched from it, because person ids are per-server tag ids.
    let serverID: String?
    let media: MediaService
    #if os(tvOS)
    @FocusState private var isFocused: Bool
    #endif

    var body: some View {
        #if os(tvOS)
        let avatarSize: CGFloat = 144
        let cardWidth: CGFloat = 156
        let avatarTextSpacing: CGFloat = 14
        let artworkShape = RoundedRectangle(cornerRadius: PosterArtwork.cornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: avatarTextSpacing) {
            NavigationLink(value: AppNavigationRoute.person(person, serverID: serverID)) {
                avatarImage(size: avatarSize)
            }
            .duskSuppressTVOSButtonChrome()
            .focused($isFocused)
            .duskTVOSFocusEffectShape(artworkShape, scales: false)
            .accessibilityLabel(accessibilityLabel)
            .frame(width: avatarSize, height: avatarSize)

            personDetails(width: avatarSize)
        }
        .frame(width: cardWidth, alignment: .topLeading)
        .duskTVOSFocusedScale(isFocused)
        .zIndex(isFocused ? 1 : 0)
        #else
        // iPad: 88 pt avatars in a 96 pt card.
        let avatarSize: CGFloat = DuskPosterMetrics.isPad ? 88 : 72
        let cardWidth: CGFloat = DuskPosterMetrics.isPad ? 96 : 80
        NavigationLink(value: AppNavigationRoute.person(person, serverID: serverID)) {
            VStack(spacing: 8) {
                avatarImage(size: avatarSize)
                personDetails(width: cardWidth)
            }
            .frame(width: cardWidth)
        }
        .buttonStyle(.plain)
        .duskSuppressTVOSButtonChrome()
        #endif
    }

    @ViewBuilder
    private func avatarImage(size: CGFloat) -> some View {
        let imageSize = Int(size.rounded())
        let artworkShape = RoundedRectangle(cornerRadius: PosterArtwork.cornerRadius, style: .continuous)

        Group {
            if let thumbPath = person.thumb {
                DuskAsyncImage(url: media.imageURL(for: ArtworkRef(serverID: serverID, path: thumbPath), size: ImageSize(width: imageSize, height: imageSize))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    default:
                        placeholder(size: size)
                    }
                }
            } else {
                placeholder(size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(artworkShape)
        .contentShape(artworkShape)
    }

    private func placeholder(size: CGFloat) -> some View {
        ZStack {
            Color.duskSurface

            Image(systemName: "person.fill")
                .font(.system(size: size * 0.30, weight: .regular))
                .foregroundStyle(Color.duskTextSecondary)
        }
    }

    private func personDetails(width: CGFloat) -> some View {
        VStack(spacing: 2) {
            Text(person.name)
                .font(DuskFont.cardSubtitle(ios: .caption))
                .foregroundStyle(Color.primary)
                .lineLimit(1)

            if let roleName = person.roleName, !roleName.isEmpty {
                Text(roleName)
                    .font(DuskFont.cardSubtitle(ios: .caption2))
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .frame(width: width)
    }

    private var accessibilityLabel: String {
        if let roleName = person.roleName, !roleName.isEmpty {
            return "View \(person.name), \(roleName)"
        }

        return "View \(person.name)"
    }
}

struct DetailCastSection: View {
    let roles: [Person]
    /// The server the item's metadata came from; its cast lives there too.
    let serverID: String?
    let media: MediaService
    var title = "Cast"
    var horizontalPadding: CGFloat = DuskPosterMetrics.detailHorizontalPadding
    var maxVisibleRoles = 20

    var body: some View {
        #if os(tvOS)
        let castSpacing: CGFloat = 24
        let castVerticalPadding: CGFloat = 12
        let headerSpacing: CGFloat = 10
        #else
        let castSpacing: CGFloat = DuskPosterMetrics.isPad ? 16 : 12
        let castVerticalPadding: CGFloat = 0
        let headerSpacing: CGFloat = 12
        #endif

        VStack(alignment: .leading, spacing: headerSpacing) {
            Text(title)
                .font(DuskFont.sectionHeader(ios: .headline))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: castSpacing) {
                    ForEach(Array(roles.prefix(maxVisibleRoles).enumerated()), id: \.offset) { _, role in
                        ActorCreditCard(
                            person: PersonReference(role: role),
                            serverID: serverID,
                            media: media
                        )
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, castVerticalPadding)
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
