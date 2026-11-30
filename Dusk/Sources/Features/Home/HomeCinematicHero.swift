import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct HomeCinematicHeroLayout {
    var heroHeightFactor: CGFloat = 0.72
    var heroHeightRange: ClosedRange<CGFloat> = 520 ... 760
    /// When true the hero ignores `heroHeightFactor` / `heroHeightRange` and
    /// simply takes the container height it is handed, unmodified (no
    /// `topInset` addition — the caller already sized the container to the whole
    /// display). tvOS uses this for the full-bleed cinematic home hero.
    var fillsContainerHeight: Bool = false
    /// Caps the factor-derived height (before `topInset`) at this multiple of
    /// the container width, so a tall portrait iPad doesn't crop a 16:9
    /// backdrop down to a sliver. Ignored with `fillsContainerHeight`.
    var maxHeightToWidthRatio: CGFloat? = nil
    /// Caps the hero (`topInset` included) at the container height, so the
    /// title, actions and pager all land on the first screen. iPhone Duo's
    /// 466pt-tall cover display in landscape is shorter than the 520pt floor.
    /// Ignored with `fillsContainerHeight`.
    var fitsContainerHeight: Bool = false
    var maxContentWidth: CGFloat = 620
    var contentHorizontalPadding: CGFloat = 20
    var contentTopPadding: CGFloat = 64
    var contentBottomPaddingWithPager: CGFloat = 52
    var contentBottomPaddingWithoutPager: CGFloat = 28
    var actionsTopPadding: CGFloat = 0
    var actionsBottomPadding: CGFloat = 0
    var pagerHorizontalPadding: CGFloat = 20
    var pagerBottomPadding: CGFloat = 28
    /// Most pager pills shown at once. Past it the pager becomes a sliding
    /// window, see `HomeHeroPagerWindow`.
    var pagerMaxVisibleItems: Int = 7
    var titleFontSize: CGFloat = 42
    var titleLogoMaxWidth: CGFloat = 420
    var titleLogoMaxHeight: CGFloat = 108
    var backdropImageAlignment: Alignment = .center
    /// tvOS-only bottom mask of the backdrop + overlay stack. iOS ignores it.
    var backdropBottomFadeStyle: DuskHeroBottomFadeStyle = .compact
    /// Scrim strength of `DuskHeroBackdropOverlay`.
    var backdropOverlayStyle: DuskHeroOverlayStyle = .standard
    /// Gap between the title (logo or text) and the lines under it. Movies have
    /// no episode title, so their block breathes a little wider.
    var titleBlockSpacingMovie: CGFloat = 18
    var titleBlockSpacingOther: CGFloat = 14
    var episodeTitleFont: Font = .title3.weight(.semibold)
    var metadataFont: Font = .subheadline.weight(.medium)
    var summaryFont: Font = .body
    var summaryLineLimit: Int = 3
    var summaryLineSpacing: CGFloat = 4

    static let ios = HomeCinematicHeroLayout(summaryLineLimit: 2)
    /// iPad (regular width): a near-full-screen take on the tvOS hero. It fills
    /// the scroll viewport down to the bottom inset, so only the first shelf's
    /// header and the top of its posters peek in under it — enough of a hint
    /// that the page scrolls, since iPad has no tvOS-style "More" affordance.
    /// Portrait is held to a square (`maxHeightToWidthRatio`) to keep the
    /// backdrop's crop sane, and `.cinematic` keeps the artwork nearly clear
    /// above the title block.
    static let iPad = HomeCinematicHeroLayout(
        heroHeightFactor: 1,
        heroHeightRange: 560 ... 1200,
        maxHeightToWidthRatio: 1,
        maxContentWidth: 680,
        // The hero text on the rows' 20 pt edge.
        contentHorizontalPadding: 20,
        contentTopPadding: 64,
        contentBottomPaddingWithPager: 64,
        contentBottomPaddingWithoutPager: 36,
        actionsTopPadding: 6,
        pagerHorizontalPadding: 20,
        pagerBottomPadding: 32,
        pagerMaxVisibleItems: 9,
        titleFontSize: 54,
        titleLogoMaxWidth: 520,
        titleLogoMaxHeight: 136,
        backdropOverlayStyle: .cinematic,
        titleBlockSpacingMovie: 16,
        titleBlockSpacingOther: 12,
        episodeTitleFont: .title2.weight(.semibold),
        metadataFont: .callout.weight(.medium),
        summaryLineLimit: 3
    )
    #if os(macOS)
    /// Mac window: the iPad hero, but never much taller than the backdrop's
    /// own 16:9 (`maxHeightToWidthRatio`), so a wide window doesn't crop the
    /// artwork to a strip, and a little short of the viewport so the first
    /// shelf shows under it.
    ///
    /// The height is worked out in `HomeCinematicHero.macHeroHeight` (at most
    /// `MacUILayout.heroMaxHeightFraction` of the window, toolbar included),
    /// and the page fades into the window background only in the last
    /// `macBottomFadeHeight` points, below the pager.
    static let mac: HomeCinematicHeroLayout = {
        var layout = iPad
        layout.heroHeightRange = 360 ... 1000
        layout.maxContentWidth = MacUILayout.readableTextWidth
        layout.contentHorizontalPadding = MacUILayout.contentInset
        layout.pagerHorizontalPadding = MacUILayout.contentInset
        layout.contentTopPadding = 16
        // The dark art runs on `macDarkClearance` under the pager (the
        // button row sits ~50pt above the fade), then the short fade.
        layout.pagerBottomPadding = macBottomFadeHeight + macDarkClearance
        layout.contentBottomPaddingWithPager = macBottomFadeHeight + macDarkClearance + 10 + 18
        layout.contentBottomPaddingWithoutPager = macBottomFadeHeight + 40
        layout.actionsTopPadding = 2
        layout.titleFontSize = 40
        layout.titleLogoMaxWidth = 360
        layout.titleLogoMaxHeight = 110
        layout.titleBlockSpacingMovie = 12
        layout.titleBlockSpacingOther = 10
        layout.episodeTitleFont = .title2.weight(.semibold)
        layout.metadataFont = .callout.weight(.medium)
        layout.summaryFont = .body
        layout.summaryLineSpacing = 2
        return layout
    }()

    /// `mac`, with the title block grown on a wide window (a 2000pt window
    /// left a 360pt logo and 13pt text looking lost on an 800pt hero): the
    /// logo, text width and summary/metadata sizes step up with the width,
    /// up to a cap.
    static func mac(width: CGFloat) -> HomeCinematicHeroLayout {
        var layout = mac
        let scale = min(max((width - 1100) / 700, 0), 1)
        layout.titleLogoMaxWidth = (360 + 160 * scale).rounded()
        layout.titleLogoMaxHeight = (110 + 40 * scale).rounded()
        layout.titleFontSize = (40 + 12 * scale).rounded()
        layout.maxContentWidth = (MacUILayout.readableTextWidth + 120 * scale).rounded()
        if scale >= 0.5 {
            layout.summaryFont = .title3
            layout.metadataFont = .body.weight(.medium)
            layout.episodeTitleFont = .title.weight(.semibold)
        }
        return layout
    }

    /// The hero's bottom strip whose art eases out onto the page background,
    /// below the text, button and pager, so the dark hero meets a light or
    /// dark page without a band.
    /// Short and steep: a long fade from dark art onto a light page reads
    /// as a muddy grey band.
    static let macBottomFadeHeight: CGFloat = 64

    /// Dark hero left between the pager and the start of the fade.
    static let macDarkClearance: CGFloat = 24
    #endif

    /// Apple TV: the hero owns the **entire** screen. Heights come from the
    /// container (`fillsContainerHeight`), and the paddings below are measured
    /// from the real display edges, not from a banner box:
    ///
    /// - `contentBottomPaddingWithPager` sits the text/button block just above
    ///   the pager pills. The "More" hint `HomeTVView` overlays is bottom
    ///   *centre*, and the lowest thing in this leading-aligned block is the
    ///   narrow play button, so the block only has to clear the pills.
    /// - `pagerBottomPadding` = 60pt overscan inset + ~18pt so the pills share a
    ///   baseline with that hint.
    static let tv = HomeCinematicHeroLayout(
        heroHeightFactor: 1,
        heroHeightRange: 560 ... 2160,
        fillsContainerHeight: true,
        maxContentWidth: 920,
        contentHorizontalPadding: 56,
        contentTopPadding: 64,
        contentBottomPaddingWithPager: 124,
        contentBottomPaddingWithoutPager: 96,
        actionsTopPadding: 10,
        actionsBottomPadding: 8,
        pagerHorizontalPadding: 56,
        pagerBottomPadding: 78,
        pagerMaxVisibleItems: 10,
        titleFontSize: DuskFont.TV.Size.heroTitle,
        titleLogoMaxWidth: 640,
        titleLogoMaxHeight: 150,
        backdropImageAlignment: .center,
        backdropBottomFadeStyle: .fullBleed,
        backdropOverlayStyle: .cinematic,
        titleBlockSpacingMovie: 14,
        titleBlockSpacingOther: 10,
        episodeTitleFont: DuskFont.TV.heroSubtitle,
        metadataFont: DuskFont.TV.metadata,
        summaryFont: DuskFont.TV.body,
        summaryLineLimit: 3,
        summaryLineSpacing: 3
    )
}

struct HomeCinematicHeroCallbacks {
    let pauseRotation: () -> Void
    let restartRotation: () -> Void
    let showPrevious: () -> Void
    let showNext: () -> Void
    /// iOS: gives a hero button the page's long-press menu through a UIKit
    /// interaction that never touches the button itself. SwiftUI's
    /// `.contextMenu` on a glass button lifts the artwork it refracts as a
    /// ghosted box, and on its label it re-lays the label out mid-press.
    var withContextMenu: (AnyView) -> AnyView = { $0 }
}

