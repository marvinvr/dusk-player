import Foundation
import Testing
@testable import Dusk

/// A 1.9 install's account opens as it did in 1.9 (docs/accounts/
/// equal-accounts-plan.md §8.1, §8.3): the roster is the one Plex account,
/// the scope string and the Home member are the same, and the account's
/// storage loses no key, changes none and gains only the new account keys.
///
/// Each variant starts from the defaults and Keychain names EA-T0 captured
/// from 1.9 (`DuskTests/Fixtures/Upgrade19`, iPhone captures; the account
/// machine is the same on every platform, and variant d checks each
/// platform's offline rule). plex.tv is what the variant was captured
/// against (`MockHome`), served in process. A variant whose
/// fixture is missing is skipped with that reason, never passed.
///
/// `TEST_RUNNER_DUSK_UPGRADE19_FIXTURES=<dir>` reads the fixtures from
/// another directory.
@Suite("1.9 upgrade", .serialized)
@MainActor
struct Upgrade19Tests {
    // MARK: Variants

    /// a. No Plex Home: no sign-in screen; Home loads.
    @Test(.enabled(if: Upgrade19Fixture.exists("a"), "the variant a fixture lands with EA-T0"))
    func aNoPlexHome() async throws {
        let launch = try await Launch(variant: "a", withHome: false)
        defer { launch.close() }
        let service = launch.service

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == launch.expect.scope)
        #expect(!service.canSwitchProfiles)
        launch.expectSameAccount()
    }

    /// b. Automatic sign-in on, a non-owner member active: same member, no
    /// picker.
    @Test(.enabled(if: Upgrade19Fixture.exists("b"), "the variant b fixture lands with EA-T0"))
    func bRememberedMemberReopens() async throws {
        let launch = try await Launch(variant: "b", withHome: true)
        defer { launch.close() }
        let service = launch.service

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == launch.expect.scope)
        #expect(service.activeProfile?.id == launch.expect.scope)
        #expect(!service.needsHomeUserSelection)
        launch.expectSameAccount()
    }

    /// c. Automatic sign-in off: the picker at launch as in 1.9; after
    /// choosing, that member's scope.
    @Test(.enabled(if: Upgrade19Fixture.exists("c"), "the variant c fixture lands with EA-T0"))
    func cPickerAtLaunch() async throws {
        let launch = try await Launch(variant: "c", withHome: true)
        defer { launch.close() }
        let service = launch.service

        #expect(service.sessionState == .needsProfile)
        #expect(service.activeProfileID == nil)
        launch.expectSameAccount()

        let scope = try #require(launch.expect.scope)
        let member = try #require(service.profiles.first { $0.id == scope })
        try await service.switchProfile(member, secret: launch.home.member(scope)?.pin, remember: false)
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == scope)
    }

    /// d. The first launch after the update is offline. iOS: the cached
    /// member opens for its downloads and nothing new is stored until
    /// online. Apple TV has no downloads, so it waits for the network.
    @Test(.enabled(if: Upgrade19Fixture.exists("d"), "the variant d fixture lands with EA-T0"))
    func dOfflineFirstLaunch() async throws {
        let launch = try await Launch(variant: "d", withHome: false, offline: true)
        defer { launch.close() }
        let service = launch.service

        if DownloadsFeature.isVisible {
            #expect(service.sessionState == .ready)
            #expect(service.isUsingOfflineHomeSession)
            #expect(service.activeProfileID == launch.expect.scope)
        } else {
            #expect(service.sessionState == .bootstrapping)
        }
        launch.expectSameAccount(allowedAdded: [])
    }

    /// e. Member B has 1.9 data and is not active: switching to B lands on
    /// B's scope, where its downloads and IPTV sources are filed.
    @Test(.enabled(if: Upgrade19Fixture.exists("e"), "the variant e fixture lands with EA-T0"))
    func eInactiveMemberKeepsItsScope() async throws {
        let launch = try await Launch(variant: "e", withHome: true)
        defer { launch.close() }
        let service = launch.service

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == launch.expect.scope)
        launch.expectSameAccount()

        let other = try #require(launch.expect.scopesWithData?.first { $0 != launch.expect.scope })
        let member = try #require(service.profiles.first { $0.id == other })
        try await service.switchProfile(member, secret: launch.home.member(other)?.pin, remember: false)
        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == other)
    }
}

