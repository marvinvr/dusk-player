import Foundation

/// One Jellyfin user signed in on this device (docs/jellyfin/04-architecture.md
/// §7.1): who, on which server, reached where, and the `DeviceId` its token is
/// bound to. The token itself is in the Keychain (`JellyfinAccountStore`).
///
/// One `DeviceId` holds one token: signing in again with the same id revokes
/// the previous token (03 §10.2). Every record gets its own random id when its
/// sign-in starts, so two users on one device never log each other out.
struct JellyfinAccountRecord: Codable, Sendable, Hashable, Identifiable {
    /// `jellyfin-<serverID>-<userID>`: the account id and the storage scope
    /// (`activeProfileID`) while this user is active (04 §7.3).
    var id: String { Self.accountID(serverID: serverID, userID: userID) }

    /// Normalised (32 lower-case hex characters).
    let serverID: String
    var serverName: String
    var serverVersion: String?
    /// Normalised (32 lower-case hex characters).
    let userID: String
    var userName: String
    /// The address the user typed, as it answered at sign-in.
    var baseURL: URL
    /// The server's own LAN address from `/System/Info/Public`, raced against
    /// `baseURL` by the pool.
    var localAddress: URL?
    let deviceID: String
    var policy: JellyfinPolicySnapshot
    var hasPrimaryImage: Bool

    static func accountID(serverID: String, userID: String) -> String {
        "jellyfin-\(JellyfinID.normalized(serverID))-\(JellyfinID.normalized(userID))"
    }
}

/// The parts of a user's `Policy` Dusk acts on, kept with the record so the
/// last-known permissions hold offline. Refreshed from `/Users/Me` after
/// every launch (`JellyfinAccountProvider.refresh()`).
struct JellyfinPolicySnapshot: Codable, Sendable, Hashable {
    var isAdministrator: Bool
    var enableMediaPlayback: Bool
    var enableContentDownloading: Bool
    var enableSubtitleManagement: Bool
    var enableCollectionManagement: Bool
    var enableLiveTvAccess: Bool
    var enableUserPreferenceAccess: Bool

    /// What a missing policy means: the server defaults for a new user.
    static let serverDefaults = JellyfinPolicySnapshot(
        isAdministrator: false,
        enableMediaPlayback: true,
        enableContentDownloading: true,
        enableSubtitleManagement: false,
        enableCollectionManagement: false,
        enableLiveTvAccess: true,
        enableUserPreferenceAccess: true
    )

    init(
        isAdministrator: Bool,
        enableMediaPlayback: Bool,
        enableContentDownloading: Bool,
        enableSubtitleManagement: Bool,
        enableCollectionManagement: Bool,
        enableLiveTvAccess: Bool,
        enableUserPreferenceAccess: Bool
    ) {
        self.isAdministrator = isAdministrator
        self.enableMediaPlayback = enableMediaPlayback
        self.enableContentDownloading = enableContentDownloading
        self.enableSubtitleManagement = enableSubtitleManagement
        self.enableCollectionManagement = enableCollectionManagement
        self.enableLiveTvAccess = enableLiveTvAccess
        self.enableUserPreferenceAccess = enableUserPreferenceAccess
    }

    init(_ policy: JellyfinUserPolicyDTO?) {
        let defaults = Self.serverDefaults
        self.init(
            isAdministrator: policy?.isAdministrator ?? defaults.isAdministrator,
            enableMediaPlayback: policy?.enableMediaPlayback ?? defaults.enableMediaPlayback,
            enableContentDownloading: policy?.enableContentDownloading ?? defaults.enableContentDownloading,
            enableSubtitleManagement: policy?.enableSubtitleManagement ?? defaults.enableSubtitleManagement,
            enableCollectionManagement: policy?.enableCollectionManagement ?? defaults.enableCollectionManagement,
            enableLiveTvAccess: policy?.enableLiveTvAccess ?? defaults.enableLiveTvAccess,
            enableUserPreferenceAccess: policy?.enableUserPreferenceAccess ?? defaults.enableUserPreferenceAccess
        )
    }

    /// The neutral form (04 §3). Hiding Home rows edits the user's own
    /// `LatestItemsExcludes` (needs `EnableUserPreferenceAccess`); installing subtitles
    /// needs `EnableSubtitleManagement`; playlists are the user's own. A
    /// Jellyfin account is a user on one server, so there is no owner label.
    var permissions: ServerPermissions {
        ServerPermissions(
            canManageHomeRows: enableUserPreferenceAccess,
            canInstallSubtitles: enableSubtitleManagement || isAdministrator,
            canDownload: enableContentDownloading,
            canPlay: enableMediaPlayback,
            canEditPlaylists: true,
            ownerLabel: nil
        )
    }
}

/// One Jellyfin account as `JellyfinAccounts.v2` stores it
/// (docs/accounts/equal-accounts-plan.md §4.2): one server and the users
/// saved for it on this device. The account id is `jellyfin-<serverID>`.
///
/// Persisted: the field names never change.
struct JellyfinStoredServer: Codable, Sendable, Hashable {
    /// Normalised (32 lower-case hex characters).
    let serverID: String
    /// Every saved user of the server, in the order they were added.
    var users: [JellyfinAccountRecord]
    /// The user the account signs in as: its user id, normalised, as in
    /// `JellyfinAccountRecord.userID`.
    var activeUserID: String?
}

