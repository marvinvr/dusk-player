import Foundation

/// The Plex account glue on the facade: the Plex sign-in's end, the plex.tv
/// fresh-sign-in retry, and the persisted names and request constants. The
/// account's credentials and Plex Home are its session's
/// (`PlexAccountSession`); the facade reads them through the session names
/// (`MediaService+Session`).
extension MediaService {
    /// The Plex account. One per install until J-13 links others.
    var plexAccount: PlexAccountProvider {
        accountProvider as! PlexAccountProvider
    }

    var client: PlexClient { plexAccount.client }

    /// The plex.tv user, for the account row.
    var signedInUser: AccountUser? {
        plexAccount.state.currentUser.map {
            AccountUser(username: $0.username, title: $0.title, friendlyName: $0.friendlyName, thumb: $0.thumb, email: $0.email)
        }
    }

    /// Stores the credential of a Plex sign-in. Another account's credential
    /// starts over: every server and the previous account's Plex Home go.
    func setAuthToken(_ token: String) {
        plexAccount.plexSession.signIn(token: token) {
            tearDownServerSessions(forgetServers: true)
        }
    }

    /// Whether the WAN path is up, as the connection coordinator last saw it.
    /// While it is down, plex.tv requests of the Home bootstrap fail fast.
    var bootstrapNetworkAvailable: Bool {
        get { plexAccount.state.bootstrapNetworkAvailable }
        set { plexAccount.state.bootstrapNetworkAvailable = newValue }
    }

    // MARK: - Fresh sign-in retry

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
    static let authenticationPropagationRetryWindow = PlexAccountProvider.authenticationPropagationRetryWindow
    static let authenticationPropagationRetryAttempts = PlexAccountProvider.authenticationPropagationRetryAttempts
    /// The shared session's whole-request budget (`PlexClient.session`).
    static let requestResourceTimeout: TimeInterval = PlexClient.requestResourceTimeout
}
