import Foundation
import Testing
@testable import Dusk

/// The Plex account's session: the Plex Home machine (docs/accounts/
/// equal-accounts-plan.md §8.1, EA-01). Written against the facade before the
/// machine moved off it, and kept unchanged across the move, so each test pins
/// what a Plex user saw before equal accounts: the state, the scope string,
/// the keys left behind and the plex.tv requests sent.
///
/// Every test signs in through its own in-memory secret store and scratch
/// defaults domain (`AccountStorage`); plex.tv is a stub. Serialized because
/// the stub is one process-wide script.
@Suite("Plex session", .serialized)
@MainActor
struct PlexSessionTests {
    // MARK: Fixtures

    nonisolated static let ownerToken = "owner-token"
    nonisolated static let kidToken = "kid-token"
    nonisolated static let kidPIN = "1234"

    nonisolated static let ownerJSON = #"{"id":1,"uuid":"owner-uuid","username":"owner","title":"Owner","admin":true,"protected":false,"restricted":false,"guest":false}"#
    nonisolated static let kidJSON = #"{"id":2,"uuid":"kid-uuid","title":"Kid","admin":false,"protected":true,"restricted":true,"guest":false}"#
    nonisolated static let ownerUser = #"{"id":1,"uuid":"owner-uuid","username":"owner","title":"Owner"}"#
    nonisolated static let kidUser = #"{"id":2,"uuid":"kid-uuid","title":"Kid"}"#

    /// A signed-in install as the previous launch left it.
    struct Container {
        var secrets: [String: String] = ["PlexAuthToken": PlexSessionTests.ownerToken]
        var defaults: [String: Any] = [:]

        /// Automatic sign-in on, with `member` remembered by its token.
        static func remembering(_ memberJSON: String, token: String) -> Container {
            var container = Container()
            container.secrets["PlexActiveHomeUserToken"] = token
            container.defaults["PlexActiveHomeUserData"] = Data(memberJSON.utf8)
            container.defaults["PlexAutomaticallySignInHomeUser"] = true
            container.defaults["PlexPrimaryProfileID"] = "owner-uuid"
            container.defaults["PlexHomeMigrationCompleted"] = true
            return container
        }
    }

    /// A service on its own account storage, with last launch's server
    /// sessions (the test host's) dropped. `close()` when done.
    @MainActor
    final class Harness {
        let service: MediaService
        let secrets: InMemorySecretStore
        let defaults: UserDefaults
        private let suite: String

        init(_ container: Container) throws {
            suite = "PlexSessionTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            for (key, value) in container.defaults {
                defaults.set(value, forKey: key)
            }
            secrets = InMemorySecretStore(container.secrets.mapValues { Data($0.utf8) })
            service = MediaService(
                urlProtocolClasses: [PlexHomeStub.self],
                accountStorage: AccountStorage(secrets: secrets, defaults: defaults)
            )
            service.pool.clear(forgetCredentials: false)
        }

        func close() {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
        }

        func secret(_ key: String) -> String? { secrets.string(key: key) }

        /// What the account wrote to its defaults domain.
        var ownDefaults: [String: Any] {
            defaults.persistentDomain(forName: suite) ?? [:]
        }

        /// The Plex Home keys this account has in its defaults domain.
        var homeDefaultsKeys: Set<String> {
            Set(ownDefaults.keys).intersection([
                "PlexActiveHomeUserData", "PlexAutomaticallySignInHomeUser",
                "PlexPrimaryProfileID", "PlexHomeMigrationCompleted",
            ])
        }

        var rememberedMember: PlexHomeUser? {
            defaults.data(forKey: "PlexActiveHomeUserData")
                .flatMap { try? JSONDecoder().decode(PlexHomeUser.self, from: $0) }
        }