// MARK: - Launch

extension Upgrade19Tests {
    /// The keys the equal-accounts packages may add to a 1.9 install.
    static let newAccountKeys: Set<String> = ["DuskAccounts.v1", "DuskProfiles.v1", "PlexAccountIdentity.plex"]

    /// One variant's container, launched: seeded from its fixture, the service
    /// built on it and its account bootstrapped against the mock Home.
    @MainActor
    final class Launch {
        let service: MediaService
        let expect: Upgrade19Fixture.Expect
        /// The plex.tv the variant was captured against.
        let home: MockHome
        private let defaults: UserDefaults
        private let secrets: InMemorySecretStore
        private let suite: String
        private let defaultsBefore: [String: Any]
        private let secretsBefore: [String: String]

        init(variant: String, withHome: Bool, offline: Bool = false) async throws {
            let fixture = try Upgrade19Fixture.load(variant)
            expect = fixture.expect
            home = try MockHome.capturedBy(fixture)
            suite = "Upgrade19Tests.\(variant).\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            for (key, value) in fixture.defaults {
                defaults.set(value, forKey: key)
            }
            secrets = InMemorySecretStore(home.keychain(for: fixture).mapValues { Data($0.utf8) })
            defaultsBefore = defaults.persistentDomain(forName: suite) ?? [:]
            secretsBefore = Self.strings(in: secrets)

            Upgrade19PlexTV.serve(offline ? MockHome.offline : home.plexTV(home: withHome))
            service = MediaService(
                urlProtocolClasses: [Upgrade19PlexTV.self],
                accountStorage: AccountStorage(secrets: secrets, defaults: defaults)
            )
            // The test host's own server sessions from its last launch.
            service.pool.clear(forgetCredentials: false)
            // Offline on Apple TV ends in an error, as at a 1.9 launch.
            try? await service.bootstrapHomeSession()
        }

        func close() {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
        }

        /// The roster is the one Plex account, as 1.9 left it, and its
        /// storage changed only where the 1.9 → main reference run of the rig
        /// shows it does (`reference.diff`), plus `allowedAdded`.
        func expectSameAccount(allowedAdded: Set<String> = Upgrade19Tests.newAccountKeys) {
            #expect(service.drivingAccount.account.kind == .plex)
            #expect(service.signedInAccounts.map(\.account.id) == ["plex"])
            #expect(service.accounts.entries.map(\.id) == ["plex"])
            if let primaryProfileID = expect.primaryProfileID {
                #expect(service.primaryProfileID == primaryProfileID)
            }
            if let automaticSignIn = expect.automaticSignIn {
                #expect(service.automaticHomeSignIn == automaticSignIn)
            }

            let reference = expect.reference?.diff
            Self.expectChanges(
                in: "defaults",
                before: defaultsBefore,
                after: defaults.persistentDomain(forName: suite) ?? [:],
                allowed: reference?.defaults ?? .unchanged,
                allowedAdded: allowedAdded
            )
            Self.expectChanges(
                in: "Keychain",
                before: secretsBefore,
                after: Self.strings(in: secrets),
                allowed: reference?.keychain ?? .unchanged,
                allowedAdded: allowedAdded
            )
        }

        private static func expectChanges(
            in store: String,
            before: [String: Any],
            after: [String: Any],
            allowed: Upgrade19Fixture.Section,
            allowedAdded: Set<String>
        ) {
            // Each check compares the unexpected keys with [], so a failure
            // names them.
            let removed = Set(before.keys).subtracting(after.keys).subtracting(allowed.removed).sorted()
            #expect(removed == [], "\(store): removed")
            let added = Set(after.keys).subtracting(before.keys)
                .subtracting(allowedAdded.union(allowed.added)).sorted()
            #expect(added == [], "\(store): added")
            let changed = Set(before.keys).intersection(after.keys).sorted().filter { key in
                guard let old = before[key], let new = after[key], !Self.same(old, new) else { return false }
                if allowed.volatile.contains(key) || allowed.changed[key] != nil { return false }
                if allowed.reencoded.contains(key), Self.sameParsedJSON(old, new) { return false }
                return true
            }
            #expect(changed == [], "\(store): changed")
        }

