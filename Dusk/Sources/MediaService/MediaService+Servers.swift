import Foundation
import OSLog

/// Identity of the current server session: the active profile plus the pool's
/// generation, which changes on every sign-out and profile switch.
///
/// Discovery is slow enough that a profile switch routinely happens while a pass
/// is in flight. Every pass captures this before its first await and abandons
/// itself when it no longer matches, so the previous member's servers can never
/// be re-registered — with their tokens written back to the Keychain — into the
/// session that replaced them.
struct ServerSessionToken: Equatable {
    let profileID: String?
    let generation: Int
}

extension MediaService {

    var serverSessionToken: ServerSessionToken {
        ServerSessionToken(profileID: activeProfileID, generation: pool.generation)
    }

    /// The driving account's servers, as its service lists them.
    func discoverServers() async throws -> [AccountServer] {
        let id = drivingAccount.account.id
        return try await drivingSession.discoverServers().map { $0.filed(underAccount: id) }
    }

    /// Connects every enabled server of every account in parallel: each
    /// account discovers its servers at the same time, the results fold into
    /// the stored priority order, then the pool races each server's
    /// connections on its own. Never fails because one server, or one
    /// account other than the driving one, is unreachable: it throws only
    /// when the driving account itself cannot be used.
    ///
    /// This is the only entry point that connects the accounts; feature
    /// screens go through `ServerConnectionCoordinator` instead.
    @discardableResult
    func connectAllServers(trigger: String = "Connect") async throws -> [ServerSession] {
        try ensureMaySignInToServers()
        let accounts = signedInAccounts
        let driver = drivingAccount
        let driverSession = driver.session
        var driverCanConnect = driverSession.hasActiveCredential
            && driverSession.canDiscoverServers
            && driverSession.state != .needsProfile
            && driverSession.state != .needsSignIn
        // A driving account that needs a new sign-in leaves the others
        // connected (plan §4.3); alone it has nothing to connect.
        guard driverCanConnect || drivingAccountNeedsSignInWithOthers else {
            throw MediaServiceError.notAuthenticated
        }

        let session = serverSessionToken
        // An account-wide pass means "try again now", so it lifts the per-server
        // recovery cooldowns instead of letting them fail requests fast.
        serverRecoveryCooldowns = [:]
        recordActiveProfile()
        // The user's permissions and name can change on the server; a
        // revoked credential ends this user's session here (throws).
        if driverCanConnect {
            do {
                try await driverSession.refreshActiveUser()
            } catch MediaServiceError.unauthorized where drivingAccountNeedsSignInWithOthers {
                // Revoked now, beside another account: the app stays up and
                // the pass goes on with what the driving account remembers.
                driverCanConnect = false
            }
            guard session == serverSessionToken else { return [] }
        }

        // Every account asks its service at the same time; each one's
        // answer waits only for itself.
        let driverDiscovers = driverCanConnect
        let discoveries = accounts.enumerated().map { index, account in
            let isDriving = account === driver && driverDiscovers
            return Task { @MainActor in
                await self.discover(account, order: index, isDriving: isDriving)
            }
        }
        var passes: [AccountPass] = []
        for discovery in discoveries {
            passes.append(await discovery.value)
        }

        // The profile changed (or the session was torn down) while the
        // accounts' services were answering: reconciling or connecting now
        // would hand the new identity the previous profile's servers and
        // tokens.
        guard session == serverSessionToken else {
            plexAuthLogger.notice("Discarding a connect pass that belongs to a previous session")
            return []
        }
        // The driving account's credential was refused while it discovered,
        // beside another account (plan §4.3): it brings what it remembers and
        // the pass goes on for the others.
        if drivingAccountNeedsSignInWithOthers,
           let index = passes.firstIndex(where: { $0.accountID == driver.account.id && $0.failure != nil }) {
            let id = driver.account.id
            passes[index] = AccountPass(
                accountID: id, order: passes[index].order,
                servers: storedServers(of: driver).map { $0.filed(underAccount: id) }, failure: nil
            )
        }
        let driverFailure = passes.first { $0.accountID == driver.account.id }?.failure
        if let driverFailure, !Self.isTransportFailure(driverFailure) {
            throw driverFailure
        }

        // An account removed while it was discovering brings nothing. A
        // server two accounts list belongs to the earlier one.
        let present = Set(signedInAccounts.map(\.account.id))
        var seen = Set<String>()
        let discovered = passes
            .filter { present.contains($0.accountID) }
            .flatMap(\.servers)
            .filter { seen.insert($0.clientIdentifier).inserted }

        if let failure = driverFailure {
            // The driving account's service (plex.tv) is unreachable, which
            // says nothing about the servers themselves (a LAN-only network).
            // Validate and select from the stored snapshots instead of leaving
            // restored sessions unchecked; only a pass that finds nothing at
            // all reports the error.
            guard discovered.contains(where: { serverPriority.isEnabled($0.clientIdentifier) }) else { throw failure }
            plexConnectionLogger.notice("plex.tv unreachable (\(failure.localizedDescription, privacy: .public)); selecting from stored snapshots")
            // Keep disabled snapshots too: connectAll persists the full known
            // list, skips disabled servers and probes the rest in parallel.
            await pool.connectAll(
                discovered, priority: serverPriority,
                trigger: "\(trigger) (plex.tv unreachable)", using: bootstrapSession
            )
            guard !pool.connections.isEmpty else { throw failure }
            return pool.connections
        }

        serverPriority.reconcile(discovered: discovered)

        await pool.connectAll(discovered, priority: serverPriority, trigger: trigger, using: bootstrapSession)

        // The library-order cache is keyed on the connected servers in priority
        // order, so it invalidates itself when that set or its order changes;
        // nothing has to be dropped here.
        return pool.connections
    }

