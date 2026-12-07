import Foundation
import Testing
@testable import Dusk

/// What the sign-out dialogs say (docs/accounts/equal-accounts-plan.md §5,
/// D3): an account's page, Server Priority's Remove and Sign Out of
/// Everything name the downloads that go with them. Seeds a three-account
/// roster (`AccountRosterTests.Rig`) and a download store with records on
/// the accounts' servers.
@Suite("Sign-out dialog copy", .serialized)
@MainActor
struct SignOutDialogCopyTests {
    @Test func theDialogsNameTheDownloadsThatGo() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        for name in ["A", "B", "C"] {
            try await service.addAccount(rig.result(name))
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SignOutDialogCopyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadFileStore(rootDirectory: root)
        try store.saveSnapshot(DownloadStoreSnapshot(records: [
            record("a1", server: rig.serverID("A")),
            record("b1", server: rig.serverID("B"), bytes: 1_500_000_000),
            // Another profile's download on the same server goes as well.
            record("b2", server: rig.serverID("B"), bytes: 2_700_000_000, scope: "scope-other"),
            // A season is a placeholder, not a download of its own.
            record("b-season", server: rig.serverID("B"), type: .season),
        ]))
        let downloads = DownloadManager(media: service, preferences: UserPreferences(), fileStore: store)
        let rows = Dictionary(uniqueKeysWithValues: service.accountRows.map { ($0.id, $0) })
        let rowA = try #require(rows[rig.id("A")])
        let rowB = try #require(rows[rig.id("B")])
        let rowC = try #require(rows[rig.id("C")])
        let size = ByteCountFormatter.string(fromByteCount: 4_200_000_000, countStyle: .file)

        // An account's page: Sign Out.
        #expect(SettingsAccounts.signOutMessage(rowB, downloads: downloads)
            == "Its 2 downloads (\(size)) will be deleted from this device.")
        #expect(SettingsAccounts.signOutMessage(rowA, downloads: downloads)
            == "Its 1 download will be deleted from this device.")
        #expect(SettingsAccounts.signOutMessage(rowC, downloads: downloads) == nil)

        // Server Priority: Remove (the row is its own account).
        #expect(SettingsAccounts.removeServerMessage(serverID: rig.serverID("B"), media: service, downloads: downloads)
            == "Its 2 downloads (\(size)) will be deleted from this device.")
        #expect(SettingsAccounts.removeServerMessage(serverID: rig.serverID("C"), media: service, downloads: downloads)
            == nil)

        // Sign Out of Everything.
        #expect(SettingsAccounts.signOutEverythingMessage(downloads: downloads)
            == "Your 3 downloads (\(size)) will be deleted from this device.")
    }

    @Test func noDownloadsNoMessage() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))
        try await service.addAccount(rig.result("B"))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SignOutDialogCopyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = DownloadManager(
            media: service, preferences: UserPreferences(), fileStore: DownloadFileStore(rootDirectory: root)
        )

        let last = try #require(service.accountRows.last)
        #expect(SettingsAccounts.signOutMessage(last, downloads: downloads) == nil)
        #expect(SettingsAccounts.signOutEverythingMessage(downloads: downloads) == nil)
    }

    // MARK: Rows that read the same

    /// The test accounts report no user, so every row reads "Jellyfin": the
    /// server name tells them apart, in the row and in its dialog.
    @Test func rowsThatReadTheSameNameTheirServer() async throws {
        let rig = try AccountRosterTests.Rig()
        defer { rig.close() }
        let service = rig.makeService()
        try await service.addAccount(rig.result("A"))

        let single = try #require(service.accountRows.first)
        #expect(!single.namesServer)
        #expect(SettingsAccounts.detail(single) == "Jellyfin")
        #expect(SettingsAccounts.signOutTitle(single) == "Sign out of Jellyfin?")

        try await service.addAccount(rig.result("B"))
        let rows = service.accountRows
        #expect(rows.map(\.namesServer) == [true, true])
        #expect(rows.map { SettingsAccounts.detail($0) }
            == ["Jellyfin · Server \(rig.serverID("A"))", "Jellyfin · Server \(rig.serverID("B"))"])
        #expect(SettingsAccounts.signOutTitle(rows[1]) == "Sign out of Jellyfin on Server \(rig.serverID("B"))?")
    }

    @Test func distinctRowsKeepTheProductOnly() {
        let plex = AccountRow(id: "plex", userName: "Anna", productName: "Plex", serverName: nil,
                              isDriving: true, needsSignIn: false, managesOnlineAccount: true)
        let jellyfin = AccountRow(id: "jellyfin-1", userName: "Anna", productName: "Jellyfin",
                                  serverName: "3f2a9c1b7d4e", isDriving: false, needsSignIn: true,
                                  managesOnlineAccount: false)

        #expect(SettingsAccounts.detail(plex) == "Plex")
        #expect(SettingsAccounts.detail(jellyfin) == "Jellyfin · Not Signed In")
        #expect(SettingsAccounts.signOutTitle(jellyfin) == "Sign out of Anna?")
    }

    private func record(
        _ key: String,
        server: String,
        type: MediaKind = .episode,
        bytes: Int64 = 0,
        scope: String = "scope-A"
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
            // Paused: nothing resumes it, and only a completed record needs
            // its file on disk.
            status: .paused,
            progress: 0,
            downloadedBytes: bytes,
            totalBytes: nil,
            errorMessage: nil,
            addedAt: .now,
            updatedAt: .now
        )
    }
}
