import Foundation

/// The roster on disk (`DuskAccounts.v1`, docs/accounts/equal-accounts-plan.md
/// §4.2): which accounts are signed in on this device, in order.
///
/// An install from before the roster never wrote the key. Its roster is what
/// the providers' legacy state says (`load(legacyRoster:)`: a 1.9 Plex token
/// in the Keychain is `[plex]`), read without writing anything, so a 1.9
/// container keeps exactly its keys until something changes. A key that is
/// present wins, even when empty: that is a signed-out device.
///
/// Persisted shape, never changed: JSON `[{"id": String, "identity": String?,
/// "kind": String}]` in UserDefaults. Unreadable data reads as never written;
/// one unreadable entry (an unknown kind) is skipped.
struct AccountRosterStore {
    static let defaultsKey = "DuskAccounts.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored roster; nil when it was never written (or is unreadable).
    /// A repeated id keeps its first entry.
    var storedEntries: [AccountRosterEntry]? {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode(LossyArray<AccountRosterEntry>.self, from: data) else {
            return nil
        }
        var seen = Set<String>()
        return decoded.elements.filter { seen.insert($0.id).inserted }
    }

    /// The roster: the stored one, else `legacyRoster()` (asked only then).
    /// Writes nothing.
    func load(legacyRoster: () -> [AccountRosterEntry]) -> [AccountRosterEntry] {
        storedEntries ?? legacyRoster()
    }

    /// Stores `entries` in order. An empty roster is stored as empty, not
    /// removed: it must not read as an install from before the roster.
    func save(_ entries: [AccountRosterEntry]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
