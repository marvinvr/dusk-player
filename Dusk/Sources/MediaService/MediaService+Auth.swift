import Foundation
import OSLog

/// Sign-in, sign-out and the fresh-sign-in retry. The Plex calls and the
/// account credential are `PlexAccountProvider`'s; this keeps the state
/// transitions (teardown on an account change, the Home reset) in one place.
extension MediaService {
    /// The sign-in host's flows, in registry order.
    var signInFlows: [any SignInFlow] { accounts.signInFlows }

    /// The primary account's own session when that account runs one: every
    /// provider but Plex, whose Plex Home state the facade runs (`+Home`).
    /// nil while Plex is signed in, and while nobody is.
    var accountSession: (any AccountSession)? {
        guard primaryAccountToken == nil else { return nil }
        return accounts.primaryProvider?.session
    }

    /// The primary account: the one with its own session, else Plex's.
    var primaryAccount: any MediaAccountProvider {
        if accountSession != nil, let provider = accounts.primaryProvider { return provider }
        return accountProvider
    }

    /// The signed-in account's product name ("Plex", "Jellyfin"), for the
    /// account rows and the sign-out prompt.
    var accountProductName: String { primaryAccount.account.displayName }

    /// The account lives on a website Dusk can link to (plex.tv). A Jellyfin
    /// user exists only on its server.
    var hasOnlineAccount: Bool { accountSession == nil }

    // MARK: - Accounts
    //
    // The verbs of equal accounts (docs/accounts/equal-accounts-plan.md §4.3,
    // §5). Their bodies are interim (EA-00): each does what the app did before
    // the roster, so Settings and Add Server can be built against them. EA-02
    // makes them real on `AccountRoster`.

    /// The signed-in accounts, driving account first, for Settings: the
    /// primary account, then the active profile's linked accounts.
    var accountRows: [AccountRow] {
        guard isAuthenticated else { return [] }
        let primary = AccountRow(
            id: primaryAccount.account.id,
            userName: primaryAccountUserName,
            productName: accountProductName,
            serverName: accountSession?.accountServers().first?.name,
            isDriving: true,
            needsSignIn: false,
            managesOnlineAccount: hasOnlineAccount
        )
        let linked = linkedServers()
        let linkedRows = linkedAccountIDs.map { accountID in
            let holder = linkingProviders.first { $0.linkedAccountIDs.contains(accountID) }
            return AccountRow(
                id: accountID,
                userName: nil,
                productName: (holder as? any MediaAccountProvider)?.account.displayName ?? accountProductName,
                serverName: linked.first { $0.accountID == accountID }?.server.name,
                isDriving: false,
                needsSignIn: false,
                managesOnlineAccount: false
            )
        }
        return [primary] + linkedRows
    }

    /// The product a server belongs to ("Plex", "Jellyfin"), for copy about
    /// that server. nil, or a server Dusk does not know: the signed-in
    /// account's product, as before.
    func productName(forServer serverID: String?) -> String {
        guard let serverID = serverID?.nilIfEmpty,
              pool.server(for: serverID) != nil
                || providers.factories.contains(where: { $0.ownsServer(serverID) }) else {
            return accountProductName
        }
        let kind = providers.kind(for: serverID, registry: serverRegistry)
        return providers.factory(for: kind)?.makeSignInFlow().productName ?? accountProductName
    }

    /// Adds a signed-in account. Throws `AccountRosterError.duplicate` for an
    /// account already in Dusk.
    ///
    /// Interim: only the first sign-in of a Plex account works, as before the
    /// roster. Every other result throws `AccountRosterError.unsupported`
    /// without storing anything; Jellyfin still completes through its own
    /// flow (`completeJellyfinSignIn`, `linkJellyfinAccount`).
    func addAccount(_ result: SignInResult) async throws {
        guard !isAuthenticated else {
            // A Jellyfin account's identity is its server: refused when that
            // server is in Dusk already, as Add Server does today.
            if result.kind == .jellyfin, hasServer(result.identity) {
                throw AccountRosterError.duplicate
            }
            throw AccountRosterError.unsupported
        }
        switch result.kind {
        case .plex:
            setAuthToken(result.credential)
        case .jellyfin:
            throw AccountRosterError.unsupported
        }
    }

