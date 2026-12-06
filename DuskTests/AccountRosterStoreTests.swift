import Foundation
import Testing
@testable import Dusk

/// EA-00 (docs/accounts/equal-accounts-plan.md §4.1, §4.2, §8.1): the roster on
/// disk, its reading of an install from before the roster, account ids, the
/// in-memory `AccountRoster` over it, and the `SecretStore` seam the stores
/// are tested through. Each test runs on its own scratch defaults domain and
/// an in-memory secret store; nothing touches the app's defaults or the
/// simulator's Keychain.
@Suite("Account roster store")
@MainActor
struct AccountRosterStoreTests {
    private static let plexEntry = AccountRosterEntry(id: "plex", kind: .plex, identity: "acct-a")
    private static let jellyfinEntry = AccountRosterEntry(
        id: "jellyfin-0e13aa00000000000000000000000001",
        kind: .jellyfin,
        identity: "0e13aa00000000000000000000000001"
    )

    private func withDefaults<T>(_ body: (UserDefaults) throws -> T) throws -> T {
        let suite = "AccountRosterStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        return try body(defaults)
    }

    private func account(_ entry: AccountRosterEntry) -> any MediaAccountProvider {
        FakeAccountProvider(record: StoredAccount(
            id: entry.id, kind: entry.kind, displayName: "Fake", credentialRef: "unused", deviceID: nil
        ))
    }

    // MARK: Before the roster

    /// A 1.9 container: no roster key, the Plex token in the Keychain. It
    /// reads as `[plex]` and nothing is written (invariant 1, 6).
    @Test func a19ContainerReadsAsThePlexAccountWithoutAWrite() throws {
        try withDefaults { defaults in
            let secrets = InMemorySecretStore(["PlexAuthToken": Data("token".utf8)])
            let store = AccountRosterStore(defaults: defaults)

            let entries = store.load { PlexAccountKeys.legacyRoster(secrets: secrets) }

            #expect(entries == [AccountRosterEntry(id: "plex", kind: .plex, identity: nil)])
            #expect(store.storedEntries == nil)
            #expect(defaults.object(forKey: "DuskAccounts.v1") == nil)
        }
    }