        /// Someone else's Jellyfin sign-in on the test host would drive the
        /// app once Plex signs out; those assertions only hold without one.
        var hostHasJellyfinSignIn: Bool {
            service.signedInAccounts.contains { $0.account.kind == .jellyfin }
        }
    }

    private func home(_ users: String...) -> PlexHomeStub.Reply {
        .json("[\(users.joined(separator: ","))]")
    }

    /// The plex.tv of a Home with the owner and a PIN-protected kid.
    private func twoMemberHome(kidTokenValid: Bool = true) -> PlexHomeStub.Handler {
        let home = home(Self.ownerJSON, Self.kidJSON)
        return { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v2/home/users"):
                return request.token == Self.ownerToken ? home : .status(401)
            case ("GET", "/api/v2/user"):
                if request.token == Self.ownerToken { return .json(Self.ownerUser) }
                if request.token == Self.kidToken, kidTokenValid { return .json(Self.kidUser) }
                return .status(401)
            case ("POST", "/api/home/users/2/switch"):
                guard request.token == Self.ownerToken else { return .status(401) }
                guard request.query["pin"] == Self.kidPIN else { return .status(403) }
                return .json(#"{"authToken":"\#(Self.kidToken)"}"#)
            case ("POST", "/api/home/users/1/switch"):
                return .json(#"{"authToken":"\#(Self.ownerToken)"}"#)
            default:
                return .status(404)
            }
        }
    }

    private var kidProfile: Profile {
        get throws { try #require(PlexHomeStub.decode(Self.kidJSON)).profile }
    }

    private var ownerProfile: Profile {
        get throws { try #require(PlexHomeStub.decode(Self.ownerJSON)).profile }
    }

    // MARK: Bootstrap

    /// A Home of one (the owner): opens on the owner, who adopts the data
    /// from before profiles existed.
    @Test func aOneMemberHomeOpensOnTheOwner() async throws {
        PlexHomeStub.script { request in
            switch request.path {
            case "/api/v2/home/users": return .json("[\(Self.ownerJSON)]")
            case "/api/v2/user": return .json(Self.ownerUser)
            default: return .status(404)
            }
        }
        let harness = try Harness(Container())
        defer { harness.close() }
        let service = harness.service
        #expect(service.isAuthenticated)
        #expect(service.sessionState == .bootstrapping)
        #expect(!service.isSessionReady)

        try await service.bootstrapHomeSession()

        #expect(service.sessionState == .ready)
        #expect(service.isSessionReady)
        #expect(service.homeBootstrapCompleted)
        #expect(!service.needsHomeUserSelection)
        #expect(service.activeProfileID == "owner-uuid")
        #expect(service.primaryProfileID == "owner-uuid")
        #expect(service.activeProfile?.id == "owner-uuid")
        #expect(service.profiles.map(\.id) == ["owner-uuid"])
        #expect(!service.canSwitchProfiles)
        #expect(service.shouldAdoptLegacyProfileData)
        #expect(!service.isUsingOfflineHomeSession)
        #expect(harness.defaults.string(forKey: "PlexPrimaryProfileID") == "owner-uuid")
        #expect(harness.defaults.bool(forKey: "PlexHomeMigrationCompleted"))
        #expect(harness.rememberedMember?.uuid == "owner-uuid")
        #expect(harness.secrets.keys == ["PlexAuthToken"])
        #expect(PlexHomeStub.calls().sorted() == ["GET /api/v2/home/users owner", "GET /api/v2/user owner"])
    }

    /// No Plex Home at all: no profile list, the account's uuid is the scope.
    @Test func anAccountWithoutAHomeOpensOnTheAccount() async throws {
        PlexHomeStub.script { request in
            switch request.path {
            case "/api/v2/home/users": return .json("[]")
            case "/api/v2/user": return .json(Self.ownerUser)
            default: return .status(404)
            }
        }
        let harness = try Harness(Container())
        defer { harness.close() }
        try await harness.service.bootstrapHomeSession()

        #expect(harness.service.sessionState == .ready)
        #expect(harness.service.activeProfile == nil)
        #expect(harness.service.profiles.isEmpty)
        #expect(harness.service.activeProfileID == "owner-uuid")
        #expect(harness.service.shouldAdoptLegacyProfileData)
        #expect(harness.defaults.object(forKey: "PlexActiveHomeUserData") == nil)
        #expect(harness.defaults.string(forKey: "PlexPrimaryProfileID") == "owner-uuid")
    }

    /// 1.9 variant b: a remembered member opens on that member, no picker,
    /// and lands on its old scope string before plex.tv answers.
    @Test func aRememberedMemberReopensWithoutThePicker() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        let generation = service.pool.generation
        #expect(service.activeProfileID == "kid-uuid")

        try await service.bootstrapHomeSession()

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "kid-uuid")
        #expect(service.activeProfile?.id == "kid-uuid")
        #expect(service.canSwitchProfiles)
        #expect(service.automaticHomeSignIn)
        #expect(!service.shouldAdoptLegacyProfileData)
        #expect(service.pool.generation == generation)
        #expect(harness.secret("PlexActiveHomeUserToken") == Self.kidToken)
        #expect(PlexHomeStub.calls().sorted() == [
            "GET /api/v2/home/users owner", "GET /api/v2/user kid", "GET /api/v2/user owner",
        ])
    }

    /// The remembered member's token was revoked: ask who's watching, with
    /// the old server sessions gone (they may carry owner-level access).
    @Test func aRejectedRememberedTokenAsksWhoIsWatching() async throws {
        PlexHomeStub.script(twoMemberHome(kidTokenValid: false))
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        let generation = service.pool.generation

        try await service.bootstrapHomeSession()

        #expect(service.sessionState == .needsProfile)
        #expect(service.needsHomeUserSelection)
        #expect(service.activeProfileID == nil)
        #expect(service.activeProfile == nil)
        #expect(!service.isSessionReady)
        #expect(service.pool.generation > generation)
        #expect(harness.secret("PlexActiveHomeUserToken") == nil)
        #expect(harness.secret("PlexAuthToken") == Self.ownerToken)
    }

    /// 1.9 variant c: automatic sign-in off asks at every launch. The
    /// remembered member token is dropped at launch, before plex.tv answers.
    @Test func withoutAutomaticSignInEveryLaunchAsks() async throws {
        PlexHomeStub.script(twoMemberHome())
        var container = Container.remembering(Self.kidJSON, token: Self.kidToken)
        container.defaults["PlexAutomaticallySignInHomeUser"] = false
        let harness = try Harness(container)
        defer { harness.close() }
        let service = harness.service
        #expect(!service.automaticHomeSignIn)
        #expect(harness.secret("PlexActiveHomeUserToken") == nil)
        #expect(harness.defaults.object(forKey: "PlexAutomaticallySignInHomeUser") as? Bool == false)

        try await service.bootstrapHomeSession()

        #expect(service.sessionState == .needsProfile)
        #expect(service.activeProfileID == nil)
        #expect(service.profiles.map(\.id) == ["owner-uuid", "kid-uuid"])
        #expect(PlexHomeStub.calls().sorted() == ["GET /api/v2/home/users owner", "GET /api/v2/user owner"])
    }

    // MARK: Switching

    /// A protected member needs its PIN; a wrong one changes nothing; the
    /// right one switches, and remembering keeps the member's token.
    @Test func aProtectedMemberSwitchesWithItsPIN() async throws {
        PlexHomeStub.script(twoMemberHome())
        var container = Container()
        container.defaults["PlexAutomaticallySignInHomeUser"] = false
        let harness = try Harness(container)
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()
        #expect(service.sessionState == .needsProfile)
        let kid = try kidProfile

        await #expect(throws: MediaServiceError.homePINRequired) {
            try await service.switchProfile(kid, secret: nil, remember: true)
        }
        await #expect(throws: MediaServiceError.homePINIncorrect) {
            try await service.switchProfile(kid, secret: "0000", remember: true)
        }
        #expect(service.sessionState == .needsProfile)
        #expect(harness.secret("PlexActiveHomeUserToken") == nil)

        let generation = service.pool.generation
        try await service.switchProfile(kid, secret: " \(Self.kidPIN) ", remember: true)

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "kid-uuid")
        #expect(service.activeProfile?.isProtected == true)
        #expect(service.automaticHomeSignIn)
        #expect(service.pool.generation > generation)
        #expect(harness.secret("PlexActiveHomeUserToken") == Self.kidToken)
        #expect(harness.defaults.object(forKey: "PlexAutomaticallySignInHomeUser") as? Bool == true)
        #expect(harness.rememberedMember?.uuid == "kid-uuid")
        // The PIN goes out in the switch request only.
        #expect(PlexHomeStub.calls().filter { $0.hasPrefix("POST") } == [
            "POST /api/home/users/2/switch?pin=0000 owner", "POST /api/home/users/2/switch?pin=1234 owner",
        ])
        #expect(!harness.ownDefaults.values.contains { "\($0)".contains(Self.kidPIN) })
    }

    /// Switching without "remember" keeps no member token and turns
    /// automatic sign-in off.
    @Test func switchingWithoutRememberingKeepsNoToken() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()

        try await service.switchProfile(try ownerProfile, secret: nil, remember: false)

        #expect(service.activeProfileID == "owner-uuid")
        #expect(!service.automaticHomeSignIn)
        #expect(harness.secret("PlexActiveHomeUserToken") == nil)
        #expect(harness.defaults.object(forKey: "PlexAutomaticallySignInHomeUser") as? Bool == false)
        #expect(service.shouldAdoptLegacyProfileData)
    }

    /// The picker opened from Settings keeps the current member until another
    /// one is chosen, and can be dismissed. The launch picker cannot.
    @Test func onlyTheSettingsPickerCanBeDismissed() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()

        service.requestHomeUserSelection()
        #expect(service.sessionState == .needsProfile)
        #expect(service.needsHomeUserSelection)
        #expect(service.activeProfileID == "kid-uuid")
        service.cancelHomeUserSelection()
        #expect(service.sessionState == .ready)

        var container = Container()
        container.defaults["PlexAutomaticallySignInHomeUser"] = false
        let launch = try Harness(container)
        defer { launch.close() }
        try await launch.service.bootstrapHomeSession()
        launch.service.cancelHomeUserSelection()
        #expect(launch.service.sessionState == .needsProfile)
    }

    // MARK: Failures

    /// Invariant 5, the escape hatch: the first Home lookup after the Home
    /// upgrade fails while last launch's server session is there. That launch
    /// keeps the session and records nothing, so the next one checks again.
    @Test func theFirstFailedHomeLookupKeepsTheLegacySession() async throws {
        PlexHomeStub.script { _ in .status(401) }
        let harness = try Harness(Container())
        defer { harness.close() }
        let service = harness.service
        let serverID = adoptServer(into: service)
        defer { ServerPool.forget(serverID: serverID) }

        try await service.bootstrapHomeSession()

        #expect(service.homeBootstrapCompleted)
        #expect(service.sessionState == .ready)
        #expect(!service.isUsingOfflineHomeSession)
        #expect(harness.defaults.object(forKey: "PlexHomeMigrationCompleted") == nil)
        #expect(harness.secret("PlexAuthToken") == Self.ownerToken)
    }

    /// The escape hatch is a one-time step: once a Home lookup succeeded, a
    /// failure is a failure, and without a session there is nothing to keep.
    @Test func theEscapeHatchNeedsALegacySessionAndAnUnmigratedInstall() async throws {
        PlexHomeStub.script { _ in .status(401) }
        var migrated = Container()
        migrated.defaults["PlexHomeMigrationCompleted"] = true
        let harness = try Harness(migrated)
        defer { harness.close() }
        let serverID = adoptServer(into: harness.service)
        defer { ServerPool.forget(serverID: serverID) }
        await #expect(throws: MediaServiceError.unauthorized) {
            try await harness.service.bootstrapHomeSession()
        }
        #expect(harness.service.sessionState == .bootstrapping)

        let empty = try Harness(Container())
        defer { empty.close() }
        await #expect(throws: MediaServiceError.unauthorized) {
            try await empty.service.bootstrapHomeSession()
        }
        #expect(!empty.service.homeBootstrapCompleted)
    }

    #if os(iOS)
    /// Offline with a remembered member: that member opens on its downloads,
    /// with servers allowed, and plex.tv validates it later.
    @Test func offlineARememberedMemberResumes() async throws {
        PlexHomeStub.script { _ in .offline }
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service

        try await service.bootstrapHomeSession()

        #expect(service.isSessionReady)
        #expect(service.isUsingOfflineHomeSession)
        #expect(!service.offlineSessionIsLocalOnly)
        #expect(service.activeProfileID == "kid-uuid")
        #expect(harness.secret("PlexActiveHomeUserToken") == Self.kidToken)
    }

    /// Offline, automatic sign-in off, the last member PIN-protected: no
    /// offline PIN bypass, the launch fails.
    @Test func offlineAProtectedMemberDoesNotOpen() async throws {
        PlexHomeStub.script { _ in .offline }
        var container = Container.remembering(Self.kidJSON, token: Self.kidToken)
        container.defaults["PlexAutomaticallySignInHomeUser"] = false
        let harness = try Harness(container)
        defer { harness.close() }

        await #expect(throws: (any Error).self) {
            try await harness.service.bootstrapHomeSession()
        }
        #expect(!harness.service.isSessionReady)
        #expect(!harness.service.isUsingOfflineHomeSession)
    }
    #endif

    // MARK: Sign-in and sign-out

    /// Sign-out takes effect at once and forgets every Plex Home key.
    @Test func signOutIsImmediateAndForgetsTheAccount() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()

        service.signOut()

        #expect(!service.isAuthenticated || harness.hostHasJellyfinSignIn)
        if !harness.hostHasJellyfinSignIn {
            #expect(service.sessionState == .signedOut)
            #expect(service.activeProfileID == nil)
        }
        #expect(harness.secrets.keys.isEmpty)
        #expect(harness.homeDefaultsKeys.isEmpty)
    }

    /// Another account signs in: the previous Home state is gone, and the new
    /// account bootstraps from scratch.
    @Test func aNewSignInStartsTheHomeOver() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()

        service.setAuthToken("other-token")

        #expect(service.isAuthenticated)
        #expect(service.sessionState == .bootstrapping)
        #expect(service.activeProfile == nil)
        #expect(service.profiles.isEmpty)
        #expect(service.automaticHomeSignIn)
        #expect(harness.secrets.keys == ["PlexAuthToken"])
        #expect(harness.secret("PlexAuthToken") == "other-token")
        #expect(harness.homeDefaultsKeys.isEmpty)
    }

    /// The same token again changes nothing.
    @Test func theSameSignInAgainKeepsTheHome() async throws {
        PlexHomeStub.script(twoMemberHome())
        let harness = try Harness(.remembering(Self.kidJSON, token: Self.kidToken))
        defer { harness.close() }
        let service = harness.service
        try await service.bootstrapHomeSession()

        service.setAuthToken(Self.ownerToken)

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "kid-uuid")
        #expect(harness.secret("PlexActiveHomeUserToken") == Self.kidToken)
    }

    // MARK: Invariant 5: the single-server migration

    /// The pre-multi-server session moves onto the per-server keys at launch
    /// and the old keys are retired; `PlexServerID` stays (it seeds the
    /// priority order). Synchronous from seed to check, so no other test runs
    /// in between on the main actor.
    @Test func theSingleServerStateMovesOntoPerServerKeys() throws {
        let serverID = "legacy-\(UUID().uuidString.lowercased())"
        let standard = UserDefaults.standard
        let server = AccountServer(
            name: "Legacy", clientIdentifier: serverID, product: "Plex Media Server",
            productVersion: nil, platform: nil, platformVersion: nil, provides: "server",
            owned: true, presence: true, accessToken: "snapshot-token", sourceTitle: nil, connections: []
        )
        // Not a scheme a token may go to, so no other service restores it.
        let url = "ftp://legacy.invalid:32400"
        let previousServerID = standard.object(forKey: "PlexServerID")
        let previousSnapshots = standard.object(forKey: ServerPool.defaultsSnapshotsKey)
        standard.set(try JSONEncoder().encode(server), forKey: "PlexServerData")
        standard.set(url, forKey: "PlexServerURL")
        standard.set(url, forKey: "PlexLastGoodConnectionURI")
        KeychainHelper.save(key: "PlexServerAuthToken", data: Data("legacy-token".utf8))
        defer {
            ServerPool.forget(serverID: serverID)
            ServerPool.saveSnapshots(ServerPool.storedSnapshots().filter { $0.clientIdentifier != serverID })
            if previousSnapshots == nil, ServerPool.storedSnapshots().isEmpty {
                standard.removeObject(forKey: ServerPool.defaultsSnapshotsKey)
            }
        }

        let harness = try Harness(Container())
        harness.close()

        #expect(ServerPool.storedToken(serverID: serverID) == "legacy-token")
        #expect(ServerPool.storedBaseURL(serverID: serverID)?.absoluteString == url)
        #expect(ServerPool.lastGoodConnectionURI(serverID: serverID) == url)
        let snapshot = try #require(ServerPool.storedSnapshots().first { $0.clientIdentifier == serverID })
        #expect(snapshot.accessToken == nil)
        #expect(standard.object(forKey: "PlexServerData") == nil)
        #expect(standard.object(forKey: "PlexServerURL") == nil)
        #expect(standard.object(forKey: "PlexLastGoodConnectionURI") == nil)
        #expect(KeychainHelper.load(key: "PlexServerAuthToken") == nil)
        #expect(standard.object(forKey: "PlexServerID") as? String == previousServerID as? String)
    }

    /// Older releases kept the server token inside the snapshot; it moves too.
    @Test func aTokenInsideTheOldSnapshotMovesToo() throws {
        let serverID = "legacy-\(UUID().uuidString.lowercased())"
        let standard = UserDefaults.standard
        let server = AccountServer(
            name: "Legacy", clientIdentifier: serverID, product: "Plex Media Server",
            productVersion: nil, platform: nil, platformVersion: nil, provides: "server",
            owned: true, presence: true, accessToken: "snapshot-token", sourceTitle: nil, connections: []
        )
        let previousSnapshots = standard.object(forKey: ServerPool.defaultsSnapshotsKey)
        standard.set(try JSONEncoder().encode(server), forKey: "PlexServerData")
        defer {
            ServerPool.forget(serverID: serverID)
            ServerPool.saveSnapshots(ServerPool.storedSnapshots().filter { $0.clientIdentifier != serverID })
            if previousSnapshots == nil, ServerPool.storedSnapshots().isEmpty {
                standard.removeObject(forKey: ServerPool.defaultsSnapshotsKey)
            }
        }

        let harness = try Harness(Container())
        harness.close()

        #expect(ServerPool.storedToken(serverID: serverID) == "snapshot-token")
        #expect(standard.object(forKey: "PlexServerData") == nil)
    }

    // MARK: Helpers

    /// A server session as last launch restored it. Its address is one no
    /// token may go to, so nothing else in the test host restores it.
    private func adoptServer(into service: MediaService) -> String {
        let serverID = "escape-\(UUID().uuidString.lowercased())"
        let server = AccountServer(
            name: "Escape", clientIdentifier: serverID, product: "Plex Media Server",
            productVersion: nil, platform: nil, platformVersion: nil, provides: "server",
            owned: true, presence: true, accessToken: nil, sourceTitle: nil, connections: []
        )
        service.pool.adopt(
            server: server, baseURL: URL(string: "ftp://escape.invalid:32400")!,
            token: "server-token", connection: nil, verified: false
        )
        return serverID
    }
}