        private static func same(_ lhs: Any, _ rhs: Any) -> Bool {
            (lhs as AnyObject).isEqual(rhs)
        }

        /// Data whose bytes changed while its parsed JSON did not.
        private static func sameParsedJSON(_ lhs: Any, _ rhs: Any) -> Bool {
            guard let lhs = lhs as? Data, let rhs = rhs as? Data,
                  let old = try? JSONSerialization.jsonObject(with: lhs) as AnyObject,
                  let new = try? JSONSerialization.jsonObject(with: rhs) as AnyObject else { return false }
            return old.isEqual(new)
        }

        private static func strings(in store: InMemorySecretStore) -> [String: String] {
            Dictionary(uniqueKeysWithValues: store.keys.compactMap { key in
                store.string(key: key).map { (key, $0) }
            })
        }
    }
}

// MARK: - Mock Home

/// The plex.tv a variant was captured against, served in process. The mock
/// variants signed in to the rig's mock Home (`scripts/upgrade19/home_mock.py`):
/// the owner and, with a Home, two more members. The real variants signed in
/// to a real account without a Home, which the fixture keeps as its cached
/// user. Every token is a placeholder, not a credential.
struct MockHome: Sendable {
    struct Member: Sendable {
        let id: Int
        let uuid: String
        let title: String
        let pin: String?
        let token: String
        /// The member's `/api/v2/home/users` entry as plex.tv lists it, when
        /// a capture recorded it; else the rig's.
        var listing: String?
    }

    /// Owner first.
    let members: [Member]

    var owner: Member { members[0] }

    func member(_ uuid: String) -> Member? {
        members.first { $0.uuid == uuid }
    }

    /// `home_mock.py`'s Home.
    static let rig = MockHome(members: [
        Member(id: 1, uuid: "rigowner", title: "Rig Owner", pin: nil, token: "dusk-screenshot-demo-token"),
        Member(id: 2, uuid: "rigbee", title: "Rig Bee", pin: "1234", token: "rig-member-token-bee"),
        Member(id: 3, uuid: "rigcee", title: "Rig Cee", pin: nil, token: "rig-member-token-cee"),
    ])

    /// The plex.tv `fixture` was captured against: the rig's Home, or for a
    /// real capture its account alone, as 1.9 cached it.
    static func capturedBy(_ fixture: Upgrade19Fixture) throws -> MockHome {
        guard fixture.expect.provenance == "real" else { return rig }
        let user = try #require(fixture.cachedUser, "a real capture caches its account's user")
        let uuid = try #require(user.uuid?.nilIfEmpty, "the cached user has a uuid")
        // plex.tv lists the account as 1.9 cached it, so the session finds
        // the user it already has.
        let listing = try String(decoding: JSONEncoder().encode(user), as: UTF8.self)
        return MockHome(members: [
            Member(
                id: user.id, uuid: uuid, title: user.title ?? uuid, pin: nil,
                token: "upgrade19-account-token", listing: listing
            ),
        ])
    }

    /// The Keychain the fixture lists (names and lengths only), with
    /// placeholder values. The account token is always there: the rig signed
    /// the mock variants in through screenshot mode, which keeps it out of
    /// the Keychain, where a real 1.9 sign-in stores it.
    func keychain(for fixture: Upgrade19Fixture) -> [String: String] {
        var items = ["PlexAuthToken": owner.token]
        for account in fixture.keychainAccounts where items[account] == nil {
            switch account {
            case "PlexActiveHomeUserToken":
                let remembered = fixture.cachedUser?.uuid.flatMap(member)
                items[account] = remembered?.token ?? "rig-unknown-member-token"
            case let name where name.hasPrefix("PlexServerAuthToken."):
                items[account] = "big-server-token"
            default:
                items[account] = "upgrade19-placeholder"
            }
        }
        return items
    }

