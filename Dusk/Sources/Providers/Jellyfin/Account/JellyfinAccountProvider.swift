import Foundation
import OSLog

let jellyfinAccountLogger = Logger(subsystem: "app.dusk", category: "JellyfinAccount")

/// The users saved for one Jellyfin account (one server) and which one is
/// active. Main-actor bound and observable: the facade's session state reads
/// it.
@MainActor
@Observable
final class JellyfinAccountState {
    /// Every saved user of the account's server, in the order they were added.
    var records: [JellyfinAccountRecord] = []
    /// The active user's record id (`jellyfin-<server>-<user>`).
    var activeAccountID: String?
    /// Tokens by record id, loaded from the Keychain at launch.
    @ObservationIgnored var tokens: [String: String] = [:]
    /// The profile picker was asked for (Switch User).
    var profileSelectionRequested = false
    /// The server refused the active user's token (revoked from the
    /// dashboard, or its device id signed in again elsewhere). The record
    /// stays, so the profile scope still forms; the user signs in again
    /// (`AccountSessionState.needsSignIn`). Not stored: the next launch's
    /// refresh finds it again.
    var activeUserNeedsSignIn = false
    /// `/Users/Public` of the server, for the picker. Often empty.
    var publicUsers: [JellyfinPublicUser] = []
    /// Each user's `OrderedViews` / `MyMediaExcludes` as last read or written
    /// (`JellyfinAccountPreferences`), by record id.
    @ObservationIgnored var libraryViews: [String: JellyfinLibraryViews] = [:]

    var activeRecord: JellyfinAccountRecord? {
        guard let activeAccountID else { return nil }
        return records.first { $0.id == activeAccountID }
    }
}

/// A user the server lists on its login screen.
struct JellyfinPublicUser: Sendable, Hashable {
    let id: String
    let name: String
    let hasPassword: Bool
    let hasPrimaryImage: Bool
}

/// What a Jellyfin sign-in hands the roster inside its `SignInResult`: the
/// user record the account stores (`JellyfinProviderFactory.storeAccount`).
struct JellyfinSignInPayload: SignInPayload {
    let record: JellyfinAccountRecord
}

/// Jellyfin's `MediaAccountProvider` (docs/accounts/equal-accounts-plan.md
/// §4.1, §4.3): **one account per server**, id `jellyfin-<serverID>`. It holds
/// the users saved for that server, the active one's session (`userSession`,
/// its `AccountSession`) and the server itself.
///
/// A saved user is one user on the server with its own token and `DeviceId`.
/// Switch User moves between the saved users without logging any of them out;
/// a user that is not saved yet signs in with a password and joins the list.
/// The facade offers Switch User only for the driving account, so another
/// Jellyfin account stays on the user it signed in with.
///
/// Built by `JellyfinAccountDirectory`, one instance per server for the
/// service's lifetime, alive while signed out too. An instance without a
/// server (`serverID == nil`) is the sign-in flow's and the tests'.
final class JellyfinAccountProvider: MediaAccountProvider {
    let state: JellyfinAccountState
    let sessions: JellyfinSessions
    /// Where the account's users and tokens are stored.
    let storage: AccountStorage
    /// The account's server, normalised. nil: not bound to a server.
    let serverID: String?
    /// The account's session: the active user and Switch User.
    let userSession: JellyfinAccountSession
    let account: AccountDescriptor
    /// Screenshot mode's account: in memory, never stored.
    @MainActor var isEphemeral = false
    /// The directory that built this account; the unbound sign-in account
    /// hands it the facade's pool and host (`attach`).
    @MainActor weak var directory: JellyfinAccountDirectory?
    @MainActor private weak var recovering: (any SessionRecovering)?

