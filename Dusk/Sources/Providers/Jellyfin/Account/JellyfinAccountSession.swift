import Foundation

/// The Jellyfin account's session (`AccountSession`, docs/accounts/
/// equal-accounts-plan.md §4.1) over `JellyfinAccountProvider`: the active
/// saved user, Switch User between the saved users of the account's server,
/// and that one server. The facade reads Switch User from the driving
/// account only; any other Jellyfin account stays on its active user.
///
/// Nothing to bootstrap: a saved user is ready as soon as it is loaded, and
/// the connect pass re-reads it (`refreshActiveUser`). No offline restore and
/// no automatic sign-in choice: a Jellyfin user always reopens as itself.
///
/// One per provider (`userSession`), alive while signed out too.
@MainActor
final class JellyfinAccountSession: AccountSession {
    /// Set by the provider when it is built.
    weak var account: JellyfinAccountProvider?
    private weak var host: (any AccountSessionHost)?

    func attach(host: any AccountSessionHost) {
        self.host = host
        // The unbound sign-in account stands for every account built later
        // (the facade before the roster attached only it).
        if let account, account.serverID == nil {
            account.directory?.attach(host: host)
        }
    }

    private var activeRecord: JellyfinAccountRecord? {
        guard let account, let record = account.state.activeRecord,
              account.state.tokens[record.id] != nil else { return nil }
        return record
    }

    private var profilesProvider: JellyfinProfiles? {
        account.map(JellyfinProfiles.init(account:))
    }

    // MARK: - State

    /// Ready while a user is active; the picker is Switch User's. A user
    /// whose token the server refused, or an account with no usable user,
    /// needs a sign-in; the cached user keeps the scope meanwhile.
    var state: AccountSessionState {
        guard let account, account.serverID == nil || account.state.activeRecord != nil else { return .needsSignIn }
        if account.state.activeUserNeedsSignIn { return .needsSignIn }
        return account.needsProfileSelection ? .needsProfile : .ready
    }

    /// The account still holds a saved user of its server, one whose token
    /// the server refused included. false once `signOut()` forgot them.
    var isSignedIn: Bool {
        account?.state.records.contains { account?.state.tokens[$0.id] != nil } ?? false
    }

    // MARK: - Identity

    var accountIdentity: String? { activeRecord?.serverID }

    var activeUserID: String? { activeRecord?.userID }

    /// `jellyfin-<server>-<user>`.
    var derivedScopeID: String? { account?.activeProfileID }

    var ownerScopeID: String? { nil }

    var adoptsLegacyProfileData: Bool { false }

    var hasOnlineAccount: Bool { false }

    // MARK: - Bootstrap

    func bootstrap() async throws {}

    @discardableResult func restoreOffline() -> Bool { false }

    var isUsingOfflineSession: Bool { false }

    var offlineSessionIsLocalOnly: Bool { false }

    // MARK: - Users

    var profilesTitle: String { "Users" }

    var profiles: [Profile] { profilesProvider?.all ?? [] }

    var activeUser: Profile? { profilesProvider?.current }

    /// Not while the active user needs a sign-in (plan §4.3).
    var canSwitchProfiles: Bool {
        guard account?.state.activeUserNeedsSignIn != true else { return false }
        return profilesProvider?.canSwitch ?? false
    }

    var profileSecret: ProfileSecretKind { .password }

    /// `remember` does not apply: every saved user reopens as itself.
    func switchProfile(_ profile: Profile, secret: String?, remember: Bool) async throws {
        guard let account else { throw MediaServiceError.notAuthenticated }
        let previous = derivedScopeID
        try await account.switchProfile(profile, secret: secret)
        if derivedScopeID != previous {
            // Server sessions carry the previous user's token.
            host?.accountUserWillChange()
        }
    }

    func requestProfileSelection() {
        account?.requestProfileSelection()
    }

    func cancelProfileSelection() {
        account?.cancelProfileSelection()
    }

    var offersAutomaticSignIn: Bool { false }

    var automaticSignIn: Bool {
        get { true }
        set {}
    }

    // MARK: - Servers

    var hasActiveCredential: Bool { activeRecord != nil && account?.state.activeUserNeedsSignIn != true }

    /// The server's address is stored with the user: nothing to wait for.
    var canDiscoverServers: Bool { true }

    var accountServerID: String? { storedServers().first?.clientIdentifier }

    func refreshActiveUser() async throws {
        guard let account else { return }
        do {
            try await account.refresh()
        } catch MediaServiceError.unauthorized {
            // The revoked user needs a sign-in; its sessions carried its token.
            host?.accountUserWillChange()
            throw MediaServiceError.unauthorized
        }
    }

    /// The active user's server, from what is stored: no round trip.
    func discoverServers() async throws -> [AccountServer] {
        storedServers()
    }

    func storedServers() -> [AccountServer] {
        account?.accountServers() ?? []
    }

    // MARK: - Sign-out

    /// Forgets this account's saved users here at once; each is logged out
    /// on the server in the background (best effort). Other Jellyfin
    /// accounts are untouched.
    func signOut() {
        guard let account else { return }
        let logout = account.forgetAllUsers()
        Task { await logout() }
    }
}
