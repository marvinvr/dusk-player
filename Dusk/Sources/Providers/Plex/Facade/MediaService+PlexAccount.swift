import Foundation

/// The Plex account glue on the facade: the Plex accounts and their routers,
/// the plex.tv fresh-sign-in retry, and the persisted names and request
/// constants. Each account's credentials and Plex Home are its session's
/// (`PlexAccountSession`); the facade reads them through the session names
/// (`MediaService+Session`).
extension MediaService {
    /// The install's Plex accounts (`PlexAccountDirectory`).
    var plexAccounts: PlexAccountDirectory {
        guard let factory = providers.factories.lazy.compactMap({ $0 as? PlexProviderFactory }).first else {
            preconditionFailure("Every MediaService registers the Plex provider")
        }
        return factory.directory
    }

    var client: PlexClient { plexAccounts.client }

    /// The Plex account plex.tv requests without a server go through: the
    /// driving account when it is Plex, else the first signed-in Plex
    /// account, else `plex`.
    var plexTVAccount: PlexAccountProvider {
        if let driving = drivingAccount as? PlexAccountProvider { return driving }
        return signedInAccounts.lazy.compactMap { $0 as? PlexAccountProvider }.first ?? plexAccounts.legacy
    }

    /// The Plex account that brought `serverID` (nil: the primary server):
    /// its router sends, retries and heals that server's requests.
    func plexProvider(owning serverID: String?) -> PlexAccountProvider {
        let id = serverID?.nilIfEmpty ?? (try? resolveServerID(nil))
        guard let id else { return plexTVAccount }
        return owningAccount(forServer: id) as? PlexAccountProvider
            ?? plexAccounts.account(forServerOf: pool.accountID(forServer: id))
    }

    /// The routed send of the Plex account that brought `serverID`.
    func plexRouter(forServer serverID: String?) -> PlexServerRouter {
        plexProvider(owning: serverID).router
    }

    /// The plex.tv user, for the account row: the driving Plex account's.
    var signedInUser: AccountUser? { signedInUser(of: drivingAccount) }

    /// A Plex account's plex.tv user, as its watch history or bootstrap last
    /// read it; nil for an account of another provider.
    func signedInUser(of account: any MediaAccountProvider) -> AccountUser? {
        guard let plex = account as? PlexAccountProvider else { return nil }
        if let user = plex.state.currentUser {
            return AccountUser(username: user.username, title: user.title, friendlyName: user.friendlyName, thumb: user.thumb, email: user.email)
        }
        // Another account before its bootstrap has read who it is: as the
        // sign-in recorded it.
        guard !isDriving(account), plex.state.activeHomeUser == nil,
              let identity = plex.plexSession.storedIdentity else { return nil }
        return AccountUser(username: nil, title: identity.name, friendlyName: nil, thumb: identity.thumb, email: nil)
    }

    /// Stores the credential of a Plex sign-in on the first Plex account.
    /// Another account's credential starts over: every server and the
    /// previous account's Plex Home go.
    func setAuthToken(_ token: String) {
        plexAccounts.legacy.plexSession.signIn(token: token) {
            tearDownServerSessions(forgetServers: true)
        }
    }

    /// Whether the WAN path is up, as the connection coordinator last saw it.
    /// While it is down, plex.tv requests of every Plex account's Home
    /// bootstrap fail fast.
    var bootstrapNetworkAvailable: Bool {
        get { plexAccounts.network.isAvailable }
        set { plexAccounts.network.isAvailable = newValue }
    }

    // MARK: - Fresh sign-in retry

    /// A token of the plex.tv account (`plexTVAccount`) was issued moments ago.
    var isAuthenticationFresh: Bool { plexTVAccount.isAuthenticationFresh }

    /// The token of the account that brought `serverID` was issued moments ago.
    func isAuthenticationFresh(forServer serverID: String) -> Bool {
        plexProvider(owning: serverID).isAuthenticationFresh
    }

    func retryAfterFreshAuthentication<T>(
        forServer serverID: String? = nil,
        attempts: Int? = nil,
        delay: Duration = .seconds(1),
        _ operation: () async throws -> T
    ) async throws -> T {
        let account = serverID.map { plexProvider(owning: $0) } ?? plexTVAccount
        return try await account.retryAfterFreshAuthentication(attempts: attempts, delay: delay, operation)
    }

    func shouldRetryAfterFreshAuthentication(_ error: Error) -> Bool {
        plexTVAccount.shouldRetryAfterFreshAuthentication(error)
    }

    // MARK: - Persisted names and constants

    static var plexTVBase: String { PlexAccountProvider.plexTVBase }
    /// Kept at the legacy name so existing users' linked-account credential
    /// migrates without requiring another sign-in.
    static let keychainTokenKey = PlexAccountProvider.keychainTokenKey
    static let keychainActiveHomeTokenKey = PlexAccountProvider.keychainActiveHomeTokenKey
    static let defaultsClientIDKey = "PlexClientIdentifier"
    // The four keys below are the single-server layout. Nothing writes them any
    // more: they are read once by `migrateLegacySingleServerState()` and then
    // deleted, and `ServerPool` reuses their names as the prefix of its
    // per-server keys ("PlexServerURL.<id>", …) so an install keeps one
    // recognisable namespace.
    static let keychainServerTokenKey = "PlexServerAuthToken"
    static let defaultsServerURLKey = "PlexServerURL"
    static let defaultsServerDataKey = "PlexServerData"
    static let defaultsLastGoodConnectionURIKey = "PlexLastGoodConnectionURI"
    /// Legacy selection, still read by `ServerPriorityStore` to seed the first
    /// priority order. Only sign-out removes it.
    static let defaultsServerIDKey = "PlexServerID"
    static let defaultsActiveHomeUserDataKey = PlexAccountProvider.defaultsActiveHomeUserDataKey
    static let defaultsAutomaticHomeSignInKey = PlexAccountProvider.defaultsAutomaticHomeSignInKey
    static let defaultsHomeMigrationCompletedKey = PlexAccountProvider.defaultsHomeMigrationCompletedKey
    static let defaultsPrimaryProfileIDKey = PlexAccountProvider.defaultsPrimaryProfileIDKey
    /// The shared session's whole-request budget (`PlexClient.session`).
    static let requestResourceTimeout: TimeInterval = PlexClient.requestResourceTimeout
}
