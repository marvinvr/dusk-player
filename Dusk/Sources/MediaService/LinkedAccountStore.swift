import Foundation

/// Which linked accounts each profile scope uses (docs/jellyfin/04-architecture.md
/// §7.3). Linked accounts are filed per scope, like IPTV sources: switching
/// profile also switches which extra servers are present. The accounts
/// themselves (records, credentials) are their provider's (`AccountLinking`).
///
/// New keys only, written only once an account is linked:
/// - UserDefaults `LinkedAccounts.<scopeID>`: `[String]` account ids, in the
///   order they were added.
enum LinkedAccountStore {
    static let keyPrefix = "LinkedAccounts"

    static func key(scopeID: String) -> String { "\(keyPrefix).\(scopeID)" }

    static func accountIDs(scopeID: String, defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key(scopeID: scopeID)) ?? []
    }

    static func save(_ accountIDs: [String], scopeID: String, defaults: UserDefaults = .standard) {
        if accountIDs.isEmpty {
            defaults.removeObject(forKey: key(scopeID: scopeID))
        } else {
            defaults.set(accountIDs, forKey: key(scopeID: scopeID))
        }
    }

    /// Every scope's linked accounts.
    static func allScopes(defaults: UserDefaults = .standard) -> [String: [String]] {
        let prefix = "\(keyPrefix)."
        var scopes: [String: [String]] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let ids = value as? [String] else { continue }
            scopes[String(key.dropFirst(prefix.count))] = ids
        }
        return scopes
    }

    static func removeAll(defaults: UserDefaults = .standard) {
        for scopeID in allScopes(defaults: defaults).keys {
            defaults.removeObject(forKey: key(scopeID: scopeID))
        }
    }
}
