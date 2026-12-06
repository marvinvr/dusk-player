import Foundation
import OSLog

/// One signed-in plex.tv account (docs/jellyfin/04-architecture.md §3, §7;
/// docs/accounts/equal-accounts-plan.md §4.3).
///
/// Owns the account's session (`plexSession`: the credentials and the Plex
/// Home machine, over the values in `state`), its routed send (`router`), the
/// plex.tv request core with its fresh-sign-in retry, and server discovery.
/// The facade runs the connect pass over the session (`MediaService+Servers`)
/// and reads its users through the neutral session names
/// (`MediaService+Session`).
///
/// One per Plex account in the roster, each with its own keys
/// (`PlexAccountKeys`): `plex` keeps the legacy names, `plex-<8 hex>` the
/// suffixed ones. `PlexAccountDirectory` builds and holds them; every one
/// shares the install's `PlexClient`.
final class PlexAccountProvider: MediaAccountProvider {
    let client: PlexClient
    /// The account's values. Main-actor bound, observable. The session owns
    /// every change; the router and facets read the active token here.
    let state: PlexAccountState
    /// The account's session: its credentials and Plex Home machine.
    let plexSession: PlexAccountSession
    /// The routed send every facet of this account's servers uses.
    let router: PlexServerRouter
    let account: AccountDescriptor
    /// Where the account keeps its state.
    let keys: PlexAccountKeys

    // Persisted names. Never change them (04 §19): they are existing users'
    // sign-in. Every account reads its own through `keys`; these are the
    // `plex` account's (`PlexAccountKeys.legacy`).
    /// Kept at the legacy name so existing users' linked-account credential
    /// migrates without requiring another sign-in.
    static let keychainTokenKey = "PlexAuthToken"
    static let keychainActiveHomeTokenKey = "PlexActiveHomeUserToken"
    static let defaultsActiveHomeUserDataKey = "PlexActiveHomeUserData"
    static let defaultsAutomaticHomeSignInKey = "PlexAutomaticallySignInHomeUser"
    static let defaultsHomeMigrationCompletedKey = "PlexHomeMigrationCompleted"
    static let defaultsPrimaryProfileIDKey = "PlexPrimaryProfileID"

    static let authenticationPropagationRetryWindow: TimeInterval = 20
    static let authenticationPropagationRetryAttempts = 20

    @MainActor static var plexTVBase: String {
        #if DEBUG
        if let override = ScreenshotMode.plexTVBase { return override }
        #endif
        return "https://plex.tv"
    }

    /// - Parameters:
    ///   - id: The roster id (`plex`, `plex-<8 hex>`); its keys follow from it.
    ///   - storage: Where the account keeps its sign-in.
    ///   - network: The install's WAN state, shared by every Plex account.
    @MainActor
    init(
        client: PlexClient,
        id: String = PlexAccountKeys.legacyAccountID,
        storage: AccountStorage = .standard,
        network: PlexBootstrapNetwork = PlexBootstrapNetwork()
    ) {
        self.client = client
        self.account = AccountDescriptor(id: id, kind: .plex, displayName: "Plex")
        self.keys = PlexAccountKeys(accountID: id)
        let state = PlexAccountState(network: network)
        self.state = state
        self.plexSession = PlexAccountSession(values: state, storage: storage, keys: keys)
        self.router = PlexServerRouter(client: client)
        router.account = self
        plexSession.account = self
    }

    @MainActor
    func attach(recovering: any SessionRecovering) {
        router.recovering = recovering
    }

    // MARK: - Stored account

    /// The signed-in account as a `StoredAccount`, read in place from the
    /// Keychain credential `restoreCredentials` loaded. Empty while signed out.
    @MainActor var storedAccounts: [StoredAccount] {
        guard state.primaryAccountToken != nil else { return [] }
        return [StoredAccount(
            id: account.id,
            kind: .plex,
            displayName: account.displayName,
            credentialRef: keys.authToken,
            deviceID: nil
        )]
    }