    /// No route to plex.tv.
    static let offline: Upgrade19PlexTV.Handler = { _ in .offline }

    /// plex.tv with (`home`) or without a Plex Home.
    func plexTV(home: Bool) -> Upgrade19PlexTV.Handler {
        let owner = owner
        let listed = home ? members : [owner]
        return { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v2/home/users"):
                guard request.token == owner.token else { return .status(401) }
                return .json("[\(listed.map { Self.homeUserJSON($0, owner: owner) }.joined(separator: ","))]")
            case ("GET", "/api/v2/user"):
                guard let member = listed.first(where: { $0.token == request.token }) else { return .status(401) }
                return .json(Self.accountJSON(member, owner: owner, homeSize: listed.count))
            case let ("POST", path) where path.hasPrefix("/api/home/users/") && path.hasSuffix("/switch"):
                let ident = path.split(separator: "/")[3]
                guard home, request.token == owner.token,
                      let member = listed.first(where: { String($0.id) == ident || $0.uuid == ident }) else {
                    return .status(404)
                }
                if let pin = member.pin, request.query["pin"] != pin { return .status(401) }
                return .json(Self.accountJSON(member, owner: owner, homeSize: listed.count))
            default:
                return .status(404)
            }
        }
    }

    private static func homeUserJSON(_ member: Member, owner: Member) -> String {
        if let listing = member.listing { return listing }
        let isOwner = member.id == owner.id
        return """
            {"id":\(member.id),"uuid":"\(member.uuid)","title":"\(member.title)",\
            "username":"\(isOwner ? member.uuid : "")","friendlyName":"\(member.title)","thumb":"",\
            "restricted":false,"admin":\(isOwner),"guest":false,"protected":\(member.pin != nil),"home":true}
            """
    }

    private static func accountJSON(_ member: Member, owner: Member, homeSize: Int) -> String {
        """
        {"id":\(member.id),"uuid":"\(member.uuid)","username":"\(member.uuid)","title":"\(member.title)",\
        "friendlyName":"\(member.title)","thumb":"","authToken":"\(member.token)","homeSize":\(homeSize),\
        "homeAdmin":\(member.id == owner.id)}
        """
    }
}

// MARK: - Fixtures

/// One EA-T0 capture of a 1.9 install (`Upgrade19-<variant>-iphone-*.json`):
/// its defaults with their types, the names of its Keychain items, and what
/// the upgrade must keep (`expect`).
struct Upgrade19Fixture {
    let defaults: [String: Any]
    let keychainAccounts: [String]
    let expect: Expect

    struct Expect: Decodable {
        /// "mock" (the rig's Home) or "real" (a real account, renamed).
        let provenance: String?
        let scope: String?
        let primaryProfileID: String?
        let automaticSignIn: Bool?
        let scopesWithData: [String]?
        let reference: Reference?
    }

    struct Reference: Decodable {
        let diff: Diff
    }

    struct Diff: Decodable {
        let defaults: Section
        let keychain: Section
    }

    /// What the rig's 1.9 → main reference run saw change in one store.
    struct Section: Decodable {
        var added: Set<String> = []
        var removed: Set<String> = []
        var reencoded: Set<String> = []
        var volatile: Set<String> = []
        var changed: [String: [String]] = [:]

        /// A store the reference run saw unchanged.
        static let unchanged = Section()

        private enum CodingKeys: String, CodingKey {
            case added, removed, reencoded, volatile, changed
        }