    @MainActor
    init(serverID: String? = nil, sessions: JellyfinSessions = .standard, storage: AccountStorage = .standard) {
        let serverID = serverID.map(JellyfinID.normalized)
        self.serverID = serverID
        self.state = JellyfinAccountState()
        self.sessions = sessions
        self.storage = storage
        self.userSession = JellyfinAccountSession()
        self.account = AccountDescriptor(
            id: serverID.map(Self.accountID(serverID:)) ?? "jellyfin",
            kind: .jellyfin,
            displayName: "Jellyfin"
        )
        userSession.account = self
    }

    /// `jellyfin-<serverID>`, the roster id (`AccountRosterEntry.mintID`).
    nonisolated static func accountID(serverID: String) -> String {
        "jellyfin-\(JellyfinID.normalized(serverID))"
    }

    /// The server id in a roster id; nil for another kind of id.
    nonisolated static func serverID(accountID: String) -> String? {
        let prefix = "jellyfin-"
        guard accountID.hasPrefix(prefix) else { return nil }
        return String(accountID.dropFirst(prefix.count)).nilIfEmpty.map(JellyfinID.normalized)
    }

    // MARK: - Stored accounts

    /// The account as the pre-roster facade lists it (`ProviderFactory
    /// .storedAccounts()`): one entry while a user is active and usable.
    @MainActor var storedAccounts: [StoredAccount] {
        guard let active = state.activeRecord, state.tokens[active.id] != nil,
              !state.activeUserNeedsSignIn else { return [] }
        return [StoredAccount(
            id: account.id,
            kind: .jellyfin,
            displayName: active.userName,
            credentialRef: JellyfinAccountStore.tokenKey(recordID: active.id),
            deviceID: active.deviceID
        )]
    }

    /// The user a server's requests go out as: the active user, else a saved
    /// user of that server. nil for another server.
    @MainActor
    func record(forServer serverID: String) -> JellyfinAccountRecord? {
        let id = JellyfinID.normalized(serverID)
        if let active = state.activeRecord, active.serverID == id { return active }
        return state.records.first { $0.serverID == id }
    }

    @MainActor
    func token(for record: JellyfinAccountRecord) -> String? {
        state.tokens[record.id]
    }