    /// Resolves the users of an account that does not drive, once, without
    /// gating anything (plan §4.3): it opens on the member chosen when it was
    /// added, or offline on its cached one. A failure leaves the account as
    /// it is; its servers come from what it remembers. Joins a bootstrap
    /// already running for the account.
    func bootstrapInBackground(_ account: any MediaAccountProvider) async {
        let id = account.account.id
        if let running = accountBootstrapTasks[id] {
            await running.value
            return
        }
        guard account.session.state == .bootstrapping, account.session.isSignedIn else { return }
        let task = Task { @MainActor in
            do {
                try await account.session.bootstrap()
            } catch {
                accountsLogger.notice("An account other than the driving one could not resolve its users: \(error.localizedDescription, privacy: .public)")
            }
        }
        accountBootstrapTasks[id] = task
        await task.value
        accountBootstrapTasks[id] = nil
    }

    /// One account's part of a connect pass. `@unchecked`: `failure` is any
    /// error, read only on the main actor.
    struct AccountPass: @unchecked Sendable {
        let accountID: String
        let order: Int
        /// The account's servers, filed under it.
        let servers: [AccountServer]
        /// Why the driving account's discovery failed (its stored servers
        /// stand in when that is a transport failure). Always nil for another
        /// account.
        let failure: (any Error)?
    }

    /// Asks one account for its servers. The driving account's failure is
    /// the pass's to judge; any other account that cannot discover (offline,
    /// waiting for a user, a revoked credential) brings the servers it
    /// remembers, so they show as offline or not signed in rather than
    /// vanishing, and never fails the pass.
    private func discover(_ account: any MediaAccountProvider, order: Int, isDriving: Bool) async -> AccountPass {
        let id = account.account.id
        let session = account.session
        func pass(_ servers: [AccountServer], _ failure: (any Error)? = nil) -> AccountPass {
            AccountPass(accountID: id, order: order, servers: servers.map { $0.filed(underAccount: id) }, failure: failure)
        }
        if !isDriving, account !== drivingAccount {
            await bootstrapInBackground(account)
        }
        let canDiscover = session.hasActiveCredential
            && session.canDiscoverServers
            && session.state == .ready
        guard isDriving || canDiscover else { return pass(storedServers(of: account)) }
        do {
            if !isDriving {
                try await session.refreshActiveUser()
            }
            let servers = try await session.discoverServers()
            noteDiscovery(of: id, listed: servers)
            return pass(servers)
        } catch {
            guard !isDriving else {
                return Self.isTransportFailure(error) ? pass(storedServers(of: account), error) : pass([], error)
            }
            accountsLogger.notice("An account other than the driving one could not discover its servers: \(error.localizedDescription, privacy: .public)")
            return pass(storedServers(of: account))
        }
    }

    /// Connects the servers of one account that just joined (Add Server, Sign
    /// In Again) without a full pass: the others keep running.
    func connectServers(of account: any MediaAccountProvider, trigger: String) async {
        let id = account.account.id
        if account !== drivingAccount {
            await bootstrapInBackground(account)
        }
        var servers: [AccountServer]
        do {
            servers = try await account.session.discoverServers().map { $0.filed(underAccount: id) }
            noteDiscovery(of: id, listed: servers)
        } catch {
            servers = storedServers(of: account)
        }
        // A server another account already brought stays that account's
        // (the earlier one in the roster owns it, plan §4.3).
        let present = Set(signedInAccounts.map(\.account.id))
        servers.removeAll { server in
            guard let owner = pool.accountID(forServer: server.clientIdentifier) else { return false }
            return owner != id && present.contains(owner)
        }
        await rankServers(ofAccountsBefore: account)
        serverPriority.reconcile(discovered: servers)
        for server in servers {
            serverRecoveryCooldowns[server.clientIdentifier] = nil
            await pool.connect(to: server, priority: serverPriority, trigger: trigger)
        }
        accountsLogger.notice("Connected an account with \(servers.count, privacy: .public) server(s)")
    }