struct HomeCinematicHero: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(MediaService.self) private var media
    @Environment(PlaybackCoordinator.self) private var playback

    let items: [MediaItem]
    let viewModel: HomeViewModel
    let containerSize: CGSize
    let topInset: CGFloat
    var contentLeadingInset: CGFloat = 0
    var contentTrailingInset: CGFloat = 0
    var layout: HomeCinematicHeroLayout = .ios
    var autoRotates = true
    var supportsDragNavigation = false
    let selectionResetRevision: Int
    /// tvOS: the hero's `onMoveCommand(.down)`. It fires for every down move
    /// from the play button, whether or not the focus engine moved focus for
    /// it; `HomeTVView` decides what the move amounts to.
    var onMoveDown: (() -> Void)? = nil
    /// tvOS: the `storageKey` of the page whose play button has focus, `nil`
    /// while focus is anywhere else. Rotation only runs while it is set.
    var focusedItemKey: String? = nil
    /// tvOS: moves focus to that page's play button. Rotation (and a step
    /// the page strip could not offer the engine, see `HeroTVPageStrip`)
    /// pages through it, so a page change is always a focus move.
    var onFocusItem: ((MediaItem) -> Void)? = nil
    /// tvOS: the `storageKey` of the page on screen, whenever it changes.
    /// It follows the page scroll, so it is the page actually showing even
    /// when focus is elsewhere and the hero has been reset or refilled.
    var onVisibleItemChange: ((String?) -> Void)? = nil
    let primaryAction: (MediaItem, HomeCinematicHeroCallbacks) -> AnyView
    var secondaryAction: ((MediaItem, HomeCinematicHeroCallbacks) -> AnyView)? = nil
    var detailsAction: ((MediaItem) -> Void)? = nil
    /// iOS: long-press menu items for a page, on its artwork and (through
    /// `HomeCinematicHeroCallbacks.withContextMenu`) its button, always with
    /// `heroContextMenuPreview` as the lifted card.
    var contextMenuActions: ((MediaItem) -> [HomeItemMenuAction])? = nil

    @State private var currentHeroIndex = Self.initialHeroIndex
    @State private var heroRotationRevision = 0
    @State private var isHeroRotationPaused = false
    @State private var heroRotationStartedAt = Date()
    @State private var pausedHeroRotationProgress: Double?
    @State private var transitioningHeroIndex: Int?
    @State private var heroSlideProgress: CGFloat = 1
    @State private var heroSlideRevision = 0
    @State private var heroTransitionDirection: HeroTransitionDirection = .forward
    @State private var pendingHeroTransition: PendingHeroTransition?
    @State private var heroDragOffset: CGFloat = 0
    @State private var heroDragTargetIndex: Int?
    @State private var heroDragRevision = 0
    @State private var isHeroDragging = false
    #if os(tvOS)
    /// The horizontal page scroll of the tvOS hero. See `tvPages`.
    @State private var tvPagePosition = ScrollPosition()
    /// Where each page sits on the looping page strip. See `tvPages`.
    @State private var tvStrip = HeroTVPageStrip(firstItem: Self.initialHeroIndex)
    /// The page a jump left (`slideToPage`), drawn over the hero while it
    /// fades out.
    @State private var jumpFadeItem: MediaItem?
    @State private var jumpFadeOpacity: Double = 0
    /// Height of a page's action row, so the fading page's text sits exactly
    /// where it did. It has no buttons of its own: they would be a second
    /// focus target bound to the same page.
    @State private var heroActionsHeight: CGFloat = 0
    #endif
    #if os(macOS)
    /// The pointer is over the hero; shows `macPageChevrons`.
    @State private var isPointerOverHero = false
    /// The Mac's right-click menu for a page (`macContextMenu(_:)`).
    var macContextMenuContent: ((MediaItem) -> AnyView)? = nil
    #endif
    /// Every page's backdrop and title logo, decoded (`preloadHeroImages`).
    @State private var preloadedHeroBackdropImages: [String: HeroPreparedImage] = [:]
    @State private var preloadedHeroTitleImages: [String: HeroPreparedImage] = [:]
    @State private var failedHeroTitleImageKeys: Set<String> = []

    private let heroRotationInterval: UInt64 = 7_000_000_000

    /// Duration of a user-driven hero move (remote press, pager tap, chevron).
    /// tvOS is shorter: every Siri Remote click waits on this slide, so the
    /// iOS-paced 0.5s read as lag there.
    #if os(tvOS)
    private let heroPressTransitionDuration: TimeInterval = 0.32
    /// The tvOS page slide (`tvPages`). The focus engine's own reveal scroll
    /// took ~0.9s, most of it a slow creep onto the page. Eased out, but not
    /// as front-loaded as `heroSlideAnimation`: across the whole display that
    /// curve's first frames read as a jump.
    private let tvPageSlide = Animation.timingCurve(0.25, 0.75, 0.25, 1, duration: 0.5)
    #else
    private let heroPressTransitionDuration: TimeInterval = 0.5
    #endif

    var body: some View {
        let resolvedIndex = resolvedHeroIndex
        let heroWidth = pixelAlignedLength(containerSize.width)
        #if os(macOS)
        let rawHeroHeight = macHeroHeight
        #else
        let rawHeroHeight: CGFloat = layout.fillsContainerHeight
            // Full-bleed: the caller already sized `containerSize` to the whole
            // display, top safe area included, so adding `topInset` again would
            // push the hero past the bottom of the screen.
            ? containerSize.height
            : min(
                max(containerSize.height * layout.heroHeightFactor, layout.heroHeightRange.lowerBound),
                layout.heroHeightRange.upperBound,
                layout.maxHeightToWidthRatio.map { containerSize.width * $0 } ?? .infinity,
                layout.fitsContainerHeight ? containerSize.height : .infinity
            ) + topInset
        #endif
        let heroHeight = pixelAlignedLength(rawHeroHeight)
        let backdropWidth = Int(heroWidth.rounded(.up))
        let backdropHeight = Int(heroHeight.rounded(.up))
        let safeContentWidth = max(heroWidth - contentLeadingInset - contentTrailingInset, 0)
        let contentWidth = min(
            max(safeContentWidth - (layout.contentHorizontalPadding * 2), 0),
            layout.maxContentWidth
        )
        let titleLogoWidth = Int(min(contentWidth, layout.titleLogoMaxWidth).rounded(.up))
        let titleLogoHeight = Int(layout.titleLogoMaxHeight.rounded(.up))

        let baseHero = ZStack(alignment: .bottomLeading) {
            heroSlides(
                resolvedIndex: resolvedIndex,
                heroWidth: heroWidth,
                heroHeight: heroHeight,
                backdropWidth: backdropWidth,
                backdropHeight: backdropHeight,
                contentWidth: contentWidth
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        #if os(macOS)
        .coordinateSpace(.named(Self.macCoordinateSpace))
        #endif
        // An overlay, not a ZStack sibling: the pager must never size the
        // hero. As a sibling, a pager wider than the screen (one pill per
        // Continue Watching item) widened the whole ZStack and pushed the
        // centred title block and Play button off the right edge.
        .overlay(alignment: heroContentBlockAlignment) {
            if items.count > 1 {
                heroPager(currentIndex: resolvedIndex)
                    .environment(\.colorScheme, .dark)
                    .padding(.leading, contentLeadingInset + layout.pagerHorizontalPadding)
                    .padding(.trailing, contentTrailingInset + layout.pagerHorizontalPadding)
                    .padding(.bottom, layout.pagerBottomPadding)
            }
        }
        .frame(height: heroHeight)
        .frame(maxWidth: .infinity)
        .clipped()
        #if os(macOS)
        // The sidebar floats over the window: the current page's art
        // continues under it, mirrored and blurred by the system, like the TV
        // app. A separate, unclipped layer, because the sliding pages are
        // clipped to the hero.
        .background(alignment: .top) {
            macSidebarExtension(
                resolvedIndex: resolvedIndex,
                heroHeight: heroHeight,
                backdropWidth: backdropWidth,
                backdropHeight: backdropHeight
            )
        }
        #endif
        .contentShape(Rectangle())
        .onChange(of: heroItemIDs) { oldIDs, ids in
            guard !ids.isEmpty else {
                resetHeroSelection(restartRotation: false)
                return
            }

            // A refreshed list (a server connecting or answering late, a
            // reload) keeps the page on screen if it is still in it. Going
            // back to the first page made the hero jump there mid-rotation,
            // with nothing pressed.
            let visibleKey = oldIDs.isEmpty ? nil : oldIDs[min(currentHeroIndex, oldIDs.count - 1)]
            resetHeroSelection(toIndex: visibleKey.flatMap { ids.firstIndex(of: $0) })
        }
        .onChange(of: selectionResetRevision) { _, _ in
            resetHeroSelection()
        }
        .onChange(of: playback.showPlayer) { _, isShowing in
            // The player presents as a full-screen cover, which does not change
            // scenePhase, so the rotation timer would otherwise keep advancing the
            // hero behind it. Pause while playing and restart fresh on return so we
            // come back to the hero the user launched from.
            if isShowing {
                pauseHeroRotation()
            } else {
                restartHeroRotation()
            }
        }
        .task(id: heroRotationSeed) {
            await rotateHeroIfNeeded()
        }
        .task(id: heroImagePrefetchSeed(
            backdropWidth: backdropWidth,
            backdropHeight: backdropHeight,
            logoWidth: titleLogoWidth,
            logoHeight: titleLogoHeight
        )) {
            await preloadHeroImages(
                backdropWidth: backdropWidth,
                backdropHeight: backdropHeight,
                logoWidth: titleLogoWidth,
                logoHeight: titleLogoHeight
            )
        }

        #if os(tvOS)
        return baseHero
            .duskTVOSStandardImageDynamicRange()
            .onMoveCommand(perform: handleHeroMoveCommand)
            // Focus arriving on a play button (Home on screen, back from the
            // shelves or the tab bar, a page change) starts a fresh interval;
            // focus going anywhere else holds the rotation where it is.
            //
            // A page change restarts right away. Focus leaving or coming back
            // is the hero ⇄ shelves move, whose scroll starts in that same
            // frame: there the rotation stops (`isRotationSuspended`) and the
            // pager freezes (`HeroPagerTimelineSchedule`) without any state
            // change, and the pause or restart is recorded once the move has
            // settled (`.task` below). Writing it at once re-rendered every
            // hero page a second time in the move's first frame.
            .onChange(of: focusedItemKey) { old, key in
                // Focus left: the task below records the pause.
                guard key != nil else { return }
                // Back after the pause was recorded: the task restarts it. A
                // return before then restarts here, or the interval would
                // count the time focus spent away.
                if old == nil, isHeroRotationPaused { return }
                restartHeroRotation()
            }
            .task(id: focusedItemKey == nil) {
                let changedAt = Date()
                // Past the end of the page scroll (about a second).
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                if focusedItemKey == nil {
                    pauseHeroRotation(at: changedAt)
                } else if isHeroRotationPaused {
                    restartHeroRotation()
                }
            }
            .onChange(of: visibleItemKey, initial: true) { _, key in
                onVisibleItemChange?(key)
            }
        #else
        if supportsDragNavigation {
            return AnyView(
                baseHero
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 20)
                            .onChanged { value in
                                handleHeroDragChanged(value)
                            }
                            .onEnded { value in
                                handleHeroDragEnded(value, heroWidth: heroWidth)
                            }
                    )
                    #if os(iOS)
                    .gesture(heroIndirectScrollGesture(HeroTrackpadScroll.self, heroWidth: heroWidth))
                    .gesture(heroIndirectScrollGesture(HeroWheelScroll.self, heroWidth: heroWidth))
                    #endif
                    #if os(macOS)
                    .overlay { macPageChevrons }
                    .background {
                        MacHeroScrollSwipeMonitor(
                            isEnabled: isPointerOverHero && heroItemIDs.count > 1 && !playback.showPlayer,
                            onStep: { $0 > 0 ? showNextHero() : showPreviousHero() }
                        )
                    }
                    .onHover { isPointerOverHero = $0 }
                    #endif
            )
        } else {
            return AnyView(baseHero)
        }
        #endif
    }

    @ViewBuilder
    private func heroSlides(
        resolvedIndex: Int,
        heroWidth: CGFloat,
        heroHeight: CGFloat,
        backdropWidth: Int,
        backdropHeight: Int,
        contentWidth: CGFloat
    ) -> some View {
        #if os(tvOS)
        tvPages(
            heroWidth: heroWidth,
            heroHeight: heroHeight,
            backdropWidth: backdropWidth,
            backdropHeight: backdropHeight,
            contentWidth: contentWidth
        )
        #else
        ZStack(alignment: .bottomLeading) {
            if let backgroundHeroIndex,
               items.indices.contains(backgroundHeroIndex) {
                heroSlide(
                    item: items[backgroundHeroIndex],
                    heroHeight: heroHeight,
                    backdropWidth: backdropWidth,
                    backdropHeight: backdropHeight,
                    contentWidth: contentWidth,
                    reservesPagerSpace: items.count > 1
                )
                .offset(x: backgroundHeroOffset(width: heroWidth))
                .id("background-\(items[backgroundHeroIndex].id.storageKey)")
                .zIndex(0)
            }

            if items.indices.contains(resolvedIndex) {
                heroSlide(
                    item: items[resolvedIndex],
                    heroHeight: heroHeight,
                    backdropWidth: backdropWidth,
                    backdropHeight: backdropHeight,
                    contentWidth: contentWidth,
                    reservesPagerSpace: items.count > 1
                )
                .offset(x: foregroundHeroOffset(width: heroWidth))
                .id("foreground-\(items[resolvedIndex].id.storageKey)")
                .zIndex(1)
            }
        }
        #endif
    }

    #if os(tvOS)
    /// tvOS: every hero item is a full-width page of one horizontal scroll
    /// view, and each page carries its own play button.
    ///
    /// Paging is therefore an ordinary focus move: left/right from one play
    /// button goes to its neighbour a page away. Clicks and touch-surface
    /// swipes are the engine's own, exactly as in any row of cards. The page
    /// scroll itself is the hero's: scrolling is disabled, so the engine does
    /// not reveal the newly focused button with its own slow scroll (~0.9s),
    /// and the hero slides to the focused page instead (`tvPageSlide`). The
    /// hero used to be a single slide with the only focusable item on screen,
    /// paged by `onMoveCommand`; with nothing to the left or right the engine
    /// had no horizontal move to make, and the arc of a sideways swipe ended
    /// as a move down into the shelves.
    ///
    /// The pages loop. They sit on a long strip of page slots
    /// (`HeroTVPageStrip`), and when the page on screen reaches either end of
    /// the run of pages, the page at the far end, off screen, is put back on
    /// the near side. So the page on screen always has real neighbours, with
    /// their own play buttons, on both sides, and the wrap from the last page
    /// to the first (or back) is the same one-page focus move and slide as
    /// any other step. It used to jump there with a cross-fade.
    ///
    /// Not lazy: a page the engine is to move to must exist before it is on
    /// screen, and the hero holds at most `heroItemLimit` items.
    private func tvPages(
        heroWidth: CGFloat,
        heroHeight: CGFloat,
        backdropWidth: Int,
        backdropHeight: Int,
        contentWidth: CGFloat
    ) -> some View {
        ScrollView(.horizontal) {
            HeroTVPageStripContent(strip: tvStrip, count: items.count, pageWidth: heroWidth) {
                ForEach(items, id: \.id) { item in
                    heroSlide(
                        item: item,
                        heroHeight: heroHeight,
                        backdropWidth: backdropWidth,
                        backdropHeight: backdropHeight,
                        contentWidth: contentWidth,
                        reservesPagerSpace: items.count > 1
                    )
                    .frame(width: heroWidth, height: heroHeight)
                }
            }
        }
        .overlay {
            if let jumpFadeItem {
                heroSlide(
                    item: jumpFadeItem,
                    heroHeight: heroHeight,
                    backdropWidth: backdropWidth,
                    backdropHeight: backdropHeight,
                    contentWidth: contentWidth,
                    reservesPagerSpace: items.count > 1,
                    showsActions: false
                )
                .frame(width: heroWidth, height: heroHeight)
                .opacity(jumpFadeOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.zero, for: .scrollContent)
        // The strip opens on its middle slot, where the first page sits.
        .defaultScrollAnchor(.center, for: .initialOffset)
        .scrollPosition($tvPagePosition)
        .scrollDisabled(true)
        .onChange(of: focusedItemKey) { old, key in
            guard let key, let index = heroItemIDs.firstIndex(of: key) else {
                if key == nil { tvStrip.noteFocusLeft() }
                return
            }
            tvStrip.noteFocusMove(
                from: old.flatMap { heroItemIDs.firstIndex(of: $0) },
                to: index,
                count: items.count
            )
            guard tvStrip.slot(ofItem: index, count: items.count) != tvStrip.restingSlot else { return }
            slideToPage(index, heroWidth: heroWidth)
        }
        .onScrollPhaseChange { _, phase in
            guard phase == .idle else { return }
            settleTVPages(heroWidth: heroWidth)
        }
        // The scroll offset is a slot times the page width: a new width
        // (first real layout, a display mode change) moves it with it.
        .onChange(of: heroWidth) { _, width in
            withoutAnimation {
                tvPagePosition.scrollTo(x: CGFloat(tvStrip.restingSlot) * width)
            }
        }
        .onScrollGeometryChange(for: HeroTVVisibleSlots.self) { geometry in
            HeroTVVisibleSlots(
                offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                pageWidth: heroWidth
            )
        } action: { _, slots in
            tvStrip.visibleSlots = slots
            if let item = tvStrip.item(atSlot: slots.nearest, count: items.count),
               item != currentHeroIndex {
                currentHeroIndex = item
            }
        }
    }

    /// The page slide that follows focus, with the hero's own curve.
    ///
    /// Only to a neighbouring slot, which every one-page step is, the wrap
    /// included (`HeroTVPageStrip`). A page further away (several presses
    /// whose slides were dropped, a reset) would slide across every
    /// full-screen page in between. That move jumps there unanimated
    /// instead, and the page left behind fades out on top.
    private func slideToPage(_ index: Int, heroWidth: CGFloat, fromSlot: Int? = nil) {
        let count = items.count
        guard items.indices.contains(index) else { return }
        let from = fromSlot ?? tvStrip.restingSlot
        let target = tvStrip.slot(ofItem: index, count: count)
        tvStrip.restingSlot = target
        let x = CGFloat(target) * heroWidth

        guard abs(target - from) > 1 else {
            withoutAnimation {
                tvStrip.ensureNeighbours(ofSlot: target, count: count)
            }
            withAnimation(tvPageSlide) {
                tvPagePosition.scrollTo(x: x)
            }
            return
        }

        if let fromItem = tvStrip.item(atSlot: from, count: count) {
            jumpFadeItem = items[fromItem]
            jumpFadeOpacity = 1
        }
        withoutAnimation {
            tvPagePosition.scrollTo(x: x)
            // The fading page covers the slots around the old position.
            tvStrip.ensureNeighbours(ofSlot: target, count: count, evenIfVisible: true)
        }
        withAnimation(.easeOut(duration: accessibilityReduceMotion ? 0.2 : 0.35)) {
            jumpFadeOpacity = 0
        } completion: {
            if jumpFadeOpacity == 0 { jumpFadeItem = nil }
        }
    }

    /// The page scroll came to rest.
    private func settleTVPages(heroWidth: CGFloat) {
        let count = items.count
        guard count > 0, heroWidth > 0 else { return }
        let visibleSlot = tvStrip.visibleSlots.nearest

        // A `scrollTo` issued while the previous slide is still running is
        // sometimes dropped (measured with quick left/right presses): the
        // hero settled a page or two short of the focused play button, which
        // then sat off screen, and nothing moved it again until the next
        // press. Once the scroll is at rest, finish the move it missed.
        if visibleSlot != tvStrip.restingSlot,
           let restingItem = tvStrip.item(atSlot: tvStrip.restingSlot, count: count) {
            slideToPage(restingItem, heroWidth: heroWidth, fromSlot: visibleSlot)
            return
        }

        // A press that found no page to move to, mid-slide.
        if tvStrip.queuedSteps != 0, count > 1,
           let item = tvStrip.item(atSlot: visibleSlot, count: count) {
            let step = tvStrip.queuedSteps > 0 ? 1 : -1
            tvStrip.queuedSteps -= step
            if withoutAnimation({ tvStrip.bringNeighbour(ofSlot: visibleSlot, direction: step, count: count) }) {
                focusTVPage((item + step + count) % count)
                return
            }
        }

        withoutAnimation {
            // Neighbours a quick press could not move while they were on screen.
            tvStrip.ensureNeighbours(ofSlot: visibleSlot, count: count)
            // Hundreds of steps the same way bring the pages near the end of
            // the strip: move them, and the scroll with them, back to the
            // middle in one go. The page on screen does not change.
            if let delta = tvStrip.recentringDelta(count: count) {
                tvStrip.recentre(by: delta)
                tvPagePosition.scrollTo(x: CGFloat(tvStrip.restingSlot) * heroWidth)
            }
        }
    }

    /// Moves focus to a page's play button from the hero itself (rotation,
    /// a wrap with two pages), so `noteFocusMove` does not take it for the
    /// focus engine's.
    private func focusTVPage(_ index: Int) {
        guard items.indices.contains(index) else { return }
        tvStrip.programmaticFocusItem = index
        onFocusItem?(items[index])
    }

    private func withoutAnimation<Result>(_ body: () -> Result) -> Result {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return withTransaction(transaction, body)
    }
    #endif

    private func actionCallbacks(for item: MediaItem) -> HomeCinematicHeroCallbacks {
        var callbacks = HomeCinematicHeroCallbacks(
            pauseRotation: pauseHeroRotation,
            restartRotation: restartHeroRotation,
            showPrevious: showPreviousHero,
            showNext: showNextHero
        )
        #if os(iOS)
        if let contextMenuActions {
            let previewSize = heroContextMenuPreviewSize
            callbacks.withContextMenu = { button in
                AnyView(
                    button
                        .background(
                            HeroButtonContextMenuInteraction(
                                actions: { contextMenuActions(item) },
                                previewSize: previewSize,
                                preview: { AnyView(heroContextMenuPreview(for: item)) }
                            )
                        )
                        .accessibilityActions {
                            HomeItemMenuButtons(actions: contextMenuActions(item))
                        }
                )
            }
        }
        #elseif os(macOS)
        // A Mac menu has no lift preview, so SwiftUI's own menu is fine here.
        if let macContextMenuContent {
            callbacks.withContextMenu = { button in
                AnyView(button.contextMenu { macContextMenuContent(item).duskMenuItemIcons() })
            }
        } else if let contextMenuActions {
            callbacks.withContextMenu = { button in
                AnyView(
                    button.contextMenu {
                        HomeItemMenuButtons(actions: contextMenuActions(item))
                            .labelStyle(.titleAndIcon)
                    }
                )
            }
        }
        #endif
        return callbacks
    }

    private static var initialHeroIndex: Int {
        #if DEBUG
        ScreenshotMode.heroIndex ?? 0
        #else
        0
        #endif
    }

    private var resolvedHeroIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(currentHeroIndex, items.count - 1)
    }

    private var heroItemIDs: [String] {
        items.map(\.id.storageKey)
    }

    private var visibleItemKey: String? {
        items.isEmpty ? nil : items[resolvedHeroIndex].id.storageKey
    }

    private func pixelAlignedLength(_ length: CGFloat) -> CGFloat {
        let scale = displayScale
        guard scale > 0, length.isFinite else { return length }
        return (length * scale).rounded(.up) / scale
    }

    private var heroRotationDuration: TimeInterval {
        #if DEBUG
        if let seconds = ScreenshotMode.heroRotationSeconds { return seconds }
        #endif
        return Double(heroRotationInterval) / 1_000_000_000
    }

    private var heroRotationSeed: String {
        [
            heroItemIDs.joined(separator: "|"),
            String(heroRotationRevision),
            String(accessibilityReduceMotion),
            String(scenePhase == .active),
            String(isHeroRotationPaused),
            String(autoRotates),
            String(isHeroDragging),
            String(isRotationSuspended),
        ].joined(separator: "::")
    }

    /// tvOS: rotation pages by moving focus between the pages' play buttons,
    /// so it only runs while one of them has focus. That also holds it while
    /// Home is behind another tab or the player, and keeps it from paging a
    /// hero the user is not looking at.
    private var isRotationSuspended: Bool {
        #if os(tvOS)
        focusedItemKey == nil
        #else
        false
        #endif
    }

    private var backgroundHeroIndex: Int? {
        if isHeroDragActive {
            return heroDragTargetIndex
        }

        return transitioningHeroIndex
    }

    private var isHeroDragActive: Bool {
        isHeroDragging || heroDragTargetIndex != nil || heroDragOffset != 0
    }

    private var isHeroDragSettling: Bool {
        heroDragTargetIndex != nil && !isHeroDragging
    }

    private func heroSlide(
        item: MediaItem,
        heroHeight: CGFloat,
        backdropWidth: Int,
        backdropHeight: Int,
        contentWidth: CGFloat,
        reservesPagerSpace: Bool,
        showsActions: Bool = true
    ) -> some View {
        let metadata = viewModel.heroMetadata(for: item)

        return ZStack(alignment: .bottomLeading) {
            ZStack {
                heroBackdrop(
                    for: item,
                    width: backdropWidth,
                    height: backdropHeight,
                    heroHeight: heroHeight
                )

                #if os(macOS)
                MacHomeHeroScrim()
                #else
                DuskHeroBackdropOverlay(style: layout.backdropOverlayStyle)
                #endif
            }
            #if os(iOS)
            .modifier(HomeHeroLightPageBackdrop())
            #endif
            #if os(macOS)
            // The art itself fades out at the bottom, onto the page
            // background behind it, in either appearance (a dark scrim fading
            // to a light page read as a grey band).
            .mask { MacHomeHeroFadeMask(fadeHeight: HomeCinematicHeroLayout.macBottomFadeHeight) }
            #endif
            .duskHeroBackdropBottomFade(layout.backdropBottomFadeStyle)

            #if os(iOS)
            if let detailsAction {
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture {
                        restartHeroRotation()
                        detailsAction(item)
                    }
                    .heroContextMenu(contextMenuActions.map { actions in { actions(item) } }) {
                        heroContextMenuPreview(for: item)
                    }
                    .accessibilityHidden(true)
            }
            #elseif os(macOS)
            if let detailsAction {
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture {
                        restartHeroRotation()
                        detailsAction(item)
                    }
                    .contextMenu {
                        Group {
                            if let macContextMenuContent {
                                macContextMenuContent(item)
                            } else if let contextMenuActions {
                                HomeItemMenuButtons(actions: contextMenuActions(item))
                            }
                        }
                        .duskMenuItemIcons()
                    }
                    .accessibilityHidden(true)
            }
            #endif

            VStack(alignment: heroContentHorizontalAlignment, spacing: 16) {
                VStack(alignment: heroContentHorizontalAlignment, spacing: heroTitleBlockSpacing(for: item)) {
                    heroTitle(for: item, contentWidth: contentWidth, heroHeight: heroHeight)

                    if let episodeTitle = viewModel.heroEpisodeTitle(for: item) {
                        Text(episodeTitle)
                            .font(layout.episodeTitleFont)
                            .foregroundStyle(Color.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(heroTextAlignment)
                            .frame(maxWidth: contentWidth, alignment: heroContentFrameAlignment)
                    }

                    if !metadata.isEmpty {
                        Text(metadata.joined(separator: " · "))
                            .font(layout.metadataFont)
                            .foregroundStyle(Color.primary.opacity(0.78))
                            .lineLimit(2)
                            .multilineTextAlignment(heroTextAlignment)
                            .frame(maxWidth: contentWidth, alignment: heroContentFrameAlignment)
                    }
                }

                // Always in full: Hide Spoilers leaves Home's descriptions alone.
                if showsHeroSummary, let summary = viewModel.heroSummary(for: item) {
                    Text(summary)
                        .font(layout.summaryFont)
                        .foregroundStyle(Color.primary.opacity(0.76))
                        .lineLimit(summaryLineLimit(heroHeight: heroHeight))
                        .lineSpacing(layout.summaryLineSpacing)
                        .multilineTextAlignment(heroTextAlignment)
                        .frame(maxWidth: contentWidth, alignment: heroContentFrameAlignment)
                }

                Group {
                    #if os(tvOS)
                    if showsActions {
                        heroActions(for: item)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                heroActionsHeight = height
                            }
                    } else {
                        Color.clear.frame(height: heroActionsHeight)
                    }
                    #else
                    heroActions(for: item)
                    #endif
                }
                .padding(.top, layout.actionsTopPadding)
                .padding(.bottom, layout.actionsBottomPadding)
            }
            // The hero is a dark context in both appearances: white text on
            // the scrim, the dark-glass button.
            .environment(\.colorScheme, .dark)
            .padding(.leading, contentLeadingInset + layout.contentHorizontalPadding)
            .padding(.trailing, contentTrailingInset + layout.contentHorizontalPadding)
            .padding(.bottom, reservesPagerSpace ? layout.contentBottomPaddingWithPager : layout.contentBottomPaddingWithoutPager)
            .padding(.top, topInset + layout.contentTopPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: heroContentBlockAlignment)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    #if os(macOS)
    /// Previous/next chevrons that appear while the pointer is over the hero,
    /// like the Mac TV app's carousels. Only with more than one page.
    @ViewBuilder
    private var macPageChevrons: some View {
        if items.count > 1 {
            HomeHeroMacPageChevrons(
                isVisible: isPointerOverHero,
                inset: MacUILayout.contentInset,
                bottomPadding: layout.pagerBottomPadding - 9,
                onPrevious: showPreviousHero,
                onNext: showNextHero
            )
        }
    }

    /// The current page's backdrop (with its scrim and bottom fade) behind
    /// the hero, extended under the sidebar by the system.
    @ViewBuilder
    private func macSidebarExtension(
        resolvedIndex: Int,
        heroHeight: CGFloat,
        backdropWidth: Int,
        backdropHeight: Int
    ) -> some View {
        if items.indices.contains(resolvedIndex) {
            let item = items[resolvedIndex]
            ZStack {
                heroBackdrop(
                    for: item,
                    width: backdropWidth,
                    height: backdropHeight,
                    heroHeight: heroHeight
                )
                MacHomeHeroScrim(includesLeadingShade: false)
            }
            .mask { MacHomeHeroFadeMask(fadeHeight: HomeCinematicHeroLayout.macBottomFadeHeight) }
            .frame(height: heroHeight)
            .id(item.id.storageKey)
            .transition(.opacity)
            .animation(.easeInOut(duration: heroPressTransitionDuration), value: item.id.storageKey)
            .backgroundExtensionEffect()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
    #endif

    private func summaryLineLimit(heroHeight: CGFloat) -> Int {
        #if os(macOS)
        heroHeight < 480 ? 2 : 3
        #else
        layout.summaryLineLimit
        #endif
    }

    #if os(macOS)
    static let macCoordinateSpace = "DuskMacHomeHero"

    /// At most `MacUILayout.heroMaxHeightFraction` of the window (the hero
    /// runs under the toolbar, so that is the container plus `topInset`) and
    /// never taller than half its width, so the first shelf always shows.
    private var macHeroHeight: CGFloat {
        let windowHeight = containerSize.height + topInset
        let height = min(
            windowHeight * MacUILayout.heroMaxHeightFraction,
            containerSize.width * 0.5,
            layout.heroHeightRange.upperBound
        )
        return max(height, layout.heroHeightRange.lowerBound)
    }

    /// The Mac's right-click menu for each page, on the artwork and the button.
    func macContextMenu(_ content: @escaping (MediaItem) -> AnyView) -> Self {
        var copy = self
        copy.macContextMenuContent = content
        return copy
    }
    #endif

    private func heroTitleBlockSpacing(for item: MediaItem) -> CGFloat {
        item.type == .movie ? layout.titleBlockSpacingMovie : layout.titleBlockSpacingOther
    }

    private var showsHeroSummary: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone
        #else
        true
        #endif
    }

    // iPhone centers the entire hero block — title logo, text, action button, and
    // pager — while iPad and tvOS keep the leading-aligned cinematic layout.
    private var centersHeroContent: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var heroContentHorizontalAlignment: HorizontalAlignment {
        centersHeroContent ? .center : .leading
    }

    private var heroContentFrameAlignment: Alignment {
        centersHeroContent ? .center : .leading
    }

    private var heroContentBlockAlignment: Alignment {
        centersHeroContent ? .bottom : .bottomLeading
    }

    private var heroTextAlignment: TextAlignment {
        centersHeroContent ? .center : .leading
    }

    @ViewBuilder
    private func heroTitle(for item: MediaItem, contentWidth: CGFloat, heroHeight: CGFloat) -> some View {
        let logoWidth = min(contentWidth, layout.titleLogoMaxWidth)
        #if os(macOS)
        // A short window gets a smaller logo, so the text block still fits.
        let logoHeight = min(layout.titleLogoMaxHeight, (heroHeight * 0.2).rounded())
        #else
        let logoHeight = layout.titleLogoMaxHeight
        #endif
        if item.clearLogo != nil {
            heroTitleArtwork(for: item, width: logoWidth, height: logoHeight)
        } else {
            heroTitleFallback(for: item)
        }
    }

    @ViewBuilder
    private func heroTitleArtwork(for item: MediaItem, width: CGFloat, height: CGFloat) -> some View {
        if let image = preloadedHeroTitleImages[item.id.storageKey]?.image {
            Image(platformImage: image)
                .resizable()
                .scaledToFit()
                .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
                .frame(width: width, height: height, alignment: heroContentBlockAlignment)
        } else if failedHeroTitleImageKeys.contains(item.id.storageKey) {
            heroTitleFallback(for: item)
        } else {
            Color.clear
                .frame(width: width, height: height, alignment: heroContentBlockAlignment)
        }
    }

    private func heroTitleFallback(for item: MediaItem) -> some View {
        // When a show/movie has no title-logo artwork, the title renders as text.
        // Force it white (rather than `Color.primary`) so it always reads against
        // the dark hero backdrop, even in Light mode. Only this fallback title is
        // affected — episode title, metadata, and summary keep `Color.primary`.
        Text(viewModel.displayTitle(for: item))
            .font(.system(size: layout.titleFontSize, weight: .heavy, design: .rounded))
            .foregroundStyle(Color.white)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
            .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
            .multilineTextAlignment(heroTextAlignment)
            .frame(maxWidth: .infinity, alignment: heroContentFrameAlignment)
    }

    @ViewBuilder
    private func heroActions(for item: MediaItem) -> some View {
        let callbacks = actionCallbacks(for: item)
        let primary = primaryAction(item, callbacks)
        let secondary = secondaryAction?(item, callbacks)

        if let secondary {
            HStack(spacing: 16) {
                primary
                secondary
            }
        } else {
            primary
        }
    }

    #if os(iOS)
    /// The lifted card for the long-press menu: the page's backdrop with its
    /// title logo and episode line, like a Continue Watching tile. UIKit
    /// rounds and shadows it and morphs it out of the pressed button.
    private var heroContextMenuPreviewSize: CGSize {
        let width: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 480 : 340
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    private func heroContextMenuPreview(for item: MediaItem) -> some View {
        let width = heroContextMenuPreviewSize.width
        let height = heroContextMenuPreviewSize.height
        let key = item.id.storageKey
        let subtitle = viewModel.heroEpisodeTitle(for: item)
        let metadata = viewModel.heroMetadata(for: item).joined(separator: " · ")

        return ZStack(alignment: .bottomLeading) {
            Color.duskSurface

            if let backdrop = preloadedHeroBackdropImages[key]?.image {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height, alignment: heroBackdropImageAlignment)
                    .clipped()
            }

            LinearGradient(
                colors: [.black.opacity(0), .black.opacity(0.35), .black.opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                if let logo = preloadedHeroTitleImages[key]?.image {
                    Image(uiImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: width * 0.5, maxHeight: height * 0.3, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                } else {
                    Text(viewModel.displayTitle(for: item))
                        .font(.title3.weight(.heavy))
                        .lineLimit(2)
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }

                if !metadata.isEmpty {
                    Text(metadata)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .padding(16)
        }
        .frame(width: width, height: height)
        .environment(\.colorScheme, .dark)
    }
    #endif

    @ViewBuilder
    private func heroPager(currentIndex: Int) -> some View {
        #if os(macOS)
        // Dots carry no rotation progress, so no 20 Hz timeline.
        macPagerDots(currentIndex: currentIndex)
            // The dots' hit padding, so the first dot lines up with the text.
            .padding(.horizontal, -4)
        #else
        if autoRotates {
            // A paused or suspended rotation draws its frozen progress, so it
            // stops the 20 Hz ticks too (on tvOS, all the while focus is off
            // the hero).
            TimelineView(
                HeroPagerTimelineSchedule(isPaused: pausedHeroRotationProgress != nil || isRotationSuspended)
            ) { timeline in
                pagerContent(currentIndex: currentIndex, date: timeline.date)
            }
        } else {
            pagerContent(currentIndex: currentIndex, date: nil)
        }
        #endif
    }

    #if os(macOS)
    /// Plain page dots, the current one white (macOS page controls, not iOS's
    /// progress pills). Past `pagerMaxVisibleItems` they slide in the same
    /// window as iPad, edge dots shrunk, so a long list stays a short row.
    private func macPagerDots(currentIndex: Int) -> some View {
        let window = HomeHeroPagerWindow(
            count: items.count,
            currentIndex: currentIndex,
            maxVisible: layout.pagerMaxVisibleItems
        )

        return HStack(spacing: 2) {
            ForEach(Array(window.range), id: \.self) { index in
                Button {
                    selectHero(at: index)
                } label: {
                    Circle()
                        .fill(Color.white.opacity(index == currentIndex ? 0.95 : 0.4))
                        .frame(width: 7, height: 7)
                        .scaleEffect(window.scale(for: index))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(MacHeroPagerPillHover(title: viewModel.displayTitle(for: items[index])))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .animation(.easeOut(duration: 0.2), value: currentIndex)
        .animation(.snappy(duration: 0.3), value: window.range)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Continue Watching"))
        .accessibilityValue(
            Text("\(viewModel.displayTitle(for: items[currentIndex])), \(currentIndex + 1) of \(items.count)")
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                selectHero(at: (currentIndex + 1) % items.count)
            case .decrement:
                selectHero(at: (currentIndex - 1 + items.count) % items.count)
            @unknown default:
                break
            }
        }
    }
    #endif

    @ViewBuilder
    private func pagerContent(currentIndex: Int, date: Date?) -> some View {
        let window = HomeHeroPagerWindow(
            count: items.count,
            currentIndex: currentIndex,
            maxVisible: layout.pagerMaxVisibleItems
        )

        let pills = HStack(spacing: 8) {
            ForEach(Array(window.range), id: \.self) { index in
                #if os(tvOS)
                HomeHeroPagerPill(
                    isActive: index == currentIndex,
                    progress: pagerProgress(for: index, currentIndex: currentIndex, date: date)
                )
                .scaleEffect(window.scale(for: index))
                .accessibilityHidden(true)
                #else
                Button {
                    selectHero(at: index)
                } label: {
                    HomeHeroPagerPill(
                        isActive: index == currentIndex,
                        progress: pagerProgress(for: index, currentIndex: currentIndex, date: date)
                    )
                    .scaleEffect(window.scale(for: index))
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .modifier(MacHeroPagerPillHover(title: viewModel.displayTitle(for: items[index])))
                #endif
                .transition(.scale.combined(with: .opacity))
                #endif
            }
        }
        .animation(.snappy(duration: 0.3), value: window.range)

        #if os(tvOS)
        pills
        #else
        // One adjustable element, like UIPageControl, instead of a button per
        // item that the window may be hiding.
        pills
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Continue Watching"))
            .accessibilityValue(
                Text("\(viewModel.displayTitle(for: items[currentIndex])), \(currentIndex + 1) of \(items.count)")
            )
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    selectHero(at: (currentIndex + 1) % items.count)
                case .decrement:
                    selectHero(at: (currentIndex - 1 + items.count) % items.count)
                @unknown default:
                    break
                }
            }
        #endif
    }

    private func pagerProgress(for index: Int, currentIndex: Int, date: Date?) -> Double {
        guard index == currentIndex else { return 0 }
        guard autoRotates, let date else { return 1 }
        return heroRotationProgress(at: date)
    }

    private func rotateHeroIfNeeded() async {
        #if DEBUG
        // Screenshot mode holds the first slide so captures are deterministic,
        // unless a capture asks for rotation (`heroRotationSeconds`).
        if ScreenshotMode.isActive, ScreenshotMode.heroRotationSeconds == nil { return }
        #endif
        guard autoRotates,
              heroItemIDs.count > 1,
              !accessibilityReduceMotion,
              scenePhase == .active,
              !isHeroRotationPaused,
              !isRotationSuspended else {
            return
        }

        do {
            try await Task.sleep(nanoseconds: remainingHeroRotationNanoseconds(at: Date()))
        } catch {
            return
        }

        guard !Task.isCancelled else { return }

        await MainActor.run {
            guard autoRotates,
                  heroItemIDs.count > 1,
                  !isHeroRotationPaused,
                  !isRotationSuspended else { return }

            #if os(tvOS)
            // One page on from the page the strip rests on (the focused
            // one), read from the strip itself: this task's copy of the
            // view's properties is from when the interval started.
            let count = items.count
            let index = tvStrip.item(atSlot: tvStrip.restingSlot, count: count) ?? resolvedHeroIndex
            // With more than two pages the next one is already to the right.
            // With two, the other page may be on the left: bring it round.
            _ = withoutAnimation {
                tvStrip.bringNeighbour(
                    ofSlot: tvStrip.slot(ofItem: index, count: count),
                    direction: 1,
                    count: count
                )
            }
            focusTVPage((index + 1) % count)
            #else
            moveHero(
                to: (currentHeroIndex + 1) % heroItemIDs.count,
                direction: .forward,
                duration: 0.42
            )
            #endif
            restartHeroRotation()
        }
    }

    private func selectHero(at index: Int) {
        guard index != currentHeroIndex else {
            restartHeroRotation()
            return
        }

        restartHeroRotation()
        moveHero(
            to: index,
            direction: resolvedHeroTransitionDirection(
                from: currentHeroIndex,
                to: index,
                itemCount: heroItemIDs.count
            ),
            duration: heroPressTransitionDuration
        )
    }

    private func restartHeroRotation() {
        guard autoRotates else { return }
        // Suspended, a fresh interval waits at the start until focus is back.
        isHeroRotationPaused = isRotationSuspended
        pausedHeroRotationProgress = isRotationSuspended ? 0 : nil
        heroRotationStartedAt = Date()
        heroRotationRevision += 1
    }

    private func pauseHeroRotation() {
        pauseHeroRotation(at: Date())
    }

    /// Pauses with the progress the rotation had at `date`.
    private func pauseHeroRotation(at date: Date) {
        guard autoRotates, !isHeroRotationPaused else { return }
        isHeroRotationPaused = true
        pausedHeroRotationProgress = heroRotationProgress(at: date)
        heroRotationRevision += 1
    }

    #if !os(tvOS)
    private func handleHeroDragChanged(_ value: DragGesture.Value) {
        handleHeroHorizontalNavigationChanged(
            horizontalOffset: value.translation.width,
            verticalOffset: value.translation.height
        )
    }

    private func handleHeroDragEnded(_ value: DragGesture.Value, heroWidth: CGFloat) {
        handleHeroHorizontalNavigationEnded(
            horizontalOffset: value.translation.width,
            verticalOffset: value.translation.height,
            predictedHorizontalOffset: value.predictedEndTranslation.width,
            heroWidth: heroWidth
        )
    }

    private func handleHeroHorizontalNavigationChanged(
        horizontalOffset: CGFloat,
        verticalOffset: CGFloat = 0
    ) {
        guard supportsDragNavigation,
              heroItemIDs.count > 1,
              transitioningHeroIndex == nil,
              !isHeroDragSettling else {
            return
        }

        guard abs(horizontalOffset) > abs(verticalOffset),
              abs(horizontalOffset) > 8 else {
            return
        }

        if !isHeroDragging {
            pauseHeroRotation()
            isHeroDragging = true
        }

        heroDragTargetIndex = adjacentHeroIndex(forDragOffset: horizontalOffset)
        heroDragOffset = resolvedHeroDragOffset(for: horizontalOffset)
    }

    private func handleHeroIndirectScrollChanged(horizontalOffset: CGFloat) {
        handleHeroHorizontalNavigationChanged(horizontalOffset: horizontalOffset)
    }

    #if os(iOS)
    /// Trackpad or scroll-wheel paging; see `HeroIndirectScrollGesture`.
    private func heroIndirectScrollGesture<Kind: HeroScrollKind>(
        _ kind: Kind.Type,
        heroWidth: CGFloat
    ) -> HeroIndirectScrollGesture<Kind> {
        HeroIndirectScrollGesture<Kind>(
            isEnabled: supportsDragNavigation && heroItemIDs.count > 1,
            onChanged: { horizontalOffset in
                handleHeroIndirectScrollChanged(horizontalOffset: horizontalOffset)
            },
            onEnded: { horizontalOffset, predictedHorizontalOffset in
                handleHeroIndirectScrollEnded(
                    horizontalOffset: horizontalOffset,
                    predictedHorizontalOffset: predictedHorizontalOffset,
                    heroWidth: heroWidth,
                    isDiscrete: Kind.scrollTypes == .discrete
                )
            }
        )
    }
    #endif

    private func handleHeroIndirectScrollEnded(
        horizontalOffset: CGFloat,
        predictedHorizontalOffset: CGFloat,
        heroWidth: CGFloat,
        isDiscrete: Bool = false
    ) {
        // Any horizontal wheel burst turns the page, even a single notch that
        // moved less than the drag's 8 pt start. A trackpad swipe has to
        // travel (or fling) a bit further.
        if isDiscrete, !isHeroDragActive {
            guard transitioningHeroIndex == nil,
                  !isHeroDragSettling,
                  abs(horizontalOffset) >= 1,
                  let targetIndex = adjacentHeroIndex(forDragOffset: horizontalOffset) else {
                return
            }
            selectHero(at: targetIndex)
            return
        }

        let commitThreshold = isDiscrete ? 1 : max(min(heroWidth * 0.08, 96), 32)

        handleHeroHorizontalNavigationEnded(
            horizontalOffset: horizontalOffset,
            predictedHorizontalOffset: predictedHorizontalOffset,
            heroWidth: heroWidth,
            commitThreshold: commitThreshold
        )
    }

    private func handleHeroHorizontalNavigationEnded(
        horizontalOffset: CGFloat,
        verticalOffset: CGFloat = 0,
        predictedHorizontalOffset: CGFloat,
        heroWidth: CGFloat,
        commitThreshold: CGFloat? = nil
    ) {
        guard supportsDragNavigation, isHeroDragActive else { return }

        let horizontalDrag = abs(horizontalOffset) > abs(verticalOffset)
        let projectedOffset = resolvedHeroDragOffset(for: predictedHorizontalOffset)
        let commitThreshold = commitThreshold ?? max(heroWidth * 0.18, 56)
        let targetIndex = heroDragTargetIndex

        if horizontalDrag,
           let targetIndex,
           abs(projectedOffset) >= commitThreshold {
            completeHeroDragTransition(to: targetIndex, heroWidth: heroWidth)
        } else {
            cancelHeroDragTransition()
        }
    }
    #endif

    #if os(tvOS)
    private func handleHeroMoveCommand(_ direction: MoveCommandDirection) {
        switch direction {
        case .down:
            onMoveDown?()
        case .left, .right:
            // Moving to the neighbouring page's play button is the focus
            // engine's (`tvPages`), the wrap included: the page strip always
            // has a page on either side of the focused one.
            //
            // This fires when the press is released, usually after the
            // engine has moved focus for it, and for a held click (measured:
            // 180 ms) the slide is past half way by then. The old wrap here
            // ("an end page at rest on screen") read that as a second move
            // and jumped from the second-last page straight to the first.
            // `noteMoveCommand` pairs it with the engine's move instead.
            restartHeroRotation()
            let step = direction == .right ? 1 : -1
            guard !tvStrip.noteMoveCommand(step),
                  items.count > 1,
                  let focusedItemKey,
                  let focusedIndex = heroItemIDs.firstIndex(of: focusedItemKey) else { return }
            let count = items.count
            let slot = tvStrip.slot(ofItem: focusedIndex, count: count)
            // A page on that side: the engine's move.
            guard tvStrip.item(atSlot: slot + step, count: count) == nil else { return }
            // Nothing there (two pages, or presses quicker than the strip
            // could follow): bring the next page round and move there. If
            // that page is still on screen, sliding out, the step waits for
            // the slide to end (`settleTVPages`).
            if withoutAnimation({ tvStrip.bringNeighbour(ofSlot: slot, direction: step, count: count) }) {
                focusTVPage((focusedIndex + step + count) % count)
            } else {
                tvStrip.queuedSteps += step
            }
        case .up:
            // The focus engine's: the tab bar.
            break
        @unknown default:
            break
        }
    }
    #endif

    private func showPreviousHero() {
        guard heroItemIDs.count > 1 else { return }

        let heroCount = heroItemIDs.count
        restartHeroRotation()
        moveHero(
            to: (currentHeroIndex - 1 + heroCount) % heroCount,
            direction: .backward,
            duration: heroPressTransitionDuration
        )
    }

    private func showNextHero() {
        guard heroItemIDs.count > 1 else { return }

        let heroCount = heroItemIDs.count
        restartHeroRotation()
        moveHero(
            to: (currentHeroIndex + 1) % heroCount,
            direction: .forward,
            duration: heroPressTransitionDuration
        )
    }

    private func heroRotationProgress(at date: Date) -> Double {
        if let pausedHeroRotationProgress {
            return max(0, min(pausedHeroRotationProgress, 1))
        }

        let elapsed = date.timeIntervalSince(heroRotationStartedAt)
        guard heroRotationDuration > 0 else { return 0 }
        return max(0, min(elapsed / heroRotationDuration, 1))
    }

    private func remainingHeroRotationNanoseconds(at date: Date) -> UInt64 {
        let progress = heroRotationProgress(at: date)
        let remaining = max(0, 1 - progress) * heroRotationDuration
        return UInt64((remaining * 1_000_000_000).rounded())
    }

    private func resetHeroSlideState() {
        heroSlideRevision += 1
        pendingHeroTransition = nil
        transitioningHeroIndex = nil
        heroSlideProgress = 1
    }

    private func resetHeroDragState() {
        heroDragRevision += 1
        heroDragOffset = 0
        heroDragTargetIndex = nil
        isHeroDragging = false
    }

    /// Back to the first page, or to `index`.
    private func resetHeroSelection(toIndex index: Int? = nil, restartRotation: Bool = true) {
        resetHeroSlideState()
        resetHeroDragState()
        currentHeroIndex = index ?? Self.initialHeroIndex
        #if os(tvOS)
        // That page on the strip's middle slot, its neighbours either side,
        // in the same transaction as the scroll.
        withoutAnimation {
            tvStrip.reset(firstItem: min(index ?? Self.initialHeroIndex, max(items.count - 1, 0)))
            tvPagePosition.scrollTo(x: CGFloat(tvStrip.restingSlot) * pixelAlignedLength(containerSize.width))
        }
        #endif

        if restartRotation {
            restartHeroRotation()
        }
    }

    private func heroImagePrefetchSeed(
        backdropWidth: Int,
        backdropHeight: Int,
        logoWidth: Int,
        logoHeight: Int
    ) -> String {
        [
            items.map { "\($0.id.storageKey):\($0.clearLogo ?? "")" }.joined(separator: "|"),
            "\(backdropWidth)x\(backdropHeight)",
            "\(logoWidth)x\(logoHeight)",
            // Off tvOS the decoded backdrops follow the page on screen.
            heroBackdropWindowAnchor.map(String.init) ?? ""
        ].joined(separator: "::")
    }

    /// How many pages either side of the page on screen keep a decoded
    /// backdrop. The tvOS hero holds at most `heroItemLimit` full-screen
    /// pages and pages through all of them, so all of them. iOS and the Mac
    /// keep an unbounded list of banner-sized backdrops: a window that moves
    /// with the hero, three pages ahead of any one-page step or rotation.
    /// Pages outside it keep their backdrop loaded but not decoded.
    private var heroBackdropPrepareRadius: Int {
        #if os(tvOS)
        Int.max
        #else
        3
        #endif
    }

    /// The page the decoded-backdrop window is centred on, nil while the
    /// window holds every page anyway.
    private var heroBackdropWindowAnchor: Int? {
        let radius = heroBackdropPrepareRadius
        guard radius != .max, items.count > radius * 2 + 1 else { return nil }
        return resolvedHeroIndex
    }

    /// A page slide is running. A commit then re-renders every page in the
    /// middle of it, so the pages further away wait for it to end.
    private var isHeroPageMoving: Bool {
        #if os(tvOS)
        tvStrip.visibleSlots.low != tvStrip.visibleSlots.high
        #else
        transitioningHeroIndex != nil || isHeroDragActive
        #endif
    }

    /// Loads every page's backdrop and title logo once Home has its items, at
    /// the size the hero draws them, nearest pages first: the page on screen,
    /// then the next and the previous one, and on round the loop.
    ///
    /// Each image is decoded here, off the main thread. An image left lazy
    /// decodes on the main thread in the commit that first shows it, which
    /// stalled the first pass through the hero's pages (on Apple TV most of
    /// all); once every page had been shown, it no longer did. The images
    /// reach the hero in a few batches, not one by one: every arrival
    /// renders all of the hero's pages again. A backdrop that fails to load
    /// is tried again a little later.
    private func preloadHeroImages(
        backdropWidth: Int,
        backdropHeight: Int,
        logoWidth: Int,
        logoHeight: Int
    ) async {
        let count = items.count
        let validKeys = Set(items.map(\.id.storageKey))
        let startIndex = resolvedHeroIndex
        let radius = heroBackdropPrepareRadius

        var requests: [HeroImageRequest] = []
        var windowBackdropKeys: Set<String> = []
        var requestedLogoKeys: Set<String> = []
        for distance in 0..<count {
            // 0, +1, −1, +2, −2, … from the page on screen.
            let ring = (distance + 1) / 2
            let step = ring * (distance.isMultiple(of: 2) ? -1 : 1)
            let item = items[(startIndex + step + count) % count]
            let key = item.id.storageKey
            let isNear = ring <= 1
            if let url = viewModel.heroBackgroundURL(for: item, width: backdropWidth, height: backdropHeight) {
                let inWindow = ring <= radius
                let loaded = preloadedHeroBackdropImages[key]
                if inWindow { windowBackdropKeys.insert(key) }
                if loaded?.url != url || (inWindow && loaded?.isDecoded == false) {
                    requests.append(HeroImageRequest(itemID: key, kind: .backdrop, url: url, isNear: isNear, decodes: inWindow))
                }
            }
            if let url = viewModel.heroTitleLogoURL(for: item, width: logoWidth, height: logoHeight) {
                requestedLogoKeys.insert(key)
                if preloadedHeroTitleImages[key]?.url != url {
                    requests.append(HeroImageRequest(itemID: key, kind: .titleLogo, url: url, isNear: isNear, decodes: true))
                }
            }
        }

        // Items that left the hero, logos it no longer asks for; pages that
        // left the window go back to their undecoded image.
        var backdrops = preloadedHeroBackdropImages.filter { validKeys.contains($0.key) }
        for (key, image) in backdrops where image.isDecoded && !windowBackdropKeys.contains(key) {
            backdrops[key] = image.undecoded
        }
        if backdrops.keys != preloadedHeroBackdropImages.keys
            || backdrops.contains(where: { $0.value.isDecoded != preloadedHeroBackdropImages[$0.key]?.isDecoded }) {
            preloadedHeroBackdropImages = backdrops
        }
        let logos = preloadedHeroTitleImages.filter { requestedLogoKeys.contains($0.key) }
        if logos.count != preloadedHeroTitleImages.count {
            preloadedHeroTitleImages = logos
        }
        let failedLogos = failedHeroTitleImageKeys.intersection(requestedLogoKeys)
        if failedLogos != failedHeroTitleImageKeys {
            failedHeroTitleImageKeys = failedLogos
        }

        var attempt = 0
        while !requests.isEmpty, !Task.isCancelled {
            let failed = await loadHeroImages(requests, validKeys: validKeys)
            attempt += 1
            // Only backdrops: a logo that fails has the text title instead.
            requests = failed.filter { $0.kind == .backdrop }
            guard !requests.isEmpty, attempt < Self.heroBackdropLoadAttempts else { return }
            try? await Task.sleep(for: .seconds(3 * attempt))
        }
    }

    /// Loads and decodes `requests`, a few at a time, and hands the results
    /// to the hero in batches. Returns the requests that failed.
    private func loadHeroImages(_ requests: [HeroImageRequest], validKeys: Set<String>) async -> [HeroImageRequest] {
        await withTaskGroup(of: HeroImageLoad.self) { group in
            // A few at a time, so the nearest pages are not queued behind
            // every other page's request.
            var nextRequest = 0
            func addRequest(to group: inout TaskGroup<HeroImageLoad>) {
                guard nextRequest < requests.count else { return }
                let request = requests[nextRequest]
                nextRequest += 1
                group.addTask {
                    await HeroImageLoad.load(request, using: media)
                }
            }
            for _ in 0..<Self.heroImagePrefetchConcurrency {
                addRequest(to: &group)
            }

            var failed: [HeroImageRequest] = []
            var batch: [HeroImageLoad] = []
            var lastCommit = ContinuousClock.now
            for await load in group {
                addRequest(to: &group)
                if load.image == nil { failed.append(load.request) }
                batch.append(load)
                // The nearest pages at once (one of them may be sliding in),
                // the rest at most twice a second and not mid-slide.
                if load.request.isNear
                    || (ContinuousClock.now - lastCommit >= .milliseconds(500) && !isHeroPageMoving) {
                    commitHeroImages(batch, validKeys: validKeys)
                    batch.removeAll()
                    lastCommit = .now
                }
            }
            while !batch.isEmpty, isHeroPageMoving, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            commitHeroImages(batch, validKeys: validKeys)
            return failed
        }
    }

    /// One state change for a whole batch, so the hero renders once for it.
    private func commitHeroImages(_ loads: [HeroImageLoad], validKeys: Set<String>) {
        guard !loads.isEmpty, !Task.isCancelled else { return }
        var backdrops = preloadedHeroBackdropImages
        var logos = preloadedHeroTitleImages
        var failedLogos = failedHeroTitleImageKeys
        for load in loads where validKeys.contains(load.request.itemID) {
            let key = load.request.itemID
            switch load.request.kind {
            case .backdrop:
                if let image = load.image, let raw = load.raw {
                    backdrops[key] = HeroPreparedImage(image: image, raw: raw, url: load.request.url, isDecoded: load.request.decodes)
                }
            case .titleLogo:
                if let image = load.image, let raw = load.raw {
                    logos[key] = HeroPreparedImage(image: image, raw: raw, url: load.request.url, isDecoded: true)
                    failedLogos.remove(key)
                } else {
                    failedLogos.insert(key)
                }
            }
        }
        preloadedHeroBackdropImages = backdrops
        preloadedHeroTitleImages = logos
        if failedLogos != failedHeroTitleImageKeys {
            failedHeroTitleImageKeys = failedLogos
        }
    }

    private static let heroBackdropLoadAttempts = 3
    private static let heroImagePrefetchConcurrency = 4

    @ViewBuilder
    private func heroBackdrop(
        for item: MediaItem,
        width: Int,
        height: Int,
        heroHeight: CGFloat
    ) -> some View {
        let imageAlignment = heroBackdropImageAlignment

        if let image = preloadedHeroBackdropImages[item.id.storageKey]?.image {
            GeometryReader { geometry in
                ZStack {
                    Color.duskSurface

                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: imageAlignment)
                        .frame(
                            width: geometry.size.width,
                            height: geometry.size.height,
                            alignment: imageAlignment
                        )
                        .clipped()
                }
                .frame(
                    width: geometry.size.width,
                    height: geometry.size.height,
                    alignment: imageAlignment
                )
                .clipped()
            }
            .frame(height: heroHeight)
            .frame(maxWidth: .infinity)
        } else {
            #if os(tvOS)
            // Every page is in the hierarchy at once (`tvPages`), so a page
            // loading its own backdrop here got it undecoded and decoded it
            // on the main thread, page after page, while Home was being
            // paged. The decoded preload arrives for it instead.
            Color.duskSurface
                .frame(height: heroHeight)
                .frame(maxWidth: .infinity)
            #else
            DetailHeroBackdrop(
                imageURL: viewModel.heroBackgroundURL(
                    for: item,
                    width: width,
                    height: height
                ),
                height: heroHeight,
                imageAlignment: imageAlignment
            )
            #endif
        }
    }

    private var heroBackdropImageAlignment: Alignment {
        layout.backdropImageAlignment
    }

    private func moveHero(to index: Int, direction: HeroTransitionDirection, duration: TimeInterval) {
        guard items.indices.contains(index), index != currentHeroIndex else { return }

        if transitioningHeroIndex != nil {
            #if os(tvOS)
            // A remote press never waits for the slide in flight: land it where
            // it is headed and start the new one now. Queueing made quick
            // presses sit behind the whole previous slide (and dropped every
            // press past the first queued one). With the front-loaded curve the
            // in-flight slide is nearly settled by the time a second press can
            // land, so finishing it in place is a small, fast jump.
            resetHeroSlideState()
            #else
            pendingHeroTransition = PendingHeroTransition(
                index: index,
                direction: direction,
                duration: duration
            )
            return
            #endif
        }

        resetHeroDragState()

        let previousIndex = currentHeroIndex
        let slideRevision = heroSlideRevision + 1

        heroSlideRevision = slideRevision
        heroTransitionDirection = direction
        transitioningHeroIndex = previousIndex
        currentHeroIndex = index
        heroSlideProgress = 0

        Task { @MainActor in
            // Give SwiftUI a transaction to mount the incoming slide at its
            // off-screen offset before animating it. Without this boundary tvOS
            // can coalesce progress 0 and 1, making the artwork appear to pop in
            // from behind the outgoing slide.
            await Task.yield()
            guard heroSlideRevision == slideRevision else { return }

            withAnimation(heroSlideAnimation(duration: duration)) {
                heroSlideProgress = 1
            }

            try? await Task.sleep(
                nanoseconds: UInt64((duration * 1_000_000_000).rounded())
            )

            guard heroSlideRevision == slideRevision else { return }
            let pendingTransition = pendingHeroTransition
            pendingHeroTransition = nil
            transitioningHeroIndex = nil
            heroSlideProgress = 1

            if let pendingTransition {
                moveHero(
                    to: pendingTransition.index,
                    direction: pendingTransition.direction,
                    duration: pendingTransition.duration
                )
            }
        }
    }

    private func heroSlideAnimation(duration: TimeInterval) -> Animation {
        #if os(tvOS)
        // Front-loaded ease-out: the slide is already moving fast on the first
        // frame after the press and spends its time settling. `easeInOut`
        // barely moves for its first ~100ms, which made clicks feel ignored.
        .timingCurve(0.16, 0.84, 0.3, 1, duration: duration)
        #else
        .easeInOut(duration: duration)
        #endif
    }

    private func heroSlideOffset(for role: HeroSlideRole, width: CGFloat) -> CGFloat {
        guard transitioningHeroIndex != nil else { return 0 }

        switch (heroTransitionDirection, role) {
        case (.forward, .outgoing):
            return -width * heroSlideProgress
        case (.forward, .incoming):
            return width * (1 - heroSlideProgress)
        case (.backward, .outgoing):
            return width * heroSlideProgress
        case (.backward, .incoming):
            return -width * (1 - heroSlideProgress)
        }
    }

    private func foregroundHeroOffset(width: CGFloat) -> CGFloat {
        if isHeroDragActive {
            return heroDragOffset
        }

        return heroSlideOffset(for: .incoming, width: width)
    }

    private func backgroundHeroOffset(width: CGFloat) -> CGFloat {
        if isHeroDragActive {
            guard let heroDragTargetIndex,
                  items.indices.contains(heroDragTargetIndex) else {
                return 0
            }

            if heroDragOffset < 0 {
                return width + heroDragOffset
            } else {
                return -width + heroDragOffset
            }
        }

        return heroSlideOffset(for: .outgoing, width: width)
    }

    private func adjacentHeroIndex(forDragOffset offset: CGFloat) -> Int? {
        guard heroItemIDs.count > 1 else { return nil }

        let heroCount = heroItemIDs.count

        if offset < 0 {
            return (currentHeroIndex + 1) % heroCount
        }

        if offset > 0 {
            return (currentHeroIndex - 1 + heroCount) % heroCount
        }

        return nil
    }

    private func resolvedHeroDragOffset(for rawOffset: CGFloat) -> CGFloat {
        guard rawOffset != 0 else { return 0 }

        guard adjacentHeroIndex(forDragOffset: rawOffset) != nil else {
            return rawOffset * 0.18
        }

        return rawOffset
    }

    private func completeHeroDragTransition(to index: Int, heroWidth: CGFloat) {
        guard heroWidth > 0 else {
            currentHeroIndex = index
            resetHeroDragState()
            restartHeroRotation()
            return
        }

        let dragRevision = heroDragRevision + 1
        let finalOffset = heroDragOffset < 0 ? -heroWidth : heroWidth
        let settleDuration = 0.24

        heroDragRevision = dragRevision
        isHeroDragging = false

        withAnimation(.easeOut(duration: settleDuration)) {
            heroDragOffset = finalOffset
        }

        Task {
            try? await Task.sleep(nanoseconds: UInt64((settleDuration * 1_000_000_000).rounded()))

            await MainActor.run {
                guard heroDragRevision == dragRevision else { return }
                currentHeroIndex = index
                resetHeroDragState()
                restartHeroRotation()
            }
        }
    }

    private func cancelHeroDragTransition() {
        let dragRevision = heroDragRevision + 1
        let settleDuration = 0.24

        heroDragRevision = dragRevision
        isHeroDragging = false

        withAnimation(.easeOut(duration: settleDuration)) {
            heroDragOffset = 0
        }

        Task {
            try? await Task.sleep(nanoseconds: UInt64((settleDuration * 1_000_000_000).rounded()))

            await MainActor.run {
                guard heroDragRevision == dragRevision else { return }
                resetHeroDragState()
                restartHeroRotation()
            }
        }
    }

    private func resolvedHeroTransitionDirection(
        from currentIndex: Int,
        to nextIndex: Int,
        itemCount: Int
    ) -> HeroTransitionDirection {
        guard itemCount > 1, currentIndex != nextIndex else { return .forward }

        let forwardDistance = nextIndex >= currentIndex
            ? nextIndex - currentIndex
            : itemCount - currentIndex + nextIndex
        let backwardDistance = currentIndex >= nextIndex
            ? currentIndex - nextIndex
            : currentIndex + itemCount - nextIndex

        return forwardDistance <= backwardDistance ? .forward : .backward
    }
}

/// One image the hero preloads (`preloadHeroImages`).
private struct HeroImageRequest: Sendable {
    enum Kind: Sendable {
        case backdrop
        case titleLogo
    }

    let itemID: String
    let kind: Kind
    let url: URL
    /// The page on screen or one of its neighbours.
    let isNear: Bool
    /// Decode it here (see `heroBackdropPrepareRadius`).
    let decodes: Bool
}

/// One image's answer in the hero preload task group; nil means it failed. A
/// named type built in one place on purpose: see `Result.capturing`.
private struct HeroImageLoad: Sendable {
    let request: HeroImageRequest
    let image: PlatformImage?
    /// As loaded, before decoding.
    var raw: PlatformImage? = nil

    /// The group child's whole body: no `catch` in the child. Off the main
    /// actor, so the decode is too.
    static func load(_ request: HeroImageRequest, using media: MediaService) async -> HeroImageLoad {
        guard let image = try? await DuskImageLoader.shared.image(for: request.url, using: media) else {
            return HeroImageLoad(request: request, image: nil)
        }
        return HeroImageLoad(
            request: request,
            image: request.decodes ? await decoded(image) : image,
            raw: image
        )
    }

    /// The image with its bitmap decoded, so the first frame that shows it
    /// does not decode it on the main thread.
    private static func decoded(_ image: PlatformImage) async -> PlatformImage {
        #if canImport(UIKit)
        return await image.byPreparingForDisplay() ?? image
        #else
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                  data: nil,
                  width: cgImage.width,
                  height: cgImage.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return image }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        guard let decoded = context.makeImage() else { return image }
        return NSImage(cgImage: decoded, size: image.size)
        #endif
    }
}

/// A preloaded hero image and the URL it came from, so a later pass only
/// loads what changed.
private struct HeroPreparedImage {
    let image: PlatformImage
    /// The image as loaded, kept to go back to when it leaves the decode
    /// window (`heroBackdropPrepareRadius`).
    let raw: PlatformImage
    let url: URL
    let isDecoded: Bool

    var undecoded: HeroPreparedImage {
        HeroPreparedImage(image: raw, raw: raw, url: url, isDecoded: false)
    }
}

private enum HeroTransitionDirection {
    case forward
    case backward
}

private struct PendingHeroTransition {
    let index: Int
    let direction: HeroTransitionDirection
    let duration: TimeInterval
}

#if os(tvOS)
/// Where the tvOS hero's pages sit on its looping page strip (`tvPages`).
///
/// The strip is a row of `slotCount` page-wide slots. The pages fill a run
/// of `count` neighbouring slots in their cyclic order (…, last, first,
/// second, …), which starts at `blockStart` with the page `blockItem`.
/// Shifting the run by one slot moves only the page at one end to the other
/// end, so a shift that keeps the page on screen in the middle of the run
/// moves a page nobody can see.
///
/// Only `shift` and `firstItem` are observed, and only by
/// `HeroTVPageStripContent`, which lays the pages out: a shift re-places the
/// pages without rendering the hero again.
@MainActor
@Observable
final class HeroTVPageStrip {
    /// Odd, so the middle slot is where `defaultScrollAnchor(.center)` opens.
    /// Two hundred steps either way before a recentre (`recentringDelta`).
    nonisolated static let slotCount = 401
    nonisolated static let centerSlot = slotCount / 2

    /// Run shifts since the last reset; positive is towards the right.
    private(set) var shift = 0
    /// The page on the middle slot after a reset.
    private(set) var firstItem: Int

    /// The slot the page scroll rests on or is sliding to.
    @ObservationIgnored var restingSlot = centerSlot
    /// The slots on screen, from the scroll geometry.
    @ObservationIgnored var visibleSlots = HeroTVVisibleSlots(slot: centerSlot)
    /// The page the hero itself is moving focus to (`focusTVPage`).
    @ObservationIgnored var programmaticFocusItem: Int?
    /// The halves of a left/right press seen so far (`noteFocusMove`).
    @ObservationIgnored private var pendingEngineMove: (step: Int, at: Date)?
    @ObservationIgnored private var pendingMoveCommand: (step: Int, at: Date)?
    /// Presses that found no page to move to while the page they needed
    /// was still on screen; positive is towards the right.
    @ObservationIgnored var queuedSteps = 0
    @ObservationIgnored private var lastFocusedItem: Int?
    @ObservationIgnored private var focusLeftAt: Date?

    init(firstItem: Int) {
        self.firstItem = firstItem
    }

    func reset(firstItem: Int) {
        self.firstItem = firstItem
        shift = 0
        restingSlot = Self.centerSlot
        visibleSlots = HeroTVVisibleSlots(slot: Self.centerSlot)
        programmaticFocusItem = nil
        pendingEngineMove = nil
        pendingMoveCommand = nil
        lastFocusedItem = nil
        focusLeftAt = nil
        queuedSteps = 0
    }

    /// The run's first slot. `firstItem` sits on the middle slot with the
    /// spare page of an even count on its right.
    func blockStart(count: Int) -> Int {
        Self.centerSlot - (max(count, 1) - 1) / 2 + shift
    }

    /// The page on `blockStart`.
    func blockItem(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return Self.wrapped(firstItem - (count - 1) / 2 + shift, count: count)
    }

    func slot(ofItem item: Int, count: Int) -> Int {
        guard count > 0 else { return Self.centerSlot }
        return blockStart(count: count) + Self.wrapped(item - blockItem(count: count), count: count)
    }

    /// The page on `slot`, nil for an empty slot.
    func item(atSlot slot: Int, count: Int) -> Int? {
        let offset = slot - blockStart(count: count)
        guard count > 0, offset >= 0, offset < count else { return nil }
        return Self.wrapped(blockItem(count: count) + offset, count: count)
    }

    /// Puts a page on `slot + direction` if that slot is empty, by moving the
    /// page at the run's other end over. Not while that page is on screen
    /// (a quick press with a short run), unless `evenIfVisible`. Returns
    /// whether the slot has a page now.
    @discardableResult
    func bringNeighbour(ofSlot slot: Int, direction: Int, count: Int, evenIfVisible: Bool = false) -> Bool {
        guard count > 1 else { return false }
        if item(atSlot: slot + direction, count: count) != nil { return true }
        let start = blockStart(count: count)
        let otherEnd = direction > 0 ? start : start + count - 1
        guard otherEnd != slot, evenIfVisible || !visibleSlots.contains(otherEnd) else { return false }
        shift += direction > 0 ? 1 : -1
        return item(atSlot: slot + direction, count: count) != nil
    }

    /// With three or more pages, a page on both sides of `slot`. With two
    /// there is only ever one neighbour, brought round on demand.
    func ensureNeighbours(ofSlot slot: Int, count: Int, evenIfVisible: Bool = false) {
        guard count > 2 else { return }
        bringNeighbour(ofSlot: slot, direction: 1, count: count, evenIfVisible: evenIfVisible)
        bringNeighbour(ofSlot: slot, direction: -1, count: count, evenIfVisible: evenIfVisible)
    }

    /// A whole number of runs that moves the resting page back near the
    /// middle, once it is close to either end of the strip.
    func recentringDelta(count: Int) -> Int? {
        let margin = max(count, 1) + 2
        guard restingSlot < margin || restingSlot > Self.slotCount - 1 - margin else { return nil }
        let runs = Int((Double(Self.centerSlot - restingSlot) / Double(max(count, 1))).rounded())
        return runs == 0 ? nil : runs * max(count, 1)
    }

    /// Moves every page and the resting slot by `delta` slots. The caller
    /// scrolls by the same amount in the same transaction.
    func recentre(by delta: Int) {
        shift += delta
        restingSlot += delta
    }

    /// Records a focus change on the hero's play buttons. Together with
    /// `noteMoveCommand`, it pairs the two halves of one left/right press:
    /// the focus engine's own move to the neighbouring page (not
    /// `programmaticFocusItem`), and the hero's `onMoveCommand`. The two
    /// arrive in either order (both measured), and whichever comes second
    /// takes the first one's place, so one press is never counted twice.
    func noteFocusMove(from oldItem: Int?, to newItem: Int, count: Int) {
        let now = Date()
        defer {
            lastFocusedItem = newItem
            focusLeftAt = nil
        }
        if programmaticFocusItem == newItem {
            programmaticFocusItem = nil
            pendingEngineMove = nil
            pendingMoveCommand = nil
            return
        }
        // A page change can pass through no focus at all for a moment; focus
        // back from the shelves or the tab bar is no page move.
        let from = oldItem ?? focusLeftAt.flatMap { left in
            now.timeIntervalSince(left) < Self.focusGapTolerance ? lastFocusedItem : nil
        }
        guard let from, from != newItem else { return }
        let step = slot(ofItem: newItem, count: count) - slot(ofItem: from, count: count)
        guard abs(step) == 1 else {
            pendingEngineMove = nil
            return
        }
        if let command = pendingMoveCommand,
           command.step == step,
           now.timeIntervalSince(command.at) < Self.pressPairingWindow {
            // The command for this press came first, saw a page on that
            // side, and left the move to the engine.
            pendingMoveCommand = nil
            return
        }
        pendingEngineMove = (step, now)
    }

    /// Focus left the hero's play buttons.
    func noteFocusLeft() {
        focusLeftAt = Date()
        queuedSteps = 0
    }

    /// The hero's `onMoveCommand` for a left/right press. Returns whether
    /// the focus engine already moved focus for this press.
    func noteMoveCommand(_ step: Int) -> Bool {
        let now = Date()
        if let move = pendingEngineMove,
           move.step == step,
           now.timeIntervalSince(move.at) < Self.pressPairingWindow {
            pendingEngineMove = nil
            return true
        }
        pendingEngineMove = nil
        pendingMoveCommand = (step, now)
        return false
    }

    /// Longer than one press takes from the engine's move to the command
    /// (a held click, measured: 180 ms), shorter than two presses apart.
    nonisolated static let pressPairingWindow: TimeInterval = 0.5
    nonisolated static let focusGapTolerance: TimeInterval = 0.25

    nonisolated static func wrapped(_ value: Int, count: Int) -> Int {
        ((value % count) + count) % count
    }
}

/// The page slots a horizontal offset shows: one at rest, two mid-slide.
struct HeroTVVisibleSlots: Equatable {
    var low: Int
    var high: Int
    var nearest: Int

    init(slot: Int) {
        low = slot
        high = slot
        nearest = slot
    }

    init(offset: CGFloat, pageWidth: CGFloat) {
        let position = pageWidth > 0 && offset.isFinite ? offset / pageWidth : 0
        low = Int((position + 0.001).rounded(.down))
        high = Int((position - 0.001).rounded(.up))
        nearest = Int(position.rounded())
    }

    func contains(_ slot: Int) -> Bool {
        (low...max(low, high)).contains(slot)
    }
}

/// Lays the hero's pages out on their strip slots. Its own view, so a run
/// shift re-lays the pages out without the hero's body running again.
private struct HeroTVPageStripContent<Content: View>: View {
    let strip: HeroTVPageStrip
    let count: Int
    let pageWidth: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        HeroTVPageStripLayout(
            blockStart: strip.blockStart(count: count),
            blockItem: strip.blockItem(count: count),
            pageWidth: pageWidth
        ) {
            content
        }
    }
}

/// Places subview `i` (page `i`) on its slot: the run starts at
/// `blockStart` with page `blockItem`, in cyclic order. A real layout, not
/// an offset, so the focus engine sees every play button where it is drawn.
private struct HeroTVPageStripLayout: Layout {
    var blockStart: Int
    var blockItem: Int
    var pageWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: pageWidth * CGFloat(HeroTVPageStrip.slotCount), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let count = subviews.count
        guard count > 0 else { return }
        for (index, subview) in subviews.enumerated() {
            let slot = blockStart + HeroTVPageStrip.wrapped(index - blockItem, count: count)
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(slot) * pageWidth, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: pageWidth, height: bounds.height)
            )
        }
    }
}
#endif

private enum HeroSlideRole {
    case outgoing
    case incoming
}

#if os(iOS)
private protocol HeroScrollKind {
    static var scrollTypes: UIScrollTypeMask { get }
}

/// Trackpad and Magic Mouse swipes.
private enum HeroTrackpadScroll: HeroScrollKind {
    static var scrollTypes: UIScrollTypeMask { .continuous }
}

/// Scroll-wheel notches.
private enum HeroWheelScroll: HeroScrollKind {
    static var scrollTypes: UIScrollTypeMask { .discrete }
}

/// Pages the hero from a two-finger trackpad swipe or a horizontal scroll
/// wheel: on iPad with a trackpad or mouse, and in Dusk on the Mac.
///
/// The recognizer takes scroll events only (no touch types), so finger swipes
/// stay with the hero's `DragGesture`. As a SwiftUI gesture it sits on the
/// hero itself and takes part in SwiftUI's hit testing; a recognizer on a
/// `.background` platform view never got the scroll, because the hero content
/// in front of it was the hit view.
///
/// One swipe moves one page. UIKit ends a trackpad pan when the fingers lift
/// and does not hand the momentum that follows to the recognizer. A short
/// pause after each gesture keeps a trailing burst from turning a second page.
/// The translation follows the system's natural-scrolling setting.
///
/// The trackpad and the wheel each get their own recognizer (`Kind`), because
/// they need different commit distances and UIKit does not say which kind of
/// scroll a pan came from.
private struct HeroIndirectScrollGesture<Kind: HeroScrollKind>: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.allowedScrollTypesMask = Kind.scrollTypes
        recognizer.allowedTouchTypes = []
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)

        switch recognizer.state {
        case .began, .changed:
            onChanged(translation.x)
        case .ended:
            let velocity = recognizer.velocity(in: recognizer.view)
            context.coordinator.gestureDidEnd()
            onEnded(translation.x, translation.x + velocity.x * Coordinator.projectedVelocityDuration)
        case .cancelled, .failed:
            context.coordinator.gestureDidEnd()
            onEnded(translation.x, translation.x)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        static var projectedVelocityDuration: CGFloat { 0.18 }
        /// How long after a swipe a new scroll is taken as its tail.
        private static var restartDelay: TimeInterval { 0.35 }
        private var lastEndedAt: Date?

        func gestureDidEnd() {
            lastEndedAt = Date()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }

            if let lastEndedAt, Date().timeIntervalSince(lastEndedAt) < Self.restartDelay {
                return false
            }

            // Mostly vertical scrolling belongs to the Home scroll view.
            var direction = pan.translation(in: pan.view)
            if direction == .zero {
                direction = pan.velocity(in: pan.view)
            }
            return abs(direction.x) > abs(direction.y)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
#endif

#if os(iOS)
private extension View {
    /// Attaches the hero's long-press menu, when it has one, with its own
    /// preview card.
    @ViewBuilder
    func heroContextMenu<Preview: View>(
        _ actions: (() -> [HomeItemMenuAction])?,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        if let actions {
            contextMenu {
                HomeItemMenuButtons(actions: actions())
            } preview: {
                preview()
            }
        } else {
            self
        }
    }
}
#endif

#if os(iOS)
/// The long-press menu of a hero button, as a `UIContextMenuInteraction` on
/// the view hosting the button rather than SwiftUI's `.contextMenu`.
///
/// SwiftUI's menu makes UIKit snapshot its source for the press highlight and
/// the lift. On the glass button that snapshot is the hero the glass refracts
/// (a ghosted box); on the button's label it is drawn where the label sits
/// unpressed while the glass is in its pressed state, so the title and icon
/// jump mid-press. Here the highlight and dismissal previews are a clear
/// capsule over the button: UIKit never moves, hides or redraws the button,
/// whose glass keeps its own press feedback until the card grows out of it.
private struct HeroButtonContextMenuInteraction: UIViewRepresentable {
    let actions: () -> [HomeItemMenuAction]
    let previewSize: CGSize
    let preview: () -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        context.coordinator.anchor = view
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.actions = actions
        context.coordinator.previewSize = previewSize
        context.coordinator.preview = preview
        context.coordinator.installIfPossible()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.uninstall()
        uiView.coordinator = nil
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.installIfPossible()
        }
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        weak var anchor: UIView?
        var actions: () -> [HomeItemMenuAction] = { [] }
        var previewSize: CGSize = .zero
        var preview: () -> AnyView = { AnyView(EmptyView()) }

        private weak var hostView: UIView?
        private var interaction: UIContextMenuInteraction?

        /// The interaction sits on the scroll view hosting the hero, where
        /// SwiftUI's own context menus live: SwiftUI content is no UIView, so
        /// a touch on the button hit-tests to that scroll view, never to the
        /// anchor (or its platform host) behind the button.
        func installIfPossible() {
            guard let anchor, let window = anchor.window else { return }
            var host: UIView = window
            var ancestor = anchor.superview
            while let view = ancestor {
                if view is UIScrollView {
                    host = view
                    break
                }
                ancestor = view.superview
            }
            guard hostView !== host else { return }
            uninstall()
            let interaction = UIContextMenuInteraction(delegate: self)
            host.addInteraction(interaction)
            hostView = host
            self.interaction = interaction
        }

        func uninstall() {
            if let interaction {
                hostView?.removeInteraction(interaction)
            }
            hostView = nil
            interaction = nil
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let anchor, anchor.window != nil, let hostView = interaction.view else { return nil }
            let point = hostView.convert(location, to: anchor)
            guard capsulePath(in: anchor.bounds).contains(point) else { return nil }

            let actions = actions()
            guard !actions.isEmpty else { return nil }
            let previewSize = previewSize
            let preview = preview

            return UIContextMenuConfiguration(
                identifier: nil,
                previewProvider: {
                    let controller = UIHostingController(rootView: preview())
                    controller.view.backgroundColor = .clear
                    controller.preferredContentSize = previewSize
                    return controller
                },
                actionProvider: { _ in
                    UIMenu(children: actions.map { action in
                        UIAction(title: action.title, image: UIImage(systemName: action.systemImage)) { _ in
                            action.perform()
                        }
                    })
                }
            )
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            clearPreview()
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            dismissalPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            clearPreview()
        }

        /// The button's own shape, transparent and unshadowed: the card grows
        /// out of and shrinks back into the button with nothing drawn over it.
        private func clearPreview() -> UITargetedPreview? {
            guard let anchor, anchor.window != nil else { return nil }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = capsulePath(in: anchor.bounds)
            parameters.shadowPath = UIBezierPath()
            return UITargetedPreview(view: anchor, parameters: parameters)
        }

        private func capsulePath(in rect: CGRect) -> UIBezierPath {
            UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
        }
    }
}
#endif

