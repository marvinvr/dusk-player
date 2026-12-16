import SwiftUI

/// Detail screen for video clips ("Other Videos" / YouTube-style libraries).
/// Modeled on `MovieDetailView` but trimmed for clip metadata: no tagline,
/// ratings, cast, collections, or media-info sections. The hero backdrop is the
/// clip's `art` (falling back to its 16:9 `thumb` frame grab), the metadata line
/// is "channel · upload date · duration", and a 16:9 "More from this channel"
/// carousel replaces the movie extras.
struct VideoDetailView: View {
    @Environment(MediaService.self) private var media
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(UserPreferences.self) private var preferences
    @State private var viewModel: VideoDetailViewModel
    @State private var showSubtitleSearch = false

    private let horizontalPadding: CGFloat = DuskPosterMetrics.detailHorizontalPadding

    /// The list this page was opened from, when playing should continue
    /// through it (Videos libraries and folders, collections).
    private let playThrough: PlaybackListContext?

    init(
        id: MediaItemID,
        media: MediaService,
        downloadManager: DownloadManager? = nil,
        offlinePlaybackSyncManager: OfflinePlaybackSyncManager? = nil,
        playThrough: PlaybackListContext? = nil
    ) {
        self.playThrough = playThrough
        _viewModel = State(initialValue: VideoDetailViewModel(
            id: id,
            media: media,
            downloadManager: downloadManager,
            offlinePlaybackSyncManager: offlinePlaybackSyncManager
        ))
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if viewModel.isLoading && viewModel.details == nil {
                FeatureLoadingView()
            } else if let error = viewModel.error, viewModel.details == nil {
                FeatureErrorView(message: error) {
                    Task { await viewModel.loadDetails() }
                }
            } else if let details = viewModel.details {
                contentView(details)
            }
        }
        .duskNavigationBarTitleDisplayModeInline()
        #if !os(macOS)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .task {
            await viewModel.loadDetails()
        }
        .onChange(of: playback.showPlayer) { _, isShowing in
            if !isShowing {
                Task { await viewModel.refreshDetails() }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, viewModel.details != nil else { return }
            Task { await viewModel.refreshDetails() }
        }
        .detailSubtitleSearchPresentation(isPresented: $showSubtitleSearch) {
            viewModel.makeSubtitleSearchViewModel(
                preferredLanguageCode: preferences.defaultSubtitleLanguage
            )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func contentView(_ details: MediaDetails) -> some View {
        GeometryReader { geometry in
            // The backdrop runs under side insets (iPhone landscape, iPhone
            // Duo's vertical bar); the hero content stays inside them.
            let heroBackgroundWidth = geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
            let heroBackgroundLeadingInset = geometry.safeAreaInsets.leading

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heroSection(
                        details,
                        topInset: geometry.safeAreaInsets.top,
                        containerWidth: heroBackgroundWidth,
                        containerHeight: geometry.size.height,
                        backgroundLeadingInset: heroBackgroundLeadingInset
                    )
#if os(tvOS)
                    .focusSection()
#endif
                    // On iPad the description lives in the hero's right column;
                    // the centered iPhone hero (and tvOS) keep it as a section below.
                    if detailShowsSynopsisBelowHero(for: sizeClass), let summary = details.summary, !summary.isEmpty {
                        descriptionSection(summary)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 40)
#if os(tvOS)
                            .focusSection()
#endif
                    }
                    if let offlineBannerText = viewModel.offlineBannerText {
                        OfflineMetadataBanner(message: offlineBannerText)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 24)
                    }
                    channelSection()
                }
                .padding(.top, -geometry.safeAreaInsets.top)
                .padding(.bottom, 56)
                .frame(width: geometry.size.width, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scrollIndicators(.hidden)
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
            .duskTVOSPageBackground()
        }
    }

    // MARK: - Hero

    @ViewBuilder
    private func heroSection(
        _ details: MediaDetails,
        topInset: CGFloat,
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        backgroundLeadingInset: CGFloat = 0
    ) -> some View {
        let heroBase = min(max(containerHeight * 0.72, 520), 760)
        let heroHeight = heroBase + topInset
        DetailHeroSection(
            backdropURL: viewModel.backdropURL(width: Int(containerWidth.rounded(.up)), height: Int(heroHeight.rounded(.up))),
            title: details.title,
            descriptionText: details.summary,
            topInset: topInset,
            containerWidth: containerWidth,
            backgroundLeadingInset: backgroundLeadingInset,
            heroBaseHeight: heroBase
        ) {
            metadataLine()
                .multilineTextAlignment(detailHeroTextAlignment(for: sizeClass))
        } actions: {
            actionButtons(details)
        }
    }

    @ViewBuilder
    private func metadataLine() -> some View {
        if let line = viewModel.metadataLine {
            Text(line)
                .font(DuskFont.metadata(ios: .subheadline.weight(.medium)))
                .foregroundStyle(Color.primary.opacity(0.78))
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actionButtons(_ details: MediaDetails) -> some View {
        #if os(tvOS)
        HStack(spacing: detailHeroActionSpacing) {
            playButton(details)
            downloadButton(details)
            subtitleSearchButton()
            watchedButton()
            AddToPlaylistHeroButton(target: AddToPlaylistTarget(details: details))
        }
        #else
        // Primary fills the stack width; the secondary row sits centered beneath
        // it on iPhone and at the text column's leading edge on iPad.
        VStack(alignment: usesFullWidthActionButtons ? .center : .leading, spacing: detailHeroActionSpacing) {
            playButton(details)

            HStack(spacing: detailHeroSecondaryRowSpacing(isCompactPhone: usesFullWidthActionButtons)) {
                downloadButton(details)
                watchedButton()
                AddToPlaylistHeroButton(target: AddToPlaylistTarget(details: details))
            }
        }
        .detailHeroActionStackFrame(isCompactPhone: usesFullWidthActionButtons)
        #endif
    }

    private func playButton(_ details: MediaDetails) -> some View {
        Button {
            guard !viewModel.isUsingCachedData || viewModel.isPlayableOffline else { return }
            Task {
                await playback.play(
                    id: details.id,
                    resumeOffsetMilliseconds: details.resumeOffsetMs,
                    resumeOffsetDurationMilliseconds: details.duration,
                    placeholder: PlaybackPlaceholder(details: details),
                    queue: playThrough?.queue(startingAt: details.id)
                )
            }
        } label: {
            DetailHeroPrimaryActionButtonLabel(
                title: viewModel.formattedResume.map { "Resume from \($0)" } ?? "Play",
                systemImage: "play.fill",
                fillsWidth: fillsActionWidth
            )
        }
        .detailHeroNativePrimaryButtonStyle()
        .disabled(viewModel.isUsingCachedData && !viewModel.isPlayableOffline)
        .contextMenu {
            if !viewModel.isUsingCachedData || viewModel.isPlayableOffline {
                PlayVersionContextMenu(versions: details.media) { version in
                    Task {
                        await playback.playVersion(
                            id: details.id,
                            mediaID: version.id,
                            resumeOffsetMilliseconds: details.resumeOffsetMs,
                            placeholder: PlaybackPlaceholder(details: details),
                            queue: playThrough?.folderQueue(startingAt: details.id)
                        )
                    }
                }
            }

            #if !os(tvOS)
            if viewModel.canDownloadSubtitles {
                Button {
                    showSubtitleSearch = true
                } label: {
                    Label("Download Subtitles", systemImage: "arrow.down.circle")
                }
            }
            #endif
        }
    }

    private func downloadButton(_ details: MediaDetails) -> some View {
        DownloadActionButton(
            id: details.id,
            type: details.type,
            isClip: true,
            iconOnly: true
        )
    }

    /// Secondary hero action on tvOS only; iOS reaches the same flow from the
    /// Play button's context menu so it does not compete with Play.
    @ViewBuilder
    private func subtitleSearchButton() -> some View {
        #if os(tvOS)
        if viewModel.canDownloadSubtitles {
            Button {
                showSubtitleSearch = true
            } label: {
                DetailHeroSecondaryIconLabel(systemImage: "captions.bubble", title: "Download Subtitles")
            }
            .detailHeroNativeSecondaryButtonStyle()
            .accessibilityLabel("Download Subtitles")
        }
        #else
        EmptyView()
        #endif
    }

    private func watchedButton() -> some View {
        Button {
            Task { await viewModel.toggleWatched() }
        } label: {
            DetailHeroSecondaryIconLabel(systemImage: viewModel.isWatched ? "eye.slash" : "eye", title: viewModel.isWatched ? "Mark Unwatched" : "Mark Watched")
        }
        .detailHeroNativeSecondaryButtonStyle()
        .accessibilityLabel(viewModel.isWatched ? "Mark Unwatched" : "Mark Watched")
    }

    private var usesFullWidthActionButtons: Bool {
        usesFullWidthDetailActionButtons(for: sizeClass)
    }

    // The primary label fills its container on all iOS layouts (the action stack
    // owns the final width); tvOS keeps content-sized buttons in an inline row.
    private var fillsActionWidth: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    // MARK: - Description

    private func descriptionSection(_ summary: String) -> some View {
        ExpandableSummaryText(
            text: summary,
            collapsedLineLimit: descriptionCollapsedLineLimit
        )
    }

    // YouTube-style descriptions can be very long, so keep the collapsed block
    // short on iPhone and let "Show More" reveal the rest.
    private var descriptionCollapsedLineLimit: Int {
        #if os(tvOS)
        9
        #else
        4
        #endif
    }

    // MARK: - Channel

    @ViewBuilder
    private func channelSection() -> some View {
        if !viewModel.channelItems.isEmpty, let title = viewModel.channelRowTitle {
            MediaItemPosterCarouselSection(
                title: title,
                items: viewModel.channelItems,
                posterWidth: DuskPosterMetrics.videoCarouselWidth,
                imageAspectRatio: 16.0 / 9.0,
                showAllRoute: viewModel.channelShowAllRoute,
                subtitle: { $0.standardPosterSubtitle },
                posterURL: { item, width, height in
                    item.posterImageURL(media: media, width: width, height: height)
                },
                progress: { $0.posterProgress }
            )
            .padding(.top, 40)
#if os(tvOS)
            .focusSection()
#endif
        }
    }
}