    /// Loads the account's credentials and remembered Home member, as the
    /// previous launch left them (`PlexAccountSession.restore`).
    @MainActor
    func restoreCredentials(readsStoredSignIn: Bool) {
        plexSession.restore(readsStoredSignIn: readsStoredSignIn)
    }

    @MainActor var session: any AccountSession { plexSession }

    // MARK: - MediaAccountProvider

    func servers() async throws -> [ServerCandidateSet] {
        try await discoverServerCandidateSets()
    }

    func probe(_ candidate: ConnectionCandidate, in set: ServerCandidateSet) async -> ProbeResult {
        guard let credential = set.credential else { return .unauthorized }
        let (headers, session) = await probeContext()
        return await ConnectionSelector.probe(
            candidate,
            serverID: set.seed.serverID,
            headers: headers.merging(["X-Plex-Token": credential]) { _, new in new },
            session: session
        )
    }

    /// Plex sign-out is local: plex.tv has no session to end
    /// (`PlexAccountSession.signOut`).
    func signOut() async {
        await plexSession.signOut()
    }

    @MainActor
    private func probeContext() -> ([String: String], URLSession) {
        var headers = client.plexRequestHeaders
        headers.removeValue(forKey: "X-Plex-Token")
        return (headers, client.probeSession)
    }

    @MainActor
    private func discoverServerCandidateSets() async throws -> [ServerCandidateSet] {
        let servers = try await discoverServers()
        return servers.map { server in
            let serverID = server.clientIdentifier
            return ServerCandidateSet(
                seed: Self.seed(for: server),
                credential: server.usableAccessToken ?? ServerPool.storedToken(serverID: serverID),
                candidates: ServerPool.connectionCandidates(
                    for: server,
                    lastKnownGood: ServerPool.storedBaseURL(serverID: serverID)
                )
            )
        }
    }

    static func seed(for server: AccountServer) -> ServerSessionSeed {
        ServerSessionSeed(
            serverID: server.clientIdentifier,
            name: server.name,
            version: server.productVersion,
            owned: server.owned,
            sourceTitle: server.sourceTitle
        )
    }

    // MARK: - Server discovery

