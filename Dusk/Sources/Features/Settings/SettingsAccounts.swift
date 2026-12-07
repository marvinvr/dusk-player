import Foundation

/// The confirmation copy and actions for signing out
/// (docs/accounts/equal-accounts-plan.md §5, D3). Removing one of several
/// accounts deletes the downloads from its servers, and Sign Out of
/// Everything deletes every download (`DownloadManager`'s footprints), so a
/// dialog that leads there says so whenever there are any. The one-account
/// Sign Out keeps today's dialog and deletes nothing.
@MainActor
enum SettingsAccounts {
    /// "Sign out of ‹account›?", "Sign out of ‹account› on ‹server›?" when
    /// another row reads the same.
    static func signOutTitle(_ row: AccountRow) -> String {
        guard row.namesServer, let serverName = row.serverName?.nilIfEmpty else {
            return "Sign out of \(row.title)?"
        }
        return "Sign out of \(row.title) on \(serverName)?"
    }

    static let signOutEverythingTitle = "Sign out of everything?"

    /// One account of several: the downloads from its servers that go with
    /// it; nil when there are none.
    static func signOutMessage(_ row: AccountRow, downloads: DownloadManager) -> String? {
        deletion(downloads.downloadFootprint(ofAccount: row.id), lead: "Its")
    }

    static func signOutEverythingMessage(downloads: DownloadManager) -> String? {
        deletion(downloads.downloadFootprintOfEveryAccount, lead: "Your")
    }

    /// An account row's subtitle: the product, and whether it needs a
    /// sign-in. The server name only when another row reads the same: a
    /// Jellyfin server in Docker reports its container id as its name.
    static func detail(_ row: AccountRow) -> String {
        let product = row.namesServer ? row.detail : row.productName
        return row.needsSignIn ? "\(product) · Not Signed In" : product
    }

    /// Sign Out of Everything, confirmed: every download goes first, then
    /// every account (EA-08's order).
    static func signOutOfEverything(_ media: MediaService, downloads: DownloadManager) {
        downloads.deleteDownloadsOfEveryAccount()
        media.signOutOfEverything()
    }

    /// The driving account leaving from the profile picker or the recovery
    /// screen while other accounts stay: its downloads go with it. nil with
    /// one account (a plain sign-out keeps them) or nothing to delete.
    static func drivingAccountMessage(media: MediaService, downloads: DownloadManager) -> String? {
        let rows = media.accountRows
        guard rows.count > 1, let driving = rows.first(where: \.isDriving) else { return nil }
        return deletion(downloads.downloadFootprint(ofAccount: driving.id), lead: "Its")
    }

    /// Server Priority's Remove (D4): the row is its own account.
    static func removeServerMessage(serverID: String, media: MediaService, downloads: DownloadManager) -> String? {
        let account = media.owningAccount(forServer: serverID)
        return deletion(downloads.downloadFootprint(ofAccount: account.account.id), lead: "Its")
    }

    /// Signs out of the driving account; with one account that is today's
    /// sign-out, which keeps the downloads.
    static func signOutOfDrivingAccount(_ media: MediaService) {
        let rows = media.accountRows
        guard rows.count > 1, let driving = rows.first(where: \.isDriving) else {
            media.signOut()
            return
        }
        Task { await media.removeAccount(driving.id) }
    }

    // MARK: - Copy

    /// "Its 3 downloads (4.2 GB) will be deleted from this device."; nil when
    /// nothing would be.
    private static func deletion(_ footprint: AccountDownloads.Footprint, lead: String) -> String? {
        guard footprint.count > 0 else { return nil }
        var downloads = footprint.count == 1 ? "1 download" : "\(footprint.count) downloads"
        if footprint.bytes > 0 {
            downloads += " (\(ByteCountFormatter.string(fromByteCount: footprint.bytes, countStyle: .file)))"
        }
        return "\(lead) \(downloads) will be deleted from this device."
    }

}
