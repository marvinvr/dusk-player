import Foundation
import Testing
@testable import Dusk

/// J-13: several accounts in one profile, Plex and Jellyfin mixed
/// (docs/jellyfin/04-architecture.md §6.2, §7.3, §17). Merge canonicalisation,
/// the alternates index, the library interleave, the split preference write,
/// and the Jellyfin linked records. Nothing reaches a server.
@Suite("Linked accounts", .serialized)
@MainActor
struct LinkedAccountsTests {
    /// A Jellyfin server id no other test uses: the registry only grows.
    nonisolated private static let jellyfin = "0e13aa00000000000000000000000001"
    nonisolated private static let secondJellyfin = "0e13aa00000000000000000000000002"
    nonisolated private static let plex = "plexserver-j13"
    nonisolated private static let otherPlex = "plexserver-j13-b"

    init() {
        ContentIdentityRegistry.markWithoutNativeIDs(Self.jellyfin)
        ContentIdentityRegistry.markWithoutNativeIDs(Self.secondJellyfin)
    }

    // MARK: Items

    private func item(
        _ key: String, server: String, type: String, title: String,
        guid: String? = nil, ids: [String] = [], show: String? = nil,
        season: Int? = nil, index: Int? = nil
    ) throws -> MediaItem {
        var value: [String: Any] = [
            "ratingKey": key, "key": "/library/metadata/\(key)", "type": type, "title": title,
            "Guid": ids.map { ["id": $0] },
        ]
        if let guid { value["guid"] = guid }
        if let show { value["grandparentTitle"] = show }
        if let season { value["parentIndex"] = season }
        if let index { value["index"] = index }
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = server
        return try decoder.decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func plexShow(_ key: String = "p1", server: String = plex) throws -> MediaItem {
        try item(key, server: server, type: "show", title: "The Office (US)",
                 guid: "plex://show/5d9c0873ef619b002047fda0",
                 ids: ["imdb://tt0386676", "tmdb://2316", "tvdb://73244"])
    }

    private func jellyfinShow(_ key: String = "j1", server: String = jellyfin) throws -> MediaItem {
        try item(key, server: server, type: "show", title: "The Office",
                 ids: ["imdb://tt0386676", "tmdb://2316", "tvdb://73244"])
    }

    private func plexEpisode() throws -> MediaItem {
        try item("pe", server: Self.plex, type: "episode", title: "Pilot",
                 guid: "plex://episode/65dcf6116534bf7f07ba3e5f",
                 ids: ["imdb://tt0664521", "tmdb://170135", "tvdb://110413"],
                 show: "The Office (US)", season: 1, index: 1)
    }

    private func jellyfinEpisode(ids: [String] = ["imdb://tt0664521", "tmdb://170135", "tvdb://110413"]) throws -> MediaItem {
        try item("je", server: Self.jellyfin, type: "episode", title: "Pilot", ids: ids,
                 show: "The Office", season: 1, index: 1)
    }

    // MARK: Canonicalisation

    @Test func jellyfinShowAndEpisodeMergeOntoTheirPlexCopies() throws {
        let plexShow = try plexShow(), jellyfinShow = try jellyfinShow()
        let merged = MediaItemMerge.interleave([[plexShow], [jellyfinShow]])
        #expect(merged.items.map(\.id) == [plexShow.id])
        #expect(merged.alternates[plexShow.contentKey] == [plexShow.id, jellyfinShow.id])

        let plexEpisode = try plexEpisode(), jellyfinEpisode = try jellyfinEpisode()
        let episodes = ContinueWatchingMerge.merge([[jellyfinEpisode], [plexEpisode]])
        #expect(episodes.items.count == 1)
        #expect(episodes.alternates[plexEpisode.contentKey]?.contains(jellyfinEpisode.id) == true)
    }

    @Test func aJellyfinEpisodeWithoutIDsNeverBecomesAnAlternate() throws {
        let plexEpisode = try plexEpisode(), bare = try jellyfinEpisode(ids: [])
        let merged = MediaItemMerge.interleave([[plexEpisode], [bare]])
        #expect(merged.items.count == 2)
        #expect(merged.alternates.values.allSatisfy { !$0.contains(bare.id) })
    }

    /// Plex alone: a legacy-agent show (external primary) and a modern one
    /// (native primary) with the same ids stay apart, exactly as before.
    @Test func plexOnlyListsAreNeverReKeyed() throws {
        let modern = try plexShow()
        let legacy = try item("p2", server: Self.otherPlex, type: "show", title: "The Office (US)",
                              guid: "com.plexapp.agents.thetvdb://73244", ids: ["tmdb://2316"])
        #expect(MediaItemMerge.canonicalPrimaryKeys(for: [modern, legacy]).isEmpty)
        let merged = MediaItemMerge.interleave([[modern], [legacy]])
        #expect(merged.items.count == 2)
        #expect(MediaItemMerge.contentKeys(in: [[modern], [legacy]])[legacy.id] == legacy.contentKey)
    }

    @Test func twoJellyfinServersMergeThroughTheirSharedExternalID() throws {
        let first = try jellyfinShow("j1"), second = try jellyfinShow("j2", server: Self.secondJellyfin)
        let merged = MediaItemMerge.interleave([[first], [second]])
        #expect(merged.items.map(\.id) == [first.id])
        #expect(merged.alternates[first.contentKey] == [first.id, second.id])
    }

    @Test func aReKeyedCopyStaysInItsNativeGroup() throws {
        let plexShow = try plexShow(), jellyfinShow = try jellyfinShow()
        let index = ContentAlternatesIndex()
        index.register([plexShow.id, jellyfinShow.id], for: plexShow.contentKey)
        // A later Jellyfin-only list keys the copy on its external id.
        index.register([jellyfinShow.id], for: jellyfinShow.contentKey)
        #expect(index.instances(of: plexShow.id) == [plexShow.id, jellyfinShow.id])
        #expect(index.instances(of: jellyfinShow.id) == [jellyfinShow.id, plexShow.id])
    }

    // MARK: Home rows

    private func row(
        server: String, title: String, type: String, scope: HomeRow.LibraryScope,
        identifier: String, items: [MediaItem]
    ) -> HomeRow {
        HomeRow(
            key: "/hubs/\(identifier)", title: title, type: type, hubIdentifier: identifier,
            size: items.count, more: false, libraryID: nil, librarySectionTitle: nil, items: items,
            kind: .recentlyAdded, libraryScope: scope, mergeKey: "\(identifier)|\(type)", canHide: true,
            serverID: server, sources: [HomeRowSource(serverID: server, key: "/hubs/\(identifier)", size: items.count, more: false)]
        )
    }

    /// A Plex user a server is shared with gets "Recently Added TV" for every
    /// library; Jellyfin sends one row per library. Its rows fold into Plex's.
    @Test func jellyfinLibraryRowsFoldIntoPlexsTypeWideRow() throws {
        let plexRow = row(server: Self.plex, title: "Recently Added TV", type: "mixed", scope: .global,
                          identifier: "home.television.recent", items: [try plexShow()])
        let realTV = row(server: Self.jellyfin, title: "Recently Added in Real TV", type: "mixed",
                         scope: .section("a"), identifier: "tv.recentlyadded", items: [try jellyfinShow()])
        let shorts = row(server: Self.jellyfin, title: "Recently Added in Shorts", type: "mixed",
                         scope: .section("b"), identifier: "tv.recentlyadded",
                         items: [try item("j9", server: Self.jellyfin, type: "show", title: "Weekend Projects")])
        let merged = HubMerge.merge([[realTV, shorts], [plexRow]])
        #expect(merged.hubs.count == 1)
        #expect(merged.hubs.first?.title == "Recently Added TV")
        #expect(merged.hubs.first?.items.count == 2)
        #expect(merged.hubs.first?.sources.count == 3)

        // Two Plex servers keep their rows apart, exactly as before.
        let otherPlexRow = row(server: Self.otherPlex, title: "Recently Added in TV", type: "mixed",
                               scope: .section("2"), identifier: "tv.recentlyadded", items: [try plexShow("p9", server: Self.otherPlex)])
        #expect(HubMerge.merge([[plexRow], [otherPlexRow]]).hubs.count == 2)
    }

    // MARK: Library interleave

    private func library(_ key: String, server: String) throws -> Library {
        let decoder = JSONDecoder()
        decoder.userInfo[.duskServerID] = server
        return try decoder.decode(Library.self, from: JSONSerialization.data(withJSONObject: ["key": key, "title": key, "type": "movie"]))
    }

    @Test func interleaveGivesEachSlotToItsAccountInTheAccountsOwnOrder() throws {
        let p1 = try library("1", server: Self.plex), p2 = try library("2", server: Self.plex)
        let j1 = try library("a", server: Self.jellyfin), j2 = try library("b", server: Self.jellyfin)
        let interleave = LibraryInterleave(
            slots: [j1.id, p1.id, j2.id, p2.id],
            owners: [Self.jellyfin: "jellyfin-account"]
        )
        // The Jellyfin account has since swapped its two libraries.
        let order = [p1, p2, j2, j1]
        #expect(LibraryOrderArrangement.interleaved(order, by: interleave).map(\.id) == [j2.id, p1.id, j1.id, p2.id])

        // A new library follows; a vanished slot is skipped.
        let p3 = try library("3", server: Self.plex)
        let stale = LibraryInterleave(slots: ["gone|x", j1.id, p1.id], owners: interleave.owners)
        #expect(LibraryOrderArrangement.interleaved([p1, p3, j1], by: stale).map(\.id) == [j1.id, p1.id, p3.id])
        #expect(LibraryOrderArrangement.interleaved([p1, j1], by: LibraryInterleave(slots: [], owners: [:])) == [p1, j1])
    }

    @Test func eachAccountWritesOnlyItsOwnLibraries() async throws {
        let p1 = try library("1", server: Self.plex)
        let j1 = try library("a", server: Self.jellyfin)
        let plexPreferences = RecordingPreferences()
        let jellyfinPreferences = RecordingPreferences()
        let preferences = LinkedAccountPreferences(
            routes: [
                .init(serverIDs: nil, preferences: plexPreferences),
                .init(serverIDs: [Self.jellyfin], preferences: jellyfinPreferences),
            ],
            current: .neverCustomized
        )
        let layout = try await preferences.saveLibraryLayout(
            [j1, p1], hidden: [j1.id], serverIDs: [Self.plex, Self.jellyfin], didRead: { _ in }
        )
        #expect(plexPreferences.writes.map(\.order) == [[p1.id]])
        #expect(plexPreferences.writes.map(\.serverIDs) == [[Self.plex]])
        #expect(plexPreferences.writes.map(\.hidden) == [Set<String>()])
        #expect(jellyfinPreferences.writes.map(\.order) == [[j1.id]])
        #expect(jellyfinPreferences.writes.map(\.hidden) == [Set([j1.id])])
        #expect(layout.entries.map(\.id) == [p1.id, j1.id])

        let read = try await preferences.libraryLayout()
        #expect(read.entries.map(\.id) == [p1.id, j1.id])
    }

    // MARK: Jellyfin linked records

    private func record(server: String, user: String, device: String) -> JellyfinAccountRecord {
        JellyfinAccountRecord(
            serverID: server, serverName: "Demo \(server.suffix(1))", serverVersion: "12.4.0",
            userID: user, userName: "duskcompare", baseURL: URL(string: "http://jellyfin-demo")!,
            localAddress: nil, deviceID: device, policy: .serverDefaults, hasPrimaryImage: false
        )
    }

    @Test func linkedUsersAreNeverThePrimaryAccountAndResolveByScope() {
        let account = JellyfinAccountProvider(sessions: JellyfinSessions(urlProtocolClasses: [JellyfinStubURLProtocol.self]))
        let first = record(server: Self.jellyfin, user: "00000000000000000000000000000a01", device: "d1")
        let second = record(server: Self.jellyfin, user: "00000000000000000000000000000a02", device: "d2")
        account.state.linkedRecords = [first, second]
        account.state.linkedTokens = [first.id: "t1", second.id: "t2"]

        #expect(account.storedAccounts.isEmpty)
        #expect(!account.isSignedIn)
        #expect(account.activeProfileID == nil)
        #expect(JellyfinProviderFactory(account: account).ownsServer(Self.jellyfin))

        account.useLinkedAccounts([second.id])
        #expect(account.record(forServer: Self.jellyfin) == second)
        #expect(account.token(for: second) == "t2")
        #expect(account.linkedServers([second.id]).map(\.server.usableAccessToken) == ["t2"])
        account.useLinkedAccounts([first.id])
        #expect(account.record(forServer: Self.jellyfin) == first)
        #expect(account.linkedServers(["unknown"]).isEmpty)
        #expect(account.linkedPreferences(accountID: first.id) != nil)
        #expect(account.linkedPreferences(accountID: "unknown") == nil)
    }

    @Test func persistedNamesAreFixed() {
        #expect(JellyfinAccountStore.defaultsLinkedAccountsKey == "JellyfinLinkedAccounts")
        #expect(JellyfinAccountStore.linkedTokenKey(accountID: "jellyfin-a-b") == "JellyfinLinkedAccessToken.jellyfin-a-b")
        #expect(LinkedAccountStore.key(scopeID: "scope") == "LinkedAccounts.scope")
        #expect(LibraryInterleaveStore.key(scopeID: "scope") == "LibraryInterleave.scope")
    }

    @Test func linkedAccountsAreFiledPerScope() throws {
        let suite = "LinkedAccountsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(LinkedAccountStore.accountIDs(scopeID: "a", defaults: defaults).isEmpty)
        LinkedAccountStore.save(["x", "y"], scopeID: "a", defaults: defaults)
        LinkedAccountStore.save(["y"], scopeID: "b", defaults: defaults)
        #expect(LinkedAccountStore.accountIDs(scopeID: "a", defaults: defaults) == ["x", "y"])
        #expect(LinkedAccountStore.allScopes(defaults: defaults) == ["a": ["x", "y"], "b": ["y"]])
        LinkedAccountStore.save([], scopeID: "b", defaults: defaults)
        #expect(defaults.object(forKey: LinkedAccountStore.key(scopeID: "b")) == nil)
        LinkedAccountStore.removeAll(defaults: defaults)
        #expect(LinkedAccountStore.allScopes(defaults: defaults).isEmpty)
    }

    @Test func linkedRecordsRoundTripApartFromSavedUsers() throws {
        let suite = "LinkedAccountsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let linked = record(server: Self.jellyfin, user: "00000000000000000000000000000a01", device: "d1")
        JellyfinAccountStore.saveLinkedRecords([linked], defaults: defaults)
        #expect(JellyfinAccountStore.loadLinkedRecords(defaults: defaults) == [linked])
        #expect(JellyfinAccountStore.loadRecords(defaults: defaults).isEmpty)
        JellyfinAccountStore.saveLinkedRecords([], defaults: defaults)
        #expect(defaults.object(forKey: JellyfinAccountStore.defaultsLinkedAccountsKey) == nil)
    }
}

/// Records each layout write; reads answer the last write.
@MainActor
final class RecordingPreferences: AccountPreferencesProviding, @unchecked Sendable {
    struct Write: Equatable {
        let order: [String]
        let hidden: Set<String>?
        let serverIDs: Set<String>
    }

    private(set) var writes: [Write] = []
    private var stored = AccountLibraryLayout.neverCustomized

    func libraryLayout() async throws -> AccountLibraryLayout { stored }

    func saveLibraryLayout(
        _ order: [Library],
        hidden: Set<String>?,
        serverIDs: Set<String>,
        didRead: (AccountLibraryLayout) -> Void
    ) async throws -> AccountLibraryLayout {
        didRead(stored)
        writes.append(Write(order: order.map(\.id), hidden: hidden, serverIDs: serverIDs))
        stored = AccountLibraryLayout(entries: order.compactMap { library in
            library.serverID.map {
                AccountLibraryLayout.Entry(serverID: $0, libraryID: library.key, isHidden: hidden?.contains(library.id) ?? false)
            }
        })
        return stored
    }

    func languageDefaults() async throws -> AccountLanguageDefaults? { nil }
}
