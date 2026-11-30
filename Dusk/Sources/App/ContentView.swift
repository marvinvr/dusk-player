import SwiftUI

/// Root view that routes between sign-in, the Plex Home profile picker, and the
/// main tab shell.
///
/// There is no server step: once the session is ready the shell mounts and
/// `ServerConnectionCoordinator` connects every enabled server underneath it.
/// The user never waits for the slowest server, and a server that never answers
/// is a per-screen note or the iOS Downloads fallback rather than a wall.
struct ContentView: View {
    @Environment(PlexService.self) private var plexService
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    /// The app owns it on the Mac, so Settings and the menu bar share it.
    @Environment(ServerConnectionCoordinator.self) private var connections
    #else
    @State private var connections = ServerConnectionCoordinator()
    #endif
    @State private var homeBootstrapError: String?
    @State private var isBootstrappingHome = false
    /// Cold-launch only: lives as long as the window, so a profile switch or a
    /// sign-out never brings the splash back.
    @State private var launchSplash = LaunchSplashState()

    var body: some View {
        Group {
            if !plexService.isAuthenticated {
                SignInView()
            } else if !plexService.homeBootstrapCompleted {
                homeBootstrapView
            } else if plexService.needsHomeUserSelection {
                HomeUserPickerView(
                    users: plexService.homeUsers,
                    rememberSelection: plexService.automaticHomeSignIn,
                    onSignOut: {
                        signOut()
                    }
                )
            } else {
                #if os(macOS)
                MacRootView()
                    .id(plexService.activeProfileID)
                #else
                MainTabView()
                    .id(plexService.activeProfileID)
                #endif
            }
        }
        .environment(connections)
        .environment(launchSplash)
        .overlay {
            if showsLaunchSplash {
                LaunchSplashOverlay(state: launchSplash)
            }
        }
        .onChange(of: revealsWithoutHome, initial: true) { _, reveals in
            if reveals { launchSplash.contentIsReady() }
        }
        .animation(.default, value: plexService.isAuthenticated)
        .animation(.default, value: plexService.homeBootstrapCompleted)
        .animation(.default, value: plexService.needsHomeUserSelection)
        .background(Color.duskBackground.ignoresSafeArea())
        .duskSuppressTVOSButtonChrome()
        .task(id: plexService.isAuthenticated) {
            await bootstrapHomeIfNeeded()
        }
        .task(id: serverConnectionTaskID) {
            connections.isPlayerShowing = { [weak playback] in playback?.showPlayer == true }
            connections.start(plexService: plexService)
            await connections.connectIfNeeded(session: plexService.activeProfileID)
        }
        .task(id: offlineRecoveryTaskID) {
            // A server may return without the system network path changing.
            // Retry only while foregrounded, keeping the Downloads stack and
            // any local playback mounted throughout recovery.
            guard offlineRecoveryTaskID else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
                await connections.refresh(trigger: "Offline recovery")
            }
        }
        .task(id: sharePlayReadinessTaskID) {
            await playback.retryPendingSharePlayActivityIfPossible()
        }
        .onChange(of: connections.isNetworkAvailable) { _, available in
            if !available, !plexService.homeBootstrapCompleted {
                homeBootstrapError = URLError(.notConnectedToInternet).localizedDescription
            } else if available, homeBootstrapError != nil {
                Task { await bootstrapHomeIfNeeded(force: true) }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            connections.applicationDidBecomeActive()
        }
        .playerSharePlayPresentation(isPlayer: false)
    }

    /// Screenshot captures time their shots from launch, so the splash stays
    /// out of them unless `-DuskLaunchSplash YES` asks for it (DEBUG only, to
    /// record the splash against the mock server).
    private var showsLaunchSplash: Bool {
        #if os(macOS)
        // A Mac window opens straight onto its content.
        return false
        #else
        #if DEBUG
        if ScreenshotMode.isActive {
            return UserDefaults.standard.bool(forKey: "DuskLaunchSplash")
        }
        #endif
        return true
        #endif
    }

    /// The screens that are complete the moment they mount, so the launch
    /// splash can leave without waiting for Home (which reports itself).
    private var revealsWithoutHome: Bool {
        if !plexService.isAuthenticated { return true }
        if !plexService.homeBootstrapCompleted {
            return homeBootstrapError != nil || connections.lastError != nil
        }
        return plexService.needsHomeUserSelection
    }

    /// Re-runs the connect pass whenever the session identity changes: sign-in,
    /// the end of Home bootstrap, and every profile switch.
    private var serverConnectionTaskID: ServerConnectionTaskID {
        ServerConnectionTaskID(
            isAuthenticated: plexService.isAuthenticated,
            homeBootstrapCompleted: plexService.homeBootstrapCompleted,
            needsHomeUserSelection: plexService.needsHomeUserSelection,
            profileID: plexService.activeProfileID
        )
    }

    private var offlineRecoveryTaskID: Bool {
        scenePhase == .active && connections.isNetworkAvailable && connections.needsRecovery
    }

    /// A pending SharePlay activity may be for an item on any server, so the
    /// retry is keyed on the whole pool rather than on one server: the item's
    /// server may well be the last one to answer.
    private var sharePlayReadinessTaskID: SharePlayReadinessTaskID {
        SharePlayReadinessTaskID(
            isAuthenticated: plexService.isAuthenticated,
            homeBootstrapCompleted: plexService.homeBootstrapCompleted,
            needsHomeUserSelection: plexService.needsHomeUserSelection,
            servers: plexService.serverContentRevision
        )
    }

