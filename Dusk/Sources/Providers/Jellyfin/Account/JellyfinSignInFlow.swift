import Foundation

/// Jellyfin's sign-in (docs/jellyfin/04-architecture.md §7.2): a server
/// address, then a Quick Connect code approved on another device or a user
/// name and password. The steps are `SignInJellyfinFlowView`; the result goes
/// to `MediaService.completeJellyfinSignIn`.
///
/// One attempt holds one fresh `DeviceId` from the moment it starts: the token
/// it ends with is bound to that id, and no other account shares it.
struct JellyfinSignInFlow: SignInFlow {
    let account: JellyfinAccountProvider

    var kind: ProviderKind { .jellyfin }
    var productName: String { "Jellyfin" }

    /// A server that answered as Jellyfin at one of the typed address's URLs.
    struct Server: Sendable, Hashable {
        let baseURL: URL
        let info: JellyfinPublicSystemInfoDTO
        let quickConnectEnabled: Bool
        /// The server hosts jellyfin-web with the Quick Connect page that
        /// takes the code from its URL (`JellyfinQuickConnectLink`).
        let hasQuickConnectPage: Bool
        /// The `DeviceId` this attempt signs in with.
        let deviceID: String

        var name: String { info.serverName?.nilIfEmpty ?? baseURL.host ?? "Jellyfin" }

        /// What the QR code opens: the approval page with `code` filled in.
        /// nil when the server has no such page.
        func quickConnectApprovalURL(code: String) -> URL? {
            hasQuickConnectPage ? JellyfinQuickConnectLink.approvalURL(baseURL: baseURL, code: code) : nil
        }
    }

    /// The end of a sign-in: everything the account needs to save.
    struct Result: Sendable {
        let record: JellyfinAccountRecord
        let accessToken: String

        /// What the roster adds (`MediaService.addAccount`): the account is
        /// the server, the record rides along for the account to store.
        var signInResult: SignInResult {
            SignInResult(
                kind: .jellyfin,
                identity: record.serverID,
                userName: record.userName,
                serverName: record.serverName,
                credential: accessToken,
                payload: JellyfinSignInPayload(record: record)
            )
        }
    }

    enum Failure: Error, Equatable, LocalizedError, AnalyticsCauseCarrying {
        case invalidAddress
        /// The message shown, and the reportable cause of the most preferred
        /// address's failure (`URLError` domain/code, HTTP status).
        case unreachable(String, cause: AnalyticsErrorCause? = nil)
        case notJellyfin
        case wrongCredentials
        case wrongPassword
        case userUnavailable
        /// Add Server only: the server is in Dusk already.
        case serverAlreadyAdded

        var errorDescription: String? {
            switch self {
            case .invalidAddress: "Enter a server address, like jellyfin.example.com."
            case let .unreachable(reason, _): reason
            case .notJellyfin: "No Jellyfin server answered at this address."
            case .wrongCredentials: "Incorrect user name or password."
            case .wrongPassword: "Incorrect password."
            case .userUnavailable: "That user is no longer available."
            case .serverAlreadyAdded: "This server is already in Dusk."
            }
        }

        /// The case name as `kind`, plus what `unreachable` knows about its
        /// cause. The bridged domain (`…Failure`) and code (the case tag) say
        /// nothing, so they are never sent.
        var analyticsCause: AnalyticsErrorCause? {
            var cause: AnalyticsErrorCause
            switch self {
            case .invalidAddress: cause = AnalyticsErrorCause(kind: .invalidAddress)
            case let .unreachable(_, underlying): cause = underlying ?? AnalyticsErrorCause(); cause.kind = .unreachable
            case .notJellyfin: cause = AnalyticsErrorCause(kind: .notJellyfin)
            case .wrongCredentials: cause = AnalyticsErrorCause(kind: .wrongCredentials)
            case .wrongPassword: cause = AnalyticsErrorCause(kind: .wrongPassword)
            case .userUnavailable: cause = AnalyticsErrorCause(kind: .userUnavailable)
            case .serverAlreadyAdded: cause = AnalyticsErrorCause(kind: .serverAlreadyAdded)
            }
            return cause
        }
    }

    // MARK: - Address