    @Test func aSignedOut19ContainerReadsAsNoAccount() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            #expect(store.load { PlexAccountKeys.legacyRoster(secrets: InMemorySecretStore()) }.isEmpty)
        }
    }

    /// A stored roster wins over the legacy reading, even an empty one: that
    /// is a device signed out of everything.
    @Test func aStoredRosterWinsEvenWhenEmpty() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            store.save([])
            var askedLegacy = false
            let entries = store.load {
                askedLegacy = true
                return [AccountRosterEntry(id: "plex", kind: .plex)]
            }
            #expect(entries.isEmpty)
            #expect(!askedLegacy)
            #expect(defaults.data(forKey: "DuskAccounts.v1") != nil)
        }
    }

    // MARK: On disk

    @Test func theRosterRoundTripsInOrder() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let entries = [Self.jellyfinEntry, Self.plexEntry, AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex)]
            store.save(entries)
            #expect(AccountRosterStore(defaults: defaults).storedEntries == entries)
        }
    }

    @Test func theStoredShapeIsFrozen() throws {
        try withDefaults { defaults in
            AccountRosterStore(defaults: defaults).save([
                Self.plexEntry,
                AccountRosterEntry(id: "jellyfin-0e13", kind: .jellyfin, identity: "0e13"),
                AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex),
            ])
            let data = try #require(defaults.data(forKey: "DuskAccounts.v1"))
            #expect(String(decoding: data, as: UTF8.self) == #"[{"id":"plex","identity":"acct-a","kind":"plex"},"#
                + #"{"id":"jellyfin-0e13","identity":"0e13","kind":"jellyfin"},{"id":"plex-1a2b3c4d","kind":"plex"}]"#)
        }
    }

    @Test func anEmptyIdentityIsNoIdentity() {
        #expect(AccountRosterEntry(id: "plex", kind: .plex, identity: "").identity == nil)
    }

    /// Invariant 8: whatever a later or damaged build left there, the launch
    /// reads what it can.
    @Test func unreadableDataReadsAsNeverWritten() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            defaults.set(Data("{".utf8), forKey: "DuskAccounts.v1")
            #expect(store.storedEntries == nil)
            #expect(store.load { [Self.plexEntry] } == [Self.plexEntry])

            defaults.set(["not", "data"], forKey: "DuskAccounts.v1")
            #expect(store.storedEntries == nil)
        }
    }

    @Test func anUnknownKindIsSkippedAndARepeatedIDKeepsItsFirstEntry() throws {
        try withDefaults { defaults in
            let json = #"""
            [{"id":"emby-1","kind":"emby","identity":"x"},
             {"id":"plex","kind":"plex","identity":"acct-a"},
             {"id":"plex","kind":"plex","identity":"acct-b"},
             {"id":"jellyfin-0e13","kind":"jellyfin"}]
            """#
            defaults.set(Data(json.utf8), forKey: "DuskAccounts.v1")
            #expect(AccountRosterStore(defaults: defaults).storedEntries == [
                AccountRosterEntry(id: "plex", kind: .plex, identity: "acct-a"),
                AccountRosterEntry(id: "jellyfin-0e13", kind: .jellyfin),
            ])
        }
    }

    // MARK: Account ids

    @Test func theFirstPlexAccountIsPlex() {
        #expect(AccountRosterEntry.mintID(kind: .plex, identity: "acct-a", taken: []) == "plex")
        #expect(AccountRosterEntry.mintID(kind: .plex, identity: "acct-a", taken: ["jellyfin-0e13"]) == "plex")
    }

    @Test func aFurtherPlexAccountGetsEightHexDigits() {
        var taken: Set<String> = ["plex"]
        for _ in 0 ..< 50 {
            let id = AccountRosterEntry.mintID(kind: .plex, identity: "acct-b", taken: taken)
            #expect(id.wholeMatch(of: /plex-[0-9a-f]{8}/) != nil)
            #expect(!taken.contains(id))
            taken.insert(id)
        }
    }

    @Test func plexIsReusedOnceFree() {
        #expect(AccountRosterEntry.mintID(kind: .plex, identity: "acct-c", taken: ["plex-1a2b3c4d"]) == "plex")
    }

    @Test func aJellyfinAccountIsItsServer() {
        #expect(AccountRosterEntry.mintID(kind: .jellyfin, identity: "0e13aa00000000000000000000000001", taken: [])
            == "jellyfin-0e13aa00000000000000000000000001")
    }

    @Test func sameAccountMeansSameIDOrSameKnownIdentity() {
        let a = AccountRosterEntry(id: "plex", kind: .plex, identity: "acct-a")
        #expect(a.isSameAccount(as: AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex, identity: "acct-a")))
        #expect(a.isSameAccount(as: AccountRosterEntry(id: "plex", kind: .plex)))
        #expect(!a.isSameAccount(as: AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex, identity: "acct-b")))
        #expect(!a.isSameAccount(as: AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex)))
        #expect(!a.isSameAccount(as: AccountRosterEntry(id: "jellyfin-acct-a", kind: .jellyfin, identity: "acct-a")))
    }

    // MARK: The roster over the store

    @Test func theFirstAccountDrives() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let roster = AccountRoster(store: store, entries: [Self.jellyfinEntry, Self.plexEntry]) { account($0) }
            #expect(roster.driverEntry == Self.jellyfinEntry)
            #expect(roster.driver?.account.id == Self.jellyfinEntry.id)
            #expect(roster.accounts.map(\.account.id) == [Self.jellyfinEntry.id, "plex"])
            // Starting from a roster writes nothing.
            #expect(store.storedEntries == nil)
        }
    }

    @Test func addingWritesThroughAndADuplicateIsRefused() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let roster = AccountRoster(store: store, entries: [Self.plexEntry]) { account($0) }

            try roster.add(Self.jellyfinEntry, provider: account(Self.jellyfinEntry))
            #expect(store.storedEntries == [Self.plexEntry, Self.jellyfinEntry])

            let sameAccount = AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex, identity: "acct-a")
            #expect(throws: AccountRosterError.duplicate) {
                try roster.add(sameAccount, provider: account(sameAccount))
            }
            #expect(store.storedEntries == [Self.plexEntry, Self.jellyfinEntry])
            #expect(AccountRosterError.duplicate.errorDescription == "This account is already in Dusk.")
        }
    }

    @Test func removingTheDriverHandsOverToTheNext() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let roster = AccountRoster(store: store, entries: [Self.plexEntry, Self.jellyfinEntry]) { account($0) }

            #expect(roster.remove(id: "plex") == Self.plexEntry)
            #expect(roster.driverEntry == Self.jellyfinEntry)
            #expect(roster.provider(id: "plex") == nil)
            #expect(store.storedEntries == [Self.jellyfinEntry])
            #expect(roster.remove(id: "unknown") == nil)
        }
    }

    @Test func aLearnedIdentityIsStored() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let legacy = AccountRosterEntry(id: "plex", kind: .plex)
            let roster = AccountRoster(store: store, entries: [legacy]) { account($0) }

            roster.setIdentity("", forAccount: "plex")
            #expect(store.storedEntries == nil)

            roster.setIdentity("acct-a", forAccount: "plex")
            #expect(store.storedEntries == [Self.plexEntry])
            #expect(roster.mintAccountID(for: SignInResult(
                kind: .plex, identity: "acct-b", userName: "B", credential: "t"
            )).hasPrefix("plex-"))
        }
    }

    /// An entry this build cannot restore keeps its place on disk.
    @Test func anEntryWithoutAProviderIsKept() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let roster = AccountRoster(store: store, entries: [Self.plexEntry, Self.jellyfinEntry]) { entry in
                entry.kind == .plex ? nil : account(entry)
            }
            #expect(roster.driverEntry == Self.jellyfinEntry)
            #expect(roster.accounts.count == 1)

            let other = AccountRosterEntry(id: "plex-1a2b3c4d", kind: .plex, identity: "acct-b")
            try roster.add(other, provider: account(other))
            #expect(store.storedEntries == [Self.plexEntry, Self.jellyfinEntry, other])
        }
    }

    @Test func removingEverythingStoresAnEmptyRoster() throws {
        try withDefaults { defaults in
            let store = AccountRosterStore(defaults: defaults)
            let roster = AccountRoster(store: store, entries: [Self.plexEntry]) { account($0) }
            roster.removeAll()
            #expect(roster.isEmpty)
            #expect(roster.driver == nil)
            // Stored empty: it must not read as a 1.9 install again.
            #expect(store.load { [Self.plexEntry] }.isEmpty)
        }
    }

    // MARK: Sign-in result

    @Test func aSignInResultBecomesItsEntry() {
        let result = SignInResult(
            kind: .jellyfin,
            identity: "0e13aa00000000000000000000000001",
            userName: "duskcompare",
            serverName: "Demo",
            credential: "token"
        )
        #expect(result.rosterEntry(id: "jellyfin-0e13aa00000000000000000000000001") == Self.jellyfinEntry)
    }

    // MARK: Secret store

    @Test func theInMemorySecretStoreKeepsItsOwnItems() {
        let a = InMemorySecretStore()
        let b = InMemorySecretStore()
        #expect(a.save(key: "k", string: "v"))
        #expect(a.string(key: "k") == "v")
        #expect(b.load(key: "k") == nil)

        a.save(key: "empty", data: Data())
        #expect(a.load(key: "empty") == Data())
        #expect(a.string(key: "empty") == nil)

        #expect(a.delete(key: "k"))
        #expect(a.delete(key: "never-there"))
        #expect(a.keys == ["empty"])
    }
}
