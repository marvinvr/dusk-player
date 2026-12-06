import Foundation
import OSLog

@MainActor
@Observable
final class MediaService {
    // MARK: - Account
    //
    // The session names (`isAuthenticated`, `sessionState`, `activeProfileID`,
    // `profiles`, …) forward to the driving account's session
    // (`MediaService+Session`).

    /// Cached account library order (plex.tv `experience` setting) plus the
    /// connected server's sections. See `MediaService+LibraryOrder`.
    let libraryOrder = LibraryOrderStore()

    /// The account's video playlists on every connected server. See
    /// `MediaService+Playlists`.
    let playlists = PlaylistStore()

    /// The playlists pinned to Home for each profile. See `PinnedPlaylistStore`.
    let pinnedPlaylists = PinnedPlaylistStore()

    /// The account's Plex Watchlist (plex.tv). See `MediaService+Watchlist`.
    let watchlist = WatchlistStore()

    /// Every server this account can use and the live session with each one.
    /// Everything that talks to a server resolves through here.
    let pool = ServerPool()

    /// The user's server order and per-server on/off switch.
    let serverPriority = ServerPriorityStore()

    /// Which items on different servers are the same content. Filled by the
    /// merge layers, read by playback to fall back to another server.
    let alternates = ContentAlternatesIndex()

    /// Per-server recovery bookkeeping. Owned by `MediaService+Servers`
    /// (`recoverServer(serverID:)`) — nothing else may touch these.
    @ObservationIgnored var serverRecoveryTasks: [String: Task<ServerSession, Error>] = [:]
    @ObservationIgnored var serverRecoveryCooldowns: [String: Date] = [:]
    /// The background Home bootstraps of accounts that do not drive, by
    /// account id (`bootstrapInBackground`).
    @ObservationIgnored var accountBootstrapTasks: [String: Task<Void, Never>] = [:]
    /// The server ids each account's last discovery this launch listed, in
    /// its order (`noteDiscovery`), for a hand-over while it cannot be asked
    /// and for ranking an added account's servers after it.
    @ObservationIgnored var listedServerIDs: [String: [String]] = [:]

    @ObservationIgnored var streamSelectionWriteTask: Task<Void, Error>?

    /// The provider factories. The roster restores its accounts and the pool
    /// builds each session's server provider with them.
    let providers: ProviderRegistry
    /// The accounts signed in on this device, in order; the first one drives
    /// Switch User and the session gate (docs/accounts/equal-accounts-plan.md
    /// §4.1). See `MediaService+Accounts`.
    let accounts: AccountRoster
    /// Which storage scope opens for which driving user (`DuskProfiles.v1`).
    @ObservationIgnored let profileStore: ProfileStore
    /// The first Plex account (`plex`): the session that drives while nobody
    /// is signed in. Every other account comes from the roster.
    let signedOutAccount: any MediaAccountProvider
    /// Each account's side of the pool (`AccountSessionHost`), by account id.
    /// Sessions hold their host weakly; these keep them alive.
    @ObservationIgnored var accountHosts: [String: AccountPoolHost] = [:]
    /// The accounts `signedInAccounts` last listed, with what they were
    /// listed from (`SignedInAccountsKey`).
    @ObservationIgnored var signedInAccountsCache: (key: SignedInAccountsKey, accounts: [any MediaAccountProvider])?
    /// Scopes read from `profileStore`, by driving key. Every write clears it.
    @ObservationIgnored var profileScopeCache: [ProfileDriverKey: String] = [:]
    /// Told which servers leave with a removed account, before they are
    /// forgotten, so their downloads go too (plan D3). Set by
    /// `DownloadManager`; see `MediaService+Downloads`.
    @ObservationIgnored var onAccountServersLeaving: ((Set<String>) -> Void)?
    /// Which provider each server id belongs to. Empty: every server is Plex.
    let serverRegistry: ServerRegistry
    let decoder: JSONDecoder
    let encoder: JSONEncoder

    /// How long requests to a server keep failing fast after its recovery
    /// failed. Long enough that a screenful of requests cannot re-run discovery
    /// over and over, short enough that a server coming back is picked up on the
    /// next screen refresh.
    static let serverRecoveryCooldown: TimeInterval = 30