    /// Signs out of one account; its servers leave Dusk. Removing the last
    /// account is signing out. Deletes no downloads or other profile data.
    ///
    /// Interim: the primary account signs out of everything, as before the
    /// roster; a linked account is removed with its servers.
    func removeAccount(_ accountID: String) async {
        if accountID == primaryAccount.account.id {
            signOutOfEverything()
            return
        }
        guard let serverID = linkedServers().first(where: { $0.accountID == accountID })?.server.clientIdentifier else {
            return
        }
        await removeLinkedServer(serverID)
    }

    /// Signs out of every account and returns to sign-in.
    func signOutOfEverything() {
        signOut()
    }

    /// The primary account's user, for its row: the plex.tv account's name,
    /// else the active profile's.
    private var primaryAccountUserName: String? {
        if hasOnlineAccount, let user = signedInUser,
           let name = user.title?.nilIfEmpty ?? user.friendlyName?.nilIfEmpty ?? user.username?.nilIfEmpty {
            return name
        }
        return activeProfile?.displayName
    }

    /// The end of the Plex sign-in flow: the account it signed in to and the
    /// credential it obtained. Jellyfin's flow ends in
    /// `completeJellyfinSignIn`, because its account is more than a token.
    func completeSignIn(_ account: StoredAccount, credential: String) {
        switch account.kind {
        case .plex:
            setAuthToken(credential)
        case .jellyfin:
            assertionFailure("Jellyfin sign-in completes through completeJellyfinSignIn")
        }
    }

    func setAuthToken(_ token: String) {
        let normalizedToken = token.nilIfEmpty
        if primaryAccountToken != normalizedToken {
            tearDownServerSessions(forgetServers: true)
            currentUser = nil
            resetHomeSession(clearPreference: true)
        }
        primaryAccountToken = normalizedToken
        activeAccountToken = normalizedToken
        authTokenUpdatedAt = Date()

        plexAuthLogger.notice("Stored new Plex auth token and opened bootstrap retry window")

        plexAccount.saveCredential(primaryAccountToken)
    }

    func clearAuthToken() {
        plexAccount.clearCredential()
        resetHomeSession(clearPreference: true)
        plexAuthLogger.notice("Cleared Plex auth token")
    }

    func signOut() {
        tearDownServerSessions(forgetServers: true)
        // Linked accounts belong to the account signing out (04 §7.3).
        if !linkingProviders.allSatisfy({ $0.linkedAccountIDs.isEmpty }) {
            Task { await unlinkAllAccounts() }
        }
        if let accountSession {
            Task { await accountSession.signOutAll() }
            return
        }
        clearAuthToken()
    }

    var isAuthenticationFresh: Bool { plexAccount.isAuthenticationFresh }

    func retryAfterFreshAuthentication<T>(
        attempts: Int? = nil,
        delay: Duration = .seconds(1),
        _ operation: () async throws -> T
    ) async throws -> T {
        try await plexAccount.retryAfterFreshAuthentication(attempts: attempts, delay: delay, operation)
    }

    func shouldRetryAfterFreshAuthentication(_ error: Error) -> Bool {
        plexAccount.shouldRetryAfterFreshAuthentication(error)
    }

    private func resetHomeSession(clearPreference: Bool) {
        homeUsers = []
        activeHomeUser = nil
        primaryProfileID = nil
        homeBootstrapCompleted = false
        isUsingOfflineHomeSession = false
        homeSelectionRequested = false
        hasRememberedHomeUserToken = false
        plexAccount.storage.secrets.delete(key: Self.keychainActiveHomeTokenKey)
        plexAccount.storage.defaults.removeObject(forKey: Self.defaultsActiveHomeUserDataKey)
        plexAccount.storage.defaults.removeObject(forKey: Self.defaultsHomeMigrationCompletedKey)
        plexAccount.storage.defaults.removeObject(forKey: Self.defaultsPrimaryProfileIDKey)
        if clearPreference {
            automaticHomeSignIn = true
            plexAccount.storage.defaults.removeObject(forKey: Self.defaultsAutomaticHomeSignInKey)
        }
    }
}
