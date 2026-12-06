import Foundation

/// One stored profile (docs/accounts/equal-accounts-plan.md §4.1): a storage
/// scope and the driving users that open it.
struct StoredProfile: Codable, Sendable, Hashable {
    /// The storage scope (`activeProfileID`). Downloads, IPTV sources, pins,
    /// remembered tracks, Trakt and Seerr are filed under it. Never changes
    /// once stored.
    let scopeID: String
    /// The driving users that open this profile. Empty once every key moved
    /// to another profile: the profile is then kept, unreachable, and its
    /// data stays on disk.
    var driverKeys: [ProfileDriverKey]
}

/// The stored profiles (`DuskProfiles.v1`): which storage scope opens for
/// which driving user (docs/accounts/equal-accounts-plan.md §4.1, §4.2).
///
/// The scope is stored, not derived from an account, so it survives the
/// driving account being removed (takeover: `rebind`) and a sign-out of
/// everything: nothing here is cleared on sign-out, and signing in again to
/// the same account finds the same profile.
///
/// The store never invents a scope string. A new profile is minted with the
/// string the account derives for its user (`MediaAccountSession
/// .derivedScopeID`), which is exactly the string 1.9 used, so a 1.9 install
/// never gets a scope it did not have.
///
/// Persisted shape, never changed: JSON `[{"driverKeys": [String], "scopeID":
/// String}]` in UserDefaults. Unreadable data reads as no profiles; one
/// unreadable entry is skipped.
struct ProfileStore {
    static let defaultsKey = "DuskProfiles.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Every stored profile, in the order they were first stored.
    var profiles: [StoredProfile] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode(LossyArray<StoredProfile>.self, from: data) else {
            return []
        }
        return decoded.elements
    }

    /// The scope `key` opens; nil when no profile holds it. Writes nothing.
    func scopeID(holding key: ProfileDriverKey) -> String? {
        profiles.first { $0.driverKeys.contains(key) }?.scopeID
    }

    /// The driving keys that open `scopeID`; empty for an unknown scope.
    func driverKeys(scopeID: String) -> [ProfileDriverKey] {
        profiles.first { $0.scopeID == scopeID }?.driverKeys ?? []
    }

    /// The scope `key` opens. When no profile holds the key yet, the profile
    /// with scope `mint` takes it (the driving user's derived scope: that is
    /// the data 1.9 filed for this user), or a new profile with that scope is
    /// stored.
    @discardableResult
    func scopeID(for key: ProfileDriverKey, minting mint: String) -> String {
        var profiles = profiles
        if let held = profiles.first(where: { $0.driverKeys.contains(key) }) {
            return held.scopeID
        }
        if let index = profiles.firstIndex(where: { $0.scopeID == mint }) {
            profiles[index].driverKeys.append(key)
        } else {
            profiles.append(StoredProfile(scopeID: mint, driverKeys: [key]))
        }
        save(profiles)
        return mint
    }

    /// Takeover: the profile with `scopeID` keeps its scope and its keys and
    /// gains `key`. A profile that held `key` loses it and is kept, even with
    /// no key left. Stores the profile when `scopeID` was not stored yet.
    func rebind(scopeID: String, to key: ProfileDriverKey) {
        var profiles = profiles
        for index in profiles.indices where profiles[index].scopeID != scopeID {
            profiles[index].driverKeys.removeAll { $0 == key }
        }
        if let index = profiles.firstIndex(where: { $0.scopeID == scopeID }) {
            if !profiles[index].driverKeys.contains(key) {
                profiles[index].driverKeys.append(key)
            }
        } else {
            profiles.append(StoredProfile(scopeID: scopeID, driverKeys: [key]))
        }
        save(profiles)
    }

    private func save(_ profiles: [StoredProfile]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(profiles) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// An array that decodes the elements it can and skips the rest, so one
/// unreadable entry (written by a later build, damaged) never loses the
/// others or crashes the launch.
struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                // A failed decode does not advance the container: step over
                // the unreadable element.
                do { _ = try container.decode(Skipped.self) } catch { break }
            }
        }
        self.elements = elements
    }

    private struct Skipped: Decodable {
        init(from decoder: any Decoder) throws {}
    }
}