#if os(iOS) || os(macOS)
/// Opaque down to the last `fadeHeight` points, which ease out to clear, so
/// the hero dissolves into whatever page background is behind it.
private struct MacHomeHeroFadeMask: View {
    let fadeHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.9), location: 0.18),
                    .init(color: .black.opacity(0.55), location: 0.45),
                    .init(color: .black.opacity(0.18), location: 0.75),
                    .init(color: .black.opacity(0), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: fadeHeight)
        }
    }
}
#endif

#if os(iOS)
/// Light mode: the backdrop and its scrim in their dark scheme, so the white
/// title block sits on dark art instead of a light wash, then a short fade
/// below the pager into the light page. Dark mode: unchanged.
private struct HomeHeroLightPageBackdrop: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    /// Under the pager (28 pt up on iPhone, 32 pt on iPad).
    private static let fadeHeight: CGFloat = 24

    func body(content: Content) -> some View {
        if colorScheme == .light {
            content
                .environment(\.colorScheme, .dark)
                .mask { MacHomeHeroFadeMask(fadeHeight: Self.fadeHeight) }
        } else {
            content
        }
    }
}
#endif

#if os(macOS)
/// The hero's hover chevrons on the Mac: a pair of neutral glass circles at
/// the hero's bottom trailing corner, level with the page dots, only while
/// the pointer is over it. Not at the side edges: the title block starts at
/// the same inset as the left one would (it sat on the logo), and higher up
/// they covered faces in the art.
private struct HomeHeroMacPageChevrons: View {
    let isVisible: Bool
    let inset: CGFloat
    /// Lines the buttons' centres up with the page dots.
    let bottomPadding: CGFloat
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            chevron("chevron.left", label: "Previous", action: onPrevious)
            chevron("chevron.right", label: "Next", action: onNext)
        }
        .padding(.trailing, inset)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .environment(\.colorScheme, .dark)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .animation(.easeOut(duration: 0.18), value: isVisible)
    }

    private func chevron(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The Mac hero's scrim. Black, whatever the appearance, so the hero stays a
/// dark context: a light top for the toolbar, the leading side and the bottom
/// darkened under the text. The bottom fade onto the page is a mask
/// (`MacHomeHeroFadeMask`), not a colour.
private struct MacHomeHeroScrim: View {
    /// The leading shade behind the text; left out of the copy that extends
    /// under the sidebar, which would otherwise show as a dark smudge there.
    var includesLeadingShade = true

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.28), location: 0),
                    .init(color: .black.opacity(0.0), location: 0.2),
                    .init(color: .black.opacity(0.08), location: 0.42),
                    .init(color: .black.opacity(0.5), location: 0.72),
                    .init(color: .black.opacity(0.72), location: 0.9),
                    // The same dark bottom in both appearances: the hero is
                    // a dark context down to the fade, which (the mask)
                    // takes it straight to the page.
                    .init(color: .black.opacity(0.78), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if includesLeadingShade {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.62), location: 0),
                        .init(color: .black.opacity(0.36), location: 0.36),
                        .init(color: .black.opacity(0.08), location: 0.66),
                        .init(color: .black.opacity(0), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .allowsHitTesting(false)
    }
}



/// A pager pill under the pointer brightens and grows a little and names
/// its page in a tooltip.
private struct MacHeroPagerPillHover: ViewModifier {
    let title: String
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .scaleEffect(isHovered ? 1.2 : 1)
            .brightness(isHovered ? 0.15 : 0)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
            .help(title)
    }
}
#endif

/// The pager's progress ticks: every 50 ms, or just once while the rotation
/// is paused.
private struct HeroPagerTimelineSchedule: TimelineSchedule {
    let isPaused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if isPaused {
            return AnyIterator([startDate].makeIterator())
        }
        return AnyIterator(
            PeriodicTimelineSchedule(from: startDate, by: 0.05)
                .entries(from: startDate, mode: mode)
                .makeIterator()
        )
    }
}
