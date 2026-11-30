import Foundation

/// IPTV sources per Plex profile. The source list (names and URLs) is a plain
/// preference in UserDefaults, keyed by profile like other per-user settings;
/// header values and server login passwords are secrets and live in the
/// Keychain (one item each, a dictionary keyed by source id).
struct IPTVSourceStore {
    private static let defaultsKeyPrefix = "IPTVSources."
    private static let keychainKey = "IPTVSourceHeaderValues"
    private static let passwordKeychainKey = "IPTVSourcePasswords"

    private let defaults: UserDefaults
    /// Seams for tests: the Keychain is unavailable to a hostless test bundle.
    private let secrets: SecretStorage
    private let passwords: SecretStorage

    struct SecretStorage: Sendable {
        var load: @Sendable () -> Data?
        var save: @Sendable (Data) -> Void
        var delete: @Sendable () -> Void

        static let keychain = SecretStorage(
            load: { KeychainHelper.load(key: IPTVSourceStore.keychainKey) },
            save: { KeychainHelper.save(key: IPTVSourceStore.keychainKey, data: $0) },
            delete: { KeychainHelper.delete(key: IPTVSourceStore.keychainKey) }
        )

        static let passwordKeychain = SecretStorage(
            load: { KeychainHelper.load(key: IPTVSourceStore.passwordKeychainKey) },
            save: { KeychainHelper.save(key: IPTVSourceStore.passwordKeychainKey, data: $0) },
            delete: { KeychainHelper.delete(key: IPTVSourceStore.passwordKeychainKey) }
        )
    }

    init(
        defaults: UserDefaults = .standard,
        secrets: SecretStorage = .keychain,
        passwords: SecretStorage = .passwordKeychain
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.passwords = passwords
    }

    func sources(profileID: String) -> [IPTVSource] {
        guard let data = defaults.data(forKey: Self.defaultsKeyPrefix + profileID),
              let sources = try? JSONDecoder().decode([IPTVSource].self, from: data) else {
            return []
        }
        return sources
    }

    func save(_ sources: [IPTVSource], profileID: String) {
        let key = Self.defaultsKeyPrefix + profileID
        guard !sources.isEmpty, let data = try? JSONEncoder().encode(sources) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    func headerValue(for sourceID: UUID) -> String? {
        Self.load(secrets)[sourceID.uuidString]
    }

    func setHeaderValue(_ value: String?, for sourceID: UUID) {
        Self.set(value, for: sourceID, in: secrets)
    }

    /// A server login's password.
    func password(for sourceID: UUID) -> String? {
        Self.load(passwords)[sourceID.uuidString]
    }

    func setPassword(_ value: String?, for sourceID: UUID) {
        Self.set(value, for: sourceID, in: passwords)
    }

    private static func set(_ value: String?, for sourceID: UUID, in storage: SecretStorage) {
        var all = load(storage)
        // A password may be spaces; only an empty value removes it.
        all[sourceID.uuidString] = value?.isEmpty == false ? value : nil
        guard !all.isEmpty, let data = try? JSONEncoder().encode(all) else {
            storage.delete()
            return
        }
        storage.save(data)
    }

    private static func load(_ storage: SecretStorage) -> [String: String] {
        guard let data = storage.load(),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return values
    }
}
