#if !os(tvOS)
import SwiftUI

struct ShowDetailView: View {
    @Environment(PlexService.self) private var plexService
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: ShowDetailViewModel
    @State private var extras = DetailExtrasModel()
    @State private var userRating = DetailUserRatingModel()

    private let horizontalPadding: CGFloat = DuskPosterMetrics.detailHorizontalPadding
    private let gridSpacing: CGFloat = DuskPosterMetrics.detailGridSpacing
    // iPad: bigger season posters (128 pt target).
    private let preferredPosterWidth: CGFloat = DuskPosterMetrics.isPad ? 128 : DuskPosterMetrics.detailGridPreferredWidth
    private let minimumColumnCount = 2

    init(
        id: PlexItemID,
        plexService: PlexService,
        seerrService: SeerrService? = nil,
        downloadManager: DownloadManager? = nil,
        offlinePlaybackSyncManager: OfflinePlaybackSyncManager? = nil,
        prefersOfflineAvailability: Bool = false
    ) {
        _viewModel = State(initialValue: ShowDetailViewModel(
            id: id,
            plexService: plexService,
            seerrService: seerrService,
            downloadManager: downloadManager,
            offlinePlaybackSyncManager: offlinePlaybackSyncManager,
            prefersOfflineAvailability: prefersOfflineAvailability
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
        .detailMacWindowTitle(viewModel.details?.title)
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
    }

    @ViewBuilder
    private func contentView(_ details: PlexMediaDetails) -> some View {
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
                        Text(summary)
                            .font(DuskFont.body(ios: .body))
                            .foregroundStyle(Color.primary.opacity(0.76))
                            .lineSpacing(4)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 32)
                    }

                    if let offlineBannerText = viewModel.offlineBannerText {
                        OfflineMetadataBanner(message: offlineBannerText)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 24)
                    }

                    seasonsSection(width: geometry.size.width)
                        .padding(.top, detailSectionSpacing)

                    DetailExtrasShelf(itemID: details.id, ownerTitle: details.title, model: extras)

                    DetailCollectionShelves(
                        itemID: details.id,
                        sectionID: details.librarySectionID,
                        tags: details.collections,
                        plexService: plexService
                    )

