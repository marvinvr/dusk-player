import SwiftUI

struct SettingsTVView: View {
    @Environment(MediaService.self) private var media
    @Environment(SeerrService.self) private var seerrService
    @Environment(TraktService.self) private var traktService
    @Environment(IPTVService.self) private var iptvService
    @Environment(UserPreferences.self) private var preferences
    @Environment(SupporterStore.self) private var supporterStore
    let viewModel: SettingsViewModel
    @State private var showsSupporterSheet = false
    @State private var confirmsSigningOut = false

    var body: some View {
        SettingsContainer(viewModel: viewModel) {
            settingsContent
        }
        .duskPopUp(isPresented: $showsSupporterSheet) {
            SupporterView(context: .settings)
        }
    }

    private var settingsContent: some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle("Settings")

                TVSettingsSection(title: "Support", footer: SettingsSupport.supporterFooterText) {
                    TVSettingsActionRow(
                        title: supporterStore.isSupporter ? "You're a Supporter ❤️" : "Support Dusk",
                        tint: Color.duskTextPrimary,
                        showsChevron: !supporterStore.hasActiveSubscription,
                        detail: supporterStore.hasActiveSubscription ? "Subscribed" : nil
                    ) {
                        showsSupporterSheet = true
                    }
                }

                if media.canSwitchProfiles, let activeProfile = media.activeProfile {
                    TVSettingsSection(
                        title: media.profilesSectionTitle,
                        footer: media.offersAutomaticProfileSignIn ? "When off, Dusk asks who’s watching at launch and after a while away." : nil
                    ) {
                        HStack(spacing: 22) {
                            ProfileAvatar(profile: activeProfile, size: 68)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Current User")
                                    .font(DuskFont.badge(ios: .caption.weight(.semibold)))
                                    .textCase(.uppercase)
                                    .tracking(0.5)
                                    .foregroundStyle(Color.duskTextSecondary)

                                Text(activeProfile.displayName)
                                    .font(DuskFont.rowTitle(ios: .headline.weight(.semibold)))
                                    .foregroundStyle(Color.duskTextPrimary)
                                    .lineLimit(1)
                            }

                            Spacer()
                        }
                        .frame(minHeight: 100)
                        .padding(.vertical, 14)

                        tvRowDivider

                        TVSettingsActionRow(
                            title: "Switch User",
                            showsChevron: true
                        ) {
                            viewModel.showHomeUserPicker = true
                        }

                        if media.offersAutomaticProfileSignIn {
                            tvRowDivider

                            TVSettingsToggleRow(
                                title: "Automatically Sign In",
                                isOn: automaticHomeSignInBinding
                            )
                        }
                    }
                }

                TVSettingsSection {
                    TVSettingsNavigationRow(title: "Playback") {
                        TVSettingsPage(title: "Playback") {
                            playbackDefaultsSection
                            playbackBehaviorSection
                            playbackAdvancedSection
                        }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Home") {
                        TVSettingsPage(title: "Home") {
                            homeSection
                            homeAdvancedSection
                        }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Appearance") {
                        TVSettingsPage(title: "Appearance") {
                            appearanceSection
                            storageSection
                        }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Libraries") {
                        TVSettingsPage(title: "Libraries") { librariesSection }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Live TV") {
                        TVSettingsPage(title: "Live TV") { liveTVSection }
                    }

                    tvRowDivider

                    TVSettingsNavigationRow(title: "Integrations") {
                        TVSettingsPage(title: "Integrations") { integrationsSection }
                    }
                }

                TVSettingsSection(title: "About") {
                    HStack(spacing: 20) {
                        Text("Version")
                            .font(DuskFont.rowTitle(ios: .headline))
                            .foregroundStyle(Color.duskTextPrimary)

                        Spacer()

                        Text(viewModel.appVersion)
                            .duskFont(tvOnly: DuskFont.TV.rowValue)
                            .foregroundStyle(Color.duskTextSecondary)
                    }
                    .frame(minHeight: TVSettingsMetrics.rowMinHeight)

                    tvRowDivider

                    TVSettingsExternalLinkRow(
                        title: "About Me",
                        subtitle: "marvinvr.ch"
                    )

                    tvRowDivider

                    TVSettingsExternalLinkRow(
                        title: "GitHub",
                        subtitle: "github.com/marvinvr/dusk-player"
                    )

                    tvRowDivider

                    TVSettingsExternalLinkRow(
                        title: "Community",
                        subtitle: "reddit.com/r/DuskPlayer"
                    )

                    tvRowDivider

                    TVSettingsExternalLinkRow(
                        title: "Feedback",
                        subtitle: "info@getdusk.app"
                    )
                }

                privacySection

                TVSettingsSection(title: "Account") {
                    TVSettingsActionRow(
                        title: "Sign Out",
                        tint: .red,
                        role: .destructive
                    ) {
                        confirmsSigningOut = true
                    }
                    .confirmationDialog(
                        "Sign out of \(media.accountProductName)?",
                        isPresented: $confirmsSigningOut,
                        titleVisibility: .visible
                    ) {
                        Button("Sign Out", role: .destructive) {
                            media.signOut()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
    }

    @ViewBuilder
    private var integrationsSection: some View {
        TVSettingsSection(footer: SettingsSupport.integrationsFooterText) {
            TVSettingsNavigationRow(
                title: "Seerr",
                detail: seerrService.connectionSubtitle
            ) {
                SeerrSettingsView()
            }
            if traktService.isAvailable {
                TVSettingsNavigationRow(
                    title: "Trakt",
                    detail: traktService.connectionSubtitle
                ) {
                    TraktSettingsView()
                }
            }
        }
    }

    @ViewBuilder
    private var liveTVSection: some View {
        TVSettingsSection(footer: SettingsSupport.liveTVFooterText) {
            TVSettingsNavigationRow(
                title: "IPTV Sources",
                detail: SettingsSupport.iptvSourcesSummary(iptvService.sources.count)
            ) {
                IPTVSourcesSettingsView()
            }
        }
    }

    @ViewBuilder
    private var librariesSection: some View {
        TVSettingsSection {
            TVSettingsNavigationRow(
                title: "Navigation Tabs",
                detail: SettingsSupport.libraryTabsSummary(preferences)
            ) {
                LibraryTabSettingsView()
            }

            tvRowDivider

            TVSettingsNavigationRow(
                title: "Hidden Libraries",
                detail: SettingsSupport.hiddenLibrariesSummary(media)
            ) {
                HiddenLibrariesSettingsView()
            }

            tvRowDivider

            TVSettingsNavigationRow(
                title: "Server Priority",
                detail: SettingsSupport.serverPrioritySummary(media)
            ) {
                ServerPrioritySettingsView()
            }
        }
    }

    @ViewBuilder
    private var homeSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(footer: SettingsSupport.homeFooterText) {
            TVSettingsNavigationRow(title: "Hidden Rows") {
                HiddenHomeRowsSettingsView()
            }

            tvRowDivider

            TVSettingsNavigationRow(
                title: "Pinned Playlists",
                detail: SettingsSupport.pinnedPlaylistsSummary(media.pinnedPlaylistPins.count)
            ) {
                PinnedPlaylistsSettingsView()
            }

            tvRowDivider

            TVSettingsToggleRow(title: "Personalized Shelves", isOn: $preferences.personalizedShelvesEnabled)

            tvRowDivider

            TVSettingsToggleRow(title: "Show Live TV", isOn: $preferences.showsLiveTVOnHome)

            tvRowDivider

            TVSettingsToggleRow(title: "Show Clock", isOn: $preferences.showsClock)
        }
    }

    @ViewBuilder
    private var homeAdvancedSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(title: "Advanced", footer: SettingsSupport.homeAdvancedFooterText) {
            TVSettingsToggleRow(
                title: "Compact Continue Watching",
                isOn: $preferences.compactHomeContinueWatching
            )

            if preferences.compactHomeContinueWatching {
                tvRowDivider

                TVSettingsMenuRow(
                    title: "Continue Watching Artwork",
                    options: ContinueWatchingArtwork.allCases,
                    selection: $preferences.continueWatchingArtwork,
                    selectedTitle: preferences.continueWatchingArtwork.displayName
                ) { $0.displayName }
            }
        }
    }

    @ViewBuilder
    private var playbackDefaultsSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(title: "Defaults", footer: SettingsSupport.playbackDefaultsFooterText) {
            TVSettingsMenuRow(
                title: "Max Resolution",
                options: MaxResolution.allCases,
                selection: $preferences.maxResolution,
                selectedTitle: preferences.maxResolution.displayName
            ) { $0.displayName }

            tvRowDivider

            TVSettingsMenuRow(
                title: "Preferred Version",
                options: PreferredMediaVersion.allCases,
                selection: $preferences.preferredVersion,
                selectedTitle: preferences.preferredVersion.displayName
            ) { $0.displayName }

            tvRowDivider

            TVSettingsNavigationRow(
                title: "Audio & Subtitles",
                detail: SettingsSupport.audioSubtitlesSummary(preferences)
            ) {
                AudioSubtitleSettingsView()
            }

            tvRowDivider

            TVSettingsMenuRow(
                title: "AI Upscaling",
                options: VideoEnhancementMode.allCases,
                selection: $preferences.videoEnhancementMode,
                selectedTitle: preferences.videoEnhancementMode.displayName
            ) { $0.displayName }
        }
    }

    @ViewBuilder
    private var playbackBehaviorSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(title: "Behavior", footer: SettingsSupport.playbackBehaviorFooterText) {
            TVSettingsMenuRow(
                title: "Auto-Skip Intros",
                options: AutoSkipIntroMode.allCases,
                selection: $preferences.autoSkipIntroMode,
                selectedTitle: preferences.autoSkipIntroMode.displayName
            ) { $0.displayName }

            tvRowDivider

            TVSettingsToggleRow(title: "Auto-Skip Credits", isOn: $preferences.autoSkipCredits)

            tvRowDivider

            TVSettingsToggleRow(title: "Up Next During Credits", isOn: $preferences.upNextDuringCreditsEnabled)

            tvRowDivider

            TVSettingsToggleRow(title: "Continuous Play", isOn: $preferences.continuousPlayEnabled)

            if preferences.continuousPlayEnabled {
                tvRowDivider

                TVSettingsMenuRow(
                    title: "Next Episode Delay",
                    options: ContinuousPlayCountdown.allCases,
                    selection: $preferences.continuousPlayCountdown,
                    selectedTitle: preferences.continuousPlayCountdown.displayName
                ) { $0.displayName }

                tvRowDivider

                TVSettingsMenuRow(
                    title: "Pause After",
                    options: SettingsSupport.passoutProtectionEpisodeOptions,
                    selection: $preferences.continuousPlayPassoutProtectionEpisodeLimit,
                    selectedTitle: SettingsSupport.passoutProtectionDisplayName(
                        for: preferences.continuousPlayPassoutProtectionEpisodeLimit
                    )
                ) {
                    SettingsSupport.passoutProtectionDisplayName(for: $0)
                }
            }

            tvRowDivider

            TVSettingsMenuRow(
                title: "Back Jump",
                options: PlayerSeekInterval.allCases,
                selection: $preferences.playerDoubleTapBackwardInterval,
                selectedTitle: preferences.playerDoubleTapBackwardInterval.displayName
            ) { $0.displayName }

            tvRowDivider

            TVSettingsMenuRow(
                title: "Forward Jump",
                options: PlayerSeekInterval.allCases,
                selection: $preferences.playerDoubleTapForwardInterval,
                selectedTitle: preferences.playerDoubleTapForwardInterval.displayName
            ) { $0.displayName }
        }
    }

    @ViewBuilder
    private var appearanceSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection {
            TVSettingsMenuRow(
                title: "Appearance",
                options: AppearanceMode.allCases,
                selection: $preferences.appearanceMode,
                selectedTitle: preferences.appearanceMode.displayName
            ) { $0.displayName }

            tvRowDivider

            TVSettingsToggleRow(
                title: "Hide Spoilers",
                isOn: $preferences.blursUnwatchedEpisodes
            )
        }
    }

    @ViewBuilder
    private var playbackAdvancedSection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(title: "Advanced", footer: SettingsSupport.playbackAdvancedFooterText) {
            TVSettingsToggleRow(
                title: "Advanced Playback Controls",
                isOn: $preferences.playerAdvancedControlsEnabled
            )

            tvRowDivider

            TVSettingsToggleRow(title: "Dolby Atmos", isOn: $preferences.spatialAudioRemuxEnabled)

            tvRowDivider

            TVSettingsToggleRow(title: "HDR & Dolby Vision", isOn: $preferences.hdrVideoRemuxEnabled)

            tvRowDivider

            TVSettingsToggleRow(title: "Dolby Vision 7 → 8.1", isOn: $preferences.dolbyVision7ConversionEnabled)
                .disabled(!preferences.hdrVideoRemuxEnabled)
                .opacity(preferences.hdrVideoRemuxEnabled ? 1 : 0.5)

            tvRowDivider

            TVSettingsToggleRow(
                title: "Transcode When Playback Stutters",
                isOn: $preferences.transcodesWhenPlaybackStutters
            )

            tvRowDivider

            TVSettingsToggleRow(title: "Force AVPlayer", isOn: $preferences.forceAVPlayer)

            tvRowDivider

            TVSettingsToggleRow(title: "Force VLCKit", isOn: $preferences.forceVLCKit)
        }
    }

    @ViewBuilder
    private var storageSection: some View {
        TVSettingsSection(title: "Storage", footer: viewModel.storageFooterText) {
            TVSettingsActionRow(
                title: "Clear Image Cache",
                detail: viewModel.formattedCacheSize
            ) {
                viewModel.clearImageCache()
            }
        }
    }

    @ViewBuilder
    private var privacySection: some View {
        @Bindable var preferences = preferences

        TVSettingsSection(title: "Privacy", footer: SettingsSupport.privacyFooterText) {
            TVSettingsToggleRow(title: "Help Improve Dusk", isOn: $preferences.analyticsEnabled)
        }
    }

    private var tvRowDivider: some View {
        Rectangle()
            .fill(Color.duskTextSecondary.opacity(0.16))
            .frame(height: 1)
    }

    private var automaticHomeSignInBinding: Binding<Bool> {
        Binding(
            get: { media.automaticHomeSignIn },
            set: { media.automaticHomeSignIn = $0 }
        )
    }
}

/// Settings sections on their own page, pushed from a root row. Laid out
/// like the root page, title included, so the cards line up the same way.
private struct TVSettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsPageTitle(title)

                content()
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
        .background(Color.duskBackground.ignoresSafeArea())
    }
}
