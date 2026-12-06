import Foundation
import Testing
@testable import Dusk

/// EA-02 (docs/accounts/equal-accounts-plan.md §4, §6, §8.1): the roster on
/// the facade. Order and the driving account, add, remove, the takeover,
/// a duplicate refused, one account failing, a revoked credential, the round
/// trip (invariant 3) and 2.0 containers (invariant 8).
///
/// The accounts are `RosterTestAccount`s from a factory registered for
/// Jellyfin, so the facade runs on the same seams the providers use, without
/// a network. Each test has its own defaults domain and secret store; the
/// pool's own keys in the standard domain are put back afterwards.
@Suite("Account roster", .serialized)
@MainActor
struct AccountRosterTests {
    // MARK: Order and driver

    @Test func aStoredRosterRestoresInOrderAndTheFirstDrives() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A")
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])

        let service = rig.makeService()
        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A"), rig.id("B")])
        #expect(service.drivingAccount.account.id == rig.id("A"))
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "scope-A")
        #expect(service.accountRows.map(\.isDriving) == [true, false])
    }

    @Test func anEntryWithoutAnAccountReadsAsSignedOut() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.storeRoster(["A"])

        let service = rig.makeService()
        #expect(!service.isAuthenticated)
        #expect(service.sessionState == .signedOut)
        #expect(service.accounts.entries.map(\.id) == [rig.id("A")])
    }

    // MARK: Add

    @Test func addingAppendsAndADuplicateIsRefused() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()

        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A"), rig.id("B")])
        #expect(rig.storedRoster == [rig.id("A"), rig.id("B")])
        #expect(service.activeProfileID == "scope-A")

        await #expect(throws: AccountRosterError.duplicate) {
            try await service.addAccount(rig.result("B"))
        }
        #expect(rig.storedRoster == [rig.id("A"), rig.id("B")])
    }

    @Test func theFirstSignInStoresItsProfile() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()

        try await service.addAccount(rig.result("A"))
        #expect(service.profileStore.scopeID(holding: rig.key("A")) == "scope-A")
    }

    // MARK: Remove and takeover

    @Test func removingTheDrivingAccountHandsTheScopeToTheNext() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        let sentinel = "IPTVSources.scope-A"
        UserDefaults.standard.set(Data("[]".utf8), forKey: sentinel)
        defer { UserDefaults.standard.removeObject(forKey: sentinel) }

        await service.removeAccount(rig.id("A"))

        #expect(service.drivingAccount.account.id == rig.id("B"))
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "scope-A")
        #expect(rig.directory.account("A")?.testSession.didSignOut == true)
        #expect(rig.storedRoster == [rig.id("B")])
        // Both drivers open the scope; the data filed under it stays.
        #expect(Set(service.profileStore.driverKeys(scopeID: "scope-A")) == [rig.key("A"), rig.key("B")])
        #expect(UserDefaults.standard.data(forKey: sentinel) != nil)
    }

    @Test func removingAnotherAccountKeepsTheDriver() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))

        await service.removeAccount(rig.id("B"))

        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A")])
        #expect(service.activeProfileID == "scope-A")
        #expect(service.profileStore.scopeID(holding: rig.key("B")) == nil)
    }

    @Test func removingTheLastAccountSignsOut() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))

        await service.removeAccount(rig.id("A"))

        #expect(service.sessionState == .signedOut)
        #expect(rig.storedRoster == [])
    }

    @Test func serverPriorityRemovesOnlyOneServerAccountsBesideAnother() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        #expect(service.removableServerIDs.isEmpty)
        try await service.addAccount(rig.result("B"))
        #expect(service.removableServerIDs == [rig.serverID("A"), rig.serverID("B")])

        await service.removeServer(rig.serverID("B"))
        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A")])
    }

    // MARK: Round trip (invariant 3)

    @Test func signingInAgainFindsTheSameProfile() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        #expect(service.activeProfileID == "scope-A")

        service.signOutOfEverything()
        #expect(service.sessionState == .signedOut)
        #expect(rig.storedRoster == [])

        try await service.addAccount(rig.result("A", scope: "scope-A-derived-again"))
        #expect(service.activeProfileID == "scope-A")
    }

    @Test func afterATakeoverEitherDriverFindsTheScope() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        await service.removeAccount(rig.id("A"))

        service.signOutOfEverything()
        try await service.addAccount(rig.result("B"))
        #expect(service.activeProfileID == "scope-A")

        service.signOutOfEverything()
        try await service.addAccount(rig.result("A"))
        #expect(service.activeProfileID == "scope-A")
    }

    // MARK: Invariant 1: nothing stored before the account confirmed a user

    @Test func aDriverWithoutAUserStoresNoProfile() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A", state: .needsProfile)
        rig.storeRoster(["A"])
        let service = rig.makeService()

        try await service.bootstrapHomeSession()

        #expect(rig.defaults.object(forKey: ProfileStore.defaultsKey) == nil)
        #expect(service.activeProfileID == "scope-A")
    }

    // MARK: Connect pass

    @Test func oneAccountFailingLeavesTheOthersConnected() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A")
        rig.directory.seed("B").testSession.discoveryError = MediaServiceError.unauthorized
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try await service.connectAllServers(trigger: "Test")

        #expect(service.pool.server(for: rig.serverID("A"))?.accountID == rig.id("A"))
        // B's server is still listed, from what B remembers.
        #expect(service.pool.server(for: rig.serverID("B"))?.accountID == rig.id("B"))
    }

    @Test func theDrivingAccountFailingFailsThePass() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A").testSession.discoveryError = MediaServiceError.unauthorized
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        await #expect(throws: MediaServiceError.unauthorized) {
            try await service.connectAllServers(trigger: "Test")
        }
    }

    // MARK: A revoked credential (plan §4.3)

    @Test func aRevokedDriverBesideAnotherAccountKeepsTheAppUp() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A", state: .needsSignIn)
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try await service.bootstrapHomeSession()
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "scope-A")
        #expect(!service.canSwitchProfiles)
        #expect(service.accountRows.first?.needsSignIn == true)
        // Nothing is removed automatically.
        #expect(rig.storedRoster == [rig.id("A"), rig.id("B")])

        try await service.connectAllServers(trigger: "Test")
        #expect(service.pool.server(for: rig.serverID("B")) != nil)
    }

    @Test func aDriverRevokedDuringAPassBesideAnotherKeepsTheOthersServers() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A").testSession.revokesOnRefresh = true
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try await service.connectAllServers(trigger: "Test")

        #expect(service.sessionState == .ready)
        #expect(service.homeBootstrapCompleted)
        #expect(service.activeProfileID == "scope-A")
        #expect(service.pool.server(for: rig.serverID("B"))?.accountID == rig.id("B"))
        #expect(service.pool.server(for: rig.serverID("A"))?.accountID == rig.id("A"))
        #expect(rig.storedRoster == [rig.id("A"), rig.id("B")])
    }

    @Test func aDriverRefusedWhileDiscoveringBesideAnotherKeepsThePassGoing() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A").testSession.revokesOnDiscovery = true
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try await service.connectAllServers(trigger: "Test")

        #expect(service.sessionState == .ready)
        #expect(service.pool.server(for: rig.serverID("A"))?.accountID == rig.id("A"))
        #expect(service.pool.server(for: rig.serverID("B"))?.accountID == rig.id("B"))
    }

    /// plex.tv refuses the Plex token (signed out everywhere) while a
    /// Jellyfin account is signed in: Plex is marked, the app stays up on the
    /// active profile. Alone it is the recovery screen
    /// (`PlexSessionTests.theEscapeHatchNeedsALegacySessionAndAnUnmigratedInstall`).
    @Test func aRevokedPlexTokenBesideAnotherAccountKeepsTheAppUp() async throws {
        let rig = try Rig(secrets: ["PlexAuthToken": "revoked-token"], urlProtocol: PlexRefusesEverything.self)
        defer { rig.close() }
        rig.defaults.set("owner-uuid", forKey: "PlexPrimaryProfileID")
        rig.defaults.set(true, forKey: "PlexHomeMigrationCompleted")
        rig.directory.seed("B")
        rig.storeRoster(["plex", "B"])
        let service = rig.makeService()
        #expect(service.drivingAccount.account.kind == .plex)

        try await service.bootstrapHomeSession()

        #expect(service.drivingSession.state == .needsSignIn)
        #expect(service.sessionState == .ready)
        #expect(service.homeBootstrapCompleted)
        #expect(service.activeProfileID == "owner-uuid")
        #expect(service.accountRows.first?.needsSignIn == true)
        #expect(!service.canSwitchProfiles)
        #expect(rig.storedRoster == ["plex", rig.id("B")])
        #expect(rig.secrets.string(key: "PlexAuthToken") == "revoked-token")

        try await service.connectAllServers(trigger: "Test")
        #expect(service.pool.server(for: rig.serverID("B"))?.accountID == rig.id("B"))
    }

    @Test func anOnlyDriverRevokedDuringAPassGoesToTheRecoveryScreen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A").testSession.revokesOnRefresh = true
        rig.storeRoster(["A"])
        let service = rig.makeService()

        await #expect(throws: MediaServiceError.unauthorized) {
            try await service.connectAllServers(trigger: "Test")
        }
        // ContentView reruns the bootstrap on this and shows its error.
        #expect(service.drivingAccountNeedsSignIn)
        #expect(service.sessionState == .bootstrapping)
        #expect(!service.homeBootstrapCompleted)
        await #expect(throws: MediaServiceError.unauthorized) {
            try await service.bootstrapHomeSession()
        }
    }

    @Test func anotherAccountRevokedTakesOnlyItsOwnServersDown() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A")
        let b = rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()
        try await service.connectAllServers(trigger: "Test")

        b.testSession.revoke()

        #expect(service.sessionState == .ready)
        #expect(service.pool.server(for: rig.serverID("A")) != nil)
        #expect(service.pool.server(for: rig.serverID("B")) != nil)
        #expect(service.drivingAccount.account.id == rig.id("A"))
    }

    @Test func aSignInForAnEntryWhoseCredentialIsGoneFillsIt() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A")
        rig.directory.seed("B").testSession.didSignOut = true
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()
        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A")])

        try await service.addAccount(rig.result("B"))

        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A"), rig.id("B")])
        #expect(rig.storedRoster == [rig.id("A"), rig.id("B")])
    }

    @Test func aRevokedOnlyAccountIsTheRecoveryScreen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A", state: .needsSignIn)
        rig.storeRoster(["A"])
        let service = rig.makeService()

        #expect(service.sessionState == .bootstrapping)
        await #expect(throws: MediaServiceError.unauthorized) {
            try await service.bootstrapHomeSession()
        }
        #expect(rig.storedRoster == [rig.id("A")])
    }

    @Test func signingInAgainRestoresARevokedAccount() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.directory.seed("A", state: .needsSignIn)
        rig.directory.seed("B")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try await service.addAccount(rig.result("A"))

        #expect(rig.directory.account("A")?.testSession.state == .ready)
        #expect(service.signedInAccounts.map(\.account.id) == [rig.id("A"), rig.id("B")])
    }

    // MARK: 2.0 containers (invariant 8)

    @Test func aPlexContainerWithLinkedAccountsLaunchesAsPlex() throws {
        let rig = try Rig(secrets: ["PlexAuthToken": "plex-token"])
        defer { rig.close() }
        rig.defaults.set(["jellyfin-linked-1"], forKey: "LinkedAccounts.owner-scope")
        rig.defaults.set(Data("[]".utf8), forKey: "JellyfinLinkedAccounts")

        let service = rig.makeService()

        #expect(service.drivingAccount.account.kind == .plex)
        #expect(service.signedInAccounts.map(\.account.id) == ["plex"])
        #expect(rig.defaults.object(forKey: "LinkedAccounts.owner-scope") == nil)
        // Nothing is written for the roster until it changes.
        #expect(rig.defaults.object(forKey: AccountRosterStore.defaultsKey) == nil)
    }

    @Test func aJellyfinFirstContainerStartsSignedOut() throws {
        let rig = try Rig(registersTestFactory: false)
        defer { rig.close() }
        rig.defaults.set(Data(#"[{"id":"x"}]"#.utf8), forKey: "JellyfinAccounts")
        rig.defaults.set("x", forKey: "JellyfinActiveAccountID")

        let service = rig.makeService()

        #expect(service.sessionState == .signedOut)
    }
}

// MARK: - Rig

extension AccountRosterTests {
    /// One test's storage and accounts.
    @MainActor
    final class Rig {
        let defaults: UserDefaults
        let secrets: InMemorySecretStore
        let directory = RosterTestDirectory()
        private let suite: String
        private let registersTestFactory: Bool
        private var services: [MediaService] = []
        /// The pool keeps its snapshots and priority in the standard domain.
        private let standardKeys = [ServerPool.defaultsSnapshotsKey, ServerPriorityStore.defaultsKey]
        private let standardBefore: [String: Any]

        private let urlProtocol: AnyClass

        init(
            secrets: [String: String] = [:],
            registersTestFactory: Bool = true,
            urlProtocol: AnyClass = FakeNetworkRecorder.self
        ) throws {
            self.urlProtocol = urlProtocol
            suite = "AccountRosterTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            self.secrets = InMemorySecretStore(secrets.mapValues { Data($0.utf8) })
            self.registersTestFactory = registersTestFactory
            var before: [String: Any] = [:]
            for key in standardKeys {
                before[key] = UserDefaults.standard.object(forKey: key)
            }
            standardBefore = before
        }

        func makeService() -> MediaService {
            let service = MediaService(
                urlProtocolClasses: [urlProtocol],
                additionalProviderFactories: registersTestFactory ? [RosterTestFactory(directory: directory)] : [],
                accountStorage: AccountStorage(secrets: secrets, defaults: defaults)
            )
            // The test host's own server sessions from its last launch.
            service.pool.clear(forgetCredentials: false)
            services.append(service)
            return service
        }

        func close() {
            for service in services {
                service.session.invalidateAndCancel()
                service.slowQuerySession.invalidateAndCancel()
                service.probeSession.invalidateAndCancel()
                service.bootstrapSession.invalidateAndCancel()
            }
            defaults.removePersistentDomain(forName: suite)
            for key in standardKeys {
                if let value = standardBefore[key] {
                    UserDefaults.standard.set(value, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }

        func id(_ name: String) -> String { "jellyfin-\(serverID(name))" }
        func serverID(_ name: String) -> String { "server-\(name)" }
        func key(_ name: String) -> ProfileDriverKey {
            ProfileDriverKey(kind: .jellyfin, accountIdentity: serverID(name), userID: "user-\(name)")
        }

        func result(_ name: String, scope: String? = nil) -> SignInResult {
            SignInResult(
                kind: .jellyfin, identity: serverID(name), userName: "User \(name)",
                serverName: "Server \(name)", credential: "token-\(name)",
                payload: RosterTestPayload(name: name, scope: scope ?? "scope-\(name)")
            )
        }

        /// `"plex"` is the Plex account; every other name a test account.
        func storeRoster(_ names: [String]) {
            AccountRosterStore(defaults: defaults).save(names.map {
                $0 == "plex"
                    ? AccountRosterEntry(id: "plex", kind: .plex)
                    : AccountRosterEntry(id: id($0), kind: .jellyfin, identity: serverID($0))
            })
        }

        var storedRoster: [String]? {
            AccountRosterStore(defaults: defaults).storedEntries?.map(\.id)
        }
    }
}

// MARK: - Test accounts

struct RosterTestPayload: SignInPayload {
    let name: String
    let scope: String
}

/// The accounts the test factory holds, by account id.
@MainActor
final class RosterTestDirectory {
    private(set) var accounts: [String: RosterTestAccount] = [:]

    func account(_ name: String) -> RosterTestAccount? {
        accounts["jellyfin-server-\(name)"]
    }

    @discardableResult
    func seed(_ name: String, state: AccountSessionState = .ready, scope: String? = nil) -> RosterTestAccount {
        let account = RosterTestAccount(name: name, scope: scope ?? "scope-\(name)", state: state)
        accounts[account.account.id] = account
        return account
    }

    func store(_ result: SignInResult, id: String) -> RosterTestAccount {
        let payload = result.payload as? RosterTestPayload
        let name = payload?.name ?? result.identity
        if let existing = accounts[id] {
            existing.testSession.state = .ready
            if let scope = payload?.scope { existing.testSession.scope = scope }
            existing.testSession.didSignOut = false
            return existing
        }
        let account = RosterTestAccount(name: name, scope: payload?.scope ?? "scope-\(name)", state: .ready)
        accounts[id] = account
        return account
    }
}

/// A factory for one-server test accounts, registered for Jellyfin.
struct RosterTestFactory: ProviderFactory {
    let directory: RosterTestDirectory

    var kind: ProviderKind { .jellyfin }

    func makeSignInFlow() -> any SignInFlow { FakeSignInFlow(kind: kind) }

    @MainActor func legacyRosterEntries() -> [AccountRosterEntry] { [] }

    @MainActor func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)? {
        directory.accounts[entry.id]
    }

    @MainActor func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider {
        directory.store(result, id: id)
    }

    @MainActor func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider {
        FakeMediaServerProvider(serverID: seed.serverID)
    }

    @MainActor func ownsServer(_ serverID: String) -> Bool {
        directory.accounts.values.contains { $0.testSession.serverID == serverID }
    }
}

/// One account on one server, signed in as one user.
final class RosterTestAccount: MediaAccountProvider {
    let account: AccountDescriptor
    @MainActor let testSession: RosterTestSession

    @MainActor
    init(name: String, scope: String, state: AccountSessionState) {
        account = AccountDescriptor(id: "jellyfin-server-\(name)", kind: .jellyfin, displayName: "Jellyfin")
        testSession = RosterTestSession(name: name, scope: scope, state: state)
    }

    func servers() async throws -> [ServerCandidateSet] { [] }
    func probe(_ candidate: ConnectionCandidate, in set: ServerCandidateSet) async -> ProbeResult {
        .failed("RosterTestAccount does not probe")
    }
    func signOut() async {}
    @MainActor func restoreCredentials(readsStoredSignIn: Bool) {}
    @MainActor func attach(recovering: any SessionRecovering) {}

    var profiles: any ProfileProviding { FakeProfiles() }
    var preferences: any AccountPreferencesProviding { FakeAccountPreferences() }
    var watchlist: (any WatchlistProviding)? { nil }
    @MainActor var seerrAuth: any SeerrAuthProviding { FakeSeerrAuth() }
    @MainActor var session: any AccountSession { testSession }
}

/// A session with one user and one server, whose state a test sets.
@MainActor
final class RosterTestSession: AccountSession {
    let serverID: String
    let userID: String
    var scope: String
    var state: AccountSessionState
    var didSignOut = false
    var discoveryError: (any Error)?

    init(name: String, scope: String, state: AccountSessionState) {
        serverID = "server-\(name)"
        userID = "user-\(name)"
        self.scope = scope
        self.state = state
    }

    private weak var host: (any AccountSessionHost)?
    /// The next `refreshActiveUser` finds the credential revoked, as the
    /// Jellyfin session does: needs a sign-in, tells its host, throws.
    var revokesOnRefresh = false
    /// The next `discoverServers` finds the credential revoked.
    var revokesOnDiscovery = false

    func attach(host: any AccountSessionHost) { self.host = host }
    var isSignedIn: Bool { !didSignOut }
    var accountIdentity: String? { serverID }
    var activeUserID: String? { state == .needsProfile ? nil : userID }
    var derivedScopeID: String? { scope }
    var ownerScopeID: String? { nil }
    var adoptsLegacyProfileData: Bool { false }
    var hasOnlineAccount: Bool { false }
    func bootstrap() async throws {}
    func restoreOffline() -> Bool { false }
    var isUsingOfflineSession: Bool { false }
    var offlineSessionIsLocalOnly: Bool { false }
    var profilesTitle: String { "Users" }
    var profiles: [Profile] { [] }
    var activeUser: Profile? { nil }
    var canSwitchProfiles: Bool { true }
    var profileSecret: ProfileSecretKind { .password }
    func switchProfile(_ profile: Profile, secret: String?, remember: Bool) async throws {}
    func requestProfileSelection() {}
    func cancelProfileSelection() {}
    var offersAutomaticSignIn: Bool { false }
    var automaticSignIn: Bool {
        get { true }
        set {}
    }
    var hasActiveCredential: Bool { !didSignOut && state != .needsSignIn }
    var canDiscoverServers: Bool { true }
    var accountServerID: String? { serverID }
    func refreshActiveUser() async throws {
        guard revokesOnRefresh else { return }
        revokesOnRefresh = false
        revoke()
        throw MediaServiceError.unauthorized
    }

    /// The credential stops working mid-session.
    func revoke() {
        state = .needsSignIn
        host?.accountUserWillChange()
    }
    func discoverServers() async throws -> [AccountServer] {
        if let discoveryError { throw discoveryError }
        if revokesOnDiscovery {
            revokesOnDiscovery = false
            revoke()
            throw MediaServiceError.unauthorized
        }
        return storedServers()
    }
    /// The server, without a token: the pool marks it not authorized
    /// instead of reaching the network.
    func storedServers() -> [AccountServer] {
        [AccountServer(
            name: "Server \(serverID)", clientIdentifier: serverID, product: "Test", productVersion: nil,
            platform: nil, platformVersion: nil, provides: "server", owned: true, presence: true,
            accessToken: nil, sourceTitle: nil, connections: []
        )]
    }
    func signOut() { didSignOut = true }
}

/// Answers every request 401: a Plex account token revoked on plex.tv.
final class PlexRefusesEverything: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
