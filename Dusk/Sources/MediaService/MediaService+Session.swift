import Foundation

/// Where the app's session stands (docs/accounts/equal-accounts-plan.md
/// §4.3): the driving account's. `ContentView` routes on it: sign-in, the
/// bootstrap screen, the profile picker, or the app.
enum SessionState: Sendable, Hashable {
    /// No account is signed in.
    case signedOut
    /// Signed in; the driving account's profiles are still being resolved,
    /// or it needs a new sign-in as the only account (the recovery screen).
    case bootstrapping
    /// The driving account has several profiles and one has to be chosen.
    case needsProfile
    /// A profile is active; the app shell mounts.
    case ready
}

/// The app-wide storage scope: the stored profile of the driving user
/// (`ProfileStore`). Downloads, IPTV sources, Trakt, Seerr, pinned playlists
/// and remembered tracks are filed under `id`, which is `activeProfileID`.
struct ProfileScope: Sendable, Hashable {
    let id: String
}

/// The session names the app reads (docs/accounts/equal-accounts-plan.md
/// §4.3): each forwards to the driving account's session (`AccountSession`),
/// whatever provider it is. The provider's own machine behind them (Plex Home,
/// Jellyfin's Switch User) lives with the provider.
extension MediaService {
    // The driving account (`drivingAccount`, `drivingSession`) is the
    // roster's first signed-in account (`MediaService+Accounts`).

    /// An account is signed in.
    var isAuthenticated: Bool { !signedInAccounts.isEmpty }

    // MARK: - Session state

    /// What `ContentView` shows: one value instead of `isAuthenticated`,
    /// `homeBootstrapCompleted` and `needsHomeUserSelection`.
    ///
    /// A driving account that needs a new sign-in (a revoked credential) keeps
    /// the app up while another account can carry it; as the only account it
    /// is the recovery screen (`bootstrapHomeSession` throws).
    var sessionState: SessionState {
        guard isAuthenticated else { return .signedOut }
        switch drivingSession.state {
        case .bootstrapping: return .bootstrapping
        case .needsSignIn: return drivingAccountNeedsSignInWithOthers ? .ready : .bootstrapping
        case .needsProfile: return .needsProfile
        case .ready: return .ready
        }
    }

    var isSessionReady: Bool {
        sessionState == .ready && activeProfileID != nil
    }

    /// The driving account has resolved its users (a user is active, or one
    /// has to be chosen). Playback, Siri and downloads wait for it.
    var homeBootstrapCompleted: Bool {
        switch drivingSession.state {
        case .needsProfile, .ready: true
        case .bootstrapping: false
        case .needsSignIn: drivingAccountNeedsSignInWithOthers
        }
    }

    /// The user picker is up: at launch, or opened from Settings.
    var needsHomeUserSelection: Bool { drivingSession.state == .needsProfile }

    /// Resolves the driving account's users after launch or sign-in
    /// (`AccountSession.bootstrap`).
    ///
    /// A driving account that needs a new sign-in throws, as the only
    /// account, so `ContentView` shows its recovery screen; with another
    /// account the app stays up on the active profile.
    func bootstrapHomeSession() async throws {
        let session = drivingSession
        if session.state == .needsSignIn {
            guard drivingAccountNeedsSignInWithOthers else { throw MediaServiceError.unauthorized }
            return
        }
        do {
            try await session.bootstrap()
        } catch MediaServiceError.unauthorized where drivingAccountNeedsSignInWithOthers {
            // Refused while bootstrapping, beside another account: the app
            // opens on the active profile with this account marked.
            return
        }
        recordActiveProfile()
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
    /// The stored profile of the driving user (`ProfileStore`), else the
    /// scope its account derives, which is the one 1.9 used
    /// (`storedOrDerivedScopeID`). Not a user id: after a takeover the scope
    /// stays while the driving user changes.
    var activeProfileID: String? { storedOrDerivedScopeID }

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
    var canSwitchProfiles: Bool {
        let session = drivingSession
        return session.state != .needsSignIn && session.canSwitchProfiles
    }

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
        recordActiveProfile()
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
    var accountProductName: String { drivingAccount.account.displayName }

    /// The account lives on a website Dusk can link to (plex.tv).
    var hasOnlineAccount: Bool { drivingSession.hasOnlineAccount }
}
