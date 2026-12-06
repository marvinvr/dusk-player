import Foundation
import Testing
@testable import Dusk

/// EA-03 (docs/accounts/equal-accounts-plan.md §4.3, §8.1): several Plex
/// accounts. Each restores on its own keys, discovers with its own token and
/// sends each server's requests through its own router; one that does not
/// drive resolves its Home in the background on the member chosen when it was
/// added; an account already in Dusk is refused.
///
/// plex.tv and every server are `PlexHomeStub`, scripted per test from
/// `TwoAccounts`. Each test has its own defaults domain and secret store; the
/// pool's keys in the standard domain and its stored server tokens are put
/// back afterwards.
@Suite("Plex accounts", .serialized)
@MainActor
struct PlexAccountsTests {
    @Test func twoPlexAccountsRestoreOnAColdLaunchWithTheirOwnTokens() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()

        #expect(service.signedInAccounts.map(\.account.id) == ["plex", world.b.id])
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == world.a.uuid)
        let b = try #require(service.signedInAccount(id: world.b.id))
        #expect(b.session.state == .ready)
        #expect(service.pool.connection(for: world.a.server)?.token == world.a.serverToken(world.a.server))
        #expect(service.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))
        #expect(service.pool.accountID(forServer: world.b.server) == world.b.id)
        #expect(service.owningAccount(forServer: world.b.server) === b)
        let bProvider = try #require(service.pool.provider(for: world.b.server) as? PlexServerProvider)
        #expect(bProvider.router === service.plexAccounts.account(id: world.b.id).router)

        // Each account read and wrote only its own keys.
        #expect(rig.secrets.string(key: "PlexAuthToken") == world.a.token)
        #expect(rig.secrets.string(key: "PlexAuthToken.\(world.b.id)") == world.b.token)
        #expect(rig.defaults.string(forKey: "PlexPrimaryProfileID") == world.a.uuid)
        #expect(rig.defaults.string(forKey: "PlexPrimaryProfileID.\(world.b.id)") == world.b.uuid)
        #expect(rig.defaults.data(forKey: "PlexAccountIdentity.plex") != nil)
        #expect(rig.defaults.data(forKey: "PlexAccountIdentity.\(world.b.id)") != nil)

        // The next cold launch, before any pass: last launch's sessions come
        // back each on its own account, token and router.
        let next = rig.makeService()
        #expect(next.signedInAccounts.map(\.account.id) == ["plex", world.b.id])
        #expect(next.pool.accountID(forServer: world.b.server) == world.b.id)
        #expect(next.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))
        #expect(next.pool.connection(for: world.shared)?.token == world.a.serverToken(world.shared))
        let restored = try #require(next.pool.provider(for: world.b.server) as? PlexServerProvider)
        #expect(restored.router === next.plexAccounts.account(id: world.b.id).router)
        #expect(next.signedInAccount(id: world.b.id)?.session.accountIdentity == world.b.uuid)
    }

    @Test func theFirstPlexAccountReadsAndWritesOnlyTheLegacyNames() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.bootstrapHomeSession()

        #expect(service.drivingAccount.account.id == "plex")
        let written = Set(rig.ownDefaults.keys)
        #expect(written.allSatisfy { !$0.contains(".plex-") })
        #expect(written.isSubset(of: [
            "PlexPrimaryProfileID", "PlexHomeMigrationCompleted", "PlexAutomaticallySignInHomeUser",
            "PlexActiveHomeUserData", "PlexAccountIdentity.plex", "DuskProfiles.v1", "DuskAccounts.v1",
        ]))
        #expect(rig.secrets.keys == ["PlexAuthToken"])
    }

    // MARK: Add

    @Test func aSecondPlexAccountIsAddedAndADuplicateIsRefused() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        let flow = service.plexSignInFlow
        let result = try await flow.result(token: world.b.token)
        #expect(result.identity == world.b.uuid)
        try await service.addAccount(result)

        let ids = service.signedInAccounts.map(\.account.id)
        #expect(ids.count == 2 && ids[0] == "plex" && ids[1].hasPrefix("plex-"))
        #expect(service.drivingAccount.account.id == "plex")
        #expect(service.activeProfileID == world.a.uuid)
        #expect(rig.secrets.string(key: "PlexAuthToken") == world.a.token)
        #expect(rig.secrets.string(key: "PlexAuthToken.\(ids[1])") == world.b.token)
        #expect(service.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))

        await #expect(throws: AccountRosterError.duplicate) {
            try await service.addAccount(try await flow.result(token: world.b.token))
        }
        await #expect(throws: AccountRosterError.duplicate) {
            try await service.addAccount(try await flow.result(token: world.a.token))
        }
        #expect(rig.storedRoster?.count == 2)
    }

    @Test func theSameAccountIsRefusedBeforeA19InstallWasOnline() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let service = rig.makeService()
        #expect(service.signedInAccounts.first?.session.accountIdentity == nil)

        await #expect(throws: AccountRosterError.duplicate) {
            try await service.addAccount(try await service.plexSignInFlow.result(token: world.a.token))
        }
        #expect(service.signedInAccounts.map(\.account.id) == ["plex"])
        #expect(service.signedInAccounts.first?.session.accountIdentity == world.a.uuid)
        #expect(rig.secrets.keys == ["PlexAuthToken"])
    }

    @Test func plexSecondBesideJellyfinConnectsAndSwitchUserStaysJellyfins() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken.\(world.b.id)": world.b.token])
        defer { rig.close() }
        rig.directory.seed("J")
        rig.storeRoster([("jellyfin-server-J", "server-J"), (world.b.id, world.b.uuid)])
        let service = rig.makeService()

        #expect(service.drivingAccount.account.id == "jellyfin-server-J")
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        #expect(service.sessionState == .ready)
        #expect(service.activeProfileID == "scope-J")
        #expect(service.profilesSectionTitle == "Users")
        #expect(service.signedInAccount(id: world.b.id)?.session.state == .ready)
        #expect(service.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))
    }

    @Test func plexAddedBesideJellyfinIsThePlexAccountAndRestoresSecond() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: [:])
        defer { rig.close() }
        let first = rig.makeService()
        try await first.addAccount(rig.jellyfinResult("J"))
        try await first.addAccount(try await first.plexSignInFlow.result(token: world.b.token))

        #expect(first.signedInAccounts.map(\.account.id) == ["jellyfin-server-J", "plex"])
        #expect(rig.secrets.string(key: "PlexAuthToken") == world.b.token)
        #expect(first.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))

        let service = rig.makeService()
        #expect(rig.storedRoster == ["jellyfin-server-J", "plex"])
        #expect(service.signedInAccounts.map(\.account.id) == ["jellyfin-server-J", "plex"])
        #expect(service.drivingAccount.account.id == "jellyfin-server-J")
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        #expect(service.activeProfileID == "scope-J")
        #expect(service.signedInAccount(id: "plex")?.session.state == .ready)
        #expect(service.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))
    }

    // MARK: A member chosen at add time

    @Test func anAddedAccountStaysOnItsMemberAcrossLaunches() async throws {
        let world = TwoAccounts(bHasHome: true)
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let first = rig.makeService()
        try await first.bootstrapHomeSession()

        let flow = first.plexSignInFlow
        let members = try await flow.homeUsers(token: world.b.token)
        let kid = try #require(members.first { $0.uuid == world.kidUUID })
        await #expect(throws: MediaServiceError.homePINIncorrect) {
            _ = try await flow.memberToken(for: kid, pin: "0000", token: world.b.token)
        }
        let kidToken = try await flow.memberToken(for: kid, pin: world.kidPIN, token: world.b.token)
        try await first.addAccount(try await flow.result(token: world.b.token, member: kid, memberToken: kidToken))
        let bID = try #require(first.signedInAccounts.last?.account.id)

        // Cold launch: B is not the driving account, so nobody picks for it.
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        let b = try #require(service.signedInAccount(id: bID))
        #expect(b.session.state == .ready)
        #expect(b.session.activeUser?.id == kid.stableProfileID)
        #expect(service.activeProfileID == world.a.uuid)
        #expect(!service.accountNeedsSignIn(b))
        #expect(rig.requests.contains { $0.path == "/api/v2/resources" && $0.token == world.kidToken })
    }

    // MARK: Watch history

    @Test func eachServersHistoryIsReadAsTheUserOfItsOwnAccount() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        let driverID = try await service.getCurrentUser().id
        #expect(driverID == 1)
        let ids = await service.historyUserIDs(
            forServers: [world.a.server, world.b.server, world.shared], driverUserID: driverID
        )
        #expect(ids == [world.a.server: 1, world.b.server: 2, world.shared: 1])
        #expect(rig.requests.contains { $0.path == "/user" && $0.token == world.b.token })
    }

    @Test func aPlexAccountBesideJellyfinReadsHistoryAsItsMember() async throws {
        let world = TwoAccounts(bHasHome: true)
        let rig = try PlexAccountsRig(world: world, secrets: [:])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.jellyfinResult("J"))
        let flow = service.plexSignInFlow
        let kid = try #require(try await flow.homeUsers(token: world.b.token).first { $0.uuid == world.kidUUID })
        let kidToken = try await flow.memberToken(for: kid, pin: world.kidPIN, token: world.b.token)
        try await service.addAccount(try await flow.result(token: world.b.token, member: kid, memberToken: kidToken))
        try await service.connectAllServers()
        #expect(service.drivingAccount.account.id == "jellyfin-server-J")

        // Jellyfin drives: no driver id, yet the Plex server is read as the
        // member that account is on, with that member's token.
        let ids = await service.historyUserIDs(forServers: [world.b.server, "server-J"], driverUserID: nil)
        #expect(ids == [world.b.server: 3])
        #expect(rig.requests.contains { $0.path == "/user" && $0.token == world.kidToken })
    }

    @Test func oneAccountUsesTheDriversIDWithoutARequest() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        let before = rig.requests.count

        let ids = await service.historyUserIDs(forServers: [world.a.server, world.shared], driverUserID: 1)
        #expect(ids == [world.a.server: 1, world.shared: 1])
        #expect(rig.requests.count == before)
    }

    // MARK: Cache

    @Test func theAccountListFollowsTheRosterAndInMemorySignIns() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: [:])
        defer { rig.close() }
        let service = rig.makeService()
        #expect(service.signedInAccounts.isEmpty)

        service.plexAccounts.legacy.state.primaryAccountToken = world.a.token
        #expect(service.signedInAccounts.map(\.account.id) == ["plex"])

        service.plexAccounts.legacy.state.primaryAccountToken = nil
        #expect(service.signedInAccounts.isEmpty)
        #expect(service.drivingAccount === service.signedOutAccount)
    }
}