    /// The account's Plex Media Servers from plex.tv `/api/v2/resources`, with
    /// their connections and server-scoped tokens.
    @MainActor
    func discoverServers() async throws -> [AccountServer] {
        guard !state.needsHomeUserSelection, let activeAccountToken = state.activeAccountToken else {
            throw MediaServiceError.notAuthenticated
        }

        return try await retryAfterFreshAuthentication {
            guard let url = client.buildURL(
                base: Self.plexTVBase,
                path: "/api/v2/resources",
                queryItems: [
                    URLQueryItem(name: "includeHttps", value: "1"),
                    URLQueryItem(name: "includeRelay", value: "1"),
                ]
            ) else { throw MediaServiceError.invalidURL }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            client.applyHeaders(to: &request, token: activeAccountToken)
            guard state.bootstrapNetworkAvailable else {
                throw MediaServiceError.networkError(URLError(.notConnectedToInternet).localizedDescription)
            }
            let data = try await execute(request, using: client.bootstrapSession)

            guard let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw MediaServiceError.decodingError("Expected JSON array from resources endpoint")
            }

            let decoder = JSONDecoder()
            let servers = jsonArray.compactMap { json -> AccountServer? in
                guard Self.isMediaServerResource(json) else { return nil }
                guard let itemData = try? JSONSerialization.data(withJSONObject: json) else {
                    return nil
                }
                return try? decoder.decode(AccountServer.self, from: itemData)
            }

            if isAuthenticationFresh,
               !servers.isEmpty,
               servers.allSatisfy({ $0.usableAccessToken == nil }) {
                plexAuthLogger.notice("Server discovery returned servers without usable access tokens during bootstrap window")
                throw AuthenticationBootstrapError.waitingForPropagation
            }

            return servers
        }
    }

    /// Whether a plex.tv resource is a Plex Media Server. `provides` normally
    /// lists "server", but plex.tv can report a real server with a wrong
    /// `provides` (the owner's main server came back as `"controller"` with
    /// `product` still "Plex Media Server", 2026-11-10), which made Dusk drop
    /// it before any connection was tried while Plex's own apps kept working.
    /// The product name is enough; `/identity` still has to name the server
    /// before any connection to it is used.
    static func isMediaServerResource(_ json: [String: Any]) -> Bool {
        let provides = (json["provides"] as? String)?
            .lowercased()
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        if provides.contains("server") { return true }
        return (json["product"] as? String)?.caseInsensitiveCompare("Plex Media Server") == .orderedSame
    }

    // MARK: - plex.tv requests

    /// The one plex.tv request path (the facade's `rawPlexTVRequest` and the
    /// account facets forward here): headers, body encoding, offline guard,
    /// fresh-sign-in retry and sessions.
    ///
    /// - Parameter timeoutInterval: Overrides the session's 15s request timeout
    ///   for this call only. Use it for plex.tv requests that are a nicety rather
    ///   than a requirement, so a LAN-only session (the server answers, the
    ///   internet does not) cannot stall a screen behind them.
    @MainActor
    func plexTVData(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem]? = nil,
        formBody: [String: String]? = nil,
        jsonBody: Data? = nil,
        accountToken: String? = nil,
        timeoutInterval: TimeInterval? = nil,
        retriesFreshAuthentication: Bool = true,
        bootstrap: Bool = false
    ) async throws -> Data {
        if bootstrap, !state.bootstrapNetworkAvailable {
            throw MediaServiceError.networkError(URLError(.notConnectedToInternet).localizedDescription)
        }
        guard let url = client.buildURL(base: Self.plexTVBase, path: path, queryItems: queryItems) else {
            throw MediaServiceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeoutInterval {
            request.timeoutInterval = timeoutInterval
        }
        client.applyHeaders(to: &request, token: accountToken ?? state.activeAccountToken)

        if let formBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var components = URLComponents()
            components.queryItems = formBody.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = components.query?.data(using: .utf8)
        } else if let jsonBody {
            // plex.tv's account-settings endpoint only accepts a JSON body.
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = jsonBody
        }

        return try await execute(
            request,
            retriesFreshAuthentication: retriesFreshAuthentication,
            using: bootstrap ? client.bootstrapSession : nil
        )
    }

    /// `plexTVData` decoded. plex.tv payloads carry no server, so the decoder
    /// stamps none.
    @MainActor
    func plexTVRequest<T: Decodable>(
        method: String = "GET",
        path: String,
        formBody: [String: String]? = nil,
        accountToken: String? = nil,
        retriesFreshAuthentication: Bool = true,
        bootstrap: Bool = false
    ) async throws -> T {
        let data = try await plexTVData(
            method: method,
            path: path,
            formBody: formBody,
            accountToken: accountToken,
            retriesFreshAuthentication: retriesFreshAuthentication,
            bootstrap: bootstrap
        )
        return try client.decode(T.self, from: data, using: JSONDecoder())
    }

    /// One request through `client`, retried while a fresh sign-in propagates.
    @MainActor
    private func execute(
        _ request: URLRequest,
        retriesFreshAuthentication: Bool = true,
        using session: URLSession? = nil
    ) async throws -> Data {
        try client.validate(request)
        let operation: () async throws -> Data = {
            try await self.client.send(request, using: session)
        }

        if retriesFreshAuthentication {
            return try await retryAfterFreshAuthentication(operation)
        }
        return try await operation()
    }

    // MARK: - Fresh sign-in

    /// A token plex.tv issued moments ago can be rejected by plex.tv and by
    /// servers until it has propagated.
    @MainActor var isAuthenticationFresh: Bool {
        guard let authTokenUpdatedAt = state.authTokenUpdatedAt else { return false }
        return Date().timeIntervalSince(authTokenUpdatedAt) < Self.authenticationPropagationRetryWindow
    }

    @MainActor
    func retryAfterFreshAuthentication<T>(
        attempts: Int? = nil,
        delay: Duration = .seconds(1),
        _ operation: () async throws -> T
    ) async throws -> T {
        let requestedAttempts = attempts ?? Self.authenticationPropagationRetryAttempts
        let maxAttempts = isAuthenticationFresh ? max(requestedAttempts, 1) : 1
        var lastError: Error?

        for attempt in 1...maxAttempts {
            do {
                return try await operation()
            } catch {
                lastError = error
                let shouldRetry = attempt < maxAttempts && shouldRetryAfterFreshAuthentication(error)

                if shouldRetry {
                    try? await Task.sleep(for: delay)
                    continue
                }

                if isAuthenticationFresh, shouldRetryAfterFreshAuthentication(error) {
                    plexAuthLogger.notice("Authentication bootstrap still pending after retries: \(error.localizedDescription, privacy: .public)")
                    throw MediaServiceError.authenticationPending
                }

                throw error
            }
        }

        throw lastError ?? MediaServiceError.authenticationPending
    }

    @MainActor
    func shouldRetryAfterFreshAuthentication(_ error: Error) -> Bool {
        guard isAuthenticationFresh else { return false }

        if error is AuthenticationBootstrapError {
            return true
        }

        guard let plexError = error as? MediaServiceError else {
            return false
        }

        switch plexError {
        case .unauthorized:
            return true
        default:
            return false
        }
    }
}

