import Foundation

/// Where one account's session stands (docs/accounts/equal-accounts-plan.md
/// §4.1). The app-wide `SessionState` is the driving account's, read from
/// this; another account in any state never gates the app.
enum AccountSessionState: Sendable, Hashable {
    /// Signed in; the account's users are still being resolved.
    case bootstrapping
    /// A user has to be chosen: at launch, or because the picker was asked
    /// for from Settings.
    case needsProfile
    /// A user is active.
    case ready
    /// The stored credential no longer works (revoked, expired). The account
    /// stays in the roster and its servers show as not signed in until the
    /// user signs in again; nothing is removed automatically. As the only
    /// account it is the recovery screen; with another account the app stays
    /// up (`MediaService+Session`).
    case needsSignIn
}

/// One signed-in account's session, the same shape for every provider
/// (docs/accounts/equal-accounts-plan.md §4.1): Plex's
/// (`PlexAccountSession`, its Plex Home machine) and Jellyfin's
/// (`JellyfinAccountSession`). Each account provider has exactly one, alive
/// while signed out too (`MediaAccountProvider.session`).
///
/// The session owns the account's users, its credentials and the discovery
/// of its servers. The facade owns the pool: a session asks it, through its
/// `AccountSessionHost`, to tear the server sessions down when the active
/// user's credential changes. Only the driving account's session decides
/// `SessionState` and the storage scope; the facade's session names
/// (`MediaService+Session`) forward to it.
@MainActor
protocol AccountSession: AnyObject {
    var state: AccountSessionState { get }

    /// Hands the session the pool side of the app it runs in. Called once,
    /// when the service is built.
    func attach(host: any AccountSessionHost)

    /// The account holds a sign-in on this device: a credential, even one
    /// the service has since revoked (`.needsSignIn`). An account that holds
    /// none reads as signed out, whatever the roster says.
    var isSignedIn: Bool { get }

    // MARK: Identity

    /// Who the account is, stable across sign-out and sign-in: the Plex
    /// account uuid, the Jellyfin server id. nil until first learned: a
    /// container from before the roster holds none, so an offline first
    /// launch has no identity.
    var accountIdentity: String? { get }
    /// `accountIdentity`, asked of the service when it is not known yet (an
    /// install from before the roster that has not been online since); nil
    /// when it cannot be learned now.
    func resolveAccountIdentity() async -> String?
    /// The active user, as the user part of the driving key
    /// (`ProfileDriverKey`). Set without a Plex Home too, where
    /// `activeUser` is nil. nil while no user is active.
    var activeUserID: String? { get }
    /// The storage scope the active user had before stored profiles: Plex's
    /// whole fallback chain (Home member, else the signed-in user's uuid,
    /// else the owner's scope), Jellyfin's `jellyfin-<server>-<user>`.
    /// A new stored profile is minted with this string, and it is the scope
    /// as long as no driving key can be formed. nil while no user is active.
    /// Stays set while the picker is open from Settings.
    var derivedScopeID: String? { get }
    /// The scope of the account owner (Plex's `PlexPrimaryProfileID`): the
    /// profile that adopts data written before profiles existed. nil when
    /// the provider has no such notion.
    var ownerScopeID: String? { get }
    /// The owner is active, as confirmed online, so data written before
    /// profiles existed (downloads and offline actions without a scope) is
    /// filed under `ownerScopeID`. Always false without an owner.
    var adoptsLegacyProfileData: Bool { get }
    /// The account lives on a website Dusk links to (plex.tv): Settings
    /// offers to manage or delete it there. A Jellyfin user exists only on
    /// its server.
    var hasOnlineAccount: Bool { get }

    // MARK: Bootstrap

    /// Resolves the account's users after launch or sign-in, and restores
    /// the remembered one when it may sign in by itself. A transport failure
    /// is not a sign-out. Returns at once for an account with nothing to
    /// resolve (it is never `.bootstrapping`).
    func bootstrap() async throws
    /// Opens on the cached user without the network (offline launch, local
    /// downloads). false when that user may not open offline.
    @discardableResult func restoreOffline() -> Bool
    /// The session runs on a cached user that the server has not confirmed.
    var isUsingOfflineSession: Bool { get }
    /// That cached user may play downloads only: servers stay away until the
    /// account answers again.
    var offlineSessionIsLocalOnly: Bool { get }

