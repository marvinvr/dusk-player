import Foundation
import Testing
@testable import Dusk

/// EA-00 (docs/accounts/equal-accounts-plan.md §4.1, §8.1): which storage scope
/// opens for which driving user. Find, mint, rebind (takeover), a key moving
/// on conflict, and a profile surviving sign-out and a cleared roster. Each
/// test runs on its own scratch defaults domain; nothing touches the app's.
@Suite("Profile store")
@MainActor
struct ProfileStoreTests {
    private static let owner = ProfileDriverKey(kind: .plex, accountIdentity: "acct-uuid", userID: "owner-uuid")
    private static let kid = ProfileDriverKey(kind: .plex, accountIdentity: "acct-uuid", userID: "24601")
    private static let jellyfinUser = ProfileDriverKey(
        kind: .jellyfin,
        accountIdentity: "0e13aa00000000000000000000000001",
        userID: "5e7d0000000000000000000000000001"
    )

    private func withStore<T>(_ body: (ProfileStore, UserDefaults) throws -> T) throws -> T {
        let suite = "ProfileStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        return try body(ProfileStore(defaults: defaults), defaults)
    }

    // MARK: Driver keys

    @Test func driverKeysJoinKindIdentityAndUser() {
        #expect(Self.owner.rawValue == "plex:acct-uuid:owner-uuid")
        #expect(Self.jellyfinUser.rawValue
            == "jellyfin:0e13aa00000000000000000000000001:5e7d0000000000000000000000000001")
        #expect(ProfileDriverKey(rawValue: "plex:acct-uuid:owner-uuid") == Self.owner)
    }

    @Test func aSeparatorInsideAPartIsEscaped() {
        let a = ProfileDriverKey(kind: .plex, accountIdentity: "a:b", userID: "c")
        let b = ProfileDriverKey(kind: .plex, accountIdentity: "a", userID: "b:c")
        #expect(a.rawValue == "plex:a%3Ab:c")
        #expect(b.rawValue == "plex:a:b%3Ac")
        #expect(a != b)
        #expect(ProfileDriverKey(kind: .plex, accountIdentity: "50%", userID: "x").rawValue == "plex:50%25:x")
    }

    // MARK: Find and mint

    @Test func findingAnUnknownKeyWritesNothing() throws {
        try withStore { store, defaults in
            #expect(store.scopeID(holding: Self.owner) == nil)
            #expect(store.driverKeys(scopeID: "owner-uuid").isEmpty)
            #expect(store.profiles.isEmpty)
            #expect(defaults.object(forKey: "DuskProfiles.v1") == nil)
        }
    }

    @Test func aNewKeyMintsTheDerivedScope() throws {
        try withStore { store, _ in
            #expect(store.scopeID(for: Self.owner, minting: "owner-uuid") == "owner-uuid")
            #expect(store.scopeID(holding: Self.owner) == "owner-uuid")
            #expect(store.profiles == [StoredProfile(scopeID: "owner-uuid", driverKeys: [Self.owner])])
        }
    }

    @Test func aKnownKeyKeepsItsScopeWhateverTheMint() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            #expect(store.scopeID(for: Self.owner, minting: "something-else") == "owner-uuid")
            #expect(store.profiles.count == 1)
        }
    }

    @Test func eachUserMintsItsOwnProfile() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            store.scopeID(for: Self.kid, minting: "plex-home-24601")
            store.scopeID(for: Self.jellyfinUser, minting: "jellyfin-0e13-5e7d")
            #expect(store.profiles.map(\.scopeID) == ["owner-uuid", "plex-home-24601", "jellyfin-0e13-5e7d"])
            #expect(store.scopeID(holding: Self.kid) == "plex-home-24601")
        }
    }

    /// A mint never invents a string: when a profile already has the derived
    /// scope (its key moved away in a takeover), the new key joins it. That
    /// scope is the data 1.9 filed for this user.
    @Test func aMintOntoAnExistingScopeJoinsThatProfile() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            let other = ProfileDriverKey(kind: .plex, accountIdentity: "acct-uuid", userID: "owner-home-id")
            #expect(store.scopeID(for: other, minting: "owner-uuid") == "owner-uuid")
            #expect(store.profiles == [StoredProfile(scopeID: "owner-uuid", driverKeys: [Self.owner, other])])
        }
    }

    // MARK: Rebind (takeover)

    @Test func rebindKeepsTheScopeAndItsKeys() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.jellyfinUser, minting: "jellyfin-0e13-5e7d")
            store.rebind(scopeID: "jellyfin-0e13-5e7d", to: Self.owner)
            #expect(store.scopeID(holding: Self.owner) == "jellyfin-0e13-5e7d")
            #expect(store.scopeID(holding: Self.jellyfinUser) == "jellyfin-0e13-5e7d")
            #expect(store.driverKeys(scopeID: "jellyfin-0e13-5e7d") == [Self.jellyfinUser, Self.owner])
        }
    }

    @Test func aConflictingKeyMovesAndItsProfileIsKept() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            store.scopeID(for: Self.jellyfinUser, minting: "jellyfin-0e13-5e7d")

            store.rebind(scopeID: "jellyfin-0e13-5e7d", to: Self.owner)

            #expect(store.scopeID(holding: Self.owner) == "jellyfin-0e13-5e7d")
            // Unreachable, not deleted: its data stays, and it is back when
            // a key that opens it returns.
            #expect(store.profiles.map(\.scopeID) == ["owner-uuid", "jellyfin-0e13-5e7d"])
            #expect(store.driverKeys(scopeID: "owner-uuid").isEmpty)
        }
    }

    @Test func rebindStoresAScopeThatWasOnlyDerived() throws {
        try withStore { store, _ in
            store.rebind(scopeID: "owner-uuid", to: Self.jellyfinUser)
            #expect(store.profiles == [StoredProfile(scopeID: "owner-uuid", driverKeys: [Self.jellyfinUser])])
        }
    }

    @Test func rebindingTwiceChangesNothing() throws {
        try withStore { store, _ in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            store.rebind(scopeID: "owner-uuid", to: Self.jellyfinUser)
            let once = store.profiles
            store.rebind(scopeID: "owner-uuid", to: Self.jellyfinUser)
            #expect(store.profiles == once)
        }
    }

    // MARK: Surviving sign-out

    /// Sign out of everything stores an empty roster; profiles stay, so
    /// signing in again to the same account finds the same scope, also after
    /// a takeover (invariant 3).
    @Test func profilesSurviveAClearedRoster() throws {
        try withStore { store, defaults in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            store.scopeID(for: Self.jellyfinUser, minting: "jellyfin-0e13-5e7d")
            store.rebind(scopeID: "owner-uuid", to: Self.jellyfinUser)

            let rosterStore = AccountRosterStore(defaults: defaults)
            rosterStore.save([
                AccountRosterEntry(id: "plex", kind: .plex, identity: "acct-uuid"),
                AccountRosterEntry(id: "jellyfin-0e13", kind: .jellyfin, identity: "0e13"),
            ])
            let roster = AccountRoster(store: rosterStore, entries: rosterStore.load { [] }) { _ in nil }
            roster.removeAll()
            #expect(rosterStore.storedEntries == [])

            let again = ProfileStore(defaults: defaults)
            #expect(again.scopeID(holding: Self.owner) == "owner-uuid")
            #expect(again.scopeID(holding: Self.jellyfinUser) == "owner-uuid")
            #expect(again.scopeID(for: Self.owner, minting: "would-be-new") == "owner-uuid")
        }
    }

    // MARK: On disk

    @Test func theStoredShapeIsFrozen() throws {
        try withStore { store, defaults in
            store.scopeID(for: Self.owner, minting: "owner-uuid")
            let data = try #require(defaults.data(forKey: "DuskProfiles.v1"))
            #expect(String(decoding: data, as: UTF8.self)
                == #"[{"driverKeys":["plex:acct-uuid:owner-uuid"],"scopeID":"owner-uuid"}]"#)
        }
    }

    @Test func unreadableDataReadsAsNoProfiles() throws {
        try withStore { store, defaults in
            defaults.set(Data("not json".utf8), forKey: "DuskProfiles.v1")
            #expect(store.profiles.isEmpty)
            #expect(store.scopeID(holding: Self.owner) == nil)
            #expect(store.scopeID(for: Self.owner, minting: "owner-uuid") == "owner-uuid")

            defaults.set("a string, not data", forKey: "DuskProfiles.v1")
            #expect(store.profiles.isEmpty)
        }
    }

    @Test func anUnreadableEntryIsSkipped() throws {
        try withStore { store, defaults in
            let json = #"""
            [{"driverKeys":["plex:a:b"],"scopeID":"one"},
             {"scopeID":7},
             "garbage",
             {"driverKeys":["jellyfin:c:d"],"scopeID":"two","addedLater":true}]
            """#
            defaults.set(Data(json.utf8), forKey: "DuskProfiles.v1")
            #expect(store.profiles.map(\.scopeID) == ["one", "two"])
            #expect(store.scopeID(holding: ProfileDriverKey(rawValue: "jellyfin:c:d")) == "two")
        }
    }
}