        init() {}

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            added = try container.decodeIfPresent(Set<String>.self, forKey: .added) ?? []
            removed = try container.decodeIfPresent(Set<String>.self, forKey: .removed) ?? []
            reencoded = try container.decodeIfPresent(Set<String>.self, forKey: .reencoded) ?? []
            volatile = try container.decodeIfPresent(Set<String>.self, forKey: .volatile) ?? []
            changed = try container.decodeIfPresent([String: [String]].self, forKey: .changed) ?? [:]
        }
    }

    private struct KeychainItem: Decodable {
        let account: String
    }

    nonisolated static let platform = "iphone"

    nonisolated static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["DUSK_UPGRADE19_FIXTURES"]?.nilIfEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Upgrade19", isDirectory: true)
    }

    nonisolated static func url(_ variant: String, _ part: String) -> URL {
        directory.appendingPathComponent("Upgrade19-\(variant)-\(platform)-\(part).json", isDirectory: false)
    }

    nonisolated static func exists(_ variant: String) -> Bool {
        ["defaults", "keychain", "expect"].allSatisfy {
            FileManager.default.fileExists(atPath: url(variant, $0).path)
        }
    }

    static func load(_ variant: String) throws -> Upgrade19Fixture {
        let rawDefaults = try JSONSerialization.jsonObject(with: Data(contentsOf: url(variant, "defaults")))
        let typed = try #require(rawDefaults as? [String: Any])
        var defaults: [String: Any] = [:]
        for (key, value) in typed {
            // A value the rig withheld (it held a secret) is not seeded.
            if let decoded = try decode(value, key: key) {
                defaults[key] = decoded
            }
        }
        let keychain = try JSONDecoder().decode(
            [KeychainItem].self, from: Data(contentsOf: url(variant, "keychain"))
        )
        let expect = try JSONDecoder().decode(Expect.self, from: Data(contentsOf: url(variant, "expect")))
        return Upgrade19Fixture(defaults: defaults, keychainAccounts: keychain.map(\.account), expect: expect)
    }

    /// The user 1.9 cached as active (`PlexActiveHomeUserData`).
    var cachedUser: PlexHomeUser? {
        (defaults["PlexActiveHomeUserData"] as? Data)
            .flatMap { try? JSONDecoder().decode(PlexHomeUser.self, from: $0) }
    }

    /// The rig's typed form of one defaults value (`rig.py` `fixture_value`:
    /// `{"string": …}`, `{"bool": …}`, `{"int": …}`, `{"real": …}`,
    /// `{"date": …}`, `{"array": […]}`, `{"dict": {…}}`, and Data as
    /// `{"data": <parsed JSON>, "encoding": "json"}` or with its `base64`).
    private static func decode(_ value: Any, key: String) throws -> Any? {
        let tagged = try #require(value as? [String: Any], "\(key): not a typed value")
        if let encoding = tagged["encoding"] as? String {
            // Data: its exact bytes when the rig kept them, else JSON content
            // re-encoded (compared parsed, as the rig does). Withheld binary
            // is not seeded.
            if let base64 = tagged["base64"] as? String, let data = Data(base64Encoded: base64) {
                return data
            }
            guard encoding == "json", let content = tagged["data"] else { return nil }
            return try JSONSerialization.data(withJSONObject: content, options: [.fragmentsAllowed])
        }
        guard tagged.count == 1, let entry = tagged.first else {
            Issue.record("\(key): unknown typed value \(tagged.keys.sorted())")
            return nil
        }
        let content = entry.value
        switch entry.key {
        case "string", "bool":
            return content
        case "int":
            return (content as? NSNumber)?.intValue
        case "double", "float", "real":
            return (content as? NSNumber)?.doubleValue
        case "date":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return (content as? String).flatMap(formatter.date(from:))
        case "array":
            return try (content as? [Any] ?? []).compactMap { try decode($0, key: key) }
        case "dict":
            return try (content as? [String: Any] ?? [:]).compactMapValues { try decode($0, key: key) }
        default:
            Issue.record("\(key): unknown type \(entry.key)")
            return nil
        }
    }
}

/// The in-process plex.tv of `Upgrade19Tests`. Its own stub, so the suite
/// never shares a script with another suite running beside it.
final class Upgrade19PlexTV: URLProtocol, @unchecked Sendable {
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

    static func serve(_ handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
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
        let reply = Self.lock.withLock { Self.handler }(
            Request(method: request.httpMethod ?? "GET", path: url.path, query: query, token: token)
        )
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