    /// Tries every URL the address stands for at once (`JellyfinAddress`).
    /// The most preferred URL wins as soon as every URL before it has failed;
    /// a less preferred one that answers first wins after `preferenceGrace`,
    /// so a bare host whose HTTPS port drops packets does not wait for its
    /// timeout, and one that serves both still lands on HTTPS.
    @MainActor
    func connect(to address: String) async throws -> Server {
        let candidates = JellyfinAddress.candidates(for: address)
        guard !candidates.isEmpty else { throw Failure.invalidAddress }
        let deviceID = JellyfinClientIdentity.newDeviceID()
        let identity = JellyfinClientIdentity.dusk(deviceID: deviceID)
        let transport = account.sessions.probeTransport

        let outcomes = await Self.race(candidates, grace: Self.preferenceGrace) { url in
            await Self.probePublicInfo(baseURL: url, identity: identity, transport: transport)
        }

        guard let index = outcomes.firstIndex(where: { $0?.info != nil }),
              let info = outcomes[index]?.info else {
            if outcomes.contains(where: { $0?.isOtherServer == true }) { throw Failure.notJellyfin }
            let failed = outcomes.lazy.compactMap { $0 }.first { $0.failure != nil }
            throw Failure.unreachable(failed?.failure ?? "Could not reach this server.", cause: failed?.cause)
        }
        let baseURL = candidates[index]
        let client = JellyfinClient(baseURL: baseURL, identity: identity, transport: transport)
        async let quickConnect = (try? await client.send(JellyfinAPI.quickConnectEnabled())) ?? false
        // A server can run without the bundled web client (`--nowebclient`).
        async let webClient = Self.hasQuickConnectPage(client: client, version: info.version)
        let quickConnectEnabled = await quickConnect
        return Server(
            baseURL: baseURL,
            info: info,
            quickConnectEnabled: quickConnectEnabled,
            hasQuickConnectPage: quickConnectEnabled ? await webClient : false,
            deviceID: deviceID
        )
    }

    private static func hasQuickConnectPage(client: JellyfinClient, version: String?) async -> Bool {
        guard JellyfinQuickConnectLink.webSupportsCodeLink(serverVersion: version) else { return false }
        return (try? await client.send(JellyfinAPI.webClientIndex())) != nil
    }

    /// How long a less preferred URL that answered waits for a more preferred
    /// one still running. A server that answers at all answers in this time.
    static let preferenceGrace: Duration = .milliseconds(600)

