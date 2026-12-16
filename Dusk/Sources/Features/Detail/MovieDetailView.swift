import SwiftUI

struct MovieDetailView: View {
    @Environment(MediaService.self) private var media
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(UserPreferences.self) private var preferences
    @State private var viewModel: MovieDetailViewModel
    @State private var showSubtitleSearch = false
    @State private var extras = DetailExtrasModel()
    @State private var userRating = DetailUserRatingModel()
    /// tvOS: pins first focus, and Down from the hero synopsis, to Play. The
    /// synopsis sits above the actions and is focusable when truncated, so
    /// geometry alone would open the page on it and drop Down onto whichever
    /// action is nearest its centre (as on the series page).
    @FocusState private var focusesPlay: Bool
    #if os(tvOS)
    /// The version picked in the hero dropdown; nil plays Play's own pick.
    @State private var pickedVersionID: MoviePlaybackVersion.ID?
    #endif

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
        _viewModel = State(initialValue: MovieDetailViewModel(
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
        .detailMacWindowTitle(viewModel.details?.title)
        #if !os(macOS)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .task {
            await viewModel.loadDetails()
        }
        .onChange(of: viewModel.details?.userRating, initial: true) { _, rating in
            userRating.sync(rating)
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
                    .defaultFocus($focusesPlay, true)
#endif
                    // On iPad the synopsis lives in the hero's right column and on
                    // tvOS in the hero under the metadata; the centered iPhone
                    // hero keeps it as a section below.
                    if !Self.showsSummaryInHero, detailShowsSynopsisBelowHero(for: sizeClass), let summary = details.summary, !summary.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            summarySection(summary)
                            creditsLine(details)
                        }
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, detailSectionSpacing)
                    } else if usesFullWidthActionButtons {
                        creditsLine(details)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, detailSectionSpacing)
                    }
                    if let offlineBannerText = viewModel.offlineBannerText {
                        OfflineMetadataBanner(message: offlineBannerText)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 24)
                    }
                    DetailExtrasShelf(itemID: details.id, ownerTitle: details.title, model: extras)
                    if let roles = details.roles, !roles.isEmpty {
                        DetailCastSection(
                            roles: roles,
                            serverID: viewModel.serverID,
                            media: media
                        )
                            .padding(.top, detailSectionSpacing)
                    }
                    DetailCollectionShelves(
                        itemID: details.id,
                        sectionID: details.libraryID,
                        tags: details.collections,
                        media: media
                    )
                    #if os(macOS)
                    DetailMacMediaSection(media: details.media.first)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, detailSectionSpacing)
                        .padding(.bottom, 48)
                    #else
                    mediaInfoSection()
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, detailSectionSpacing)
                        .padding(.bottom, 56)
                    #endif
                }
                .detailHeroPullsUnderTopInset(geometry.safeAreaInsets.top)
                .frame(width: geometry.size.width, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scrollIndicators(.hidden)
            .macHeroUnderToolbar()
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
        let heroBase = detailHeroBaseHeight(containerHeight: containerHeight, topInset: topInset) + Self.heroExtraHeight
        let heroHeight = heroBase + topInset
        DetailHeroSection(
            backdropURL: viewModel.backdropURL(width: Int(containerWidth.rounded(.up)), height: Int(heroHeight.rounded(.up))),
            titleArtworkURL: viewModel.titleLogoURL(width: Int((containerWidth * 0.45).rounded(.up)), height: 128),
            title: details.title,
            descriptionText: details.summary,
            topInset: topInset,
            containerWidth: containerWidth,
            backgroundLeadingInset: backgroundLeadingInset,
            heroBaseHeight: heroBase,
            usesAiryTVLayout: true
        ) {
            VStack(alignment: detailHeroContentAlignment(for: sizeClass), spacing: 0) {
                VStack(alignment: detailHeroContentAlignment(for: sizeClass), spacing: Self.heroMetadataSpacing) {
                    metadataTagline(details)
                    heroMetadata(details)
                }
                .multilineTextAlignment(detailHeroTextAlignment(for: sizeClass))

                #if os(tvOS)
                // Three lines like the series hero; Select opens the full text.
                if let summary = details.summary, !summary.isEmpty {
                    ExpandableSummaryText(
                        text: summary,
                        title: details.title,
                        collapsedLineLimit: DetailHeroTVLayout.summaryLineLimit,
                        font: DuskFont.TV.body,
                        lineSpacing: DetailHeroTVLayout.summaryLineSpacing
                    )
                    .frame(maxWidth: DetailHeroTVLayout.summaryMaxWidth, alignment: .leading)
                    .onMoveCommand { direction in
                        if direction == .down { focusesPlay = true }
                    }
                    .padding(.top, DetailHeroTVLayout.metadataToSummary)
                }
                #endif
            }
        } actions: {
            actionButtons(details)
        }
    }

    /// tvOS shows a 3-line synopsis in the hero instead of a section below.
    private static var showsSummaryInHero: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    private static var heroExtraHeight: CGFloat {
        #if os(tvOS)
        DetailHeroTVLayout.movieExtraHeroHeight
        #else
        0
        #endif
    }

    private static var heroMetadataSpacing: CGFloat {
        #if os(tvOS)
        10
        #else
        6
        #endif
    }

    @ViewBuilder
    private func metadataTagline(_ details: MediaDetails) -> some View {
        let parts = [
            details.year.map(String.init),
            details.editionTitle,
            ContentRatingLabel.display(details.contentRating),
            viewModel.formattedDuration,
        ].compactMap { $0 }

        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(DuskFont.metadata(ios: .subheadline.weight(.medium)))
                .foregroundStyle(Color.primary.opacity(0.78))
        }
    }

    @ViewBuilder
    private func heroMetadata(_ details: MediaDetails) -> some View {
        if let genres = viewModel.genreText {
            Text(genres)
                .font(DuskFont.metadata(ios: .caption))
                .foregroundStyle(Color.primary.opacity(0.72))
        }

        DetailRatingsLine(ratings: Rating.sources(for: details), userRating: userRating.value)

        // iPhone moves the credits under the synopsis (`creditsLine`), so the
        // hero stays three lines and the synopsis reaches the first screen.
        if !usesFullWidthActionButtons {
            if let director = viewModel.directorText {
                Text("Directed by \(director)")
                    .font(DuskFont.metadata(ios: .caption))
                    .foregroundStyle(Color.primary.opacity(0.72))
            }

            if let studio = details.studio {
                Text(studio)
                    .font(DuskFont.metadata(ios: .caption))
                    .foregroundStyle(Color.primary.opacity(0.72))
            }
        }
    }

    /// iPhone: director and studio as one caption line below the synopsis.
    @ViewBuilder
    private func creditsLine(_ details: MediaDetails) -> some View {
        let parts = [viewModel.directorText.map { "Directed by \($0)" }, details.studio].compactMap { $0 }
        if usesFullWidthActionButtons, !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(DuskFont.caption(ios: .caption))
                .foregroundStyle(Color.primary.opacity(0.72))
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actionButtons(_ details: MediaDetails) -> some View {
        #if os(tvOS)
        // Like the iPad hero: Play (and the version dropdown) over the icon row.
        DetailHeroTVActionStack {
            playButton(details)
                .focused($focusesPlay)
            versionDropdown(details)
        } secondary: {
            trailerButton(details)
            downloadButton(details)
            subtitleSearchButton()
            watchedButton()
            DetailRateHeroButton(model: userRating, id: details.id)
            AddToPlaylistHeroButton(target: AddToPlaylistTarget(details: details))
            WatchlistHeroButton(details: details)
        }
        #else
        // Primary fills the stack width; the secondary row sits centered beneath
        // it on iPhone and at the text column's leading edge on iPad.
        VStack(alignment: usesFullWidthActionButtons ? detailHeroActionStackAlignment : .leading, spacing: detailHeroActionSpacing) {
            playButton(details)

            HStack(spacing: detailHeroSecondaryRowSpacing(isCompactPhone: usesFullWidthActionButtons)) {
                trailerButton(details)
                downloadButton(details)
                watchedButton()
                DetailRateHeroButton(model: userRating, id: details.id)
                AddToPlaylistHeroButton(target: AddToPlaylistTarget(details: details))
                WatchlistHeroButton(details: details)
            }
        }
        .detailHeroActionStackFrame(isCompactPhone: usesFullWidthActionButtons)
        #endif
    }

    private func playButton(_ details: MediaDetails) -> some View {
        Button {
            guard !viewModel.isUsingCachedData || viewModel.isPlayableOffline else { return }
            #if os(tvOS)
            if let version = pickedVersion(details) {
                Task {
                    await playback.playVersion(
                        id: version.details.id,
                        mediaID: version.media.id,
                        resumeOffsetMilliseconds: viewModel.resumeDetails?.resumeOffsetMs,
                        placeholder: PlaybackPlaceholder(details: details),
                        queue: playThrough?.folderQueue(startingAt: details.id)
                    )
                }
                return
            }
            #endif
            Task {
                await playback.play(
                    id: viewModel.resumeDetails?.id ?? details.id,
                    resumeOffsetMilliseconds: viewModel.resumeDetails?.resumeOffsetMs,
                    resumeOffsetDurationMilliseconds: viewModel.resumeDetails?.duration,
                    placeholder: PlaybackPlaceholder(details: details),
                    queue: playThrough?.queue(startingAt: details.id)
                )
            }
        } label: {
            DetailHeroPrimaryActionButtonLabel(
                title: viewModel.formattedResume.map { "Resume from \($0)" } ?? "Play",
                systemImage: "play.fill",
                fillsWidth: fillsActionWidth,
                compactTitle: viewModel.formattedResume == nil ? nil : "Resume"
            )
        }
        .detailHeroNativePrimaryButtonStyle()
        .disabled(viewModel.isUsingCachedData && !viewModel.isPlayableOffline)
        .contextMenu {
            // The button resumes; long-press / right-click starts over (#83).
            if viewModel.resumePositionSeconds != nil,
               !viewModel.isUsingCachedData || viewModel.isPlayableOffline {
                Button {
                    Task {
                        await playback.playFromStart(
                            id: viewModel.resumeDetails?.id ?? details.id,
                            placeholder: PlaybackPlaceholder(details: details),
                            queue: playThrough?.folderQueue(startingAt: details.id)
                        )
                    }
                } label: {
                    Label("Play from Start", systemImage: "arrow.counterclockwise")
                }
            }

            if !viewModel.isUsingCachedData || viewModel.isPlayableOffline {
                MovieCopyVersionMenu(versions: viewModel.versions) { version in
                    Task {
                        await playback.playVersion(
                            id: version.details.id,
                            mediaID: version.media.id,
                            resumeOffsetMilliseconds: version.details.resumeOffsetMs,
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

    #if os(tvOS)
    /// Beside Play when the movie has several versions (copies included):
    /// shows what Play starts and lets the user pick another.
    @ViewBuilder
    private func versionDropdown(_ details: MediaDetails) -> some View {
        let versions = viewModel.versions
        if versions.count > 1, !viewModel.isUsingCachedData || viewModel.isPlayableOffline {
            DetailHeroVersionDropdown<MoviePlaybackVersion.ID>(
                options: versions.map {
                    .init(
                        id: $0.id,
                        title: $0.label,
                        compactTitle: MediaTextFormatter.playbackVersionResolutionTitle($0.media),
                        detail: [$0.details.id.serverID.map(media.pool.displayName(for:)), $0.detail]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                            .nilIfEmpty
                    )
                },
                selection: (pickedVersion(details) ?? defaultVersion(details))?.id
            ) { id in
                pickedVersionID = id == defaultVersion(details)?.id ? nil : id
            }
        }
    }

    /// What Play starts with nothing picked: playback's own choice.
    private func defaultVersion(_ details: MediaDetails) -> MoviePlaybackVersion? {
        MoviePlaybackVersion.playDefault(
            in: viewModel.versions,
            playing: viewModel.resumeDetails?.id ?? details.id,
            maxResolution: preferences.maxResolution,
            preference: preferences.preferredVersion
        )
    }

    /// The dropdown's pick while it still names a version of this movie (a
    /// refresh can drop a copy) and the dropdown is shown.
    private func pickedVersion(_ details: MediaDetails) -> MoviePlaybackVersion? {
        guard let pickedVersionID, viewModel.versions.count > 1 else { return nil }
        return viewModel.versions.first { $0.id == pickedVersionID }
    }
    #endif

    private func trailerButton(_ details: MediaDetails) -> some View {
        DetailTrailerHeroButton(
            model: extras,
            primaryExtraKey: details.primaryExtraKey,
            ownerTitle: details.title,
            remoteTrailerURL: details.remoteTrailerURL
        )
    }

    private func downloadButton(_ details: MediaDetails) -> some View {
        DownloadActionButton(
            id: details.id,
            type: .movie,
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

    // The primary label fills its container: the action stack owns the final
    // width on every platform (tvOS: the icon row's width, minus the dropdown).
    private var fillsActionWidth: Bool { true }

    // MARK: - Summary

    @ViewBuilder
    private func summarySection(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Synopsis")
                .font(DuskFont.sectionHeader(ios: .headline))
                .foregroundStyle(Color.primary)

            Text(summary)
                .font(DuskFont.body(ios: .body))
                .foregroundStyle(Color.primary.opacity(0.76))
                .lineSpacing(4)
        }
    }

    // MARK: - Media Info

    @ViewBuilder
    private func mediaInfoSection() -> some View {
        if let info = viewModel.mediaInfo {
            VStack(alignment: .leading, spacing: 8) {
                Text("Media")
                    .font(DuskFont.sectionHeader(ios: .headline))
                    .foregroundStyle(Color.primary)

                Text(info)
                    .font(DuskFont.metadata(ios: .subheadline).monospaced())
                    .foregroundStyle(Color.primary.opacity(0.76))
            }
            #if os(tvOS)
            .modifier(TVQuietFocusStop())
            #endif
        }
    }
}

#if os(tvOS)
/// The page's last block takes focus (Settings rows' band, no action) so Down
/// can always scroll to it: without cast, extras or collection shelves the
/// action row was the last focusable view and Media stayed off screen.
private struct TVQuietFocusStop: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .focusable()
            .focused($isFocused)
            // The Settings rows' focus band.
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.duskTextPrimary.opacity(isFocused ? 0.20 : 0))
                    .padding(.vertical, 4)
                    .padding(.horizontal, -TVSettingsMetrics.rowBandOutset)
            }
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}
#endif