    /// - Parameters:
    ///   - urlProtocolClasses: Tests only: serves every session's requests.
    ///   - serverRegistry: Tests only: server ids that belong to another
    ///     provider. The default (empty) makes every server Plex.
    ///   - additionalProviderFactories: Tests only: registered after the
    ///     standard factories, so Plex stays first (`DuskTests/Fakes`).
    ///   - accountStorage: Tests only: where the accounts keep their sign-in
    ///     (an in-memory secret store and a scratch defaults domain).
    init(
        urlProtocolClasses: [AnyClass]? = nil,
        serverRegistry: ServerRegistry = ServerRegistry(),
        additionalProviderFactories: [any ProviderFactory] = [],
        accountStorage: AccountStorage = .standard
    ) {
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
        self.serverRegistry = serverRegistry

        let clientIdentifier: String
        if let stored = UserDefaults.standard.string(forKey: Self.defaultsClientIDKey) {
            clientIdentifier = stored
        } else {
            let id = UUID().uuidString
            UserDefaults.standard.set(id, forKey: Self.defaultsClientIDKey)
            clientIdentifier = id
        }
        let standard = ProviderSetup.standard(
            clientIdentifier: clientIdentifier,
            urlProtocolClasses: urlProtocolClasses,
            accountStorage: accountStorage
        )
        let providers = ProviderRegistry(standard.registry.factories + additionalProviderFactories)
        self.signedOutAccount = standard.signedOutAccount
        self.providers = providers

        #if DEBUG
        let readsStoredSignIn = !ScreenshotMode.startsSignedOut
        // Screenshot mode signs in in memory: its roster and profiles must
        // never read or write the real ones.
        let accountDefaults = ScreenshotMode.isActive ? Self.volatileAccountDefaults() : accountStorage.defaults
        #else
        let readsStoredSignIn = true
        let accountDefaults = accountStorage.defaults
        #endif
        self.profileStore = ProfileStore(defaults: accountDefaults)

        // The Plex account loads first: an install from before the roster
        // reads its roster from it (a 1.9 token is `[plex]`).
        let plex = standard.signedOutAccount
        plex.restoreCredentials(readsStoredSignIn: readsStoredSignIn)
        let rosterStore = AccountRosterStore(defaults: accountDefaults)
        let entries = readsStoredSignIn
            ? rosterStore.load { providers.factories.flatMap { $0.legacyRosterEntries() } }
            : []
        self.accounts = AccountRoster(store: rosterStore, entries: entries) { entry in
            providers.factory(for: entry.kind)?.restoreAccount(entry)
        }

        // Before the pool restores last launch's sessions: a restored server
        // finds its provider through the accounts that hold it.
        prepare(plex, readsStoredSignIn: nil)
        for account in accounts.accounts where account !== plex {
            prepare(account, readsStoredSignIn: readsStoredSignIn)
        }
        // An account a provider holds in memory without an entry (adopted by
        // `signedInAccounts`) gets its pool and host as well.
        for account in signedInAccounts where accountHosts[account.account.id] == nil {
            prepare(account, readsStoredSignIn: nil)
        }

        pool.configure(
            probeSession: probeSession,
            baseHeaders: plexRequestHeaders,
            providers: providers,
            serverRegistry: serverRegistry
        )
        // `-DuskScreenshotSignedOut` never touches the Keychain: the stored
        // server tokens are real sign-ins too.
        if readsStoredSignIn {
            migrateLegacySingleServerState()
            dropLinkedAccountScopes(in: accountStorage.defaults)
            forgetDroppedServers()
            restorePersistedSessions()
        }
    }

    /// Seeds the pool from the sessions persisted by the previous launch, so a
    /// cold start already has every enabled server usable before plex.tv
    /// discovery answers. `ServerConnectionCoordinator`'s pass then verifies and
    /// refreshes them; a restored endpoint that has since moved simply fails
    /// over on its next request.
    private func restorePersistedSessions() {
        for server in ServerPool.storedSnapshots()
        where !server.clientIdentifier.isEmpty && serverPriority.isEnabled(server.clientIdentifier) {
            let serverID = server.clientIdentifier
            guard let token = ServerPool.storedToken(serverID: serverID) else { continue }
            guard let baseURL = ServerPool.restorableBaseURL(serverID: serverID) else { continue }

            pool.adopt(
                server: server,
                baseURL: baseURL,
                token: token,
                connection: Self.connection(in: server, matching: baseURL),
                priority: serverPriority,
                verified: false
            )
        }
    }