/// SharedServerTests (plan §8.1): one server through two Plex accounts.
@Suite("Shared server", .serialized)
@MainActor
struct SharedServerTests {
    @Test func theEarlierAccountOwnsASharedServer() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        #expect(service.pool.connections.filter { $0.serverID == world.shared }.count == 1)
        #expect(service.pool.accountID(forServer: world.shared) == "plex")
        #expect(service.pool.connection(for: world.shared)?.token == world.a.serverToken(world.shared))
        #expect(service.serverPriority.entries.filter { $0.machineIdentifier == world.shared }.count == 1)
    }

    @Test func addingAnAccountLeavesASharedServerWithItsOwner() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        try await service.addAccount(try await service.plexSignInFlow.result(token: world.b.token))

        #expect(service.pool.accountID(forServer: world.shared) == "plex")
        #expect(service.pool.connection(for: world.shared)?.token == world.a.serverToken(world.shared))
    }

    @Test func removingTheOwnerHandsTheServerToTheOther() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        var leaving: [Set<String>] = []
        service.onAccountServersLeaving = { leaving.append($0) }
        #expect(service.downloadServerIDs(leavingWithAccount: "plex") == [world.a.server])

        await service.removeAccount("plex")

        #expect(leaving == [[world.a.server]])
        #expect(service.drivingAccount.account.id == world.b.id)
        #expect(service.activeProfileID == world.a.uuid)
        #expect(service.pool.server(for: world.a.server) == nil)
        #expect(service.pool.accountID(forServer: world.shared) == world.b.id)
        #expect(service.pool.connection(for: world.shared)?.token == world.b.serverToken(world.shared))
        #expect(ServerPool.storedToken(serverID: world.shared) == world.b.serverToken(world.shared))
        #expect(rig.secrets.string(key: "PlexAuthToken") == nil)
        #expect(rig.secrets.string(key: "PlexAuthToken.\(world.b.id)") == world.b.token)
        #expect(service.serverPriority.entries.map(\.machineIdentifier).contains(world.shared))
        #expect(!service.serverPriority.entries.map(\.machineIdentifier).contains(world.a.server))
    }

    @Test func aSharedServerSwitchedOffStaysOffAndInPlace() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        service.serverPriority.setEnabled(false, for: world.shared)
        let order = service.serverPriority.entries.map(\.machineIdentifier).filter { $0 != world.a.server }

        await service.removeAccount("plex")

        #expect(service.serverPriority.entries.map(\.machineIdentifier) == order)
        #expect(service.serverPriority.entries.first { $0.machineIdentifier == world.shared }?.isEnabled == false)
        #expect(service.pool.connection(for: world.shared) == nil)
        #expect(service.pool.connection(for: world.b.server)?.token == world.b.serverToken(world.b.server))
    }

    @Test func anOfflineHeirKeepsTheSharedServerUntilItsNextDiscovery() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()

        rig.plexTVOffline(for: world.b.token)
        await service.removeAccount("plex")

        #expect(service.pool.server(for: world.a.server) == nil)
        #expect(service.pool.accountID(forServer: world.shared) == world.b.id)
        #expect(ServerPool.storedToken(serverID: world.shared) == world.a.serverToken(world.shared))
        #expect(service.serverPriority.entries.map(\.machineIdentifier).contains(world.shared))
        #expect(!service.serverPriority.entries.map(\.machineIdentifier).contains(world.a.server))
        #expect(ServerPool.pendingHandovers == [world.shared: world.b.id])

        rig.online()
        try await service.connectAllServers()
        #expect(service.pool.connection(for: world.shared)?.token == world.b.serverToken(world.shared))
        #expect(ServerPool.pendingHandovers.isEmpty)
    }

    @Test func anHeirNeverAskedThisLaunchSettlesOnItsNextDiscovery() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let first = rig.makeService()
        try await first.bootstrapHomeSession()
        try await first.connectAllServers()

        // The next launch, with plex.tv unreachable for B the whole time.
        rig.plexTVOffline(for: world.b.token)
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        var leaving: [Set<String>] = []
        service.onAccountServersLeaving = { leaving.append($0) }
        await service.removeAccount("plex")

        #expect(leaving.isEmpty)
        #expect(service.pool.accountID(forServer: world.shared) == world.b.id)
        #expect(service.pool.accountID(forServer: world.a.server) == world.b.id)
        #expect(Set(ServerPool.pendingHandovers.keys) == [world.shared, world.a.server])

        rig.online()
        try await service.connectAllServers()
        #expect(leaving == [[world.a.server]])
        #expect(service.pool.server(for: world.a.server) == nil)
        #expect(ServerPool.storedToken(serverID: world.a.server) == nil)
        #expect(!service.serverPriority.entries.map(\.machineIdentifier).contains(world.a.server))
        #expect(service.pool.connection(for: world.shared)?.token == world.b.serverToken(world.shared))
        #expect(ServerPool.pendingHandovers.isEmpty)
    }

    // MARK: Server Priority

    @Test func serverPriorityKeepsItsOrderAcrossLaunchesAndAppendsNewAccounts() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: ["PlexAuthToken": world.a.token])
        defer { rig.close() }
        let first = rig.makeService()
        try await first.bootstrapHomeSession()
        try await first.connectAllServers()
        try await first.addAccount(rig.jellyfinResult("J"))
        let plexServers = first.serverPriority.entries.map(\.machineIdentifier)
        #expect(Set(plexServers.prefix(2)) == [world.a.server, world.shared])
        #expect(plexServers.last == "server-J")

        // The user puts the other account's server first.
        let chosen = ["server-J"] + plexServers.dropLast()
        first.serverPriority.reorder(visible: chosen)

        for _ in 0..<4 {
            let service = rig.makeService()
            try await service.bootstrapHomeSession()
            #expect(service.serverPriority.entries.map(\.machineIdentifier) == chosen)
            try await service.connectAllServers()
            #expect(service.serverPriority.entries.map(\.machineIdentifier) == chosen)
            #expect(service.pool.priorityOrderedIdentifiers == chosen)
            #expect(service.pool.connections.map(\.serverID) == chosen.filter { $0 != "server-J" })
        }

        // A newly added account's server lands at the end.
        let service = rig.makeService()
        try await service.bootstrapHomeSession()
        try await service.connectAllServers()
        try await service.addAccount(rig.jellyfinResult("K"))
        #expect(service.serverPriority.entries.map(\.machineIdentifier) == chosen + ["server-K"])
        #expect(service.pool.priorityOrderedIdentifiers == chosen + ["server-K"])
        let next = rig.makeService()
        try await next.bootstrapHomeSession()
        try await next.connectAllServers()
        #expect(next.pool.priorityOrderedIdentifiers == chosen + ["server-K"])
    }

    @Test func anAccountAddedBeforeTheFirstPassStillLandsLast() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: [:])
        defer { rig.close() }
        let service = rig.makeService()
        // A fresh sign-in, and the next account added before any connect pass.
        try await service.addAccount(try await service.plexSignInFlow.result(token: world.a.token))
        try await service.addAccount(rig.jellyfinResult("J"))
        try await service.connectAllServers()

        let order = service.serverPriority.entries.map(\.machineIdentifier)
        #expect(Set(order.prefix(2)) == [world.a.server, world.shared])
        #expect(order.last == "server-J")
        #expect(service.pool.priorityOrderedIdentifiers == order)
    }

    @Test func aPlexAccountAddedBeforeTheFirstPassLandsAfterJellyfin() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world, secrets: [:])
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.jellyfinResult("J"))
        try await service.addAccount(try await service.plexSignInFlow.result(token: world.a.token))
        try await service.connectAllServers()

        let order = service.serverPriority.entries.map(\.machineIdentifier)
        #expect(order.first == "server-J")
        #expect(Set(order.dropFirst()) == [world.a.server, world.shared])
    }

    @Test func aServerThePoolDoesNotKnowIsBuiltOnItsSnapshotsAccount() async throws {
        let world = TwoAccounts()
        let rig = try PlexAccountsRig(world: world)
        defer { rig.close() }
        rig.storeRoster([("plex", world.a.uuid), (world.b.id, world.b.uuid)])
        let first = rig.makeService()
        try await first.bootstrapHomeSession()
        try await first.connectAllServers()

        let service = rig.makeService()
        _ = service.signedInAccounts
        let factory = try #require(service.providers.factories.compactMap { $0 as? PlexProviderFactory }.first)
        let provider = try #require(factory.makeServerProvider(ServerSessionSeed(
            serverID: world.b.server, name: "", version: nil, owned: false, sourceTitle: nil
        )) as? PlexServerProvider)
        #expect(provider.router === service.plexAccounts.account(id: world.b.id).router)
    }
}