    private var homeBootstrapView: some View {
        #if os(macOS)
        macHomeBootstrapView
        #else
        iosHomeBootstrapView
        #endif
    }

    #if os(macOS)
    private var macHomeBootstrapView: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            if let homeBootstrapError {
                ContentUnavailableView {
                    Label("Couldn’t Load Plex", systemImage: "person.2.slash")
                } description: {
                    Text(homeBootstrapError)
                } actions: {
                    HStack(spacing: 10) {
                        if AuthenticationFailure.requiresReauthentication(message: homeBootstrapError) {
                            Button("Sign In") { signOut() }
                        } else {
                            Button("Sign Out") { signOut() }
                            Button("Try Again") {
                                Task { await bootstrapHomeIfNeeded(force: true) }
                            }
                            .disabled(isBootstrappingHome)
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else {
                ProgressView()
            }
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
    #endif

    private var iosHomeBootstrapView: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()

            VStack(spacing: 18) {
                if let homeBootstrapError = homeBootstrapError ?? connections.lastError {
                    Image(systemName: "person.2.slash")
                        .font(DuskFont.glyphLarge(ios: .largeTitle))
                        .foregroundStyle(Color.duskTextSecondary)

                    Text("Couldn’t Load Plex")
                        .font(DuskFont.sectionHeader(ios: .headline))
                        .foregroundStyle(Color.duskTextPrimary)

                    Text(homeBootstrapError)
                        .duskFont(tvOnly: DuskFont.TV.body)
                        .foregroundStyle(Color.duskTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                        .frame(maxWidth: 680)

                    #if os(tvOS)
                    // System buttons, so only the focused one lifts: the
                    // hand-drawn white Retry capsule looked focused even while
                    // focus sat on Sign Out.
                    VStack(spacing: 12) {
                        if AuthenticationFailure.requiresReauthentication(message: homeBootstrapError) {
                            FeaturePrimaryButton(title: "Sign In") { signOut() }
                        } else {
                            FeaturePrimaryButton(title: "Retry") {
                                Task { await bootstrapHomeIfNeeded(force: true) }
                            }
                            .disabled(isBootstrappingHome)

                            Button("Sign Out", role: .destructive) {
                                signOut()
                            }
                            .font(DuskFont.buttonLabel(ios: .headline))
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                        }
                    }
                    #else
                    VStack(spacing: 12) {
                        if AuthenticationFailure.requiresReauthentication(message: homeBootstrapError) {
                            Button("Sign In") {
                                signOut()
                            }
                            .font(DuskFont.buttonLabel(ios: .headline))
                            .foregroundStyle(Color.duskPrimaryActionLabel)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 12)
                            .background(Color.primary.opacity(0.88), in: Capsule())
                            .duskSuppressTVOSButtonChrome()
                            .duskTVOSFocusEffectShape(Capsule())
                        } else {
                            Button("Retry") {
                                Task { await bootstrapHomeIfNeeded(force: true) }
                            }
                            .font(DuskFont.buttonLabel(ios: .headline))
                            .foregroundStyle(Color.duskPrimaryActionLabel)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 12)
                            .background(Color.primary.opacity(0.88), in: Capsule())
                            .disabled(isBootstrappingHome)
                            .duskSuppressTVOSButtonChrome()
                            .duskTVOSFocusEffectShape(Capsule())

                            Button("Sign Out", role: .destructive) {
                                signOut()
                            }
                            .font(DuskFont.buttonLabel(ios: .headline))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 12)
                            .background(.ultraThinMaterial, in: Capsule())
                            .duskSuppressTVOSButtonChrome()
                            .duskTVOSFocusEffectShape(Capsule())
                        }
                    }
                    #endif
                } else {
                    ProgressView()

                    Text("Loading…")
                        .duskFont(tvOnly: DuskFont.TV.body)
                        .foregroundStyle(Color.duskTextSecondary)
                }
            }
        }
    }

    private func bootstrapHomeIfNeeded(force: Bool = false) async {
        guard plexService.isAuthenticated else {
            homeBootstrapError = nil
            isBootstrappingHome = false
            return
        }

        guard force || !plexService.homeBootstrapCompleted else { return }
        guard !isBootstrappingHome else { return }

        isBootstrappingHome = true
        homeBootstrapError = nil

        do {
            try await plexService.bootstrapHomeSession()
        } catch {
            homeBootstrapError = error.localizedDescription
        }

        isBootstrappingHome = false
    }

    private func signOut() {
        homeBootstrapError = nil
        isBootstrappingHome = false
        // Sign-out clears the pool and the stored priority order in the
        // service; the coordinator only has to forget that it ever ran.
        plexService.signOut()
    }
}

private struct ServerConnectionTaskID: Hashable {
    let isAuthenticated: Bool
    let homeBootstrapCompleted: Bool
    let needsHomeUserSelection: Bool
    let profileID: String?
}

private struct SharePlayReadinessTaskID: Hashable {
    let isAuthenticated: Bool
    let homeBootstrapCompleted: Bool
    let needsHomeUserSelection: Bool
    let servers: ServerContentRevision
}