    /// Loads the saved users and their tokens. Screenshot mode and
    /// `-DuskScreenshotSignedOut` never read a real sign-in (the directory
    /// decides; an unbound account hands the call to it).
    @MainActor
    func restoreCredentials(readsStoredSignIn: Bool) {
        guard let serverID else {
            directory?.restore(readsStoredSignIn: readsStoredSignIn)
            return
        }
        guard !isEphemeral, readsStoredSignIn, directory?.readsStoredSignIn ?? true else { return }
        let stored = JellyfinAccountStore.server(serverID, defaults: storage.defaults)
        let records = stored?.users ?? []
        state.records = records
        state.tokens = Dictionary(records.compactMap { record in
            JellyfinAccountStore.token(recordID: record.id, secrets: storage.secrets).map { (record.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let active = stored?.activeUserID.flatMap { userID in records.first { $0.userID == userID } }
        state.activeAccountID = active.flatMap { state.tokens[$0.id] != nil ? $0.id : nil }
            ?? records.first { state.tokens[$0.id] != nil }?.id
        state.activeUserNeedsSignIn = false
    }

    #if DEBUG
    /// Screenshot mode's Jellyfin user on the mock server: in memory only,
    /// nothing is written to the Keychain.
    @MainActor
    func restoreScreenshotAccount(baseURL: URL) {
        let record = JellyfinAccountRecord(
            serverID: ScreenshotMode.jellyfinServerID,
            serverName: "Jellyfin",
            serverVersion: nil,
            userID: ScreenshotMode.jellyfinUserID,
            userName: "Demo",
            baseURL: baseURL,
            localAddress: nil,
            deviceID: "dusk-screenshot",
            policy: .serverDefaults,
            hasPrimaryImage: false
        )
        isEphemeral = true
        state.records = [record]
        state.tokens = [record.id: ScreenshotMode.accountToken]
        state.activeAccountID = record.id
    }
    #endif

    @MainActor
    func attach(recovering: any SessionRecovering) {
        self.recovering = recovering
        if serverID == nil { directory?.attach(recovering: recovering) }
    }

    // MARK: - Sign-in

    /// Saves a finished sign-in of this account's server and makes it the
    /// active user. Signing a saved user in again replaces its session (and
    /// clears a refused token).
    @MainActor
    func add(_ result: JellyfinSignInFlow.Result) {
        let record = result.record
        assert(serverID == nil || serverID == record.serverID, "A Jellyfin account holds one server")
        if let previous = state.records.first(where: { $0.id == record.id }), previous.deviceID != record.deviceID {
            // The old token is bound to the old device id; this sign-in replaced it.
            jellyfinAccountLogger.notice("Replacing a saved Jellyfin user's session")
        }
        state.records.removeAll { $0.id == record.id }
        state.records.append(record)
        state.tokens[record.id] = result.accessToken
        state.activeAccountID = record.id
        state.activeUserNeedsSignIn = false
        state.profileSelectionRequested = false
        if !isEphemeral {
            JellyfinAccountStore.saveToken(result.accessToken, recordID: record.id, secrets: storage.secrets)
        }
        persist()
    }

    /// Writes this account's entry of `JellyfinAccounts.v2`.
    @MainActor
    private func persist() {
        guard !isEphemeral, let serverID = serverID ?? state.records.first?.serverID else { return }
        JellyfinAccountStore.save(
            JellyfinStoredServer(serverID: serverID, users: state.records, activeUserID: state.activeRecord?.userID),
            defaults: storage.defaults
        )
    }

    // MARK: - MediaAccountProvider

    func servers() async throws -> [ServerCandidateSet] {
        await MainActor.run {
            accountServers().map { server in
                ServerCandidateSet(
                    seed: ServerSessionSeed(
                        serverID: server.clientIdentifier,
                        name: server.name,
                        version: server.productVersion,
                        owned: server.owned,
                        sourceTitle: nil
                    ),
                    credential: server.accessToken,
                    candidates: ServerPool.connectionCandidates(for: server, listedSource: .serverAddress)
                )
            }
        }
    }

    func probe(_ candidate: ConnectionCandidate, in set: ServerCandidateSet) async -> ProbeResult {
        guard let credential = set.credential,
              let probe = await connectionProbe(serverID: set.seed.serverID, credential: credential) else {
            return .unauthorized
        }
        return await probe(candidate)
    }

    /// Removes this account: every saved user is forgotten here and logged
    /// out on the server.
    func signOut() async {
        await signOutAll()
    }

    var profiles: any ProfileProviding { JellyfinProfiles(account: self) }
    var preferences: any AccountPreferencesProviding { JellyfinAccountPreferences(account: self) }
    var watchlist: (any WatchlistProviding)? { JellyfinWatchlist(account: self) }
    @MainActor var seerrAuth: any SeerrAuthProviding { JellyfinSeerrAuth(username: state.activeRecord?.userName) }
    @MainActor var session: any AccountSession { userSession }

    // MARK: - Probe

    /// `/System/Info/Public` must name `serverID` (the identity gate), then
    /// `/Users/Me` must accept the token.
    @MainActor
    func connectionProbe(serverID: String, credential: String) -> ConnectionProbe? {
        guard let record = record(forServer: serverID) else { return nil }
        let identity = JellyfinClientIdentity.dusk(deviceID: record.deviceID)
        let credentials = JellyfinCredentials(accessToken: credential, userID: record.userID)
        let transport = sessions.probeTransport
        let expected = record.serverID
        return { candidate in
            await Self.probe(candidate.baseURL, serverID: expected, identity: identity,
                             credentials: credentials, transport: transport)
        }
    }

    @inline(never)
    nonisolated static func probe(
        _ baseURL: URL,
        serverID: String,
        identity: JellyfinClientIdentity,
        credentials: JellyfinCredentials,
        transport: any JellyfinTransport
    ) async -> ConnectionProbeOutcome {
        let client = JellyfinClient(baseURL: baseURL, identity: identity, credentials: credentials, transport: transport)
        let clock = ContinuousClock()
        let started = clock.now
        let info: JellyfinPublicSystemInfoDTO
        switch await Result.capturing({ try await client.send(JellyfinAPI.publicSystemInfo()) }) {
        case let .success(value): info = value
        case let .failure(error): return outcome(for: error)
        }
        let elapsed = clock.now - started
        guard JellyfinID.same(info.id, serverID) else { return .wrongServer(info.id) }
        switch await Result.capturing({ try await client.send(JellyfinAPI.currentUser()) }) {
        case .success:
            return .reachable(latency: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        case let .failure(error):
            return outcome(for: error)
        }
    }

    nonisolated private static func outcome(for error: any Error) -> ConnectionProbeOutcome {
        if error is CancellationError { return .skipped }
        guard let error = error as? JellyfinError else {
            return .failed(error.localizedDescription, cause: AnalyticsErrorCause(error: error))
        }
        switch error {
        case .unauthorized, .notAuthenticated:
            return .unauthorized
        case let .transport(code, description):
            let urlError = URLError(URLError.Code(rawValue: code))
            return .failed(description, cause: AnalyticsErrorCause(error: urlError))
        case let .httpStatus(status):
            return .failed("HTTP \(status)", cause: .http(status))
        default:
            return .failed(error.localizedDescription, cause: AnalyticsErrorCause(error: error))
        }
    }

    // MARK: - Active user (read by `JellyfinAccountSession`)

    @MainActor var isSignedIn: Bool { !storedAccounts.isEmpty }

    /// The active user's scope, `jellyfin-<server>-<user>`. Kept while the
    /// server refuses its token: the record is the cached user.
    @MainActor var activeProfileID: String? {
        guard let active = state.activeRecord, state.tokens[active.id] != nil else { return nil }
        return active.id
    }

    @MainActor var needsProfileSelection: Bool {
        state.profileSelectionRequested
    }

    @MainActor var profileSecret: ProfileSecretKind { .password }

    /// The account's server with the active user's token. Without a usable
    /// token (refused by the server) the server is listed without one, so
    /// the pool shows it as not signed in.
    @MainActor
    func accountServers() -> [AccountServer] {
        guard let record = state.activeRecord, let token = state.tokens[record.id] else { return [] }
        return [Self.accountServer(for: record, token: state.activeUserNeedsSignIn ? nil : token)]
    }

    /// The pool's form of the active user's server: the typed address and the
    /// server's LAN address as its two connections, the user's token as its
    /// credential.
    nonisolated static func accountServer(for record: JellyfinAccountRecord, token: String?) -> AccountServer {
        func endpoint(_ url: URL, local: Bool) -> ServerEndpoint {
            let scheme = url.scheme?.lowercased() ?? "https"
            return ServerEndpoint(
                protocol: scheme,
                address: url.host ?? "",
                port: url.port ?? (scheme == "https" ? 443 : 80),
                uri: url.absoluteString,
                local: local,
                relay: false,
                iPv6: url.host?.contains(":")
            )
        }
        var connections = [endpoint(record.baseURL, local: false)]
        if let local = record.localAddress {
            connections.append(endpoint(local, local: true))
        }
        return AccountServer(
            name: record.serverName,
            clientIdentifier: record.serverID,
            product: "Jellyfin Server",
            productVersion: record.serverVersion,
            platform: nil,
            platformVersion: nil,
            provides: "server",
            owned: true,
            presence: true,
            accessToken: token,
            sourceTitle: nil,
            connections: connections
        )
    }

    /// A client for the active user on `baseURL` (the pool's live endpoint
    /// when there is one).
    @MainActor
    func client(
        for record: JellyfinAccountRecord,
        baseURL: URL? = nil,
        transport: (any JellyfinTransport)? = nil
    ) -> JellyfinClient? {
        guard let token = token(for: record),
              !(state.activeUserNeedsSignIn && record.id == state.activeAccountID) else { return nil }
        return JellyfinClient(
            baseURL: baseURL ?? recovering?.session(for: record.serverID)?.baseURL ?? record.baseURL,
            identity: .dusk(deviceID: record.deviceID),
            credentials: JellyfinCredentials(accessToken: token, userID: record.userID),
            transport: transport ?? sessions.sharedTransport
        )
    }

    /// Runs before every connect pass, so it uses the probe session: on a
    /// plane's Wi-Fi the shared one waited out its 30 s budget before the
    /// server was even tried, and the offline Downloads waited with it.
    @MainActor
    func refresh() async throws {
        guard let record = state.activeRecord,
              let client = client(for: record, transport: sessions.probeTransport) else { return }
        do {
            let user = try await client.send(JellyfinAPI.currentUser())
            guard var current = state.records.first(where: { $0.id == record.id }) else { return }
            current.policy = JellyfinPolicySnapshot(user.policy)
            current.userName = user.name?.nilIfEmpty ?? current.userName
            current.hasPrimaryImage = user.primaryImageTag?.nilIfEmpty != nil
            replace(current)
            // Switch User lists the server's login-screen users too.
            await refreshPublicUsers()
        } catch JellyfinError.unauthorized {
            // The token was revoked (signed out from the dashboard, or this
            // device id signed in again elsewhere): this user needs a new
            // sign-in. Nothing is removed: the account stays on the cached
            // user until it signs in again.
            jellyfinAccountLogger.notice("A saved Jellyfin user's token was revoked")
            state.activeUserNeedsSignIn = true
            state.profileSelectionRequested = false
            throw MediaServiceError.unauthorized
        } catch let error as JellyfinError {
            if case .transport = error { return }
            throw error
        }
    }

    /// Re-reads `/Users/Public` for the picker. Failures leave the last list.
    @MainActor
    func refreshPublicUsers() async {
        guard let record = state.activeRecord else { return }
        let client = JellyfinClient(
            baseURL: recovering?.session(for: record.serverID)?.baseURL ?? record.baseURL,
            identity: .dusk(deviceID: record.deviceID),
            transport: sessions.probeTransport
        )
        guard let users = try? await client.send(JellyfinAPI.publicUsers()) else { return }
        state.publicUsers = users.compactMap { user in
            guard let name = user.name?.nilIfEmpty else { return nil }
            return JellyfinPublicUser(
                id: JellyfinID.normalized(user.id),
                name: name,
                hasPassword: user.hasPassword ?? true,
                hasPrimaryImage: user.primaryImageTag?.nilIfEmpty != nil
            )
        }
    }

    @MainActor
    func switchProfile(_ profile: Profile, secret: String?) async throws {
        guard !state.activeUserNeedsSignIn else { throw MediaServiceError.unauthorized }
        if let saved = state.records.first(where: { $0.id == profile.id }), state.tokens[saved.id] != nil {
            activate(saved.id)
            return
        }
        guard let active = state.activeRecord,
              let user = state.publicUsers.first(where: { Self.accountID(for: $0, on: active) == profile.id }) else {
            throw JellyfinSignInFlow.Failure.userUnavailable
        }
        let deviceID = JellyfinClientIdentity.newDeviceID()
        let client = JellyfinClient(
            baseURL: recovering?.session(for: active.serverID)?.baseURL ?? active.baseURL,
            identity: .dusk(deviceID: deviceID),
            transport: sessions.probeTransport
        )
        let result: JellyfinAuthenticationResultDTO
        do {
            result = try await client.send(JellyfinAPI.authenticateByName(username: user.name, password: secret ?? ""))
        } catch JellyfinError.unauthorized {
            throw JellyfinSignInFlow.Failure.wrongPassword
        }
        let userID = JellyfinID.normalized(result.user.id)
        let record = JellyfinAccountRecord(
            serverID: active.serverID,
            serverName: active.serverName,
            serverVersion: active.serverVersion,
            userID: userID,
            userName: result.user.name?.nilIfEmpty ?? user.name,
            baseURL: active.baseURL,
            localAddress: active.localAddress,
            deviceID: deviceID,
            policy: JellyfinPolicySnapshot(result.user.policy),
            hasPrimaryImage: result.user.primaryImageTag?.nilIfEmpty != nil
        )
        let signedIn = client.signedIn(JellyfinCredentials(accessToken: result.accessToken, userID: userID))
        _ = try? await signedIn.send(JellyfinAPI.postCapabilities())
        add(JellyfinSignInFlow.Result(record: record, accessToken: result.accessToken))
    }

    @MainActor
    func requestProfileSelection() {
        state.profileSelectionRequested = true
        Task { await refreshPublicUsers() }
    }

    @MainActor
    func cancelProfileSelection() {
        guard state.activeRecord != nil else { return }
        state.profileSelectionRequested = false
    }

    /// Logs every saved user out on the server (`POST /Sessions/Logout`, best
    /// effort) and forgets them here: the account's entry and tokens go.
    @MainActor
    func signOutAll() async {
        await forgetAllUsers()()
    }

    /// Forgets every saved user here, at once. Returns the logout of each on
    /// its server, to run in the background.
    @MainActor
    func forgetAllUsers() -> @Sendable () async -> Void {
        let clients = state.records.compactMap { record in
            client(for: record, baseURL: record.baseURL)
        }
        if !isEphemeral {
            for id in state.records.map(\.id) {
                JellyfinAccountStore.deleteToken(recordID: id, secrets: storage.secrets)
            }
            if let serverID = serverID ?? state.records.first?.serverID {
                JellyfinAccountStore.remove(serverID: serverID, defaults: storage.defaults)
            }
        }
        state.records = []
        state.tokens = [:]
        state.activeAccountID = nil
        state.activeUserNeedsSignIn = false
        state.profileSelectionRequested = false
        state.publicUsers = []
        state.libraryViews = [:]
        let logouts = clients.map { client in
            JellyfinClient(
                baseURL: client.baseURL, identity: client.identity,
                credentials: client.credentials, transport: sessions.probeTransport
            )
        }
        return {
            await withTaskGroup(of: Void.self) { group in
                for client in logouts {
                    group.addTask { _ = try? await client.send(JellyfinAPI.logout()) }
                }
            }
        }
    }

    /// Logs out a sign-in that is not kept (best effort).
    @MainActor
    func discard(_ result: JellyfinSignInFlow.Result) async {
        let client = JellyfinClient(
            baseURL: result.record.baseURL,
            identity: .dusk(deviceID: result.record.deviceID),
            credentials: JellyfinCredentials(accessToken: result.accessToken, userID: result.record.userID),
            transport: sessions.probeTransport
        )
        _ = try? await client.send(JellyfinAPI.logout())
    }

    // MARK: - Helpers

    nonisolated static func accountID(for user: JellyfinPublicUser, on server: JellyfinAccountRecord) -> String {
        JellyfinAccountRecord.accountID(serverID: server.serverID, userID: user.id)
    }

    @MainActor
    private func activate(_ id: String) {
        state.activeAccountID = id
        state.profileSelectionRequested = false
        persist()
    }

    @MainActor
    private func replace(_ record: JellyfinAccountRecord) {
        guard let index = state.records.firstIndex(where: { $0.id == record.id }),
              state.records[index] != record else { return }
        state.records[index] = record
        persist()
    }
}