// MARK: - Rig

/// Two plex.tv accounts, each with its own server, both with one shared
/// server; every server-scoped token names its server and account.
struct TwoAccounts: Sendable {
    struct Account: Sendable {
        let id: String
        let uuid: String
        let token: String
        let servers: [String]

        func serverToken(_ server: String) -> String { "\(server)|\(token)" }
        var server: String { servers[0] }
    }

    let a: Account
    let b: Account
    let shared: String
    let bHasHome: Bool
    let kidUUID = "kid-uuid-b"
    let kidToken = "kid-token-b"
    let kidPIN = "4321"

    init(bHasHome: Bool = false) {
        let tag = UUID().uuidString.prefix(8).lowercased()
        shared = "shared-\(tag)"
        a = Account(id: "plex", uuid: "uuid-a-\(tag)", token: "token-a-\(tag)", servers: ["srv-a-\(tag)", shared])
        b = Account(id: "plex-0000000b", uuid: "uuid-b-\(tag)", token: "token-b-\(tag)", servers: ["srv-b-\(tag)", shared])
        self.bHasHome = bHasHome
    }

    var allServers: [String] { Array(Set(a.servers + b.servers)) }

    /// plex.tv and the servers.
    func handler(_ request: PlexHomeStub.Request) -> PlexHomeStub.Reply {
        let accounts = [a, b]
        let account = accounts.first { $0.token == request.token }
        switch (request.method, request.path) {
        case ("GET", "/api/v2/user"), ("GET", "/user"):
            if let account { return .json(#"{"id":\#(account.id == a.id ? 1 : 2),"uuid":"\#(account.uuid)","title":"User \#(account.uuid)"}"#) }
            if request.token == kidToken { return .json(#"{"id":3,"uuid":"\#(kidUUID)","title":"Kid"}"#) }
            return .status(401)
        case ("GET", "/api/v2/home/users"):
            guard let account else { return .status(401) }
            guard account.id == b.id, bHasHome else { return .json("[]") }
            return .json("""
                [{"id":2,"uuid":"\(b.uuid)","title":"Owner B","admin":true,"protected":false,"restricted":false},
                 {"id":3,"uuid":"\(kidUUID)","title":"Kid","admin":false,"protected":true,"restricted":true}]
                """)
        case ("POST", "/api/home/users/3/switch"):
            guard request.token == b.token else { return .status(401) }
            guard request.query["pin"] == kidPIN else { return .status(403) }
            return .json(#"{"authToken":"\#(kidToken)"}"#)
        case ("GET", "/api/v2/resources"):
            let lister = account ?? (request.token == kidToken ? b : nil)
            guard let lister else { return .status(401) }
            let viaKid = request.token == kidToken
            return .json("[" + lister.servers.map { server in
                let token = viaKid ? "\(server)|\(kidToken)" : lister.serverToken(server)
                return """
                    {"name":"\(server)","clientIdentifier":"\(server)","product":"Plex Media Server",
                     "provides":"server","owned":true,"presence":true,"accessToken":"\(token)",
                     "connections":[{"protocol":"https","address":"10.0.0.1","port":32400,
                       "uri":"https://\(server).test:32400","local":true,"relay":false}]}
                    """
            }.joined(separator: ",") + "]")
        case ("GET", "/identity"):
            guard let server = request.token?.split(separator: "|").first.map(String.init) else { return .status(401) }
            return .json(#"{"MediaContainer":{"machineIdentifier":"\#(server)"}}"#)
        case ("GET", "/library/sections"):
            return request.token?.contains("|") == true ? .json(#"{"MediaContainer":{"Directory":[]}}"#) : .status(401)
        default:
            return .status(404)
        }
    }
}

@MainActor
final class PlexAccountsRig {
    let world: TwoAccounts
    let defaults: UserDefaults
    let secrets: InMemorySecretStore
    let directory = RosterTestDirectory()
    private let suite: String
    private var services: [MediaService] = []
    private let standardKeys = [
        ServerPool.defaultsSnapshotsKey, ServerPriorityStore.defaultsKey, ServerPool.defaultsHandoverKey,
    ]
    private let standardBefore: [String: Any]

    init(world: TwoAccounts, secrets: [String: String]? = nil) throws {
        self.world = world
        suite = "PlexAccountsTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        let initial = secrets ?? [
            "PlexAuthToken": world.a.token,
            "PlexAuthToken.\(world.b.id)": world.b.token,
        ]
        self.secrets = InMemorySecretStore(initial.mapValues { Data($0.utf8) })
        var before: [String: Any] = [:]
        for key in standardKeys {
            before[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        standardBefore = before
        let world = world
        PlexHomeStub.script { world.handler($0) }
    }

    /// A service on the rig's storage, as a cold launch builds it.
    func makeService() -> MediaService {
        let service = MediaService(
            urlProtocolClasses: [PlexHomeStub.self],
            additionalProviderFactories: [RosterTestFactory(directory: directory)],
            accountStorage: AccountStorage(secrets: secrets, defaults: defaults)
        )
        services.append(service)
        return service
    }

    func storeRoster(_ entries: [(id: String, identity: String)]) {
        AccountRosterStore(defaults: defaults).save(entries.map {
            AccountRosterEntry(id: $0.id, kind: $0.id.hasPrefix("plex") ? .plex : .jellyfin, identity: $0.identity)
        })
    }

    /// A one-server test account (`RosterTestFactory`, registered for
    /// Jellyfin), as its sign-in hands it over.
    func jellyfinResult(_ name: String) -> SignInResult {
        SignInResult(
            kind: .jellyfin, identity: "server-\(name)", userName: "User \(name)",
            serverName: "Server \(name)", credential: "token-\(name)",
            payload: RosterTestPayload(name: name, scope: "scope-\(name)")
        )
    }

    var storedRoster: [String]? {
        AccountRosterStore(defaults: defaults).storedEntries?.map(\.id)
    }

    var ownDefaults: [String: Any] {
        defaults.persistentDomain(forName: suite) ?? [:]
    }

    var requests: [PlexHomeStub.Request] { PlexHomeStub.requests() }

    /// plex.tv unreachable for requests with `token`; servers still answer.
    func plexTVOffline(for token: String) {
        let world = world
        PlexHomeStub.script { request in
            request.token == token && request.path.hasPrefix("/api/") ? .offline : world.handler(request)
        }
    }

    func online() {
        let world = world
        PlexHomeStub.script { world.handler($0) }
    }

    func close() {
        for service in services {
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
        }
        for server in world.allServers {
            ServerPool.forget(serverID: server)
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
