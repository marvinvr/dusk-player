import Foundation

/// The confirmation copy for signing out (docs/accounts/equal-accounts-plan.md
/// §5, D3): one account, every account, or a Server Priority row that is its
/// own account. Removing an account deletes the downloads from its servers, so
/// a dialog that leads there says so whenever there are any.
@MainActor
enum SettingsAccounts {
    /// "Sign out of ‹account›?"
    static func signOutTitle(_ row: AccountRow) -> String {
        "Sign out of \(row.title)?"
    }

    static let signOutEverythingTitle = "Sign out of everything?"

    /// One account of several: its servers leave, plus its downloads.
    static func signOutMessage(_ row: AccountRow, media: MediaService, downloads: DownloadManager) -> String {
        let summary = summary(of: downloads.storedRecords, onServers: serverIDs(of: row.id, media: media))
        return ["Its servers leave Dusk.", summary.map { "Its \($0) will be deleted from this device." }]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    static func signOutEverythingMessage(downloads: DownloadManager) -> String {
        let summary = summary(of: downloads.storedRecords, onServers: nil)
        return ["Dusk forgets every account and returns to sign-in.", summary.map { "All \($0) will be deleted from this device." }]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    /// The only account (the dialog that is otherwise today's, with no
    /// message): nil unless there are downloads to delete.
    static func soleAccountMessage(downloads: DownloadManager) -> String? {
        summary(of: downloads.storedRecords, onServers: nil).map { "Your \($0) will be deleted from this device." }
    }

    /// The driving account leaves (the profile picker's and the recovery
    /// screen's Sign Out): nil unless it has downloads.
    static func drivingAccountMessage(media: MediaService, downloads: DownloadManager) -> String? {
        let rows = media.accountRows
        guard rows.count > 1 else { return soleAccountMessage(downloads: downloads) }
        guard let driving = rows.first(where: \.isDriving) else { return nil }
        return summary(of: downloads.storedRecords, onServers: serverIDs(of: driving.id, media: media))
            .map { "Its \($0) will be deleted from this device." }
    }

    /// Server Priority's Remove (D4): the row is its own account.
    static func removeServerMessage(serverID: String, downloads: DownloadManager) -> String? {
        summary(of: downloads.storedRecords, onServers: [serverID])
            .map { "Its \($0) will be deleted from this device." }
    }

    /// Signs out of the driving account; with one account that is signing
    /// out of everything.
    static func signOutOfDrivingAccount(_ media: MediaService) {
        let rows = media.accountRows
        guard rows.count > 1, let driving = rows.first(where: \.isDriving) else {
            media.signOut()
            return
        }
        Task { await media.removeAccount(driving.id) }
    }

    // MARK: - Downloads

    /// The servers whose downloads go with the account.
    private static func serverIDs(of accountID: String, media: MediaService) -> Set<String> {
        guard let account = media.signedInAccount(id: accountID) else { return [] }
        return media.serverIDs(of: account)
    }

    /// "3 downloads (4.2 GB)", "1 download"; nil when there are none. Every
    /// profile's downloads count: they go with the account's servers.
    /// `servers` nil: every download.
    static func summary(of records: [DownloadedMediaRecord], onServers servers: Set<String>?) -> String? {
        let matching = records.filter { servers?.contains($0.serverID) ?? true }
        guard !matching.isEmpty else { return nil }
        let count = matching.count == 1 ? "1 download" : "\(matching.count) downloads"
        let bytes = matching.reduce(Int64(0)) { $0 + max($1.downloadedBytes, 0) }
        guard bytes > 0 else { return count }
        return "\(count) (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
    }
}