/// Where Jellyfin accounts live on this device (docs/accounts/
/// equal-accounts-plan.md §4.2). New keys only: nothing a Plex install has
/// stored is read or written here.
///
/// - Defaults `JellyfinAccounts.v2`: `[JellyfinStoredServer]` as JSON, one
///   entry per account. Unreadable data reads as none; one unreadable entry
///   is skipped.
/// - Keychain `JellyfinAccessToken.v2.<recordID>`: each saved user's token.
///
/// The keys of 2.0 builds before equal accounts (`JellyfinAccounts`,
/// `JellyfinActiveAccountID`, `JellyfinLinkedAccounts`, Keychain
/// `JellyfinAccessToken.<id>` and `JellyfinLinkedAccessToken.<id>`) are
/// dropped at first launch (`dropLegacyKeys`): those installs start signed
/// out of Jellyfin. The v2 tokens have their own prefix, so a 2.0 build run
/// again on the device can never overwrite one.
enum JellyfinAccountStore {
    static let defaultsKey = "JellyfinAccounts.v2"
    static let keychainTokenPrefix = "JellyfinAccessToken.v2"

    static func tokenKey(recordID: String) -> String {
        "\(keychainTokenPrefix).\(recordID)"
    }

    // MARK: Accounts

    static func loadServers(defaults: UserDefaults) -> [JellyfinStoredServer] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(LossyArray<JellyfinStoredServer>.self, from: data) else {
            return []
        }
        var seen = Set<String>()
        return decoded.elements.filter { seen.insert($0.serverID).inserted }
    }

    static func server(_ serverID: String, defaults: UserDefaults) -> JellyfinStoredServer? {
        let id = JellyfinID.normalized(serverID)
        return loadServers(defaults: defaults).first { $0.serverID == id }
    }

    /// Replaces one account's entry, or appends it, leaving the others as
    /// read now: each account writes only its own entry.
    static func save(_ server: JellyfinStoredServer, defaults: UserDefaults) {
        var servers = loadServers(defaults: defaults)
        if let index = servers.firstIndex(where: { $0.serverID == server.serverID }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        write(servers, defaults: defaults)
    }

    /// Removes one account's entry. The key goes when it was the last.
    static func remove(serverID: String, defaults: UserDefaults) {
        let id = JellyfinID.normalized(serverID)
        let servers = loadServers(defaults: defaults)
        guard servers.contains(where: { $0.serverID == id }) else { return }
        write(servers.filter { $0.serverID != id }, defaults: defaults)
    }

    private static func write(_ servers: [JellyfinStoredServer], defaults: UserDefaults) {
        if servers.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(servers) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    // MARK: Tokens

    static func token(recordID: String, secrets: any SecretStore) -> String? {
        secrets.string(key: tokenKey(recordID: recordID))
    }

    static func saveToken(_ token: String, recordID: String, secrets: any SecretStore) {
        secrets.save(key: tokenKey(recordID: recordID), data: Data(token.utf8))
    }

    static func deleteToken(recordID: String, secrets: any SecretStore) {
        secrets.delete(key: tokenKey(recordID: recordID))
    }

    // MARK: 2.0 keys

    /// The keys 2.0 builds before equal accounts wrote. Never written again.
    enum Legacy {
        static let accountsKey = "JellyfinAccounts"
        static let activeAccountKey = "JellyfinActiveAccountID"
        static let linkedAccountsKey = "JellyfinLinkedAccounts"
        static let tokenPrefix = "JellyfinAccessToken"
        static let linkedTokenPrefix = "JellyfinLinkedAccessToken"

        static func tokenKey(accountID: String) -> String { "\(tokenPrefix).\(accountID)" }
        static func linkedTokenKey(accountID: String) -> String { "\(linkedTokenPrefix).\(accountID)" }
    }

    /// Drops what 2.0 builds stored for Jellyfin (docs/accounts/
    /// equal-accounts-plan.md §4.2): the saved and the linked users and their
    /// tokens. Runs only when one of those keys is there, so a 1.9 container,
    /// or one already dropped, is not written to. Unreadable records still
    /// lose their keys; only their tokens cannot be found.
    /// - Returns: the servers the dropped records were for (normalised), so
    ///   the facade can forget their sessions. Empty when nothing was there.
    @discardableResult
    static func dropLegacyKeys(storage: AccountStorage) -> Set<String> {
        let defaults = storage.defaults
        let keys = [Legacy.accountsKey, Legacy.activeAccountKey, Legacy.linkedAccountsKey]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return [] }
        let saved = legacyRecords(key: Legacy.accountsKey, defaults: defaults)
        let linked = legacyRecords(key: Legacy.linkedAccountsKey, defaults: defaults)
        for record in saved {
            storage.secrets.delete(key: Legacy.tokenKey(accountID: record.id))
        }
        for record in linked {
            storage.secrets.delete(key: Legacy.linkedTokenKey(accountID: record.id))
        }
        for key in keys {
            defaults.removeObject(forKey: key)
        }
        jellyfinAccountLogger.notice("Dropped the Jellyfin sign-ins of an earlier 2.0 build")
        return Set((saved + linked).map(\.serverID))
    }

    /// The records a 2.0 key lists, read leniently: only the two ids they
    /// are made of.
    private static func legacyRecords(key: String, defaults: UserDefaults) -> [(id: String, serverID: String)] {
        struct IDs: Decodable {
            let serverID: String
            let userID: String
        }
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(LossyArray<IDs>.self, from: data) else { return [] }
        return decoded.elements.map {
            (JellyfinAccountRecord.accountID(serverID: $0.serverID, userID: $0.userID), JellyfinID.normalized($0.serverID))
        }
    }
}
