import Foundation

/// The session names the app reads (docs/accounts/equal-accounts-plan.md
/// §4.3): each forwards to the driving account's session (`AccountSession`),
/// whatever provider it is. The provider's own machine behind them (Plex Home,
/// Jellyfin's Switch User) lives with the provider.
extension MediaService {
    // MARK: - Driving account

    /// The driving account: the first signed-in account in registry order
    /// (Plex first). Its session decides `sessionState` and the storage
    /// scope. Plex's while nobody is signed in, so the sign-in flow and a
    /// signed-out read find the same session they will sign in to.
    var primaryAccount: any MediaAccountProvider {
        for factory in providers.factories {
            if let stored = factory.storedAccounts().first {
                return factory.restoreAccount(from: stored)
            }
        }
        return accountProvider
    }

    /// The driving account's session.
    var drivingSession: any AccountSession { primaryAccount.session }

    /// An account is signed in.
    var isAuthenticated: Bool {
        providers.factories.contains { !$0.storedAccounts().isEmpty }
    }

    // MARK: - Session state

    /// What `ContentView` shows: one value instead of `isAuthenticated`,
    /// `homeBootstrapCompleted` and `needsHomeUserSelection`.
    var sessionState: SessionState {
        guard isAuthenticated else { return .signedOut }
        switch drivingSession.state {
        case .bootstrapping, .needsSignIn: return .bootstrapping
        case .needsProfile: return .needsProfile
        case .ready: return .ready
        }
    }

    var isSessionReady: Bool {
        isAuthenticated && drivingSession.state == .ready && activeProfileID != nil
    }

    /// The driving account has resolved its users (a user is active, or one
    /// has to be chosen). Playback, Siri and downloads wait for it.
    var homeBootstrapCompleted: Bool {
        switch drivingSession.state {
        case .needsProfile, .ready: true
        case .bootstrapping, .needsSignIn: false
        }
    }

    /// The user picker is up: at launch, or opened from Settings.
    var needsHomeUserSelection: Bool { drivingSession.state == .needsProfile }

    /// Resolves the driving account's users after launch or sign-in
    /// (`AccountSession.bootstrap`).
    func bootstrapHomeSession() async throws {
        try await drivingSession.bootstrap()
    }

    /// Opens on the cached user without the network
    /// (`AccountSession.restoreOffline`).
    @discardableResult
    func restoreOfflineHomeSession() -> Bool {
        drivingSession.restoreOffline()
    }

    /// The session runs on a cached user that the account has not confirmed.
    var isUsingOfflineHomeSession: Bool { drivingSession.isUsingOfflineSession }

    /// The offline profile may play its downloads but never reach a server
    /// (`AccountSession.offlineSessionIsLocalOnly`).
    var offlineSessionIsLocalOnly: Bool { drivingSession.offlineSessionIsLocalOnly }

    // MARK: - Scope

    /// The active profile's storage scope string; nil while there is none.
    var activeProfileID: String? { drivingSession.derivedScopeID }

    /// The storage scope of the active profile; nil while there is none.
    var profileScope: ProfileScope? { activeProfileID.map(ProfileScope.init(id:)) }

    /// The scope that adopts data written before profiles existed.
    var primaryProfileID: String? { drivingSession.ownerScopeID }

    var shouldAdoptLegacyProfileData: Bool { drivingSession.adoptsLegacyProfileData }

    // MARK: - Profiles

    /// The driving account's profiles, for the picker.
    var profiles: [Profile] { drivingSession.profiles }

    /// The active profile, when the account has a user list.
    var activeProfile: Profile? { drivingSession.activeUser }

    /// More than one profile to switch between.
    var canSwitchProfiles: Bool { drivingSession.canSwitchProfiles }

    /// What a protected profile asks for: a Plex Home PIN, or a password.
    var profileSecret: ProfileSecretKind { drivingSession.profileSecret }

    /// The Settings section that lists the profiles.
    var profilesSectionTitle: String { drivingSession.profilesTitle }

    /// The account can open on a remembered profile or ask at every launch.
    var offersAutomaticProfileSignIn: Bool { drivingSession.offersAutomaticSignIn }

    /// Every set persists the choice.
    var automaticHomeSignIn: Bool {
        get { drivingSession.automaticSignIn }
        set { drivingSession.automaticSignIn = newValue }
    }

    /// Switches the active profile. `secret` is sent only in the switch
    /// request; the session tears the server sessions down when the active
    /// credential changes.
    func switchProfile(_ profile: Profile, secret: String?, remember: Bool) async throws {
        try await drivingSession.switchProfile(profile, secret: secret, remember: remember)
    }

    /// Shows the picker without leaving the current profile.
    func requestHomeUserSelection() {
        drivingSession.requestProfileSelection()
    }

    /// Dismisses a picker opened from Settings.
    func cancelHomeUserSelection() {
        drivingSession.cancelProfileSelection()
    }

    // MARK: - Account

    /// The driving account's product name ("Plex", "Jellyfin"), for the
    /// account rows and the sign-out prompt.
    var accountProductName: String { primaryAccount.account.displayName }

    /// The account lives on a website Dusk can link to (plex.tv).
    var hasOnlineAccount: Bool { drivingSession.hasOnlineAccount }
}

/// The pool side of every account session (`AccountSessionHost`).
extension MediaService: AccountSessionHost {
    func accountUserWillChange() {
        tearDownServerSessions()
    }

    func accountOpensLocalOnly() {
        pool.clear(forgetCredentials: false)
    }

    var hasServerSession: Bool { pool.primary != nil }
}