    /// Probes every candidate in parallel. Returns when the most preferred
    /// one still possible answered, `grace` after the first answer, or when
    /// all have failed; candidates still running are cancelled and stay nil.
    nonisolated static func race(
        _ candidates: [URL],
        grace: Duration,
        probe: @escaping @Sendable (URL) async -> ProbeOutcome
    ) async -> [ProbeOutcome?] {
        enum Event: Sendable {
            case probed(Int, ProbeOutcome)
            case graceOver
        }
        return await withTaskGroup(of: Event.self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask { .probed(index, await probe(url)) }
            }
            var outcomes = [ProbeOutcome?](repeating: nil, count: candidates.count)
            var graceStarted = false
            var graceOver = false
            var pending = candidates.count
            for await event in group {
                switch event {
                case let .probed(index, outcome):
                    outcomes[index] = outcome
                    pending -= 1
                case .graceOver:
                    graceOver = true
                }
                // The most preferred URL that answered, once every URL before it failed.
                if let first = outcomes.firstIndex(where: { $0 == nil || $0?.info != nil }),
                   outcomes[first]?.info != nil {
                    break
                }
                guard outcomes.contains(where: { $0?.info != nil }) else {
                    if pending == 0 { break }
                    continue
                }
                if graceOver || pending == 0 { break }
                if !graceStarted {
                    graceStarted = true
                    group.addTask {
                        _ = await Swift.Result<Void, any Error>.capturing { try await Task.sleep(for: grace) }
                        return .graceOver
                    }
                }
            }
            group.cancelAll()
            return outcomes
        }
    }

    struct ProbeOutcome: Sendable, Equatable {
        var info: JellyfinPublicSystemInfoDTO?
        var isOtherServer = false
        var failure: String?
        /// Why `failure` happened, for error reports.
        var cause: AnalyticsErrorCause?
    }

    @inline(never)
    private static func probePublicInfo(
        baseURL: URL,
        identity: JellyfinClientIdentity,
        transport: any JellyfinTransport
    ) async -> ProbeOutcome {
        let client = JellyfinClient(baseURL: baseURL, identity: identity, transport: transport)
        do {
            let info = try await client.send(JellyfinAPI.publicSystemInfo())
            // Emby answers the same route; only Jellyfin names itself so.
            if let product = info.productName, !product.localizedCaseInsensitiveContains("jellyfin") {
                return ProbeOutcome(isOtherServer: true)
            }
            return ProbeOutcome(info: info)
        } catch let error as JellyfinError {
            switch error {
            case .transport(_, let description, _):
                return ProbeOutcome(failure: description, cause: AnalyticsErrorCause(error: error))
            case .decoding, .unexpectedResponse, .notFound: return ProbeOutcome(isOtherServer: true)
            default: return ProbeOutcome(failure: error.localizedDescription, cause: AnalyticsErrorCause(error: error))
            }
        } catch {
            return ProbeOutcome(failure: error.localizedDescription, cause: AnalyticsErrorCause(error: error))
        }
    }

    // MARK: - Password

    @MainActor
    func signIn(to server: Server, username: String, password: String) async throws -> Result {
        let client = makeClient(for: server)
        do {
            let result = try await client.send(JellyfinAPI.authenticateByName(username: username, password: password))
            return try await finish(result, server: server, client: client)
        } catch JellyfinError.unauthorized {
            throw Failure.wrongCredentials
        }
    }

    // MARK: - Quick Connect

    /// A code screen's session (`JellyfinQuickConnectSession`): a code to
    /// enter on another device, polled until approved, then signed in with.
    @MainActor
    func quickConnectSession(on server: Server, pollInterval: Duration = .seconds(3)) -> JellyfinQuickConnectSession {
        let client = makeClient(for: server)
        return JellyfinQuickConnectSession(steps: .init(
            initiate: {
                let request = try await client.send(JellyfinAPI.quickConnectInitiate())
                return (request.code ?? "", request.secret)
            },
            isApproved: { secret in
                try await client.send(JellyfinAPI.quickConnectState(secret: secret)).authenticated
            },
            authenticate: { secret in
                let result = try await client.send(JellyfinAPI.authenticateWithQuickConnect(secret: secret))
                return try await finish(result, server: server, client: client)
            }
        ), pollInterval: pollInterval)
    }

    // MARK: - Shared

    @MainActor
    private func makeClient(for server: Server) -> JellyfinClient {
        JellyfinClient(
            baseURL: server.baseURL,
            identity: .dusk(deviceID: server.deviceID),
            transport: account.sessions.probeTransport
        )
    }

    /// Builds the record and tells the server what this client can do
    /// (`POST /Sessions/Capabilities/Full`, once per sign-in).
    @MainActor
    private func finish(
        _ result: JellyfinAuthenticationResultDTO,
        server: Server,
        client: JellyfinClient
    ) async throws -> Result {
        let serverID = JellyfinID.normalized(result.serverID?.nilIfEmpty ?? server.info.id)
        let userID = JellyfinID.normalized(result.user.id)
        let record = JellyfinAccountRecord(
            serverID: serverID,
            serverName: server.name,
            serverVersion: server.info.version,
            userID: userID,
            userName: result.user.name?.nilIfEmpty ?? "Jellyfin",
            baseURL: server.baseURL,
            localAddress: JellyfinAddress.localAddress(server.info.localAddress, distinctFrom: server.baseURL),
            deviceID: server.deviceID,
            policy: JellyfinPolicySnapshot(result.user.policy),
            hasPrimaryImage: result.user.primaryImageTag?.nilIfEmpty != nil
        )
        let signedIn = client.signedIn(JellyfinCredentials(accessToken: result.accessToken, userID: userID))
        _ = try? await signedIn.send(JellyfinAPI.postCapabilities())
        return Result(record: record, accessToken: result.accessToken)
    }

    /// The account a finished sign-in stands for.
    func storedAccount(for result: Result) -> StoredAccount {
        StoredAccount(
            id: JellyfinAccountProvider.accountID(serverID: result.record.serverID),
            kind: .jellyfin,
            displayName: result.record.userName,
            credentialRef: JellyfinAccountStore.tokenKey(recordID: result.record.id),
            deviceID: result.record.deviceID
        )
    }
}