    // MARK: Users

    /// The Settings section that lists the users ("Plex Home", "Users").
    var profilesTitle: String { get }
    var profiles: [Profile] { get }
    /// The active user, when the account has a user list (a Plex account
    /// without a Home has none).
    var activeUser: Profile? { get }
    /// More than one user to switch between.
    var canSwitchProfiles: Bool { get }
    /// What a protected user asks for.
    var profileSecret: ProfileSecretKind { get }
    /// Makes `profile` the active user. `secret` goes only into this request.
    /// `remember`: the user opens by itself next launch (where the provider
    /// offers that). A switch that changes whose credential is active asks
    /// the host to tear the server sessions down.
    func switchProfile(_ profile: Profile, secret: String?, remember: Bool) async throws
    /// Shows the user picker without leaving the current user.
    func requestProfileSelection()
    /// Dismisses a picker opened from Settings; a picker shown because no
    /// user is active stays.
    func cancelProfileSelection()
    /// The account can open on a remembered user or ask at every launch
    /// (Plex Home). Others always reopen on their last user.
    var offersAutomaticSignIn: Bool { get }
    /// Setting it persists the choice. Always true where it is not offered.
    var automaticSignIn: Bool { get set }

    // MARK: Servers

    /// The account holds a credential for its own service: the active
    /// user's, or the owner's while a Plex Home member is being chosen.
    /// Account-level features (the watchlist) need one.
    var hasActiveCredential: Bool { get }
    /// The account lets `discoverServers()` and a server's re-authorization
    /// run now: a Plex Home waits while a member is being chosen. An account
    /// that holds its server's address itself never waits. A connect pass
    /// also needs `hasActiveCredential` and no picker up.
    var canDiscoverServers: Bool { get }
    /// The account's one server, for an account that is a single server it
    /// holds itself (Jellyfin): a request that names no server goes there,
    /// and recovering it reconnects its stored address. nil for an account
    /// whose servers a directory lists (plex.tv): a request without a server
    /// follows the pool's highest-priority one, and recovering a server asks
    /// the directory again.
    var accountServerID: String? { get }
    /// Re-reads what the service says about the active user before a connect
    /// pass (permissions, name). Throws `MediaServiceError.unauthorized` when
    /// the service revoked that user's credential; the session has then
    /// moved off that user and asked the host to tear the server sessions
    /// down. A transport failure is not an error. Plex's Home bootstrap reads
    /// the same, so it has nothing to do here.
    func refreshActiveUser() async throws
    /// Every server the active user can use, asked of the account's service.
    func discoverServers() async throws -> [AccountServer]
    /// The servers this account remembers, for a launch or a pass whose
    /// discovery failed: each with its credential, or with the server token
    /// the pool stored for it. Never reaches the network.
    func storedServers() -> [AccountServer]

    // MARK: Sign-out

    /// Forgets the account's credentials and users on this device at once,
    /// and ends its session on its service in the background where there is
    /// one. Stored profiles, downloads and other scope-keyed data stay. The
    /// facade tears the server sessions down first.
    func signOut()
}

extension AccountSession {
    var isSignedIn: Bool { hasActiveCredential || state == .needsSignIn }

    func resolveAccountIdentity() async -> String? { accountIdentity }
}

/// The pool side of the app an `AccountSession` runs in (the facade). A
/// session reaches the pool only through this, at the points its own state
/// machine decides.
@MainActor
protocol AccountSessionHost: AnyObject {
    /// The active user's credential is about to change (a switch, a revoked
    /// token, a Plex Home that turned out to need a choice): every server
    /// session carries the old one, so all of them go.
    func accountUserWillChange()
    /// The account opens offline on a user that never signed in: no server
    /// may be used with it. Live sessions close; their stored credentials
    /// stay for the next online launch.
    func accountOpensLocalOnly()
    /// A server session exists (restored from the last launch, or connected).
    var hasServerSession: Bool { get }
}