    /// Server Priority keeps its stored order and appends a new server at the
    /// end. An account added before a connect pass has ranked the accounts
    /// ahead of it (a fresh sign-in, the next account added at once) would
    /// otherwise put its server first: their servers are appended first, in
    /// roster order, from what they listed this launch, else what they
    /// remember, else a discovery now.
    private func rankServers(ofAccountsBefore account: any MediaAccountProvider) async {
        for earlier in signedInAccounts {
            guard earlier !== account else { return }
            let id = earlier.account.id
            var identifiers = listedServerIDs[id] ?? storedServers(of: earlier).map(\.clientIdentifier)
            let session = earlier.session
            if identifiers.isEmpty, session.hasActiveCredential, session.canDiscoverServers,
               let servers = try? await session.discoverServers() {
                let filed = servers.map { $0.filed(underAccount: id) }
                noteDiscovery(of: id, listed: filed)
                identifiers = filed.map(\.clientIdentifier)
            }
            serverPriority.reconcile(identifiers: identifiers)
        }
    }

    /// An account's discovery answered: what it listed is remembered for a
    /// hand-over (`removeAccount`), and the servers handed to it while it
    /// could not be asked are settled: those it lists stay (the pass connects
    /// them with its own token), the rest leave.
    func noteDiscovery(of accountID: String, listed servers: [AccountServer]) {
        listedServerIDs[accountID] = servers.map(\.clientIdentifier)
        let listed = Set(servers.map(\.clientIdentifier))
        var pending = ServerPool.pendingHandovers
        let waiting = Set(pending.filter { $0.value == accountID }.keys)
        guard !waiting.isEmpty else { return }
        for serverID in waiting {
            pending[serverID] = nil
        }
        ServerPool.pendingHandovers = pending
        let gone = waiting.subtracting(listed)
        if !gone.isEmpty {
            // Not shared after all: they leave as the removed account's did,
            // downloads included (plan D3).
            let heldElsewhere = signedInAccounts
                .filter { $0.account.id != accountID }
                .reduce(into: Set<String>()) { $0.formUnion(serverIDs(of: $1)) }
            let leaving = gone.subtracting(heldElsewhere)
            if !leaving.isEmpty {
                onAccountServersLeaving?(leaving)
            }
            forgetServers(gone)
        }
        accountsLogger.notice("Settled \(waiting.count, privacy: .public) handed-over server(s); \(gone.count, privacy: .public) left")
    }

    /// Re-discovers one server and re-races its connections. Used when a request
    /// to that server fails in a way a fresh endpoint could fix. Only that
    /// server's state changes; every other session keeps running.
    ///
    /// The server's own account is asked (`owningAccount`): an account that
    /// is its one server reconnects its stored address; a directory account
    /// (plex.tv) re-discovers, and when it cannot be reached (a LAN-only
    /// network, plex.tv down) the last known server snapshot is selected from
    /// instead: its connections, plus the endpoint that worked last, are
    /// usually all a LAN needs.
    @discardableResult
    func reconnectServer(serverID: String, reason: String = "Reconnect") async throws -> ServerSession {
        let owner = owningAccount(forServer: serverID)
        let account = owner.session
        let ownerID = owner.account.id
        if account.accountServerID != nil {
            // An account that is its one server: reconnect its stored address.
            guard let server = storedServers(of: owner).first(where: { $0.clientIdentifier == serverID }) else {
                throw MediaServiceError.noServerConnected
            }
            plexConnectionLogger.notice("Re-selecting connection for \(server.name, privacy: .public): \(reason, privacy: .public)")
            guard let connection = await pool.connect(to: server, priority: serverPriority, trigger: reason) else {
                throw connectionFailure(for: server)
            }
            serverRecoveryCooldowns[serverID] = nil
            return connection
        }
        guard account.hasActiveCredential else { throw MediaServiceError.notAuthenticated }

        let session = serverSessionToken

        return try await retryAfterFreshAuthentication(forServer: serverID) {
            let server: AccountServer
            do {
                let refreshedServers = try await account.discoverServers()
                // Same rule as a full pass: a session that has since been replaced
                // must not get this server (and its token) grafted onto it.
                guard session == serverSessionToken else {
                    throw MediaServiceError.noServerConnected
                }
                guard let found = refreshedServers.first(where: { $0.clientIdentifier == serverID }) else {
                    pool.markOffline(serverID: serverID, reason: "This server is no longer shared with your account.")
                    throw MediaServiceError.noServerConnected
                }
                server = found.filed(underAccount: ownerID)
            } catch let error as MediaServiceError where Self.isTransportFailure(error) {
                guard session == serverSessionToken, let snapshot = pool.server(for: serverID) else { throw error }
                plexConnectionLogger.notice("plex.tv unreachable (\(error.localizedDescription, privacy: .public)); selecting from the stored snapshot")
                server = snapshot
            }

            plexConnectionLogger.notice("Re-selecting connection for \(server.name, privacy: .public): \(reason, privacy: .public)")

            guard let connection = await pool.connect(to: server, priority: serverPriority, trigger: reason) else {
                throw connectionFailure(for: server)
            }
            serverRecoveryCooldowns[serverID] = nil
            return connection
        }
    }

