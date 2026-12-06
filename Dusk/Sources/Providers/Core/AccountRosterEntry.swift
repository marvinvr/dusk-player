import Foundation

/// One account in the roster, as `DuskAccounts.v1` stores it
/// (docs/accounts/equal-accounts-plan.md §4.2). Credentials and the account's
/// own state are its provider's; this only says which accounts exist, of which
/// kind, and in which order. The first one drives Switch User and the session
/// gate.
///
/// Persisted: the field names and the id formats never change.
struct AccountRosterEntry: Codable, Sendable, Hashable, Identifiable {
    /// `plex`, `plex-<8 hex>` or `jellyfin-<serverID>` (`mintID`). The first
    /// Plex account is `plex` and keeps the key names it had before the
    /// roster (`PlexAccountKeys`).
    let id: String
    let kind: ProviderKind
    /// Who the account is: the Plex account uuid, the Jellyfin server id.
    /// nil until learned: the `plex` entry of a container from before the
    /// roster has none until its first online bootstrap.
    var identity: String?

    /// The first Plex account, and every install from before the roster:
    /// its server snapshots name no account (`AccountServer.accountID`).
    static let legacyAccountID = "plex"

    init(id: String, kind: ProviderKind, identity: String? = nil) {
        self.id = id
        self.kind = kind
        self.identity = identity?.nilIfEmpty
    }

    /// The same account as `other`: same kind and same known identity. An
    /// entry whose identity is still unknown matches only by id.
    func isSameAccount(as other: AccountRosterEntry) -> Bool {
        if id == other.id { return true }
        guard kind == other.kind, let identity, let otherIdentity = other.identity else { return false }
        return identity == otherIdentity
    }

    /// The id for a new account of `kind`.
    /// - Plex: `plex` while no account holds it (it is reused once free),
    ///   else `plex-` and 8 random lower-case hex digits not in `taken`.
    /// - Jellyfin: `jellyfin-<identity>`, the server id as the Jellyfin
    ///   provider normalises it. One account per server: the roster refuses
    ///   a second account with the same identity before an id is needed.
    static func mintID(kind: ProviderKind, identity: String, taken: Set<String>) -> String {
        switch kind {
        case .plex:
            let first = legacyAccountID
            guard taken.contains(first) else { return first }
            while true {
                let candidate = "plex-" + String(format: "%08x", UInt32.random(in: .min ... .max))
                if !taken.contains(candidate) { return candidate }
            }
        case .jellyfin:
            return "jellyfin-\(identity)"
        }
    }
}

/// Why the roster refused a change.
enum AccountRosterError: Error, Equatable, LocalizedError {
    /// The account is in the roster already.
    case duplicate
    /// Not possible yet: the facade's interim verbs (EA-00) only do what the
    /// app did before the roster.
    case unsupported

    var errorDescription: String? {
        switch self {
        case .duplicate: "This account is already in Dusk."
        case .unsupported: "This account can’t be added yet."
        }
    }
}