enum AuthenticationBootstrapError: Error {
    case waitingForPropagation
}

/// The Plex account's values: the account credential, the active Home
/// member's credential and the Home bootstrap flags. `PlexAccountSession`
/// owns every transition and its persistence; the router, facets and the
/// Plex facade glue read them.
@MainActor
@Observable
final class PlexAccountState {
    /// Durable credential created by the normal Plex sign-in flow. This token
    /// belongs to the linked full account and is the only credential allowed to
    /// enumerate or switch Plex Home members.
    var primaryAccountToken: String?
    /// Credential used for account-scoped API calls in the current session.
    /// It equals `primaryAccountToken` outside Plex Home and becomes the token
    /// returned by the Home switch endpoint for another member.
    var activeAccountToken: String?
    var authTokenUpdatedAt: Date?
    var currentUser: PlexUser?
    var homeUsers: [PlexHomeUser] = []
    var activeHomeUser: PlexHomeUser?
    var homeBootstrapCompleted = false
    /// Cached identity is usable offline; Plex Home still needs online validation.
    var isUsingOfflineHomeSession = false {
        didSet {
            if !isUsingOfflineHomeSession { offlineSessionIsLocalOnly = false }
        }
    }
    /// The offline identity was not allowed to sign in by itself (automatic
    /// sign-in off, or a Home member that was not remembered): it opens its
    /// own downloads and nothing else until an online bootstrap succeeds.
    var offlineSessionIsLocalOnly = false
    var homeSelectionRequested = false
    var primaryProfileID: String?
    /// The owner's plex.tv uuid, as the Home bootstrap last read it. Not
    /// persisted.
    var accountUUID: String?
    var hasRememberedHomeUserToken = false
    /// plex.tv refused the account's credential (signed out everywhere, the
    /// token revoked): the account needs a new sign-in
    /// (`AccountSessionState.needsSignIn`). Not persisted: the next launch's
    /// bootstrap finds out again.
    var credentialRevoked = false
    /// Plain storage: `PlexAccountSession.automaticSignIn` persists every set.
    var automaticHomeSignIn = true
    /// The install's WAN state, shared by every Plex account.
    @ObservationIgnored let network: PlexBootstrapNetwork

    init(network: PlexBootstrapNetwork) {
        self.network = network
    }

    /// Whether the system reports a network route. Bootstrap requests fail
    /// fast without one instead of waiting out their timeouts. One value for
    /// every Plex account (`PlexBootstrapNetwork`).
    var bootstrapNetworkAvailable: Bool {
        get { network.isAvailable }
        set { network.isAvailable = newValue }
    }

    var hasPlexHome: Bool { homeUsers.count > 1 }

    var needsHomeUserSelection: Bool {
        homeBootstrapCompleted && hasPlexHome && homeSelectionRequested
    }
}

/// Whether the system reports a WAN route, as the connection coordinator last
/// saw it: one value for the install, read by every Plex account's Home
/// bootstrap and discovery.
@MainActor
@Observable
final class PlexBootstrapNetwork {
    var isAvailable = true
}