    private static func isTransportFailure(_ error: any Error) -> Bool {
        guard let error = error as? MediaServiceError else { return false }
        return switch error {
        case .networkError, .httpError: true
        default: false
        }
    }

    /// Per-server recovery for the request layer: one reconnect at a time per
    /// server, joined by everyone who needs it, with a short cooldown after a
    /// failure.
    ///
    /// A screen makes a dozen requests at once. Without this, a single offline
    /// server turns every one of them into its own plex.tv discovery plus a full
    /// probe race, which is both slow and a good way to get rate-limited. During
    /// the cooldown requests to that server fail fast instead; an account-wide
    /// pass (`connectAllServers`) and the explicit Retry in Server Priority
    /// clear it, because those are the user asking for another attempt.
    @discardableResult
    func recoverServer(serverID: String, reason: String = "Request failed") async throws -> ServerSession {
        try ensureMaySignInToServers()
        if let existing = serverRecoveryTasks[serverID] {
            return try await existing.value
        }

        if let coolingDownUntil = serverRecoveryCooldowns[serverID], coolingDownUntil > .now {
            throw recentRecoveryFailure(for: serverID)
        }

        let task = Task { @MainActor [weak self] () throws -> ServerSession in
            guard let self else { throw MediaServiceError.noServerConnected }
            return try await self.reconnectServer(serverID: serverID, reason: reason)
        }
        serverRecoveryTasks[serverID] = task

        do {
            let connection = try await task.value
            serverRecoveryTasks[serverID] = nil
            serverRecoveryCooldowns[serverID] = nil
            return connection
        } catch {
            serverRecoveryTasks[serverID] = nil
            serverRecoveryCooldowns[serverID] = .now.addingTimeInterval(Self.serverRecoveryCooldown)
            throw error
        }
    }

    /// A local-only offline profile (`offlineSessionIsLocalOnly`) was never
    /// signed in: it may play its downloads, but no server is reached with
    /// it, not even one a stored snapshot still knows, until its account
    /// answers.
    private func ensureMaySignInToServers() throws {
        guard !offlineSessionIsLocalOnly else {
            throw MediaServiceError.networkError(URLError(.notConnectedToInternet).localizedDescription)
        }
    }

    /// The error a request gets while its server is on the recovery cooldown.
    /// It repeats why the server is unusable rather than inventing a new reason.
    private func recentRecoveryFailure(for serverID: String) -> Error {
        switch pool.state(for: serverID) {
        case .unauthorized:
            return MediaServiceError.unauthorized
        case let .offline(reason):
            return MediaServiceError.networkError(reason)
        default:
            return MediaServiceError.networkError(
                "Could not connect to \(pool.displayName(for: serverID))"
            )
        }
    }

    /// Re-authorizes a single server. A 401 from one server says nothing about
    /// the others, so this never touches the rest of the pool.
    func refreshServerAuthorization(serverID: String) async throws {
        guard owningAccount(forServer: serverID).session.canDiscoverServers else {
            throw MediaServiceError.unauthorized
        }
        try await recoverServer(serverID: serverID, reason: "Not connected / token refresh")
    }

    /// Turns a pool failure state into the error the call site expects.
    private func connectionFailure(for server: AccountServer) -> Error {
        switch pool.state(for: server.clientIdentifier) {
        case .unauthorized:
            let fresh = isAuthenticationFresh(forServer: server.clientIdentifier)
            plexAuthLogger.notice("Server connect received 401 for \(server.name, privacy: .public) during bootstrap=\(fresh, privacy: .public)")
            return fresh
                ? AuthenticationBootstrapError.waitingForPropagation
                : MediaServiceError.unauthorized
        case let .offline(reason):
            return MediaServiceError.networkError(reason)
        default:
            return MediaServiceError.networkError("Could not connect to \(server.name)")
        }
    }
}