                    if let roles = details.roles, !roles.isEmpty {
                        DetailCastSection(
                            roles: roles,
                            serverID: viewModel.serverID,
                            plexService: plexService
                        )
                            .padding(.top, detailSectionSpacing)
                            .padding(.bottom, 56)
                    }
                }
                .detailMacPageBottomInset()
                .detailHeroPullsUnderTopInset(geometry.safeAreaInsets.top)
                .frame(width: geometry.size.width, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scrollIndicators(.hidden)
            .macHeroUnderToolbar()
        }
    }

    @ViewBuilder
    private func heroSection(
        _ details: PlexMediaDetails,
        topInset: CGFloat,
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        backgroundLeadingInset: CGFloat
    ) -> some View {
        let heroBase = detailHeroBaseHeight(containerHeight: containerHeight, topInset: topInset)
        let heroHeight = heroBase + topInset
        DetailHeroSection(
            backdropURL: viewModel.backdropURL(width: Int(containerWidth.rounded(.up)), height: Int(heroHeight.rounded(.up))),
            titleArtworkURL: viewModel.titleLogoURL(width: Int((containerWidth * 0.45).rounded(.up)), height: 128),
            title: details.title,
            descriptionText: details.summary,
            topInset: topInset,
            containerWidth: containerWidth,
            backgroundLeadingInset: backgroundLeadingInset,
            heroBaseHeight: heroBase
        ) {
            VStack(alignment: detailHeroContentAlignment(for: sizeClass), spacing: 6) {
                metadataTagline(details)
                heroMetadata(details)
            }
            .multilineTextAlignment(detailHeroTextAlignment(for: sizeClass))
        } actions: {
            actionButtons()
        }
    }

    @ViewBuilder
    private func metadataTagline(_ details: PlexMediaDetails) -> some View {
        let parts = [
            details.year.map(String.init),
            details.editionTitle,
            PlexContentRating.display(details.contentRating),
            viewModel.seasonCountText,
            viewModel.episodeCountText,
        ].compactMap { $0 }

        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(DuskFont.metadata(ios: .subheadline.weight(.medium)))
                .foregroundStyle(Color.primary.opacity(0.78))
        }
    }

    @ViewBuilder
    private func heroMetadata(_ details: PlexMediaDetails) -> some View {
        if let genres = viewModel.genreText {
            Text(genres)
                .font(DuskFont.caption(ios: .caption))
                .foregroundStyle(Color.primary.opacity(0.72))
        }

        DetailRatingsLine(ratings: PlexRating.sources(for: details), userRating: userRating.value)

        if let studio = details.studio {
            Text(studio)
                .font(DuskFont.caption(ios: .caption))
                .foregroundStyle(Color.primary.opacity(0.72))
        }
    }

    @ViewBuilder
    private func actionButtons() -> some View {
        // Primary fills the stack width; the secondary row sits centered beneath
        // it on iPhone and at the text column's leading edge on iPad.
        VStack(alignment: usesFullWidthActionButtons ? detailHeroActionStackAlignment : .leading, spacing: detailHeroActionSpacing) {
            playButton()

            HStack(spacing: detailHeroSecondaryRowSpacing(isCompactPhone: usesFullWidthActionButtons)) {
                DetailTrailerHeroButton(
                    model: extras,
                    primaryExtraKey: viewModel.details?.primaryExtraKey,
                    ownerTitle: viewModel.details?.title
                )
                downloadButton()
                watchedButton()
                if let id = viewModel.details?.id {
                    DetailRateHeroButton(model: userRating, id: id)
                }
                AddToPlaylistHeroButton(target: viewModel.details.flatMap(AddToPlaylistTarget.init(details:)))
                WatchlistHeroButton(entry: viewModel.details.flatMap(PlexWatchlistEntry.init(details:)))
            }
        }
        .detailHeroActionStackFrame(isCompactPhone: usesFullWidthActionButtons)
    }

    @ViewBuilder
    private func playButton() -> some View {
        if viewModel.nextEpisode != nil {
            Button {
                if let ep = viewModel.nextEpisode {
                    Task {
                        await playback.play(
                            id: ep.id,
                            resumeOffsetMilliseconds: ep.viewOffset,
                            resumeOffsetDurationMilliseconds: ep.duration,
                            placeholder: PlaybackPlaceholder(episode: ep)
                        )
                    }
                }
            } label: {
                DetailHeroPrimaryActionButtonLabel(
                    title: viewModel.playButtonShortLabel,
                    systemImage: "play.fill",
                    fillsWidth: true
                )
            }
            .detailHeroNativePrimaryButtonStyle()
            .contextMenu {
                if let episode = viewModel.nextEpisode {
                    PlayVersionContextMenu(versions: viewModel.nextEpisodePlayableVersions) { version in
                        Task {
                            await playback.playVersion(
                                id: episode.id,
                                mediaID: version.id,
                                resumeOffsetMilliseconds: episode.viewOffset,
                                placeholder: PlaybackPlaceholder(episode: episode)
                            )
                        }
                    }
                }

                if let nextEpisodeRoute = viewModel.nextEpisodeRoute {
                    NavigationLink(value: nextEpisodeRoute) {
                        Label(viewModel.nextEpisodeMenuLabel, systemImage: "play.rectangle")
                    }
                }

                if let nextSeasonRoute = viewModel.nextSeasonRoute {
                    NavigationLink(value: nextSeasonRoute) {
                        Label(viewModel.nextSeasonMenuLabel, systemImage: "rectangle.stack")
                    }
                }
            }
        }
    }

    private func downloadButton() -> some View {
        DownloadActionButton(
            id: viewModel.id,
            type: .show,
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

    private var usesFullWidthActionButtons: Bool {
        usesFullWidthDetailActionButtons(for: sizeClass)
    }


    @ViewBuilder
    private func seasonsSection(width: CGFloat) -> some View {
        if !viewModel.seasonItems.isEmpty {
            let layout = AdaptivePosterGridLayout.make(
                containerWidth: width,
                horizontalPadding: horizontalPadding,
                gridSpacing: gridSpacing,
                preferredPosterWidth: preferredPosterWidth,
                minimumColumnCount: minimumColumnCount
            )
            let imageWidth = Int(layout.posterWidth.rounded(.up))
            let imageHeight = Int((layout.posterWidth * 1.5).rounded(.up))

            VStack(alignment: .leading, spacing: 16) {
                Text("Seasons")
                    .font(DuskFont.sectionHeader(ios: .headline))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, horizontalPadding)

                LazyVGrid(columns: layout.columns, alignment: .leading, spacing: DuskPosterMetrics.detailGridRowSpacing) {
                    ForEach(viewModel.seasonItems) { item in
                        switch item {
                        case .plex(let season):
                            PosterNavigationCard(
                                route: viewModel.detailRoute(type: .season, id: season.id),
                                imageURL: viewModel.seasonPosterURL(season, width: imageWidth, height: imageHeight),
                                title: season.title,
                                subtitle: viewModel.seasonSubtitle(season),
                                progress: viewModel.seasonProgress(season),
                                width: layout.posterWidth,
                                availabilityBadge: viewModel.seasonAvailabilityBadge(season),
                                isDimmed: viewModel.isSeasonUnavailableOffline(season),
                                isWatched: season.isFullyWatched,
                                unwatchedCount: seasonCardUnwatchedBadge(season)
                            ) {
                                seasonContextMenu(season)
                            }
                        case .seerr(let tvID, let season):
                            PosterNavigationCard(
                                route: .seerrSeason(
                                    tvID: tvID,
                                    seasonNumber: season.seasonNumber
                                ),
                                imageURL: viewModel.seasonPosterURL(
                                    season,
                                    width: imageWidth
                                ),
                                title: season.name,
                                subtitle: season.episodeCount.map {
                                    $0 == 1 ? "1 episode" : "\($0) episodes"
                                },
                                width: layout.posterWidth,
                                availabilityBadge: viewModel.seasonRequestState(season).badgeTitle
                            )
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
            }
        }
    }

    /// The Mac spells the unwatched count out in the card subtitle
    /// (`seasonSubtitle`) instead of the corner badge.
    private func seasonCardUnwatchedBadge(_ season: PlexSeason) -> Int? {
        #if os(macOS)
        nil
        #else
        season.unwatchedEpisodeCount
        #endif
    }

    @ViewBuilder
    private func seasonContextMenu(_ season: PlexSeason) -> some View {
        let downloadState = downloadManager.downloadState(for: DownloadScope(id: season.id, type: .season))

        if !season.isFullyWatched {
            Button {
                Task { await viewModel.markSeason(season, watched: true) }
            } label: {
                Label("Mark Watched", systemImage: "eye")
            }
        }

        Button {
            Task { await viewModel.markSeason(season, watched: false) }
        } label: {
            Label("Mark Unwatched", systemImage: "eye.slash")
        }

        if !downloadState.isDeleting && downloadState.canDelete {
            Button(role: .destructive) {
                downloadManager.deleteDownload(scope: downloadState.scope)
            } label: {
                Label("Delete Season Download", systemImage: "trash")
            }
        }
    }
}
#endif