    /// Moves the pre-multi-server session (`PlexServerURL`, `PlexServerData`,
    /// `PlexLastGoodConnectionURI`, Keychain `PlexServerAuthToken`) onto the
    /// per-server keys and retires the originals. Nothing writes them any more,
    /// so this is a one-time upgrade step; `PlexServerID` is deliberately left
    /// in place because `ServerPriorityStore` still seeds its order from it.
    private func migrateLegacySingleServerState() {
        let defaults = UserDefaults.standard
        let legacyToken = KeychainHelper.load(key: Self.keychainServerTokenKey)
            .flatMap { String(data: $0, encoding: .utf8) }?
            .nilIfEmpty
        let legacyLastGoodURI = defaults
            .string(forKey: Self.defaultsLastGoodConnectionURIKey)?
            .nilIfEmpty
        let legacyBaseURL = defaults
            .string(forKey: Self.defaultsServerURLKey)
            .flatMap(URL.init(string:))
        let legacyServer = defaults
            .data(forKey: Self.defaultsServerDataKey)
            .flatMap { try? decoder.decode(AccountServer.self, from: $0) }

        if let legacyServer, !legacyServer.clientIdentifier.isEmpty {
            ServerPool.migrateLegacyState(
                serverID: legacyServer.clientIdentifier,
                // Older releases persisted the server token inside the snapshot.
                token: legacyToken ?? legacyServer.usableAccessToken,
                lastGoodURI: legacyLastGoodURI,
                baseURL: legacyBaseURL,
                snapshot: legacyServer.withoutAccessToken
            )
        }

        defaults.removeObject(forKey: Self.defaultsServerURLKey)
        defaults.removeObject(forKey: Self.defaultsServerDataKey)
        defaults.removeObject(forKey: Self.defaultsLastGoodConnectionURIKey)
        KeychainHelper.delete(key: Self.keychainServerTokenKey)
    }

    /// Matches a restored base URL back onto the stored server's connection
    /// list by host, so a session restored without a probe still knows whether
    /// it is local, remote, or relayed.
    private static func connection(in server: AccountServer, matching baseURL: URL) -> ServerEndpoint? {
        guard let host = baseURL.host else { return nil }
        return server.connections.first { connection in
            for uri in [connection.uri, connection.httpFallbackURI].compactMap({ $0 }) {
                guard let url = URL(string: uri), url.host == host else { continue }
                if let basePort = baseURL.port, let connectionPort = url.port, basePort != connectionPort {
                    continue
                }
                return true
            }
            return false
        }
    }

    // MARK: - Teardown

    /// Tears down *every* server session. Sign-out and Plex Home switches only:
    /// a single failing request must never clear the pool, because that would
    /// sign the user out of the servers that are working fine.
    ///
    /// - Parameter forgetServers: Sign-out. Also drops the stored priority order
    ///   and every per-server credential and remembered endpoint, including
    ///   those of servers that never connected this launch.
    func tearDownServerSessions(forgetServers: Bool = false) {
        libraryOrder.invalidate()
        playlists.reset()
        watchlist.reset()
        // Rating keys only mean something for the account that fetched them.
        alternates.reset()
        for task in serverRecoveryTasks.values {
            task.cancel()
        }
        serverRecoveryTasks = [:]
        serverRecoveryCooldowns = [:]
        // Server tokens belong to the identity that fetched them, so a Home
        // switch invalidates every one of them just as a sign-out does — and the
        // pool only knows the servers it has seen this launch, so the stored
        // order and snapshots have to be swept too.
        let known = Set(serverPriority.entries.map(\.machineIdentifier))
            .union(ServerPool.storedSnapshots().map(\.clientIdentifier))
            .union(pool.knownServerIDs)
        for serverID in known {
            ServerPool.forget(serverID: serverID)
        }
        pool.clear()
        // Siri's titles belong to this identity's libraries too.
        SiriTitleCatalog.shared.clear()
        SiriPlaylistCatalog.clear()
        #if os(tvOS)
        // The Top Shelf mirrors this identity's Continue Watching.
        TopShelfPublisher.shared.clear()
        #endif
        if forgetServers {
            UserDefaults.standard.removeObject(forKey: Self.defaultsServerIDKey)
            serverPriority.reset()
        }
    }
}

/// The pool side of every provider's routed send (04 §8). Declared here so the
/// conformance sits with the class.
extension MediaService: SessionRecovering {
    func session(for serverID: String?) -> ServerSession? {
        pool.connection(for: serverID)
    }

    func connectionState(for serverID: String) -> ServerConnectionState {
        pool.state(for: serverID)
    }

    func markUnauthorized(serverID: String) {
        pool.markUnauthorized(serverID: serverID)
    }

    func markVerified(serverID: String, baseURL: URL) {
        pool.markVerified(serverID: serverID, baseURL: baseURL)
    }

    func serverDecoder(for serverID: String?) -> JSONDecoder {
        pool.decoder(for: serverID)
    }

    func knownServer(for serverID: String) -> AccountServer? {
        pool.server(for: serverID)
    }
}
