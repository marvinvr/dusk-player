import Foundation
import Testing
@testable import Dusk

/// EA-06 (docs/accounts/equal-accounts-plan.md §4.3, D5): the account-level
/// features over several accounts. One merged Watchlist with each bookmark
/// written to the account of the title's server, Seerr signing in with the
/// matching account wherever it sits in the roster, and the language
/// defaults of the first account that offers them.
///
/// The accounts are `FeatureTestAccount`s from a factory registered for
/// Jellyfin, each on one server, with its own watchlist, preferences and
/// Seerr sign-in. No network.
@Suite("Account-level features", .serialized)
@MainActor
struct AccountFeaturesTests {
    // MARK: Watchlist

    @Test func theWatchlistMergesEveryAccountInRosterOrder() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let a = rig.seed("A", watchlist: ["x", "y"])
        let b = rig.seed("B", watchlist: ["y", "z"])
        let service = rig.makeService(["A", "B"])

        await service.loadWatchlist(force: true)

        #expect(service.watchlist.entries.map(\.guid) == ["x", "y", "z"])
        #expect(service.watchlist.listAccounts["y"] == [a.account.id, b.account.id])
        #expect(service.watchlist.state == .loaded)
    }

    @Test func aBookmarkGoesToTheAccountOfTheTitlesServer() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let a = rig.seed("A", watchlist: [])
        let b = rig.seed("B", watchlist: [])
        let service = rig.makeService(["A", "B"])
        await service.loadWatchlist(force: true)

        let item = try Self.item(id: "42", serverID: rig.serverID("B"))
        let entry = try #require(service.watchlistEntry(for: item))
        #expect(entry.guid == "B:42")

        try await service.setWatchlisted(true, entry: entry, match: item)

        #expect(b.testWatchlist.writes == [.init(watchlisted: true, guid: "B:42")])
        #expect(a.testWatchlist.writes.isEmpty)
        #expect(service.watchlist.contains(guid: "B:42") == true)
    }

    @Test func aRemovalGoesToEveryAccountThatListsIt() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let a = rig.seed("A", watchlist: ["y"])
        let b = rig.seed("B", watchlist: ["y"])
        let service = rig.makeService(["A", "B"])
        await service.loadWatchlist(force: true)
        let entry = try #require(service.watchlist.entries.first)

        try await service.setWatchlisted(false, entry: entry)

        #expect(a.testWatchlist.writes == [.init(watchlisted: false, guid: "y")])
        #expect(b.testWatchlist.writes == [.init(watchlisted: false, guid: "y")])
        #expect(service.watchlist.contains(guid: "y") == false)
    }

    @Test func oneAccountFailingKeepsItsTitlesOnTheRow() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let a = rig.seed("A", watchlist: ["x"])
        rig.seed("B", watchlist: ["z"])
        let service = rig.makeService(["A", "B"])
        await service.loadWatchlist(force: true)

        a.testWatchlist.fails = true
        await service.loadWatchlist(force: true)

        #expect(service.watchlist.entries.map(\.guid) == ["x", "z"])
        #expect(service.watchlist.state == .loaded)
    }

    @Test func aDetailsLookupAsksTheAccountThatListedTheTitle() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let a = rig.seed("A", watchlist: ["x"])
        let b = rig.seed("B", watchlist: ["z"])
        let service = rig.makeService(["A", "B"])
        await service.loadWatchlist(force: true)

        _ = try await service.getWatchlistMetadata(itemID: "item-z")

        #expect(b.testWatchlist.detailLookups == ["item-z"])
        #expect(a.testWatchlist.detailLookups.isEmpty)
    }

    // MARK: Seerr

    @Test func seerrSignsInWithTheAccountItAcceptsWhereverItSits() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.seed("A", seerrType: 2)
        rig.seed("B", seerrType: 1)
        let service = rig.makeService(["A", "B"])
        let settings = try Self.seerrSettings(mediaServerType: 1)

        let account = service.seerrAccount(boundTo: rig.serverID("A"), settings: settings)

        #expect(account.account.id == rig.id("B"))
        #expect(service.seerrServerID(for: account) == rig.serverID("B"))
    }

    @Test func seerrPrefersTheAccountThatOwnsItsServer() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.seed("A", seerrType: 1)
        rig.seed("B", seerrType: 1)
        let service = rig.makeService(["A", "B"])
        let settings = try Self.seerrSettings(mediaServerType: 1)

        #expect(service.seerrAccount(boundTo: rig.serverID("B"), settings: settings).account.id == rig.id("B"))
        #expect(service.seerrAccount(boundTo: nil, settings: settings).account.id == rig.id("A"))
        // Before Seerr answered, the owner of the bound server stands in.
        #expect(service.seerrAccount(boundTo: rig.serverID("B"), settings: nil).account.id == rig.id("B"))
    }

    @Test func oneAccountSignsInToSeerrAsBefore() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.seed("A", seerrType: 2)
        let service = rig.makeService(["A"])
        let settings = try Self.seerrSettings(mediaServerType: 1)

        #expect(service.seerrAccount(boundTo: "elsewhere", settings: settings).account.id == rig.id("A"))
    }

    // MARK: Language defaults (D5)

    @Test func languagesComeFromTheFirstAccountThatOffersThem() async throws {
        let offered = AccountLanguageDefaults(audioLanguage: "de", subtitleLanguage: "en", subtitleMode: nil)
        let preferences = LinkedAccountPreferences(
            routes: [
                .init(serverIDs: nil, preferences: FeaturePreferences(languages: .success(nil))),
                .init(serverIDs: ["s2"], preferences: FeaturePreferences(languages: .success(offered))),
                .init(serverIDs: ["s3"], preferences: FeaturePreferences(languages: .success(
                    AccountLanguageDefaults(audioLanguage: "fr", subtitleLanguage: nil, subtitleMode: nil)
                ))),
            ],
            current: AccountLibraryLayout(entries: [])
        )

        #expect(try await preferences.languageDefaults() == offered)
    }

    @Test func anUnreachableEarlierAccountIsNotReplacedByALaterOne() async throws {
        let preferences = LinkedAccountPreferences(
            routes: [
                .init(serverIDs: nil, preferences: FeaturePreferences(languages: .failure(.unavailable))),
                .init(serverIDs: ["s2"], preferences: FeaturePreferences(languages: .success(
                    AccountLanguageDefaults(audioLanguage: "fr", subtitleLanguage: nil, subtitleMode: nil)
                ))),
            ],
            current: AccountLibraryLayout(entries: [])
        )

        await #expect(throws: FeatureTestError.unavailable) {
            _ = try await preferences.languageDefaults()
        }
    }

    // MARK: Helpers

    static func item(id: String, serverID: String) throws -> MediaItem {
        let json: [String: Any] = ["ratingKey": id, "key": "/library/metadata/\(id)", "title": "Title \(id)", "type": "movie"]
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = serverID
        return try decoder.decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static func seerrSettings(mediaServerType: Int) throws -> SeerrPublicSettings {
        let json: [String: Any] = ["initialized": true, "mediaServerLogin": true, "mediaServerType": mediaServerType]
        return try JSONDecoder().decode(SeerrPublicSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

// MARK: - Rig

extension AccountFeaturesTests {
    @MainActor
    final class Rig {
        let defaults: UserDefaults
        private let suite: String
        private(set) var accounts: [String: FeatureTestAccount] = [:]
        private var services: [MediaService] = []
        private let standardKeys = [ServerPool.defaultsSnapshotsKey, ServerPriorityStore.defaultsKey]
        private let standardBefore: [String: Any]

        init() throws {
            suite = "AccountFeaturesTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            var before: [String: Any] = [:]
            for key in standardKeys {
                before[key] = UserDefaults.standard.object(forKey: key)
            }
            standardBefore = before
        }

        func id(_ name: String) -> String { "jellyfin-\(serverID(name))" }
        func serverID(_ name: String) -> String { "server-\(name)" }

        @discardableResult
        func seed(_ name: String, watchlist: [String] = [], seerrType: Int = 0) -> FeatureTestAccount {
            let account = FeatureTestAccount(name: name, watchlist: watchlist, seerrType: seerrType)
            accounts[account.account.id] = account
            return account
        }

        func makeService(_ roster: [String]) -> MediaService {
            AccountRosterStore(defaults: defaults).save(roster.map {
                AccountRosterEntry(id: id($0), kind: .jellyfin, identity: serverID($0))
            })
            let service = MediaService(
                urlProtocolClasses: [FakeNetworkRecorder.self],
                additionalProviderFactories: [FeatureTestFactory(rig: self)],
                accountStorage: AccountStorage(secrets: InMemorySecretStore([:]), defaults: defaults)
            )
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
    }
}

struct FeatureTestFactory: ProviderFactory {
    let rig: AccountFeaturesTests.Rig

    var kind: ProviderKind { .jellyfin }

    func makeSignInFlow() -> any SignInFlow { FakeSignInFlow(kind: kind) }

    @MainActor func legacyRosterEntries() -> [AccountRosterEntry] { [] }

    @MainActor func restoreAccount(_ entry: AccountRosterEntry) -> (any MediaAccountProvider)? {
        rig.accounts[entry.id]
    }

    @MainActor func storeAccount(_ result: SignInResult, id: String) -> any MediaAccountProvider {
        rig.accounts[id] ?? rig.seed(result.identity)
    }

    @MainActor func makeServerProvider(_ seed: ServerSessionSeed) -> any MediaServerProvider {
        FakeMediaServerProvider(serverID: seed.serverID)
    }

    @MainActor func ownsServer(_ serverID: String) -> Bool {
        rig.accounts.values.contains { $0.testSession.serverID == serverID }
    }
}

/// One account on one server with its own watchlist and Seerr sign-in.
final class FeatureTestAccount: MediaAccountProvider {
    let account: AccountDescriptor
    @MainActor let testSession: RosterTestSession
    let testWatchlist: FeatureWatchlist
    private let seerrType: Int

    @MainActor
    init(name: String, watchlist: [String], seerrType: Int) {
        account = AccountDescriptor(id: "jellyfin-server-\(name)", kind: .jellyfin, displayName: "Account \(name)")
        testSession = RosterTestSession(name: name, scope: "scope-\(name)", state: .ready)
        testWatchlist = FeatureWatchlist(name: name, guids: watchlist)
        self.seerrType = seerrType
    }

    func servers() async throws -> [ServerCandidateSet] { [] }
    func probe(_ candidate: ConnectionCandidate, in set: ServerCandidateSet) async -> ProbeResult {
        .failed("FeatureTestAccount does not probe")
    }
    func signOut() async {}
    @MainActor func restoreCredentials(readsStoredSignIn: Bool) {}
    @MainActor func attach(recovering: any SessionRecovering) {}

    var profiles: any ProfileProviding { FakeProfiles() }
    var preferences: any AccountPreferencesProviding { FakeAccountPreferences() }
    var watchlist: (any WatchlistProviding)? { testWatchlist }
    @MainActor var seerrAuth: any SeerrAuthProviding { FeatureSeerrAuth(mediaServerType: seerrType) }
    @MainActor var session: any AccountSession { testSession }
}

@MainActor
final class FeatureWatchlist: WatchlistProviding {
    struct Write: Equatable {
        let watchlisted: Bool
        let guid: String
    }

    let name: String
    var guids: [String]
    var fails = false
    private(set) var writes: [Write] = []
    private(set) var detailLookups: [String] = []

    init(name: String, guids: [String]) {
        self.name = name
        self.guids = guids
    }

    func entries() async throws -> [WatchlistEntry] {
        if fails { throw FeatureTestError.unavailable }
        return guids.map { WatchlistEntry(itemID: "item-\($0)", guid: $0, type: .movie, title: $0) }
    }

    func setWatchlisted(_ watchlisted: Bool, entry: WatchlistEntry) async throws {
        writes.append(Write(watchlisted: watchlisted, guid: entry.guid))
    }

    func details(itemID: String) async throws -> WatchlistEntry? {
        detailLookups.append(itemID)
        return nil
    }

    func availabilities(itemID: String) async throws -> [WatchlistAvailability] { [] }
    func homeLayout() async -> [HomeLayoutHub]? { nil }

    /// Any title, as Plex lists any title with a guid: the facade picks the
    /// account.
    func entry(for item: MediaItem) -> WatchlistEntry? {
        WatchlistEntry(itemID: item.itemID, guid: "\(name):\(item.itemID)", type: item.type, title: item.title)
    }

    func entry(for details: MediaDetails) -> WatchlistEntry? { nil }
}

struct FeatureSeerrAuth: SeerrAuthProviding {
    let mediaServerType: Int
    func accepts(_ settings: SeerrPublicSettings) -> Bool { settings.mediaServerType == mediaServerType }
    func login() -> SeerrLogin? { nil }
}

struct FeaturePreferences: AccountPreferencesProviding {
    let languages: Result<AccountLanguageDefaults?, FeatureTestError>

    @MainActor func libraryLayout() async throws -> AccountLibraryLayout { AccountLibraryLayout(entries: []) }

    @MainActor func saveLibraryLayout(
        _ order: [Library],
        hidden: Set<String>?,
        serverIDs: Set<String>,
        didRead: (AccountLibraryLayout) -> Void
    ) async throws -> AccountLibraryLayout {
        AccountLibraryLayout(entries: [])
    }

    @MainActor func languageDefaults() async throws -> AccountLanguageDefaults? { try languages.get() }
}

enum FeatureTestError: Error, Equatable {
    case unavailable
}