/// plex.tv for `PlexSessionTests`: answers from the current script and
/// records each request as `METHOD path[?query] <token owner>`.
final class PlexHomeStub: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let token: String?
    }

    enum Reply: Sendable {
        case json(String)
        case status(Int)
        case offline
    }

    typealias Handler = @Sendable (Request) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler = { _ in .status(404) }
    nonisolated(unsafe) private static var recorded: [Request] = []

    /// Replaces the script and forgets the recorded requests.
    static func script(_ handler: @escaping Handler) {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
    }

    /// The requests so far, tokens named by their owner.
    static func calls() -> [String] {
        lock.withLock { recorded }.map { request in
            let query = request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            let path = query.isEmpty ? request.path : "\(request.path)?\(query.joined(separator: "&"))"
            let owner = switch request.token {
            case PlexSessionTests.ownerToken: "owner"
            case PlexSessionTests.kidToken: "kid"
            case nil: "none"
            default: "other"
            }
            return "\(request.method) \(path) \(owner)"
        }
    }

    /// The requests so far, as sent.
    static func requests() -> [Request] {
        lock.withLock { recorded }
    }

    static func decode(_ json: String) -> PlexHomeUser? {
        try? JSONDecoder().decode(PlexHomeUser.self, from: Data(json.utf8))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "https://plex.tv")!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = request.value(forHTTPHeaderField: "X-Plex-Token")
            ?? items.first { $0.name == "X-Plex-Token" }?.value
        let query = Dictionary(
            items.filter { $0.name != "X-Plex-Token" }.map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, last in last }
        )
        let recordedRequest = Request(method: request.httpMethod ?? "GET", path: url.path, query: query, token: token)
        let reply = Self.lock.withLock {
            Self.recorded.append(recordedRequest)
            return Self.handler
        }(recordedRequest)

        switch reply {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case let .status(code):
            respond(code, body: Data())
        case let .json(body):
            respond(200, body: Data(body.utf8))
        }
    }

    override func stopLoading() {}

    private func respond(_ status: Int, body: Data) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
