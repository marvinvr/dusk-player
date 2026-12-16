#if !os(tvOS)
import SwiftUI

struct EpisodeDetailView: View {
    @Environment(MediaService.self) private var media
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.blursUnwatchedEpisodes) private var hidesSpoilers
    @Environment(UserPreferences.self) private var preferences
    @State private var viewModel: EpisodeDetailViewModel
    @State private var showSubtitleSearch = false
    @State private var userRating = DetailUserRatingModel()

    /// The server folder this page was opened from, when playing should
    /// continue through it instead of the show.
    private let playThrough: PlaybackListContext?

    init(
        id: MediaItemID,
        media: MediaService,
        downloadManager: DownloadManager? = nil,
        offlinePlaybackSyncManager: OfflinePlaybackSyncManager? = nil,
        playThrough: PlaybackListContext? = nil
    ) {
        self.playThrough = playThrough
        _viewModel = State(initialValue: EpisodeDetailViewModel(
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
                    Task { await viewModel.load() }
                }
            } else if let details = viewModel.details {
                contentView(details)
            }
        }
        .duskNavigationBarTitleDisplayModeInline()
        .detailMacWindowTitle(windowTitle)
        #if !os(macOS)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .task {
            await viewModel.load()
        }
        .onChange(of: viewModel.details?.userRating, initial: true) { _, rating in
            userRating.sync(rating)
        }
        .onChange(of: playback.showPlayer) { _, isShowing in
            if !isShowing {
                Task { await viewModel.refresh() }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, viewModel.details != nil else { return }
            Task { await viewModel.refresh() }
        }
        .detailSubtitleSearchPresentation(isPresented: $showSubtitleSearch) {
            viewModel.makeSubtitleSearchViewModel(
                preferredLanguageCode: preferences.defaultSubtitleLanguage
            )
        }
    }

    @ViewBuilder
    private func contentView(_ details: MediaDetails) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heroSection(
                        details,
                        topInset: geometry.safeAreaInsets.top,
                        // The backdrop runs under side insets (iPhone landscape,
                        // iPhone Duo's vertical bar); the content stays inside them.
                        containerWidth: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                        containerHeight: geometry.size.height,
                        backgroundLeadingInset: geometry.safeAreaInsets.leading
                    )

                    if detailShowsSynopsisBelowHero(for: sizeClass), let summary = details.summary, !summary.isEmpty {
                        ExpandableSummaryText(
                            text: summary,
                            title: details.title,
                            // Movie and season pages show their synopsis in
                            // full; two lines left the episode page mostly empty.
                            collapsedLineLimit: 6,
                            foregroundStyle: Color.primary.opacity(0.78),
                            allowsExpansion: false,
                            hidesSpoiler: blursSummary(details)
                        )
                            .padding(.horizontal, DuskPosterMetrics.detailHorizontalPadding)
                            // iPhone: attached to the actions (≈22 pt from the
                            // buttons to the first line's glyphs, with the
                            // hero's 14 pt bottom padding), like a caption.
                            .padding(.top, usesFullWidthActionButtons ? 4 : 24)
                    }

                    if let offlineBannerText = viewModel.offlineBannerText {
                        OfflineMetadataBanner(message: offlineBannerText)
                            .padding(.horizontal, DuskPosterMetrics.detailHorizontalPadding)
                            .padding(.top, 24)
                    }

                    DetailExtrasShelf(
                        itemID: details.id,
                        ownerTitle: details.grandparentTitle ?? details.title,
                        topPadding: 24
                    )

                    if let roles = details.roles, !roles.isEmpty {
                        DetailCastSection(
                            roles: roles,
                            serverID: viewModel.serverID,
                            media: media
                        )
                            .padding(.top, 24)
                    }

                    #if os(macOS)
                    DetailMacMediaSection(media: details.media.first)
                        .padding(.horizontal, MacUILayout.contentInset)
                        .padding(.top, detailSectionSpacing)
                    #else
                    // The movie page's Media section.
                    if let info = MediaTextFormatter.mediaInfoLine(details.media.first) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Media")
                                .font(DuskFont.sectionHeader(ios: .headline))
                                .foregroundStyle(Color.primary)

                            Text(info)
                                .font(DuskFont.metadata(ios: .subheadline).monospaced())
                                .foregroundStyle(Color.primary.opacity(0.76))
                        }
                        .padding(.horizontal, DuskPosterMetrics.detailHorizontalPadding)
                        .padding(.top, detailSectionSpacing)
                    }
                    #endif
                }
                .detailMacPageBottomInset()
                .detailHeroPullsUnderTopInset(geometry.safeAreaInsets.top)
                .frame(width: geometry.size.width, alignment: .topLeading)
                .padding(.bottom, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scrollIndicators(.hidden)
            .macHeroUnderToolbar()
        }
    }

    /// Hide Spoilers blurs an unfinished episode's synopsis until revealed.
    private func blursSummary(_ details: MediaDetails) -> Bool {
        UserPreferences.blursSummary(
            isUnwatchedEpisode: details.type == .episode && !viewModel.isWatched,
            hidesSpoilers: hidesSpoilers
        )
    }

    @ViewBuilder
    private func heroSection(
        _ details: MediaDetails,
        topInset: CGFloat,
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        backgroundLeadingInset: CGFloat
    ) -> some View {
        let heroBase = detailHeroBaseHeight(containerHeight: containerHeight, topInset: topInset)
        let heroHeight = heroBase + topInset
        DetailHeroSection(
            backdropURL: viewModel.backdropURL(width: Int(containerWidth.rounded(.up)), height: Int(heroHeight.rounded(.up))),
            title: details.title,
            descriptionText: details.summary,
            blursDescription: blursSummary(details),
            topInset: topInset,
            containerWidth: containerWidth,
            backgroundLeadingInset: backgroundLeadingInset,
            heroBaseHeight: heroBase,
            // The season·episode marker rides directly under the title (so on iPad
            // it heads the right column), while the rest of the metadata stays in
            // the left column with the show logo and the actions.
            titleAccessory: macMarkerLeadsTitle ? nil : AnyView(
                episodeMarkerRow()
                    .multilineTextAlignment(detailHeroTextAlignment(for: sizeClass))
            ),
            supertitle: {
                #if os(macOS)
                // Mac: show logo, then "Season 1 · Episode 3" in the metadata
                // style, then the episode title (TV app order).
                VStack(alignment: .leading, spacing: 14) {
                    macShowTitleLink(containerWidth: containerWidth)
                    episodeMarkerRow()
                }
                #else
                if let showTitle = viewModel.showTitle {
                    DetailHeroShowTitleLink(
                        title: showTitle,
                        logoURL: viewModel.showTitleLogoURL(
                            width: Int((containerWidth * 0.5).rounded(.up)),
                            height: 128
                        ),
                        showRoute: viewModel.showID.map {
                            AppNavigationRoute.media(type: .show, id: $0)
                        }
                    )
                }
                #endif
            },
            subtitle: {
                VStack(alignment: detailHeroContentAlignment(for: sizeClass), spacing: 6) {
                    metadataTagline(details)
                    heroMetadata(details)
                }
                .multilineTextAlignment(detailHeroTextAlignment(for: sizeClass))
            },
            actions: {
                actionButtons(details)
            }
        )
    }

    /// The Mac puts the season·episode marker above the title, not under it.
    private var macMarkerLeadsTitle: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private func macShowTitleLink(containerWidth: CGFloat) -> some View {
        if let showTitle = viewModel.showTitle {
            DetailHeroShowTitleLink(
                title: showTitle,
                logoURL: viewModel.showTitleLogoURL(
                    width: Int((containerWidth * 0.5).rounded(.up)),
                    height: 128
                ),
                showRoute: viewModel.showID.map {
                    AppNavigationRoute.media(type: .show, id: $0)
                }
            )
        }
    }
    #endif

    @ViewBuilder
    private func episodeMarkerRow() -> some View {
        let seasonLabel = viewModel.seasonLabel
        let episodeLabel = viewModel.episodeLabel

        if seasonLabel != nil || episodeLabel != nil {
            HStack(spacing: 0) {
                if let seasonLabel {
                    seasonMetadataLink(seasonLabel)
                }

                if seasonLabel != nil, episodeLabel != nil {
                    metadataSeparator
                }

                if let episodeLabel {
                    metadataMarkerText(episodeLabel)
                }
            }
        }
    }

    @ViewBuilder
    private func seasonMetadataLink(_ title: String) -> some View {
        if let seasonID = viewModel.seasonID {
            NavigationLink(value: AppNavigationRoute.media(type: .season, id: seasonID)) {
                metadataMarkerText(title)
            }
            .buttonStyle(.plain)
        } else {
            metadataMarkerText(title)
        }
    }

    private func metadataMarkerText(_ title: String) -> some View {
        Text(title)
            .font(markerFont)
            .foregroundStyle(markerColor)
    }

    private var metadataSeparator: some View {
        Text(" · ")
            .font(markerFont)
            .foregroundStyle(Color.primary.opacity(0.56))
    }

    // On iPad the season·episode marker sits under the episode title in the
    // right column as a quiet subtitle, so it reads smaller and greyer there.
    private var usesQuietMarker: Bool {
        #if os(macOS)
        // Matches the metadata line below the title on the Mac.
        false
        #else
        sizeClass == .regular
        #endif
    }

    private var markerFont: Font {
        usesQuietMarker
            ? .footnote.weight(.medium)
            : DuskFont.metadata(ios: .subheadline.weight(.medium))
    }

    private var markerColor: Color {
        usesQuietMarker ? Color.duskTextSecondary : Color.primary.opacity(0.82)
    }

    @ViewBuilder
    private func metadataTagline(_ details: MediaDetails) -> some View {
        #if os(macOS)
        // One ·-joined line, durations formatted like the movie page.
        let parts = [
            MediaTextFormatter.localizedAirDate(details.originallyAvailableAt),
            ContentRatingLabel.display(details.contentRating),
            MediaTextFormatter.playbackDuration(milliseconds: details.duration),
        ].compactMap { $0 }
        #else
        let parts = [
            ContentRatingLabel.display(details.contentRating),
            viewModel.formattedDuration,
        ].compactMap { $0 }
        #endif

        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(DuskFont.metadata(ios: .subheadline.weight(.medium)))
                .foregroundStyle(Color.primary.opacity(0.78))
        }
    }

    @ViewBuilder
    private func heroMetadata(_ details: MediaDetails) -> some View {
        #if !os(macOS)
        if let originalDate = MediaTextFormatter.localizedAirDate(details.originallyAvailableAt) {
            Text(originalDate)
                .font(DuskFont.caption(ios: .caption))
                .foregroundStyle(Color.primary.opacity(0.72))
        }
        #endif

        DetailRatingsLine(ratings: Rating.sources(for: details), userRating: userRating.value)
    }

    @ViewBuilder
    private func actionButtons(_ details: MediaDetails) -> some View {
        // Primary fills the stack width; the secondary row sits centered beneath
        // it on iPhone and at the text column's leading edge on iPad.
        VStack(alignment: usesFullWidthActionButtons ? detailHeroActionStackAlignment : .leading, spacing: detailHeroActionSpacing) {
            playButton(details)

            HStack(spacing: detailHeroSecondaryRowSpacing(isCompactPhone: usesFullWidthActionButtons)) {
                downloadButton(details)
                watchedButton()
                DetailRateHeroButton(model: userRating, id: details.id)
                AddToPlaylistHeroButton(target: AddToPlaylistTarget(details: details))
            }
        }
        .detailHeroActionStackFrame(isCompactPhone: usesFullWidthActionButtons)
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
                // The button resumes from resumeOffsetMs, so say so like movie
                // detail and the Home hero do.
                title: details.resumeOffsetMs.flatMap { $0 > 0 ? $0 : nil }
                    .flatMap { MediaTextFormatter.playbackDuration(milliseconds: $0) }
                    .map { "Resume from \($0)" } ?? "Play Episode",
                systemImage: "play.fill",
                fillsWidth: true
            )
        }
        .detailHeroNativePrimaryButtonStyle()
        .disabled(viewModel.isUsingCachedData && !viewModel.isPlayableOffline)
        .contextMenu {
            // The button resumes; long-press / right-click starts over (#83).
            if (details.resumeOffsetMs ?? 0) > 0,
               !viewModel.isUsingCachedData || viewModel.isPlayableOffline {
                Button {
                    Task {
                        await playback.playFromStart(
                            id: details.id,
                            placeholder: PlaybackPlaceholder(details: details),
                            queue: playThrough?.folderQueue(startingAt: details.id)
                        )
                    }
                } label: {
                    Label("Play from Start", systemImage: "arrow.counterclockwise")
                }
            }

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

            if viewModel.canDownloadSubtitles {
                Button {
                    showSubtitleSearch = true
                } label: {
                    Label("Download Subtitles", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func downloadButton(_ details: MediaDetails) -> some View {
        DownloadActionButton(
            id: details.id,
            type: .episode,
            iconOnly: true
        )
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

    /// "Show – Season 1" / "Show – Pilot" for the Mac window title.
    private var windowTitle: String? {
        guard let title = viewModel.details?.title else { return nil }
        guard let showTitle = viewModel.showTitle, !showTitle.isEmpty else { return title }
        return "\(showTitle) – \(title)"
    }

    private var usesFullWidthActionButtons: Bool {
        usesFullWidthDetailActionButtons(for: sizeClass)
    }

}
#endif
