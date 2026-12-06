import Foundation
import Testing
@testable import Dusk

/// EA-08 (docs/accounts/equal-accounts-plan.md D3, invariant 4): removing an
/// account deletes the downloads from its servers, in every profile, and
/// nothing else; a plain sign-out deletes none. Runs on the roster rig of
/// `AccountRosterTests` (one-server test accounts, no network).
@Suite("Account downloads", .serialized)
@MainActor
struct AccountDownloadsTests {
    // MARK: Which servers leave

    @Test func removingAnotherAccountHandsOnlyItsServersToDownloads() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        var leaving: [Set<String>] = []
        service.onAccountServersLeaving = { leaving.append($0) }

        #expect(service.downloadServerIDs(leavingWithAccount: rig.id("B")) == [rig.serverID("B")])
        await service.removeAccount(rig.id("B"))

        #expect(leaving == [[rig.serverID("B")]])
        #expect(service.activeProfileID == "scope-A")
    }

    @Test func removingTheDrivingAccountKeepsTheScopeAndTheOthersServers() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        var leaving: [Set<String>] = []
        service.onAccountServersLeaving = { leaving.append($0) }

        await service.removeAccount(rig.id("A"))

        #expect(leaving == [[rig.serverID("A")]])
        // B's downloads were filed under the scope A opened; it stays active.
        #expect(service.activeProfileID == "scope-A")
    }

    @Test func signingOutDeletesNothingOnItsOwn() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        var leaving: [Set<String>] = []
        service.onAccountServersLeaving = { leaving.append($0) }

        // The recovery screen's Sign In, the picker's Sign Out, the Mac menu.
        service.signOut()
        #expect(leaving.isEmpty)

        // The last account: removing it is signing out.
        try await service.addAccount(rig.result("A"))
        await service.removeAccount(rig.id("A"))
        #expect(leaving.isEmpty)
    }

    @Test func anAccountThatIsNotSignedInLeavesNoServers() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))

        #expect(service.downloadServerIDs(leavingWithAccount: "jellyfin-unknown").isEmpty)
    }

    // MARK: Offline launch

    @Test func aMixedRosterWithNoServerReachableOpensTheScopeOfEveryAccount() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        rig.directory.seed("A").testSession.discoveryError = MediaServiceError.networkError("Offline")
        rig.directory.seed("B").testSession.discoveryError = MediaServiceError.networkError("Offline")
        rig.storeRoster(["A", "B"])
        let service = rig.makeService()

        try? await service.connectAllServers(trigger: "Test")

        // The driving account's session decides; its scope holds the
        // downloads from both accounts' servers, which stay known.
        #expect(service.isSessionReady)
        #expect(service.activeProfileID == "scope-A")
        #expect(service.pool.connections.isEmpty)
        #expect(service.pool.server(for: rig.serverID("B"))?.accountID == rig.id("B"))
    }

    // MARK: What the dialog names

    @Test func theFootprintCountsDownloadsOfEveryProfileOnTheLeavingServers() {
        let records = [
            record("1", scope: "scope-A", server: "server-B", bytes: 100, status: .completed),
            record("2", scope: "scope-X", server: "server-B", bytes: 50, status: .downloading),
            record("3", scope: "scope-A", server: "server-A", bytes: 7, status: .completed),
            record("4", scope: "scope-A", server: "server-B", type: .season),
        ]

        #expect(AccountDownloads.footprint(of: records, servers: ["server-B"])
            == AccountDownloads.Footprint(count: 2, bytes: 150))
        #expect(AccountDownloads.footprint(of: records, servers: nil)
            == AccountDownloads.Footprint(count: 3, bytes: 157))
        #expect(AccountDownloads.footprint(of: records, servers: ["server-C"]) == AccountDownloads.Footprint())
        #expect(AccountDownloads.isLeaving("server-B", servers: ["server-B"]))
        #expect(!AccountDownloads.isLeaving("server-A", servers: ["server-B"]))
        #expect(AccountDownloads.isLeaving("server-A", servers: nil))
    }

    private func record(
        _ key: String,
        scope: String,
        server: String,
        type: MediaKind = .episode,
        bytes: Int64 = 0,
        status: DownloadStatus = .queued
    ) -> DownloadedMediaRecord {
        DownloadedMediaRecord(
            accountProfileID: scope,
            serverID: server,
            serverName: nil,
            itemID: key,
            type: type,
            title: key,
            subtitle: nil,
            parentID: nil,
            parentTitle: nil,
            grandparentID: nil,
            grandparentTitle: nil,
            thumbPath: nil,
            artPath: nil,
            mediaID: nil,
            partID: nil,
            relativeVideoPath: nil,
            resumeDataPath: nil,
            downloadTaskIdentifier: nil,
            status: status,
            progress: 0,
            downloadedBytes: bytes,
            totalBytes: nil,
            errorMessage: nil,
            addedAt: .now,
            updatedAt: .now
        )
    }
}
